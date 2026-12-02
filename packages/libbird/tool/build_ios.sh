#!/usr/bin/env bash
# Builds LadybirdKit.framework, the engine and its helpers for iOS.
#
#   bash packages/libbird/tool/build_ios.sh              # for a device
#   bash packages/libbird/tool/build_ios.sh simulator    # for the simulator
#
# The result is packages/libbird/ios/LadybirdKit.framework, which the app and its
# extensions link and the app embeds. The app's Xcode build runs this by itself
# (through tool/xcode_ios_engine.sh), so there is usually no need to. The first
# run builds every dependency for iOS, which takes hours.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LADYBIRD_DIR="${PACKAGE_ROOT}/third_party/ladybird"
IOS_DIR="${PACKAGE_ROOT}/ios"

case "${1:-device}" in
  device) sysroot=iphoneos; rust_target=aarch64-apple-ios ;;
  simulator) sysroot=iphonesimulator; rust_target=aarch64-apple-ios-sim ;;
  *) echo "usage: $0 [device|simulator]" >&2; exit 2 ;;
esac
BUILD_DIR="${IOS_DIR}/build/${sysroot}"

bash "${SCRIPT_DIR}/ensure_ladybird_source.sh"

# Ladybird pins its Rust toolchain, which needs the target's standard library.
channel="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "${LADYBIRD_DIR}/rust-toolchain.toml")"
if ! rustup "+${channel}" target list --installed | grep -qx "${rust_target}"; then
  echo "The Rust toolchain Ladybird uses has no standard library for ${rust_target}. Add it with:" >&2
  echo "  rustup target add ${rust_target} --toolchain ${channel}" >&2
  exit 1
fi

# Ladybird's vcpkg, which a desktop build of it will have made already.
if [[ ! -x "${LADYBIRD_DIR}/Build/vcpkg-release/vcpkg" ]]; then
  (cd "${LADYBIRD_DIR}" && python3 Meta/ladybird.py vcpkg)
fi

# Xcode's variables would steer the dependencies' own builds. The iOS deployment
# target in particular would make the tools they build for this Mac target iOS,
# which then cannot run. The configure step below and the triplets give it.
unset SDKROOT MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET BUILD_ROOT CFLAGS CXXFLAGS LDFLAGS CC CXX CPP
export PYTHONPATH="${LADYBIRD_DIR}"

# A configure that failed leaves a cache that remembers having found no
# compilers. The dependencies it installed are kept.
if [[ ! -f "${BUILD_DIR}/build.ninja" ]]; then
  rm -rf "${BUILD_DIR}/CMakeCache.txt" "${BUILD_DIR}/CMakeFiles"
fi

cmake -S "${IOS_DIR}" -B "${BUILD_DIR}" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_SYSTEM_PROCESSOR=arm64 \
  -DCMAKE_OSX_SYSROOT="${sysroot}" \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=26.2
cmake --build "${BUILD_DIR}" --target LadybirdKit

framework="${BUILD_DIR}/LadybirdKit.framework"
[[ -f "${framework}/LadybirdKit" ]] || { echo "no ${framework}/LadybirdKit was built" >&2; exit 1; }

# Ladybird's resources travel in the framework, where the app and each extension
# find them (ios/native/resource_root.h).
mkdir -p "${framework}/Lagom"
for directory in fonts icons ladybird themes; do
  rsync -a --delete "${LADYBIRD_DIR}/Base/res/${directory}" "${framework}/Lagom/"
done

# One place for the app to find it, holding the platform built last. Only what
# changed is copied, so that Xcode does not embed and sign it again for nothing.
rsync -a --delete "${framework}/" "${IOS_DIR}/LadybirdKit.framework/"
echo "Built ${IOS_DIR}/LadybirdKit.framework"
