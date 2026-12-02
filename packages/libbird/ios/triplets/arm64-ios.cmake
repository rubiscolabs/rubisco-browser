# Dependencies for a device, static, as they all end up in LadybirdKit.
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_OSX_SYSROOT iphoneos)
set(VCPKG_OSX_DEPLOYMENT_TARGET 26.2)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_BUILD_TYPE release)
# Puts autotools in cross compilation mode, so it does not try to run what it builds.
set(VCPKG_MAKE_CONFIGURE_OPTIONS "--build=x86_64-apple-darwin")
# CMake makes executables app bundles on iOS, which ports installing command line tools do not expect.
list(APPEND VCPKG_CMAKE_CONFIGURE_OPTIONS "-DCMAKE_MACOSX_BUNDLE=OFF")

include("${CMAKE_CURRENT_LIST_DIR}/../../third_party/ladybird/Meta/CMake/vcpkg/base-triplets/base.cmake")
