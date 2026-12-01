cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES C CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "tab_drag.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

# Dart calls the functions of tab_drag.h, which it finds by name in the
# executable.
set_target_properties(${BINARY_NAME} PROPERTIES ENABLE_EXPORTS ON)

# The Wayland protocol that carries a window along with a drag, and xdg-shell,
# whose xdg_toplevel it refers to. GTK has its own copy of the latter, which it
# does not export; these stay private to the executable too.
pkg_check_modules(WAYLAND_CLIENT REQUIRED IMPORTED_TARGET wayland-client)
pkg_get_variable(WAYLAND_PROTOCOLS_DIR wayland-protocols pkgdatadir)
pkg_get_variable(WAYLAND_SCANNER wayland-scanner wayland_scanner)
if(NOT WAYLAND_PROTOCOLS_DIR OR NOT WAYLAND_SCANNER)
  message(FATAL_ERROR
    "Building needs wayland-scanner and wayland-protocols (1.34 or newer).")
endif()

set(PROTOCOL_DIR "${CMAKE_CURRENT_BINARY_DIR}/protocols")
file(MAKE_DIRECTORY "${PROTOCOL_DIR}")
foreach(protocol
    "stable/xdg-shell/xdg-shell"
    "staging/xdg-toplevel-drag/xdg-toplevel-drag-v1")
  set(protocol_xml "${WAYLAND_PROTOCOLS_DIR}/${protocol}.xml")
  get_filename_component(protocol_name "${protocol}" NAME)
  set(protocol_header "${PROTOCOL_DIR}/${protocol_name}-client-protocol.h")
  set(protocol_code "${PROTOCOL_DIR}/${protocol_name}-protocol.c")
  add_custom_command(
    OUTPUT "${protocol_header}" "${protocol_code}"
    COMMAND "${WAYLAND_SCANNER}" client-header "${protocol_xml}" "${protocol_header}"
    COMMAND "${WAYLAND_SCANNER}" private-code "${protocol_xml}" "${protocol_code}"
    DEPENDS "${protocol_xml}"
    VERBATIM
  )
  target_sources(${BINARY_NAME} PRIVATE "${protocol_header}" "${protocol_code}")
endforeach()

target_include_directories(${BINARY_NAME} PRIVATE "${PROTOCOL_DIR}")
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::WAYLAND_CLIENT ${CMAKE_DL_LIBS})
