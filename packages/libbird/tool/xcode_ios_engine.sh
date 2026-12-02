#!/usr/bin/env bash
# What the app's "LadybirdEngine" Xcode target runs, before anything that links
# the engine is built (see tool/setup_ios_project.rb). Puts
# ios/LadybirdKit.framework in place for the platform being built, by compiling it
# or from the copy CI built, as tool/libbird_native.sh decides.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
IOS_DIR="${PACKAGE_ROOT}/ios"

platform="${PLATFORM_NAME:-iphoneos}"

# Xcode exports hundreds of build settings, which would steer the engine's own
# builds and those of the Mac tools they need. Start over with what a terminal
# would have. Xcode also leaves Homebrew and rustup out of PATH.
keep=(
  "HOME=${HOME}"
  "USER=${USER:-$(id -un)}"
  "TMPDIR=${TMPDIR:-/tmp}"
  "LANG=en_US.UTF-8"
  "PATH=${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
)
for name in DEVELOPER_DIR CI GITHUB_ACTIONS RUSTUP_HOME CARGO_HOME XDG_CACHE_HOME \
  CCACHE_DIR CCACHE_MAXSIZE SCCACHE_DIR SCCACHE_CACHE_SIZE LADYBIRD_BASELINE_CPU_TARGET \
  LIBBIRD_NATIVE_MODE LIBBIRD_NATIVE_REPO LIBBIRD_NATIVE_BASE_URL LIBBIRD_NATIVE_CACHE; do
  [[ -n "${!name:-}" ]] && keep+=("${name}=${!name}")
done

# There are prebuilt copies for devices only.
mode=local
if [[ "${platform}" == iphoneos ]]; then
  mode="$(env -i "${keep[@]}" bash "${SCRIPT_DIR}/libbird_native.sh" mode ios-arm64)"
fi

if [[ "${mode}" == prebuilt ]]; then
  env -i "${keep[@]}" bash "${SCRIPT_DIR}/libbird_native.sh" fetch ios-arm64 "${IOS_DIR}/prebuilt"
  rsync -a --delete "${IOS_DIR}/prebuilt/LadybirdKit.framework/" "${IOS_DIR}/LadybirdKit.framework/"
  exit 0
fi

target=device
[[ "${platform}" == iphonesimulator ]] && target=simulator
exec env -i "${keep[@]}" bash "${SCRIPT_DIR}/build_ios.sh" "${target}"
