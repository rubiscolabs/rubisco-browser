#!/usr/bin/env bash
# Chooses between compiling libbird's native code (Ladybird and the engine) and
# using a prebuilt copy of it, and fetches or packages the prebuilt copy.
#
# Every build step that has to decide (the macOS pod, the iOS app's Xcode build,
# the Android Gradle build,
# the Linux plugin's CMake file, the Dart build hook) asks this script, so the decision is made one way.
#
#   libbird_native.sh mode [platform]           local or prebuilt, as resolved
#   libbird_native.sh fingerprint               what a prebuilt copy must match
#   libbird_native.sh tag                       the release that holds it
#   libbird_native.sh asset-name <platform>     the file for a platform
#   libbird_native.sh fetch <platform> <dest>   download, verify and unpack it
#   libbird_native.sh package <platform> <src> <out-dir>
#                                               pack a build's output (CI)
#   libbird_native.sh relocate-linux <root>     make the Linux libraries and
#                                               helpers under <root> find each
#                                               other wherever <root> is
#   libbird_native.sh check-linux-baseline <root>
#                                               fail if anything under <root>
#                                               needs a newer glibc than the
#                                               oldest system released for
#                                               (LIBBIRD_LINUX_GLIBC_BASELINE
#                                               names another)
#
# Platforms: macos-arm64, ios-arm64, android-arm64-v8a, linux-x64, linux-arm64,
# windows-x64.
#
# The mode comes from, in this order:
#   1. the LIBBIRD_NATIVE_MODE environment variable,
#   2. a one-word file, packages/libbird/native_mode.local (ignored by git),
#   3. "auto".
# and is one of:
#   auto      prebuilt when there is a copy for this exact source, else warn and
#             compile. Also compiles, with a warning, when the Ladybird checkout
#             has changes of its own, which no copy holds.
#   prebuilt  use the copy built by CI for this exact source (see "fingerprint").
#             Fails when there is none, rather than compiling.
#   local     compile Ladybird and the engine here. Needs the toolchains, takes
#             hours the first time.
#
# Other settings:
#   LIBBIRD_NATIVE_REPO      GitHub repository whose releases hold the copies
#   LIBBIRD_NATIVE_BASE_URL  where releases are downloaded from, for a mirror
#   LIBBIRD_NATIVE_CACHE     where downloads are kept between builds

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
VERSION_FILE="${PACKAGE_ROOT}/third_party/ladybird.version"

REPOSITORY="${LIBBIRD_NATIVE_REPO:-rubiscolabs/rubisco-browser}"
BASE_URL="${LIBBIRD_NATIVE_BASE_URL:-https://github.com/${REPOSITORY}/releases/download}"
CACHE_DIR="${LIBBIRD_NATIVE_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/libbird-native}"

# Written next to what a fetch unpacks, so that the next one can tell it is there.
STAMP_NAME=".libbird-native-fingerprint"
MANIFEST_NAME="LIBBIRD_NATIVE.json"

# Everything an Android copy holds, besides the sources and assets: the engine,
# the plugin that loads it, the C++ runtime, and the helper processes (found by
# the engine as lib<Name>.so in the app's native library directory).
ANDROID_NATIVE_LIBS=(
  libengine.so
  libladybird_plugin.so
  libc++_shared.so
  libladybird-audio.so
  libladybird-camera.so
  libladybird-gpu.so
  libladybird-image.so
  libladybird-media.so
  libladybird-net.so
  libladybird-probe.so
  libladybird-render.so
  libladybird-video.so
)

# Temporary directories made along the way, removed when the script ends however
# it ends. (An empty array is an error under `set -u` in the bash 3.2 that macOS
# ships, hence the odd expansion.)
TEMP_DIRS=()
cleanup() {
  if ((${#TEMP_DIRS[@]} > 0)); then
    rm -rf "${TEMP_DIRS[@]}"
  fi
}
trap cleanup EXIT

log() { echo "libbird-native: $*" >&2; }
# Xcode and Flutter show a line that starts this way as a warning.
warn() { echo "warning: libbird-native: $*" >&2; }
die() {
  log "error: $*"
  exit 1
}

sha256_of_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

sha256_of_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -d' ' -f1
  else
    shasum -a 256 | cut -d' ' -f1
  fi
}

validate_platform() {
  case "$1" in
    macos-arm64 | ios-arm64 | android-arm64-v8a | linux-x64 | linux-arm64 | windows-x64) ;;
    *) die "unknown platform '$1' (expected macos-arm64, ios-arm64, android-arm64-v8a, linux-x64, linux-arm64 or windows-x64)" ;;
  esac
}

ladybird_revision() {
  [[ -f "${VERSION_FILE}" ]] || die "missing ${VERSION_FILE}"
  local revision
  revision="$(sed -n 's/^LADYBIRD_REVISION=//p' "${VERSION_FILE}" | head -n 1 | tr -d '[:space:]')"
  [[ -n "${revision}" ]] || die "no LADYBIRD_REVISION in ${VERSION_FILE}"
  echo "${revision}"
}

# What a prebuilt copy has to match to be the one a local build would have made:
# the Ladybird revision, and the engine's own sources and build files. The
# Flutter-side code (Dart, Swift, the plugin's Java) is compiled by the app
# either way, so it is not part of this. Changing a `native` method in the Java
# plugin does mean rebuilding the copy, which shows up as an
# UnsatisfiedLinkError, not as silent breakage.
native_fingerprint() {
  local revision
  revision="$(ladybird_revision)"
  (
    cd "${PACKAGE_ROOT}"
    echo "ladybird_revision=${revision}"
    fingerprint_files | LC_ALL=C sort -u | while IFS= read -r file; do
      [[ -f "${file}" ]] || continue
      # Without carriage returns, which Git adds on Windows: a checkout there
      # has to come to the fingerprint the others do.
      printf '%s  %s\n' "$(tr -d '\r' <"${file}" | sha256_of_stdin)" "${file}"
    done
  ) | sha256_of_stdin | cut -c1-16
}

# The files the fingerprint covers, relative to the package root. In a git
# checkout that is what git knows of them, tracked or not yet added, so that
# whatever a machine leaves lying around (clangd's cache, build output, editor
# files) cannot make its fingerprint differ from CI's. Without git, as when the
# package comes from pub.dev, it is what is there.
fingerprint_files() {
  local paths=(cpp android/src/main/cpp android/CMakeLists.txt macos/ladybird.podspec windows/CMakeLists.txt
    ios/CMakeLists.txt ios/native ios/triplets ios/Classes/LadybirdIOS.h tool/build_ios.sh)
  if git -C "${PACKAGE_ROOT}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "${PACKAGE_ROOT}" ls-files --cached --others --exclude-standard -- "${paths[@]}"
  else
    local path
    for path in "${paths[@]}"; do
      [[ -e "${PACKAGE_ROOT}/${path}" ]] || continue
      (cd "${PACKAGE_ROOT}" && find "${path}" -type f \
        -not -path 'cpp/build/*' -not -path 'cpp/.cache/*' -not -name '.DS_Store')
    done
  fi
}

release_tag() { echo "libbird-native-$1"; }
asset_name() { echo "libbird-native-$1-$2.tar.gz"; }

requested_mode() {
  local value="${LIBBIRD_NATIVE_MODE:-}"
  if [[ -z "${value}" && -f "${PACKAGE_ROOT}/native_mode.local" ]]; then
    value="$(tr -d '[:space:]' <"${PACKAGE_ROOT}/native_mode.local")"
  fi
  value="${value:-auto}"
  case "${value}" in
    local | prebuilt | auto) echo "${value}" ;;
    *) die "unknown native mode '${value}' (expected local, prebuilt or auto)" ;;
  esac
}

# Whether the release for this source has the copy for a platform.
asset_exists() {
  local platform="$1" fingerprint asset tag
  fingerprint="$(native_fingerprint)"
  asset="$(asset_name "${platform}" "${fingerprint}")"
  tag="$(release_tag "${fingerprint}")"
  # A copy downloaded before needs no network to be found again.
  if verify_checksum "${CACHE_DIR}/${asset}" "${CACHE_DIR}/${asset}.sha256"; then
    return 0
  fi
  # A one-byte ranged GET rather than a HEAD: release downloads redirect to
  # storage links that are signed for GET only.
  if curl -fsSL --max-time 15 -r 0-0 -o /dev/null "${BASE_URL}/${tag}/${asset}" 2>/dev/null; then
    return 0
  fi
  # A private repository answers curl with a 404, and the GitHub CLI, if it is
  # signed in, is how to see in.
  if command -v gh >/dev/null 2>&1 &&
    gh release view "${tag}" -R "${REPOSITORY}" --json assets -q '.assets[].name' 2>/dev/null |
    grep -qx "${asset}"; then
    return 0
  fi
  return 1
}

# Whether the Ladybird checkout holds work that a prebuilt copy cannot: the
# fingerprint knows it only by the pinned revision. Changes not committed count,
# and commits on top of the pin.
ladybird_has_local_work() {
  local dir="${PACKAGE_ROOT}/third_party/ladybird" revision head
  [[ -e "${dir}/.git" ]] || return 1
  [[ -z "$(git -C "${dir}" status --porcelain --untracked-files=no 2>/dev/null)" ]] || return 0
  revision="$(ladybird_revision)"
  head="$(git -C "${dir}" rev-parse HEAD 2>/dev/null)" || return 1
  # A checkout still on an older pin is only waiting to be moved.
  [[ "${head}" != "${revision}" ]] &&
    git -C "${dir}" merge-base --is-ancestor "${revision}" "${head}" 2>/dev/null
}

resolved_mode() {
  local platform="${1:-}" requested
  requested="$(requested_mode)"
  if [[ "${requested}" != auto ]]; then
    echo "${requested}"
    return
  fi
  # Without a platform there is nothing to look for, and compiling is the choice
  # that works everywhere.
  if [[ -z "${platform}" ]]; then
    echo local
    return
  fi
  validate_platform "${platform}"
  if ladybird_has_local_work; then
    warn "the Ladybird checkout has changes of its own; compiling locally (this takes hours the first time)"
    echo local
  elif asset_exists "${platform}"; then
    echo prebuilt
  else
    warn "no prebuilt copy of $(native_fingerprint) for ${platform}; compiling locally (this takes hours the first time)"
    echo local
  fi
}

verify_checksum() {
  local archive="$1" checksum_file="$2" expected actual
  [[ -f "${archive}" && -f "${checksum_file}" ]] || return 1
  expected="$(cut -d' ' -f1 <"${checksum_file}" | head -n 1)"
  actual="$(sha256_of_file "${archive}")"
  [[ -n "${expected}" && "${expected}" == "${actual}" ]]
}

download() {
  local tag="$1" name="$2" output="$3" scratch
  mkdir -p "$(dirname "${output}")"
  if curl -fSL --retry 3 --retry-delay 2 -o "${output}.part" "${BASE_URL}/${tag}/${name}" 2>/dev/null; then
    mv "${output}.part" "${output}"
    return 0
  fi
  rm -f "${output}.part"
  if command -v gh >/dev/null 2>&1; then
    scratch="$(mktemp -d)"
    if gh release download "${tag}" -R "${REPOSITORY}" -p "${name}" -D "${scratch}" --clobber >/dev/null 2>&1 &&
      [[ -f "${scratch}/${name}" ]]; then
      mv "${scratch}/${name}" "${output}"
      rm -rf "${scratch}"
      return 0
    fi
    rm -rf "${scratch}"
  fi
  return 1
}

required_entries() {
  case "$1" in
    macos-arm64)
      echo "libengine.dylib libraries binaries/ladybird-render binaries/ladybird-net res"
      ;;
    ios-arm64)
      echo "LadybirdKit.framework/LadybirdKit LadybirdKit.framework/Info.plist LadybirdKit.framework/Lagom"
      ;;
    android-arm64-v8a)
      echo "ladybirdHelperJniLibs/arm64-v8a/libengine.so" \
        "ladybirdHelperJniLibs/arm64-v8a/libladybird_plugin.so" \
        "ladybirdHelperJniLibs/arm64-v8a/libladybird-render.so" \
        "ladybirdAssets/ladybird-assets.zip"
      ;;
    linux-x64 | linux-arm64)
      echo "lib/libengine.so libexec/ladybird-render libexec/ladybird-net share/Lagom"
      ;;
    windows-x64)
      echo "engine.dll engine.lib ladybird-render.exe ladybird-net.exe share/Lagom"
      ;;
  esac
}

check_required_entries() {
  local platform="$1" root="$2" entry missing=()
  for entry in $(required_entries "${platform}"); do
    [[ -e "${root}/${entry}" ]] || missing+=("${entry}")
  done
  if [[ "${platform}" == android-arm64-v8a ]] && ! compgen -G "${root}/sdl3Jar/*.jar" >/dev/null; then
    missing+=("sdl3Jar/*.jar")
  fi
  if ((${#missing[@]} > 0)); then
    die "${root} is missing: ${missing[*]}"
  fi
}

fetch_artifact() {
  local platform="$1" dest="$2"
  validate_platform "${platform}"
  [[ -n "${dest}" ]] || die "fetch needs a destination"

  local fingerprint asset tag want
  fingerprint="$(native_fingerprint)"
  asset="$(asset_name "${platform}" "${fingerprint}")"
  tag="$(release_tag "${fingerprint}")"
  want="${platform}:${fingerprint}"

  if [[ -f "${dest}/${STAMP_NAME}" && "$(cat "${dest}/${STAMP_NAME}")" == "${want}" ]]; then
    log "the prebuilt ${platform} copy of ${fingerprint} is already in ${dest}"
    return 0
  fi

  local archive="${CACHE_DIR}/${asset}" checksum="${CACHE_DIR}/${asset}.sha256"
  if ! verify_checksum "${archive}" "${checksum}"; then
    rm -f "${archive}" "${checksum}"
    log "downloading ${asset}"
    download "${tag}" "${asset}" "${archive}" ||
      die "no prebuilt copy for ${platform} at ${fingerprint}: ${BASE_URL}/${tag}/${asset} was not found. Build it with the \"Native artifacts\" workflow, or set LIBBIRD_NATIVE_MODE=local to compile here (LIBBIRD_NATIVE_MODE=auto does that by itself when there is no copy)."
    download "${tag}" "${asset}.sha256" "${checksum}" ||
      die "the checksum for ${asset} was not found next to it"
    if ! verify_checksum "${archive}" "${checksum}"; then
      rm -f "${archive}" "${checksum}"
      die "${asset} does not match its checksum"
    fi
  fi

  mkdir -p "${dest}"
  # Clear what the copy brings and nothing else: an Android destination also
  # holds other generated files.
  local top
  while IFS= read -r top; do
    [[ -n "${top}" && "${top}" != "." ]] || continue
    rm -rf "${dest:?}/${top}"
  done < <(tar -tzf "${archive}" | sed 's#^\./##' | cut -d/ -f1 | sed '/^$/d' | LC_ALL=C sort -u)

  tar -xzf "${archive}" -C "${dest}"
  check_required_entries "${platform}" "${dest}"
  printf '%s' "${want}" >"${dest}/${STAMP_NAME}"
  log "unpacked the prebuilt ${platform} copy of ${fingerprint} into ${dest}"
}

package_android_stage() {
  local build_dir="$1" stage="$2"
  local ladybird_build="${build_dir}/ladybird"
  local apk="${LIBBIRD_NATIVE_APK:-${build_dir}/app/outputs/flutter-apk/app-release.apk}"

  [[ -f "${apk}" ]] || die "no APK at ${apk} (set LIBBIRD_NATIVE_APK)"
  [[ -f "${ladybird_build}/generated/ladybirdAssets/ladybird-assets.zip" ]] ||
    die "no ladybird-assets.zip under ${ladybird_build}/generated"

  local libs_dir="${stage}/ladybirdHelperJniLibs/arm64-v8a" lib
  mkdir -p "${libs_dir}" "${stage}/ladybirdAssets"
  for lib in "${ANDROID_NATIVE_LIBS[@]}"; do
    unzip -j -o -q "${apk}" "lib/arm64-v8a/${lib}" -d "${libs_dir}" ||
      die "${lib} is not in ${apk}"
  done
  cp "${ladybird_build}/generated/ladybirdAssets/ladybird-assets.zip" "${stage}/ladybirdAssets/"

  compgen -G "${ladybird_build}/generated/sdl3Jar/*.jar" >/dev/null ||
    die "no SDL3 jar under ${ladybird_build}/generated/sdl3Jar"
  cp -R "${ladybird_build}/generated/sdl3Jar" "${stage}/sdl3Jar"
}

# Rewrites where Ladybird's libraries and helper processes look for libraries.
# <root> is laid out like a Linux app bundle (and a prebuilt copy): lib/ and
# libexec/. Ladybird's build leaves paths into its own build tree in them, which
# exist on no other machine.
relocate_linux() {
  local root="$1"
  [[ -d "${root}/lib" && -d "${root}/libexec" ]] ||
    die "${root} does not have lib/ and libexec/"
  command -v patchelf >/dev/null 2>&1 || die "relocating needs patchelf"

  local file patched=()
  for file in "${root}"/lib/*.so* "${root}"/libexec/*; do
    [[ -f "${file}" && ! -L "${file}" ]] || continue
    [[ "$(head -c 4 "${file}" | tail -c 3)" == ELF ]] || continue
    case "$(basename "${file}")" in
      # An app bundle also holds these, which are not Ladybird's. Flutter's own
      # are best left as built, and jni's (unused on Linux) points at a JDK.
      libapp.so | libflutter_linux_gtk.so | libdartjni.so) continue ;;
    esac
    # Every library, not only the ones that had a path: the loader looks for a
    # library's dependencies using that library's own path, and not the path of
    # the program that loaded it.
    if [[ "${file}" == "${root}"/lib/* ]]; then
      patchelf --set-rpath '$ORIGIN' "${file}"
    else
      patchelf --set-rpath '$ORIGIN/../lib' "${file}"
    fi
    patched+=("${file}")
  done
  ((${#patched[@]} > 0)) || die "found nothing to relocate in ${root}"

  # What is left unresolved now is neither in ${root} nor on this system.
  local unresolved=0 missing
  for file in "${patched[@]}"; do
    # (Installed libraries are not executable, which ldd warns about.)
    missing="$(env -u LD_LIBRARY_PATH ldd "${file}" 2>/dev/null | grep 'not found' || true)"
    if [[ -n "${missing}" ]]; then
      log "${file}:"
      echo "${missing}" >&2
      unresolved=1
    fi
  done
  ((unresolved == 0)) || die "some libraries cannot be found (listed above)"
  log "relocated ${#patched[@]} files under ${root}"
}

# What a release has to run on: Ubuntu 24.04 and newer. A copy built elsewhere
# for one system (tool/build_linux_arm64.sh builds on the Fedora it is for)
# names that system's glibc instead.
LINUX_GLIBC_BASELINE="${LIBBIRD_LINUX_GLIBC_BASELINE:-2.39}"

# Fails if a program or library under <root> needs a newer glibc than that, which
# it does when built on a newer system.
check_linux_baseline() {
  local root="$1"
  [[ -d "${root}" ]] || die "${root} is not a directory"
  command -v objdump >/dev/null 2>&1 || die "checking the glibc baseline needs objdump"

  local file needs checked=0 too_new=0
  while IFS= read -r -d '' file; do
    [[ "$(head -c 4 "${file}" | tail -c 3)" == ELF ]] || continue
    checked=$((checked + 1))
    # The newest version among the symbols it takes from elsewhere.
    needs="$(objdump -T "${file}" 2>/dev/null |
      awk '/\*UND\*/ && match($0, /GLIBC_[0-9.]+/) { print substr($0, RSTART + 6, RLENGTH - 6) }' |
      sort -V | tail -n 1)"
    [[ -n "${needs}" ]] || continue
    if [[ "$(printf '%s\n' "${needs}" "${LINUX_GLIBC_BASELINE}" | sort -V | tail -n 1)" != "${LINUX_GLIBC_BASELINE}" ]]; then
      log "${file} needs glibc ${needs}"
      too_new=1
    fi
  done < <(find "${root}" -type f -print0)

  ((checked > 0)) || die "found no programs or libraries under ${root}"
  ((too_new == 0)) || die "releases have to run with glibc ${LINUX_GLIBC_BASELINE} (listed above is what does not)"
  log "${checked} files under ${root} run with glibc ${LINUX_GLIBC_BASELINE}"
}

# <ios_dir> is packages/libbird/ios, where tool/build_ios.sh leaves the framework.
package_ios_stage() {
  local ios_dir="$1" stage="$2"
  [[ -f "${ios_dir}/LadybirdKit.framework/LadybirdKit" ]] || die "no LadybirdKit.framework in ${ios_dir}"
  # The simulator's build lands in the same place, and is not what a device runs.
  xcrun vtool -show-build "${ios_dir}/LadybirdKit.framework/LadybirdKit" | grep -qiE 'platform (IOS|2)$' ||
    die "the framework in ${ios_dir} was not built for devices"
  cp -R "${ios_dir}/LadybirdKit.framework" "${stage}/"
}

# <build_dir> is where cpp/CMakeLists.txt was built, which holds the engine. The
# rest comes from Ladybird's build tree, the same files linux/CMakeLists.txt
# bundles after a local build.
package_linux_stage() {
  local platform="$1" build_dir="$2" stage="$3"
  local ladybird_dir="${LIBBIRD_LADYBIRD_DIR:-${PACKAGE_ROOT}/third_party/ladybird}"
  local release="${ladybird_dir}/Build/release"
  local triplet=x64-linux-dynamic
  [[ "${platform}" == linux-arm64 ]] && triplet=arm64-linux-dynamic

  [[ -f "${build_dir}/libengine.so" ]] || die "no libengine.so in ${build_dir}"
  [[ -d "${release}/libexec" ]] || die "no libexec in ${release}"
  [[ -d "${release}/share" ]] || die "no share in ${release}"

  mkdir -p "${stage}/lib"
  local dir library
  # Ladybird installs into lib or lib64, as the distribution does.
  for dir in "${release}/lib" "${release}/lib64" "${release}/vcpkg_installed/${triplet}/lib"; do
    for library in "${dir}"/*.so*; do
      [[ -e "${library}" ]] || continue
      case "$(basename "${library}")" in
        # GTK uses the system's, which these would take the place of.
        libz.so* | libharfbuzz.so*) continue ;;
        # Only Ladybird's command-line `js` uses it. Mesa may too, of the
        # system's, and ours needs a libncurses that not every system has.
        libedit.so*) continue ;;
        # Qt, where Ladybird built it, is only for Ladybird's own browser.
        libQt6*) continue ;;
      esac
      cp -P "${library}" "${stage}/lib/"
    done
  done
  cp "${build_dir}/libengine.so" "${stage}/lib/"
  cp -R "${release}/libexec" "${stage}/libexec"
  cp -R "${release}/share" "${stage}/share"

  relocate_linux "${stage}"
  check_linux_baseline "${stage}"
}

# <build_dir> is where cpp/CMakeLists.txt was built, which holds the engine and
# the library to link the plugin against. On Windows everything is flat, as the
# app is: Ladybird's own build puts its programs, and the libraries they load,
# in one directory.
package_windows_stage() {
  local build_dir="$1" stage="$2"
  local ladybird_dir="${LIBBIRD_LADYBIRD_DIR:-${PACKAGE_ROOT}/third_party/ladybird}"
  local release="${ladybird_dir}/Build/release"

  [[ -f "${build_dir}/engine.dll" ]] || die "no engine.dll in ${build_dir}"
  [[ -f "${build_dir}/engine.lib" ]] || die "no engine.lib in ${build_dir}"
  [[ -d "${release}/bin" ]] || die "no bin in ${release}"
  [[ -d "${release}/share" ]] || die "no share in ${release}"

  cp "${build_dir}/engine.dll" "${build_dir}/engine.lib" "${stage}/"
  local file
  for file in "${release}"/bin/*.dll "${release}"/bin/ladybird-*.exe; do
    [[ -e "${file}" ]] || continue
    case "$(basename "${file}")" in
      # The Qt browser is not what this is for.
      Qt6*.dll) continue ;;
    esac
    cp "${file}" "${stage}/"
  done
  cp -R "${release}/share" "${stage}/share"
}

package_artifact() {
  local platform="$1" source="$2" out_dir="$3"
  validate_platform "${platform}"
  [[ -n "${source}" && -n "${out_dir}" ]] || die "package needs a source and an output directory"
  [[ -d "${source}" ]] || die "${source} is not a directory"

  local fingerprint asset stage manifest_dir archive
  fingerprint="$(native_fingerprint)"
  asset="$(asset_name "${platform}" "${fingerprint}")"
  manifest_dir="$(mktemp -d)"
  TEMP_DIRS+=("${manifest_dir}")

  local root="${source}"
  if [[ "${platform}" != macos-arm64 ]]; then
    stage="$(mktemp -d)"
    TEMP_DIRS+=("${stage}")
    if [[ "${platform}" == linux-x64 || "${platform}" == linux-arm64 ]]; then
      package_linux_stage "${platform}" "${source}" "${stage}"
    elif [[ "${platform}" == windows-x64 ]]; then
      package_windows_stage "${source}" "${stage}"
    elif [[ "${platform}" == ios-arm64 ]]; then
      package_ios_stage "${source}" "${stage}"
    else
      package_android_stage "${source}" "${stage}"
    fi
    # mktemp makes the directory for its owner alone, and it is packed as ".".
    chmod 755 "${stage}"
    root="${stage}"
  fi
  check_required_entries "${platform}" "${root}"

  cat >"${manifest_dir}/${MANIFEST_NAME}" <<EOF
{
  "platform": "${platform}",
  "fingerprint": "${fingerprint}",
  "ladybird_revision": "$(ladybird_revision)",
  "source_commit": "${GITHUB_SHA:-unknown}",
  "created": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

  mkdir -p "${out_dir}"
  archive="${out_dir}/${asset}"
  # No AppleDouble (._*) files from macOS's tar.
  COPYFILE_DISABLE=1 tar -czf "${archive}" -C "${root}" --exclude "${STAMP_NAME}" . -C "${manifest_dir}" "${MANIFEST_NAME}"
  printf '%s  %s\n' "$(sha256_of_file "${archive}")" "${asset}" >"${archive}.sha256"
  log "packaged ${archive}"
  echo "${archive}"
}

usage() {
  sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//' >&2
}

main() {
  local command="${1:-}"
  shift || true
  case "${command}" in
    mode) resolved_mode "${1:-}" ;;
    fingerprint) native_fingerprint ;;
    tag) release_tag "$(native_fingerprint)" ;;
    asset-name)
      [[ -n "${1:-}" ]] || die "asset-name needs a platform"
      validate_platform "$1"
      asset_name "$1" "$(native_fingerprint)"
      ;;
    fetch) fetch_artifact "${1:-}" "${2:-}" ;;
    package) package_artifact "${1:-}" "${2:-}" "${3:-}" ;;
    relocate-linux)
      [[ -n "${1:-}" ]] || die "relocate-linux needs a directory"
      relocate_linux "$1"
      ;;
    check-linux-baseline)
      [[ -n "${1:-}" ]] || die "check-linux-baseline needs a directory"
      check_linux_baseline "$1"
      ;;
    -h | --help | help | "") usage ;;
    *)
      usage
      die "unknown command '${command}'"
      ;;
  esac
}

main "$@"
