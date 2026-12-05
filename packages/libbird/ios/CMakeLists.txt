# LadybirdKit: the engine, and every helper's main(), in one framework that the
# app and each of its helper extensions load. Build it with tool/build_ios.sh,
# which also says what the configure step needs.
#
# Ladybird is built as part of this build, statically, as Android's wrapper does
# (../android/CMakeLists.txt).

cmake_minimum_required(VERSION 3.25)

set(LADYBIRD_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/ladybird")
set(LADYBIRD_BINARY_DIR "${CMAKE_CURRENT_BINARY_DIR}/ladybird_build")
set(LADYBIRD_SOURCE_DIR "${LADYBIRD_DIR}")

if (NOT CMAKE_SYSTEM_NAME STREQUAL "iOS")
    message(FATAL_ERROR "This builds for iOS: configure with -DCMAKE_SYSTEM_NAME=iOS, as tool/build_ios.sh does.")
endif()

# vcpkg, as Ladybird's own presets set it up, but for iOS triplets of our own.
set(VCPKG_MANIFEST_DIR "${LADYBIRD_DIR}" CACHE PATH "" FORCE)
set(VCPKG_MANIFEST_INSTALL ON CACHE BOOL "" FORCE)
set(LADYBIRD_VCPKG_TYPE "release" CACHE STRING "" FORCE)
# These pick features of vcpkg.json that only a desktop browser has.
set(LADYBIRD_BUILD_QT OFF CACHE BOOL "" FORCE)
set(LADYBIRD_ENABLE_UPDATE_CHECK OFF CACHE BOOL "" FORCE)
set(ENV{LADYBIRD_SOURCE_DIR} "${LADYBIRD_DIR}")
set(ENV{LADYBIRD_MAIN_SOURCE_DIR} "${LADYBIRD_DIR}")
include("${LADYBIRD_DIR}/Meta/CMake/environment.cmake")
# vcpkg.json asks for HarfBuzz's CoreText support, which LibGfx uses. HarfBuzz
# builds it for iOS, but its port lists it for macOS alone. This also lets any
# other port with such a list be tried.
set(VCPKG_INSTALL_OPTIONS "${VCPKG_INSTALL_OPTIONS};--allow-unsupported" CACHE STRING "" FORCE)

if (CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
    set(VCPKG_TARGET_TRIPLET "arm64-ios-simulator" CACHE STRING "" FORCE)
    set(libbird_rust_target "aarch64-apple-ios-sim")
else()
    set(VCPKG_TARGET_TRIPLET "arm64-ios" CACHE STRING "" FORCE)
    set(libbird_rust_target "aarch64-apple-ios")
endif()
set(VCPKG_OVERLAY_TRIPLETS "${CMAKE_CURRENT_SOURCE_DIR}/triplets" CACHE STRING "" FORCE)
# Ladybird takes the host's triple for any build it does not know to cross compile.
set(RUST_TARGET_TRIPLE "${libbird_rust_target}" CACHE INTERNAL "Rust target triple" FORCE)

set(CMAKE_MACOSX_BUNDLE OFF)
set(CMAKE_SKIP_INSTALL_RULES ON)
set(BUILD_SHARED_LIBS OFF)

project(LadybirdKit LANGUAGES C CXX OBJC OBJCXX ASM)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Ladybird expects its generated headers to be reachable from the build root,
# which it is not when it is a subdirectory.
include_directories(
    "${LADYBIRD_BINARY_DIR}"
    "${LADYBIRD_BINARY_DIR}/Libraries"
    "${LADYBIRD_BINARY_DIR}/Services"
)

add_subdirectory("${LADYBIRD_DIR}" "${LADYBIRD_BINARY_DIR}")

# For our own targets. Ladybird writes some generated headers, the IPC endpoints
# among them, under the top build directory and the rest under its own.
set(libbird_include_directories
    "${LADYBIRD_DIR}"
    "${LADYBIRD_DIR}/Libraries"
    "${LADYBIRD_DIR}/Services"
    "${CMAKE_CURRENT_BINARY_DIR}"
    "${CMAKE_CURRENT_BINARY_DIR}/Libraries"
    "${CMAKE_CURRENT_BINARY_DIR}/Services"
    "${LADYBIRD_BINARY_DIR}"
    "${LADYBIRD_BINARY_DIR}/Libraries"
    "${LADYBIRD_BINARY_DIR}/Services"
)

# Each helper's main.cpp, compiled as its executable would be, with its entry
# point under a name of its own.
#
# What its executable links is linked here by name. A package's targets are only
# seen where the package was looked for and below, so those the executables name
# are looked for again here. OpenSSL, which is also one, is further down.
# RequestServer's:
find_package(CURL REQUIRED)
find_package(mimalloc CONFIG REQUIRED)

set(libbird_helper_mains)
function(libbird_add_helper_main short_name service)
    set(target "libbird_main_${short_name}")
    add_library(${target} STATIC "${LADYBIRD_DIR}/Services/${service}/main.cpp")
    target_compile_definitions(${target} PRIVATE "ladybird_main=ladybird_main_${short_name}")
    target_include_directories(${target} PRIVATE ${libbird_include_directories})
    get_target_property(libraries ${service} LINK_LIBRARIES)
    target_link_libraries(${target} PRIVATE ${libraries})
    set(libbird_helper_mains ${libbird_helper_mains} ${target} PARENT_SCOPE)
endfunction()

libbird_add_helper_main(render WebContent)
libbird_add_helper_main(gpu Compositor)
libbird_add_helper_main(net RequestServer)
libbird_add_helper_main(image ImageDecoder)

add_library(LadybirdKit SHARED
    "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/engine.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/platform/view_backend.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/platform/macos_view_backend.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/native/app_helpers.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/native/helper_process.cpp"
)

target_include_directories(LadybirdKit PRIVATE ${libbird_include_directories})
target_compile_options(LadybirdKit PRIVATE -Wno-unqualified-std-cast-call -Wno-user-defined-literals)

find_package(OpenSSL REQUIRED)

# Several of Ladybird's Rust libraries carry their own copy of the crates they
# share, and one image takes them all. The Linux and Android builds tell their
# linker to allow that (--allow-multiple-definition). Apple's has no such option,
# but with dead stripping it warns about a duplicate symbol and keeps one.
target_link_options(LadybirdKit PRIVATE "LINKER:-dead_strip")

target_link_libraries(LadybirdKit PRIVATE
    ${libbird_helper_mains}
    AK
    LibCore
    LibDatabase
    LibFileSystem
    LibGfx
    LibImageDecoderClient
    LibIPC
    LibJS
    LibWeb
    LibWebCommon
    LibWebView
    LibHTTP
    LibRequests
    LibURL
    OpenSSL::Crypto
    OpenSSL::SSL
    "-framework CoreFoundation"
    "-framework CoreVideo"
    "-framework Foundation"
    "-framework IOSurface"
    "-framework Metal"
    "-framework QuartzCore"
)

set_target_properties(LadybirdKit PROPERTIES
    FRAMEWORK TRUE
    MACOSX_FRAMEWORK_IDENTIFIER "dev.rubiscolabs.LadybirdKit"
    MACOSX_FRAMEWORK_BUNDLE_VERSION "1"
    MACOSX_FRAMEWORK_SHORT_VERSION_STRING "1.0"
    PUBLIC_HEADER "${CMAKE_CURRENT_SOURCE_DIR}/Classes/LadybirdIOS.h"
    INSTALL_NAME_DIR "@rpath"
    BUILD_WITH_INSTALL_NAME_DIR ON
)
