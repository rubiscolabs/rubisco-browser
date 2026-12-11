#!/usr/bin/env bash
# Builds libbird's native code (Ladybird and the engine) for arm64 Linux on an
# x64 Linux machine, and packs it as the linux-arm64 prebuilt copy, into the
# download cache where `libbird_native.sh fetch linux-arm64` finds it. An arm64
# app build then uses it with LIBBIRD_NATIVE_MODE=prebuilt, as it would a copy
# from CI (the "Native artifacts" workflow builds the same on an arm64 runner).
#
#   tool/build_linux_arm64.sh
#
# It runs in an arm64 Fedora container (tool/linux_arm64/Containerfile, which
# explains how it compiles at native speed) and needs podman and QEMU's
# user-mode emulation registered for arm64 (Fedora: qemu-user-static-aarch64).
# Rootless is fine. The first build takes a few hours; a second one only redoes
# what changed.
#
# What it builds is the pinned Ladybird revision (third_party/ladybird.version),
# in a checkout of its own, so the one in third_party/ladybird and its x64
# build are left as they are. The container sees that checkout in place of
# third_party/ladybird.
#
# Settings:
#   LIBBIRD_LINUX_ARM64_WORK   where the checkout and the build go (tens of GB)
#                              default: <download cache>/linux-arm64-build
#   LIBBIRD_LINUX_ARM64_JOBS   how many compiles at once (default: 3/4 of CPUs)
#   LIBBIRD_NATIVE_CACHE       the download cache, as for libbird_native.sh
#
# The copy is linked against the Fedora release in the Containerfile, so it
# needs a system with that release's glibc or newer.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
VERSION_FILE="${PACKAGE_ROOT}/third_party/ladybird.version"
NATIVE_TOOL="${SCRIPT_DIR}/libbird_native.sh"
CACHE_DIR="${LIBBIRD_NATIVE_CACHE:-${XDG_CACHE_HOME:-${HOME}/.cache}/libbird-native}"
WORK="${LIBBIRD_LINUX_ARM64_WORK:-${CACHE_DIR}/linux-arm64-build}"
IMAGE=localhost/libbird-linux-arm64-builder

log() { echo "build-linux-arm64: $*" >&2; }
die() {
  log "error: $*"
  exit 1
}

# Inside the container: build and package.
inside() {
  local ladybird="${PACKAGE_ROOT}/third_party/ladybird"
  local release="${ladybird}/Build/release"
  local jobs="${LIBBIRD_LINUX_ARM64_JOBS}"
  export CMAKE_BUILD_PARALLEL_LEVEL="${jobs}" VCPKG_MAX_CONCURRENCY="${jobs}"

  cd "${ladybird}"
  log "bootstrapping vcpkg"
  python3 Meta/ladybird.py vcpkg --preset Release

  # What `ladybird.py build` writes on arm64 Linux, which the vcpkg triplets
  # read: the system's pkg-config, and no gn of the system's.
  mkdir -p Meta/CMake/vcpkg
  printf 'set(PKGCONFIG %s)\nset(GN )\n\n' "$(command -v pkg-config)" >Meta/CMake/vcpkg/user-variables.cmake

  # Configured here rather than by the engine's CMake file (which only
  # configures a tree that has no build.ninja yet) for RUST_TARGET_TRIPLE:
  # Ladybird asks rustc for its host, which in this container is x64.
  if [[ ! -f "${release}/build.ninja" ]]; then
    log "configuring Ladybird (vcpkg builds its dependencies now)"
    cmake --preset Release -S "${ladybird}" -B "${release}" \
      -DCMAKE_C_COMPILER="${CC}" -DCMAKE_CXX_COMPILER="${CXX}" \
      -DPKG_CONFIG_EXECUTABLE="$(command -v pkg-config)" \
      -DRUST_TARGET_TRIPLE=aarch64-unknown-linux-gnu \
      -DLADYBIRD_BASELINE_CPU_TARGET=ON
  fi
  log "building Ladybird"
  cmake --build "${release}"

  # The engine's CMake file names the x64 vcpkg triplet on Linux. Rather than
  # change it, which would change the fingerprint every prebuilt copy is
  # looked up by, it is shown this build's arm64 one under that name.
  if [[ ! -e "${release}/vcpkg_installed/x64-linux-dynamic" ]]; then
    ln -s arm64-linux-dynamic "${release}/vcpkg_installed/x64-linux-dynamic"
  fi

  log "building the engine"
  cmake -S "${PACKAGE_ROOT}/cpp" -B "${WORK}/engine" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="${CC}" -DCMAKE_CXX_COMPILER="${CXX}"
  cmake --build "${WORK}/engine"

  log "packaging"
  # It runs on the Fedora it was built on and newer, so that release's glibc
  # is the baseline, not the Ubuntu one CI's copies are held to.
  LIBBIRD_LINUX_GLIBC_BASELINE="$(getconf GNU_LIBC_VERSION | cut -d' ' -f2)" \
    bash "${NATIVE_TOOL}" package linux-arm64 "${WORK}/engine" "${CACHE_DIR}"
}

if [[ "${1:-}" == --inside ]]; then
  inside
  exit 0
fi

[[ "$(uname -s)" == Linux ]] || die "this builds on Linux"
command -v podman >/dev/null || die "this needs podman"
if [[ "$(uname -m)" != aarch64 && ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]]; then
  die "arm64 programs cannot run here: install QEMU's user-mode emulation (Fedora: qemu-user-static-aarch64)"
fi

# shellcheck disable=SC1090
source "${VERSION_FILE}"
: "${LADYBIRD_REPOSITORY:?}" "${LADYBIRD_REF:?}" "${LADYBIRD_REVISION:?}"

# The repository the package is in: the fingerprint is worked out with git.
REPO_ROOT="$(git -C "${PACKAGE_ROOT}" rev-parse --show-toplevel 2>/dev/null || echo "${PACKAGE_ROOT}")"
mkdir -p "${WORK}" "${CACHE_DIR}" "${WORK}/home"

# A checkout of the pin of its own. Cloned from the one in third_party/ladybird
# when there is one, which saves downloading Ladybird's history again, and
# then pointed at the real repository for later fetches.
checkout="${WORK}/ladybird"
if [[ ! -e "${checkout}/.git" ]]; then
  log "cloning Ladybird into ${checkout}"
  if [[ -e "${PACKAGE_ROOT}/third_party/ladybird/.git" ]]; then
    git clone -q --no-checkout "${PACKAGE_ROOT}/third_party/ladybird" "${checkout}"
    git -C "${checkout}" remote set-url origin "${LADYBIRD_REPOSITORY}"
  else
    git clone -q --no-checkout --filter=blob:none --branch "${LADYBIRD_REF}" "${LADYBIRD_REPOSITORY}" "${checkout}"
  fi
fi
if [[ "$(git -C "${checkout}" rev-parse HEAD 2>/dev/null)" != "${LADYBIRD_REVISION}" ]]; then
  if ! git -C "${checkout}" cat-file -e "${LADYBIRD_REVISION}^{commit}" 2>/dev/null; then
    git -C "${checkout}" fetch -q origin "${LADYBIRD_REF}"
  fi
  git -C "${checkout}" checkout -q --detach "${LADYBIRD_REVISION}"
fi

# The builder image, made again when its Containerfile or Ladybird's Rust
# version changes.
rust_channel="$(sed -n 's/^channel *= *"\(.*\)"/\1/p' "${checkout}/rust-toolchain.toml")"
[[ -n "${rust_channel}" ]] || die "no Rust channel in ${checkout}/rust-toolchain.toml"
containerfile="${SCRIPT_DIR}/linux_arm64/Containerfile"
stamp="${WORK}/builder-image.stamp"
want="$(sha256sum "${containerfile}" | cut -d' ' -f1) ${rust_channel}"
if ! podman image exists "${IMAGE}" || [[ "$(cat "${stamp}" 2>/dev/null)" != "${want}" ]]; then
  log "building the builder image (once)"
  podman build --build-arg RUST_CHANNEL="${rust_channel}" -t "${IMAGE}" \
    -f "${containerfile}" "${SCRIPT_DIR}/linux_arm64"
  echo "${want}" >"${stamp}"
fi

jobs="${LIBBIRD_LINUX_ARM64_JOBS:-$(($(nproc) * 3 / 4))}"
((jobs > 0)) || jobs=1

log "building ${LADYBIRD_REVISION} for linux-arm64 in ${WORK}"
# As this user, so what it writes is this user's. The paths inside are the
# ones outside, as the build trees record them.
exec podman run --rm \
  --arch arm64 \
  --userns=keep-id \
  --user "$(id -u):$(id -g)" \
  --security-opt label=disable \
  -e HOME="${WORK}/home" \
  -e CARGO_HOME="${WORK}/cargo" \
  -e LIBBIRD_NATIVE_CACHE="${CACHE_DIR}" \
  -e LIBBIRD_LINUX_ARM64_WORK="${WORK}" \
  -e LIBBIRD_LINUX_ARM64_JOBS="${jobs}" \
  -v "${REPO_ROOT}:${REPO_ROOT}" \
  -v "${checkout}:${PACKAGE_ROOT}/third_party/ladybird" \
  -v "${WORK}:${WORK}" \
  -v "${CACHE_DIR}:${CACHE_DIR}" \
  -w "${PACKAGE_ROOT}" \
  "${IMAGE}" bash "${SCRIPT_DIR}/build_linux_arm64.sh" --inside
