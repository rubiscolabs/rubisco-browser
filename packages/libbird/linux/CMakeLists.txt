# The Flutter tooling requires that developers have CMake 3.10 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

# Project-level configuration.
set(PROJECT_NAME "ladybird")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "ladybird_plugin")

# Any new source files that you add to the plugin should be added here.
list(APPEND PLUGIN_SOURCES
  "ladybird_plugin.cc"
)

set(LADYBIRD_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/ladybird")
# x64, or arm64 (as on Rubisco OS's phones), whose prebuilt copy comes from CI
# or from tool/build_linux_arm64.sh. Each has a directory of its own to be
# unpacked into, so that building for one does not undo the other.
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64)$")
  set(LIBBIRD_PLATFORM "linux-arm64")
  set(VCPKG_TRIPLET "arm64-linux-dynamic")
  set(LIBBIRD_PREBUILT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/build/LadybirdBundleLinux-arm64")
else()
  set(LIBBIRD_PLATFORM "linux-x64")
  set(VCPKG_TRIPLET "x64-linux-dynamic")
  set(LIBBIRD_PREBUILT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/build/LadybirdBundleLinux")
endif()

# Either compile the engine and Ladybird here, or unpack the copy CI built for
# exactly this source. tool/libbird_native.sh decides (LIBBIRD_NATIVE_MODE, or
# the native_mode.local file, see the README).
set(LIBBIRD_NATIVE_TOOL "${CMAKE_CURRENT_SOURCE_DIR}/../tool/libbird_native.sh")
execute_process(
  COMMAND bash "${LIBBIRD_NATIVE_TOOL}" mode ${LIBBIRD_PLATFORM}
  OUTPUT_VARIABLE LIBBIRD_RESOLVED_MODE
  OUTPUT_STRIP_TRAILING_WHITESPACE
  RESULT_VARIABLE LIBBIRD_MODE_RESULT
)
if(NOT LIBBIRD_MODE_RESULT EQUAL 0)
  message(FATAL_ERROR "libbird_native.sh could not decide between a prebuilt and a local native build.")
endif()

if(LIBBIRD_RESOLVED_MODE STREQUAL "prebuilt")
  # A copy is laid out like the app bundle: lib/, libexec/ and share/.
  execute_process(
    COMMAND bash "${LIBBIRD_NATIVE_TOOL}" fetch ${LIBBIRD_PLATFORM} "${LIBBIRD_PREBUILT_DIR}"
    RESULT_VARIABLE LIBBIRD_FETCH_RESULT
  )
  if(NOT LIBBIRD_FETCH_RESULT EQUAL 0)
    message(FATAL_ERROR "Could not fetch the prebuilt native copy of libbird.")
  endif()
  # What changes the copy this source needs, so that it is fetched again.
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${LIBBIRD_NATIVE_TOOL}"
    "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/ladybird.version"
    "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/engine.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/engine.h"
  )

  add_library(engine SHARED IMPORTED GLOBAL)
  set_target_properties(engine PROPERTIES
    IMPORTED_LOCATION "${LIBBIRD_PREBUILT_DIR}/lib/libengine.so")

  set(LADYBIRD_LIBRARY_DIRS "${LIBBIRD_PREBUILT_DIR}/lib")
  file(GLOB LADYBIRD_LIBS "${LIBBIRD_PREBUILT_DIR}/lib/*.so*")
  # The engine is bundled through its target, below.
  list(REMOVE_ITEM LADYBIRD_LIBS "${LIBBIRD_PREBUILT_DIR}/lib/libengine.so")
  file(GLOB LADYBIRD_LIBEXEC "${LIBBIRD_PREBUILT_DIR}/libexec/*")
  set(LADYBIRD_SHARE_DIR "${LIBBIRD_PREBUILT_DIR}/share")
else()
  # Build the engine
  add_subdirectory("${CMAKE_CURRENT_SOURCE_DIR}/../cpp" engine_build)

  set(LADYBIRD_VCPKG_LIB_DIR "${LADYBIRD_DIR}/Build/release/vcpkg_installed/${VCPKG_TRIPLET}/lib")
  set(LADYBIRD_LIBRARY_DIRS
    "${LADYBIRD_DIR}/Build/release/lib64"
    "${LADYBIRD_DIR}/Build/release/lib"
    "${LADYBIRD_VCPKG_LIB_DIR}"
  )

  file(GLOB LADYBIRD_LIBS "${LADYBIRD_DIR}/Build/release/lib64/*.so*" "${LADYBIRD_DIR}/Build/release/lib/*.so*")
  file(GLOB VCPKG_LIBS "${LADYBIRD_VCPKG_LIB_DIR}/*.so*")
  list(FILTER VCPKG_LIBS EXCLUDE REGEX "libz\.so")
  list(FILTER VCPKG_LIBS EXCLUDE REGEX "libharfbuzz\.so")
  list(APPEND LADYBIRD_LIBS ${VCPKG_LIBS})

  file(GLOB LADYBIRD_LIBEXEC "${LADYBIRD_DIR}/Build/release/libexec/*")
  set(LADYBIRD_SHARE_DIR "${LADYBIRD_DIR}/Build/release/share")
endif()

# Only Ladybird's command-line `js` uses libedit. Mesa may too, of the system's,
# and ours needs a libncurses that not every system has. Filtered here so that it
# is left out of a prebuilt copy that holds it as well.
list(FILTER LADYBIRD_LIBS EXCLUDE REGEX "libedit\\.so")
# Qt, where Ladybird built it, is only for Ladybird's own browser.
list(FILTER LADYBIRD_LIBS EXCLUDE REGEX "/libQt6[^/]*$")

install(PROGRAMS ${LADYBIRD_LIBEXEC} DESTINATION "libexec" COMPONENT Runtime)
install(DIRECTORY "${LADYBIRD_SHARE_DIR}" DESTINATION "." COMPONENT Runtime)

# Define the plugin library target. Its name must not be changed (see comment
# on PLUGIN_NAME above).
add_library(${PLUGIN_NAME} SHARED
  ${PLUGIN_SOURCES}
)

# Apply a standard set of build settings that are configured in the
# application-level CMakeLists.txt. This can be removed for plugins that want
# full control over build settings.
apply_standard_settings(${PLUGIN_NAME})

# Symbols are hidden by default to reduce the chance of accidental conflicts
# between plugins. This should not be removed; any symbols that should be
# exported should be explicitly exported with the FLUTTER_PLUGIN_EXPORT macro.
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden
  BUILD_WITH_INSTALL_RPATH TRUE
  INSTALL_RPATH "$ORIGIN")
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

# Source include directories and library dependencies. Add any plugin-specific
# dependencies here.
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
target_link_libraries(${PLUGIN_NAME} PRIVATE engine)

foreach(library_dir ${LADYBIRD_LIBRARY_DIRS})
  target_link_libraries(${PLUGIN_NAME} PUBLIC "-Wl,-rpath-link,${library_dir}")
endforeach()

# List of absolute paths to libraries that should be bundled with the plugin.
# This list could contain prebuilt libraries, or libraries created by an
# external build triggered from this build file.
set(ladybird_bundled_libraries
  "$<TARGET_FILE:engine>"
  ${LADYBIRD_LIBS}
  PARENT_SCOPE
)

# === Tests ===
# These unit tests can be run from a terminal after building the example.

# Only enable test builds when building the example (which sets this variable)
# so that plugin clients aren't building the tests.
if (${include_${PROJECT_NAME}_tests})
if(${CMAKE_VERSION} VERSION_LESS "3.11.0")
message("Unit tests require CMake 3.11.0 or later")
else()
set(TEST_RUNNER "${PROJECT_NAME}_test")
enable_testing()

# Add the Google Test dependency.
include(FetchContent)
FetchContent_Declare(
  googletest
  URL https://github.com/google/googletest/archive/release-1.11.0.zip
)
# Prevent overriding the parent project's compiler/linker settings
set(gtest_force_shared_crt ON CACHE BOOL "" FORCE)
# Disable install commands for gtest so it doesn't end up in the bundle.
set(INSTALL_GTEST OFF CACHE BOOL "Disable installation of googletest" FORCE)

FetchContent_MakeAvailable(googletest)

# The plugin's exported API is not very useful for unit testing, so build the
# sources directly into the test binary rather than using the shared library.
add_executable(${TEST_RUNNER}
  test/ladybird_plugin_test.cc
  ${PLUGIN_SOURCES}
)
apply_standard_settings(${TEST_RUNNER})
target_include_directories(${TEST_RUNNER} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")
target_link_libraries(${TEST_RUNNER} PRIVATE flutter)
target_link_libraries(${TEST_RUNNER} PRIVATE PkgConfig::GTK)
target_link_libraries(${TEST_RUNNER} PRIVATE gtest_main gmock)

# Enable automatic test discovery.
include(GoogleTest)
gtest_discover_tests(${TEST_RUNNER})

endif()  # CMake version check
endif()  # include_${PROJECT_NAME}_tests