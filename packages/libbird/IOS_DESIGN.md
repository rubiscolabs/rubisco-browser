# Rubisco Browser on iOS

Status 2026-12-02: builds, and the engine starts on an iPhone 12. The fork's
side is `edee82ab4b`.

**The helpers are not ExtensionFoundation extensions**, whatever the sections
after "How to build" say. iOS gave those about 34 MiB each, and the entitlement
that raises an app's limit neither works for them nor can be signed with a free
account. They are old-style `NSExtension` app extensions declared as AR viewers
with an app's process type, started with private API, which had about 2 GiB (the
technique of Reynard Browser and LiveContainer). So: sideload only, and an iOS
update may break it. See `ios/App/LadybirdExtensionAPI.h`.

Other things the phone taught, all handled in the fork: no `shm_open()`, and so
little address space that the JavaScript heap, the typed array cage and the
parser's and regex compiler's zones are all far smaller. Each helper keeps its
output in `tmp/` of its own container.

## How to build

```bash
rustup target add aarch64-apple-ios --toolchain 1.98.0
```

```bash
flutter run --release
```

- The app's `LadybirdEngine` Xcode target runs `tool/xcode_ios_engine.sh` before
  anything that links the engine. The first build compiles every dependency for
  iOS and takes hours, with little to show for it in `flutter run`; to watch it,
  run `bash packages/libbird/tool/build_ios.sh` first. Later builds only compile
  what changed.
- To use the copy CI built instead, see "Native builds" in the README
  (`ios-arm64`, devices only).
- `tool/setup_ios_project.rb` sets up the Xcode project (the engine target and
  the four helper extensions) if it is regenerated. Check that signing is set for
  the app and the extensions.

Where it differs from the design below: there is no bootstrap server at all (each
side makes its own port and XPC swaps them).

Not done: audio and video playback (no audio backend, and no media or audio
extensions), private tabs (they will likely crash and are not hidden), the HTTP
disk cache, site isolation, and recovering from a helper that dies.

## Recommendation

Keep Ladybird multi-process and run each helper as an **app extension** of the
Rubisco app, launched with ExtensionFoundation (iOS 26 and later) and connected
over XPC. XPC only hands each helper a Mach port; from there Ladybird's own Mach
IPC and IOSurface frame sharing run as they do on macOS.

Do not bring back the single-process port that `36a8169` removed. It needed the
most engine patching, which is what made it unshippable to maintain.

Before touching Ladybird, spend a throwaway Xcode project proving the four things
this rests on (phase 0). If they fail, the design changes.

## What Apple allows

| Route | Processes | JIT | Who can install it |
| --- | --- | --- | --- |
| Development build or sideload, ExtensionFoundation | Own extensions, iOS 26+ | No | Your devices, sideloaders |
| BrowserEngineKit with Apple's browser engine entitlement | Web content (many), one networking, one rendering | Yes, in web content | Users in the EU, or Japan on iOS 26.2+ |
| App Store elsewhere | WebKit only | | A Ladybird app is not allowed |

- The entitlement asks for 90% of web-platform-tests and 80% of Test262 without
  JIT, plus security and privacy commitments. Ladybird reported passing the WPT
  bar in October 2025.
- Apple's terms limit those builds to those regions. Whether you can develop with
  BrowserEngineKit before being granted the entitlement: assume not.

So the first target is **a build that runs on your own iPhone**. BrowserEngineKit
is a second backend for the same seam later, if you want to distribute.

## Shape

```
Rubisco app process                       app extensions (one process each)
  Flutter UI                               WebContent     (ladybird-render)
  engine (LibWebView, the "Browser")  XPC  Compositor     (ladybird-gpu)
  Swift process host  ──────────────────▶  RequestServer  (ladybird-net)
        ▲                                  ImageDecoder   (ladybird-image)
        └── IOSurface frames (Mach) ────── later: Audio, Media, VideoDecoder
```

All Ladybird code goes into **one dynamic framework** that the app and every
extension link. Each extension is a few lines of Swift that call its service's
entry point. (The macOS libraries total about 220 MB, so a copy per extension is
not an option.)

### Launching a helper

1. The Browser wants a helper. In place of `posix_spawn`, it calls a launcher the
   embedder registered.
2. Swift starts the extension (`AppExtensionProcess`), opens an XPC session and
   learns its pid.
3. The Browser registers the child's transport ports under that pid, exactly as
   `Process::spawn_with_transport` does on macOS.
4. Swift sends the arguments and a send right to the Browser's bootstrap port
   (`xpc_dictionary_set_mach_send`, public in the iOS SDK).
5. The service runs the handshake it already has
   (`bootstrap_transport_from_server_port`). Nothing after this is iOS-specific.

### One process of each kind

Ladybird starts helpers per site and per tab. An extension appears to give one
process (the API takes only an identity), so the first version runs:

| Helper | How to keep it to one |
| --- | --- |
| WebContent | New: a "all tabs share one process" mode. No existing mode does this |
| RequestServer | Existing option: `maximum_site_request_servers = 0`, set in `engine.cpp`'s `create_platform_options` |
| ImageDecoder, media, audio | Existing: site isolation off, so they follow the one WebContent |
| Compositor | Already one |

The cost is no site isolation, and one page crash takes every tab's page with it.
If phase 0 shows an extension can have several processes, or by shipping a few
identical renderer extensions, this can be relaxed without changing the design.

## Changes to the fork

Kept to what only the engine can do. Items 1, 2 and 4 are reasonable upstream.

| # | Change | Size |
| --- | --- | --- |
| 1 | `AK/Platform.h`: define `AK_OS_IOS` from `TargetConditionals.h`. Apple's clang does not define `__IOS__`, so today an iOS build is treated as macOS | Small |
| 2 | Widen the Apple guards iOS also needs (IOSurface, Metal, Mach, CoreText), in C++ (`AK_OS_MACOS`: 367 uses in 129 files, only some relevant) and Rust (`target_os = "macos"`: about 17 files) | Large, mechanical. Most of the diff |
| 3 | Leave out what iOS has no use for or forbids: Seatbelt sandbox (no-op, as on Android), ProcessReaper, CPU profiler, window-server render clock, camera, audio device enumeration | Medium |
| 4 | A launcher hook in `WebView::Process::spawn_with_transport`, replacing `Core::Process::spawn` | Small |
| 5 | A bootstrap listener that does not call `bootstrap_register`, and a service start-up path that takes the port instead of a server name | Small |
| 6 | The shared-renderer tab mode | Small |
| 7 | JIT off: `-DENABLE_JS_JIT=OFF` exists. LibWasm has its own JIT with a runtime disable but I found no build option | Small |

Service entry points should need no fork change: our CMake can compile each
`Services/*/main.cpp` with `ladybird_main` renamed.

## Changes outside the fork

**Build** (`packages/libbird`)
- Cross-compile for `arm64-ios` and the simulator, using the Android build as the
  model and the old triplets (`git show 36a8169^:packages/libbird/ios/...`). Rust
  targets are already installed. Add the triplets as an overlay from libbird.
- Produce the framework; teach `hook/build.dart` and `libbird_native.sh` an iOS
  platform. Prebuilt copies and CI come last.

**Plugin** (`packages/libbird/ios`)
- Revive the removed Swift plugin for its texture and pump code (`CADisplayLink`).
- Reuse `macos_view_backend` for IOSurface frames.
- The process host: launch, XPC, interruption (maps to Ladybird's crash handling).

**App**
- New `ios/` Runner with the extension targets and extension points. A plugin
  cannot add these.
- Bring back `Platform.isIOS` branches. The mobile UI from Android is the base.
- Later parity: keyboard and IME, file picker, passkeys, location, share, being
  the default browser (its own entitlement).

## Phases

| Phase | Work | Done when |
| --- | --- | --- |
| 0. Spike | Tiny Swift app and extension on a real device, no Ladybird | The four checks below pass |
| 1. Compiles | Fork items 1-3 and 7, triplets, dependencies | Every needed library and service links for `arm64-ios` |
| 2. One page | Fork items 4-6, framework, extensions, process host | A page renders on device from a bare test view |
| 3. In the app | Plugin, input, mobile UI | You can browse with several tabs |
| 4. Usable | Audio and video, backgrounding, memory pressure, downloads, parity | Daily-drivable |
| 5. Optional | BrowserEngineKit host: media and audio fold into the rendering process, image decoding into web content, JIT back on | Entitlement-ready |

### Phase 0 checks

1. The app launches its extension, and Mach rights travel both ways (including a
   receive right in a `mach_msg`).
2. An IOSurface made in the extension shows up in the app.
3. Metal renders inside the extension.
4. `os_proc_available_memory()` in the extension is enough for a renderer, with
   and without `EnhancedSecurity`.

Also record: whether a second `AppExtensionProcess` gives a second process, what
happens on backgrounding, and whether any of it works in the simulator.

## Risks, worst first

1. **Extension memory limits.** Not documented, as far as I found. A renderer
   with every tab in it could easily need hundreds of MB.
2. **Metal or Mach ports restricted in extensions.** Phase 0 exists for this.
3. **Dependencies for iOS** (Skia, ANGLE, FFmpeg, curl and others). The old
   branch built them, thousands of upstream commits ago.
4. **No JIT.** JavaScript runs in the interpreter only.
5. **Merge burden.** Upstream does not build iOS, so item 2 can break silently on
   every sync. A CI compile job should come with phase 1.

If 1 or 2 fails, the fallbacks are BrowserEngineKit (needs the entitlement) or a
single process (much more engine change). Decide then, with numbers.

## Needed from you

- An iPhone or iPad on iOS 26 or later, and your Apple Developer team. A free
  team may not be enough for what the extensions need.
- Whether distribution matters. If you want EU or Japan users, request the
  entitlement early; it takes Apple's review.

## Sources

- [Alternative browser engines in the EU](https://developer.apple.com/support/alternative-browser-engines/)
  and [in Japan](https://developer.apple.com/support/alternative-browser-engines-jp/)
- [Adding support for app extensions](https://developer.apple.com/documentation/extensionfoundation/adding-support-for-app-extensions-to-your-app)
  and [AppExtensionProcess](https://developer.apple.com/documentation/extensionfoundation/appextensionprocess)
- [BrowserEngineKit architecture](https://developer.apple.com/documentation/browserenginekit/designing-your-browser-architecture)
- The iOS 27.1 SDK headers and Swift interfaces, for the Mach port, IOSurface and
  extension APIs
