# The Flutter tooling requires that developers have CMake 3.14 or later
# installed. You should not increase this version, as doing so will cause
# the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.14)

# Project-level configuration.
set(PROJECT_NAME "ladybird")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must
# not be changed.
set(PLUGIN_NAME "ladybird_plugin")

set(LADYBIRD_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/ladybird")

# tool/libbird_native.sh is bash, which on Windows has to be Git for Windows's,
# and not the launcher of WSL that System32 has under the same name.
find_program(LIBBIRD_BASH NAMES bash
  PATHS "$ENV{ProgramFiles}/Git/bin" "$ENV{ProgramW6432}/Git/bin" "$ENV{ProgramFiles}/Git/usr/bin"
  NO_DEFAULT_PATH)
if(NOT LIBBIRD_BASH)
  message(FATAL_ERROR "Building libbird on Windows needs bash from Git for Windows (https://gitforwindows.org).")
endif()

# Either compile the engine here, against a Ladybird that is built, or unpack
# the copy CI built for exactly this source. tool/libbird_native.sh decides
# (LIBBIRD_NATIVE_MODE, or the native_mode.local file, see the README).
set(LIBBIRD_NATIVE_TOOL "${CMAKE_CURRENT_SOURCE_DIR}/../tool/libbird_native.sh")
execute_process(
  COMMAND "${LIBBIRD_BASH}" "${LIBBIRD_NATIVE_TOOL}" mode windows-x64
  OUTPUT_VARIABLE LIBBIRD_RESOLVED_MODE
  OUTPUT_STRIP_TRAILING_WHITESPACE
  RESULT_VARIABLE LIBBIRD_MODE_RESULT
)
if(NOT LIBBIRD_MODE_RESULT EQUAL 0)
  message(FATAL_ERROR "libbird_native.sh could not decide between a prebuilt and a local native build.")
endif()

add_library(engine SHARED IMPORTED GLOBAL)

if(LIBBIRD_RESOLVED_MODE STREQUAL "prebuilt")
  # A copy is laid out flat, as the app is: the DLLs and helper programs, and
  # share/.
  set(LIBBIRD_PREBUILT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../cpp/build/LadybirdBundleWindows")
  execute_process(
    COMMAND "${LIBBIRD_BASH}" "${LIBBIRD_NATIVE_TOOL}" fetch windows-x64 "${LIBBIRD_PREBUILT_DIR}"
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

  set_target_properties(engine PROPERTIES
    IMPORTED_LOCATION "${LIBBIRD_PREBUILT_DIR}/engine.dll"
    IMPORTED_IMPLIB "${LIBBIRD_PREBUILT_DIR}/engine.lib")

  file(GLOB LADYBIRD_DLLS "${LIBBIRD_PREBUILT_DIR}/*.dll")
  list(REMOVE_ITEM LADYBIRD_DLLS "${LIBBIRD_PREBUILT_DIR}/engine.dll")
  file(GLOB LADYBIRD_HELPERS "${LIBBIRD_PREBUILT_DIR}/ladybird-*.exe")
  set(LADYBIRD_SHARE_DIR "${LIBBIRD_PREBUILT_DIR}/share")
else()
  # The engine is compiled with the compiler Ladybird is: clang-cl, which has to
  # be in the environment, as it is in an "x64 Native Tools" command prompt. The
  # app itself is compiled with Visual Studio's own.
  include(ExternalProject)
  find_program(LIBBIRD_CLANG_CL NAMES clang-cl)
  find_program(LIBBIRD_NINJA NAMES ninja)
  if(NOT LIBBIRD_CLANG_CL OR NOT LIBBIRD_NINJA)
    message(FATAL_ERROR "Compiling the engine needs clang-cl and ninja on the PATH: run the build from an "
      "\"x64 Native Tools Command Prompt for VS\" (with the C++ Clang tools installed), where Ladybird was built.")
  endif()

  set(LIBBIRD_ENGINE_BUILD_DIR "${CMAKE_BINARY_DIR}/engine_build")
  ExternalProject_Add(libbird_engine
    SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../cpp"
    BINARY_DIR "${LIBBIRD_ENGINE_BUILD_DIR}"
    CMAKE_GENERATOR "Ninja"
    CMAKE_ARGS
      -DCMAKE_BUILD_TYPE=RelWithDebInfo
      -DCMAKE_MAKE_PROGRAM=${LIBBIRD_NINJA}
      -DCMAKE_C_COMPILER=${LIBBIRD_CLANG_CL}
      -DCMAKE_CXX_COMPILER=${LIBBIRD_CLANG_CL}
    BUILD_ALWAYS 1
    INSTALL_COMMAND ""
    BUILD_BYPRODUCTS
      "${LIBBIRD_ENGINE_BUILD_DIR}/engine.dll"
      "${LIBBIRD_ENGINE_BUILD_DIR}/engine.lib"
  )
  add_dependencies(engine libbird_engine)
  set_target_properties(engine PROPERTIES
    IMPORTED_LOCATION "${LIBBIRD_ENGINE_BUILD_DIR}/engine.dll"
    IMPORTED_IMPLIB "${LIBBIRD_ENGINE_BUILD_DIR}/engine.lib")

  # Everything Ladybird's build leaves next to its programs: its libraries and
  # the ones they load, and the helper processes. The Qt browser is not needed.
  set(LADYBIRD_BIN_DIR "${LADYBIRD_DIR}/Build/release/bin")
  file(GLOB LADYBIRD_DLLS "${LADYBIRD_BIN_DIR}/*.dll")
  list(FILTER LADYBIRD_DLLS EXCLUDE REGEX "/Qt6[^/]*\\.dll$")
  file(GLOB LADYBIRD_HELPERS "${LADYBIRD_BIN_DIR}/ladybird-*.exe")
  set(LADYBIRD_SHARE_DIR "${LADYBIRD_DIR}/Build/release/share")
endif()

# The resources, which the engine looks for in share/Lagom beside the program.
install(DIRECTORY "${LADYBIRD_SHARE_DIR}" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)

# Any new source files that you add to the plugin should be added here.
list(APPEND PLUGIN_SOURCES
  "ladybird_plugin.cpp"
  "ladybird_plugin.h"
  "ladybird_texture.cpp"
  "ladybird_texture.h"
)

# Define the plugin library target. Its name must not be changed (see comment
# on PLUGIN_NAME above).
add_library(${PLUGIN_NAME} SHARED
  "include/ladybird/ladybird_plugin_c_api.h"
  "ladybird_plugin_c_api.cpp"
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
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)

# Source include directories and library dependencies. Add any plugin-specific
# dependencies here.
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin engine d3d11 dxgi d3dcompiler)

# List of absolute paths to libraries that should be bundled with the plugin.
# This list could contain prebuilt libraries, or libraries created by an
# external build triggered from this build file. Windows has the helper programs
# in it too: the engine starts them from the directory it is in.
set(ladybird_bundled_libraries
  "$<TARGET_FILE:engine>"
  ${LADYBIRD_DLLS}
  ${LADYBIRD_HELPERS}
  PARENT_SCOPE
)
