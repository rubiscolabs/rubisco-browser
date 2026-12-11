# Ladybird
An ***unofficial*** project to embed the Ladybird browser in your Flutter app.

## How to integrate
We currently only support **MacOS**. Linux support will begin shortly as we get the groundwork in-place, then we will target new platforms as Ladybird supports.

## Status
This project is ***very*** early. 

## How to use
1. Run `flutter pub add ladybird`
2. Build a basic window, following the `example.dart`
3. `flutter run -d macos`
Note: This clones Ladybird into `third_party/ladybird`, pins it to the revision in `third_party/ladybird.version`, and then builds it locally with the official `ladybird.py` script. I recommend navigating to the `macos` folder in your app, and running `pod install`,
as when flutter runs `pod install` automatically you cannot see build process. This will take a while! Compiling a web browser takes a lot of time.

To update Ladybird to a newer upstream commit, rebase `LADYBIRD_REF` in `third_party/ladybird.version` (the fork's `feat/flutterbird` branch, which is upstream master plus libbird's embedding hooks) onto upstream master, then set `LADYBIRD_REVISION` to the resulting commit and rerun your build. `libbird` will fetch the repository and move the checkout to the new pinned revision automatically.

## Native builds: compile locally, or use a prebuilt copy
Compiling Ladybird and the engine takes hours. For macOS (Apple Silicon), iOS (arm64 devices),
Android (arm64) and Linux (x64 and arm64) a prebuilt copy of the native code can be used instead, which makes a build take minutes and
needs no Rust, Ladybird checkout, or toolchain for Ladybird. (A Linux app still needs what any Flutter
Linux app does, as the plugin is compiled with it.)

The Linux copy is built on Ubuntu 24.04, so it needs a system at least as new (glibc 2.39): an older
glibc cannot load it. Compiling where there is no Qt 6.10 or newer, as there, also has Ladybird build
Qt, which takes longer and needs the X11 and Wayland development packages that CI installs.

The arm64 Linux copy (`linux-arm64`, for arm64 phones and computers) comes from CI's arm64 runner
on the same terms. An x64 Linux machine can also make one itself, which the next build there finds
in the download cache:

```sh
packages/libbird/tool/build_linux_arm64.sh
```

It builds in an emulated arm64 Fedora container (podman, and QEMU's user-mode emulation) with x64
compilers the host runs natively, so compiling is not slowed down by the emulation (a few hours
the first time, as an x64 build). It builds the pinned
Ladybird revision in a checkout of its own (under `~/.cache/libbird-native/linux-arm64-build`), and
links against the Fedora release in `tool/linux_arm64/Containerfile`, so what it makes needs that
release's glibc or newer. An arm64 app build is the Flutter half only, which Flutter does not
cross-compile: run it on arm64, or emulated, with `LIBBIRD_NATIVE_MODE=prebuilt`.

By default a build uses the copy CI made, and compiles only when there is none, saying so in a
warning. `LIBBIRD_NATIVE_MODE` chooses otherwise:

| Mode       | What happens                                                                                  |
|------------|-----------------------------------------------------------------------------------------------|
| `auto`     | The default. Use the copy if there is one for this exact source; otherwise warn and compile. It also warns and compiles when the Ladybird checkout has uncommitted changes or commits past the pin, which no copy holds. |
| `prebuilt` | Use the copy built by CI. Fails with a message if there is none, rather than compiling. |
| `local`    | Always compile here, as the sections above describe.                                    |

```sh
LIBBIRD_NATIVE_MODE=prebuilt flutter run -d macos --release
```

On iOS the same setting applies to the app's `LadybirdEngine` Xcode target. There is no copy for the
simulator, which always compiles.

To make a machine always use one, put the word in `packages/libbird/native_mode.local` (ignored by
git). The environment variable wins over the file. Switching back and forth is safe: each platform
build clears what the other left behind.

### Which copy is the right one
A copy is only valid for the source it was built from, so it is looked up by a *fingerprint* of the
pinned Ladybird revision (`third_party/ladybird.version`) and the engine's own sources (`cpp/`, the
Android CMake file and JNI sources, the macOS podspec, and the iOS CMake file, native sources and
build script). Print it with:

```sh
packages/libbird/tool/libbird_native.sh fingerprint
```

Changing any of those gives a new fingerprint, so a stale copy is never used. Flutter-side code (Dart,
Swift, the Android plugin's Java) is compiled by your app in both modes and is not part of it. The one
exception is the Java plugin's `native` method signatures, which have to match the engine: if you
change them, build a new copy, or use `local`.

Copies are downloaded from the release `libbird-native-<fingerprint>` of
`rubiscolabs/rubisco-browser`, verified against their SHA-256, and cached in
`~/.cache/libbird-native`. For a fork or a mirror, set `LIBBIRD_NATIVE_REPO` or
`LIBBIRD_NATIVE_BASE_URL`. A private repository works if the GitHub CLI (`gh`) is signed in.

### Publishing copies
The `Native artifacts` workflow (`.github/workflows/native-artifacts.yml`) builds a copy for each
platform and attaches it to the release for the current fingerprint. It runs when the engine or the
Ladybird pin changes on `main`, skips platforms that already have a copy, and can be started by hand
(with `force` to rebuild one that exists). After moving the pin or changing the engine, wait for it
before using `prebuilt` or `auto`.

What is in a copy:
- **macOS:** the contents of `cpp/build/LadybirdBundle` (the engine, Ladybird's libraries, its helper
  processes, resources and ICU data), unpacked into the same place a local build puts them.
- **Android:** the native libraries a local build packages (the engine, the plugin, the helper
  processes, the C++ runtime), plus Ladybird's assets and the SDL3 jar, unpacked into the
  Gradle build's `generated/` directory.
- **Linux:** laid out like the app bundle (`lib/` with the engine and the libraries, `libexec/` with
  the helper processes, `share/` with resources), unpacked into `cpp/build/LadybirdBundleLinux`
  (`LadybirdBundleLinux-arm64` for arm64).
  Packaging it needs `patchelf`: Ladybird's build leaves paths into its own build tree in the
  libraries and helpers, which `libbird_native.sh relocate-linux` replaces with paths relative to each
  file. The Linux app workflow runs the same on the bundle it builds.

## Checking the embedding after moving the Ladybird pin
`tool/engine_smoke_check.dart` drives the engine's C ABI directly (no Flutter, no window) and
checks that navigation, painting and wheel input still reach the page:

```sh
flutter build macos --debug
APP=build/macos/Build/Products/Debug/flutterbird.app
mkdir -p /tmp/libbird-home && ln -sfn "$PWD/packages/libbird/third_party/ladybird/Base/res" /tmp/libbird-home/.lagom
(cd "$APP/Contents/MacOS" && HOME=/tmp/libbird-home dart run \
    ../../../packages/libbird/tool/engine_smoke_check.dart "$APP/Contents/Resources/libengine.dylib")
```

The ABI is positional, so an engine change that renumbers an event type (Ladybird inserted
`MouseCancel` before `MouseWheel`, which silently turned every wheel event into a cancel) breaks
scrolling with no compile error. `engine.h` therefore defines its own event-type names and
`engine.cpp` maps them onto the engine's, and this check catches the rest.

## Windows (experimental, untested)

Windows is written but has never been built or run. It shows the engine's frames
without copying them through the CPU: Ladybird's compositor draws into Direct3D
textures it shares by handle, `engine.cpp` hands the handle to the plugin
(`acquire_latest_windows_d3d_frame`), and the plugin (`windows/ladybird_texture.cpp`)
opens it on the Direct3D 11 device that Flutter's renderer (ANGLE) uses, found
from Flutter's render thread. Flutter then draws the texture as it is.

Building, in an "x64 Native Tools Command Prompt for VS" with the C++ Clang tools,
Git for Windows, Python, Rust, CMake and Ninja:

1. `cd packages\libbird\third_party\ladybird` and `py Meta\ladybird.py build`.
   (Or set `LIBBIRD_BUILD_LADYBIRD=1` and let the engine's CMake do it.)
2. `flutter build windows` (or `flutter run -d windows`) from the app, in the same
   prompt. The engine is compiled by `clang-cl` as an external project of
   `windows/CMakeLists.txt`; the plugin and the app by Visual Studio's compiler.
   With `LIBBIRD_NATIVE_MODE=prebuilt` or `auto` the copy CI built is unpacked
   instead (the "Native artifacts" workflow has a Windows job).

If a page shows nothing:

- Look for `[ladybird][windows]` lines in the console (or in DebugView).
  "ANGLE's Direct3D 11 device could not be found" means the render thread could
  not reach ANGLE's device; "Opening the engine's shared texture failed" means
  the handle could not be opened on it.
- `LADYBIRD_WINDOWS_FRAME_MODE=copy` copies each frame into a texture of the
  plugin's own, on the same device. If that works and the default does not,
  ANGLE does not accept the engine's texture as it is.
- With two GPUs, the compositor uses the first adapter that supports Direct3D 12
  (the one `QT_D3D_ADAPTER_INDEX` names for the UI), which may not be the one
  Flutter draws with; textures cannot be shared across adapters.

The app is one instance: starting it again hands its links to the running one
(`RUBISCO_NEW_INSTANCE=1` starts one of its own). "Default browser" in the
settings lists the app among the browsers Windows offers and opens Windows'
settings, where the user chooses it.

## What is supported
- Launching a browser window on MacOS
- Basic navigation
- Interacting with web pages
- Scrolling

## What needs to be supported
- Linux
- Some window jank
- Content bindings (running JS, etc)
- Multi-window tabs
- Callbacks for creating new tabs, etc

It should also be noted that ladybird itself is very early, so you'll encounter a mix of issues introduced by both this library and Ladybird.

## Why?
Mostly because it's fun. I want to learn more low level Flutter stuff with Textures and such. Also, Ladybird is cool to work with and I am looking to implement [FlutterBird](https://github.com/rubiscolabs/rubisco-browser), a *creatively named* Flutter-based frontend for Ladybird.
