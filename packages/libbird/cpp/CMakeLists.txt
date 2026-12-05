cmake_minimum_required(VERSION 3.10)
project(LadybirdEngineWrapper)

set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)


set(LADYBIRD_VERSION_FILE "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/ladybird.version")
set(LADYBIRD_BOOTSTRAP_SCRIPT "${CMAKE_CURRENT_SOURCE_DIR}/../tool/ensure_ladybird_source.sh")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${LADYBIRD_VERSION_FILE}"
    "${LADYBIRD_BOOTSTRAP_SCRIPT}"
)

set(LADYBIRD_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/ladybird")

# The bootstrap script is bash. On Windows that is Git for Windows's, and not the
# launcher of WSL that System32 has under the same name.
if (WIN32)
    find_program(LIBBIRD_BASH NAMES bash
        PATHS "$ENV{ProgramFiles}/Git/bin" "$ENV{ProgramW6432}/Git/bin" "$ENV{ProgramFiles}/Git/usr/bin"
        NO_DEFAULT_PATH)
    if (NOT LIBBIRD_BASH)
        message(FATAL_ERROR "Building libbird on Windows needs bash from Git for Windows (https://gitforwindows.org).")
    endif()
else()
    set(LIBBIRD_BASH bash)
endif()

execute_process(
    COMMAND ${LIBBIRD_BASH} "${LADYBIRD_BOOTSTRAP_SCRIPT}"
    WORKING_DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/.."
    RESULT_VARIABLE LADYBIRD_BOOTSTRAP_RESULT
    OUTPUT_VARIABLE LADYBIRD_BOOTSTRAP_STDOUT
    ERROR_VARIABLE LADYBIRD_BOOTSTRAP_STDERR
)

if (NOT LADYBIRD_BOOTSTRAP_RESULT EQUAL 0)
    message(FATAL_ERROR "Failed to prepare Ladybird checkout.\n${LADYBIRD_BOOTSTRAP_STDOUT}\n${LADYBIRD_BOOTSTRAP_STDERR}")
endif()

if (ANDROID)
    message(FATAL_ERROR "Android builds moved to packages/libbird/android/CMakeLists.txt")
elseif (WIN32)
    # Ladybird's Windows build needs the environment of a Visual Studio command
    # prompt, which this build does not run in, so it is built beforehand:
    #
    #     py Meta\ladybird.py build        (in an "x64 Native Tools" prompt)
    #
    # or here, by setting LIBBIRD_BUILD_LADYBIRD to 1 in an environment that has it.
    # With it set the build runs every time, which costs nothing when nothing in
    # Ladybird changed and is what picks up a change that did. Without it a
    # Ladybird that has been built is used as it is.
    set(LADYBIRD_OUT_DIR "${LADYBIRD_DIR}/Build/release")
    if ("$ENV{LIBBIRD_BUILD_LADYBIRD}" STREQUAL "1" OR NOT EXISTS "${LADYBIRD_OUT_DIR}/bin")
        if ("$ENV{LIBBIRD_BUILD_LADYBIRD}" STREQUAL "1")
            find_program(LIBBIRD_PYTHON NAMES py python3 python REQUIRED)
            execute_process(
                COMMAND ${LIBBIRD_PYTHON} "Meta/ladybird.py" build
                WORKING_DIRECTORY "${LADYBIRD_DIR}"
                RESULT_VARIABLE LADYBIRD_BUILD_RESULT
            )
            if (NOT LADYBIRD_BUILD_RESULT EQUAL 0)
                message(FATAL_ERROR "Failed to build Ladybird.")
            endif()
        else()
            message(FATAL_ERROR "Ladybird is not built for Windows: there is no ${LADYBIRD_OUT_DIR}/bin. "
                "Build it first with `py Meta\\ladybird.py build` in ${LADYBIRD_DIR}, from an x64 Native Tools "
                "command prompt, or set LIBBIRD_BUILD_LADYBIRD=1 in one.")
        endif()
    endif()
elseif (APPLE)
    set(LADYBIRD_OUT_DIR "${LADYBIRD_DIR}/Build/release")
    set(_ladybird_build_env
        "CC=${CMAKE_C_COMPILER}"
        "CXX=${CMAKE_CXX_COMPILER}"
        "PYTHONPATH=${LADYBIRD_DIR}"
        # I'm pretty sure this is useless
        "VCPKG_MAX_CONCURRENCY=1"
    )

    # Xcode, which runs this on macOS, sets BUILD_ROOT to its own products
    # directory. Some of Ladybird's dependencies build with make, and libvpx's
    # takes a BUILD_ROOT that is set for the directory it builds in (it defaults
    # to "."), so it looks there for the headers it generates and fails with
    # "'vpx_config.h' file not found". Builds outside Xcode never see it.
    execute_process(
        COMMAND ${CMAKE_COMMAND} -E env --unset=BUILD_ROOT ${_ladybird_build_env} python3 "Meta/ladybird.py" build
        WORKING_DIRECTORY "${LADYBIRD_DIR}"
        RESULT_VARIABLE LADYBIRD_BUILD_RESULT
        OUTPUT_VARIABLE LADYBIRD_BUILD_STDOUT
        ERROR_VARIABLE LADYBIRD_BUILD_STDERR
    )

    if (NOT LADYBIRD_BUILD_RESULT EQUAL 0)
        message(FATAL_ERROR "Failed to build Ladybird.\n${LADYBIRD_BUILD_STDOUT}\n${LADYBIRD_BUILD_STDERR}")
    endif()
else()
    # Linux is built as Ladybird builds its downloads (.github/actions/build):
    # with CMake itself, vcpkg installing the dependencies while it configures.
    # `ladybird.py build` shares jobs with them in a way that the GNU Make of
    # Ubuntu 24.04, the oldest system they are built for, stops at.
    set(LADYBIRD_OUT_DIR "${LADYBIRD_DIR}/Build/release")
    get_filename_component(_ladybird_source_dir "${LADYBIRD_DIR}" REALPATH)
    set(_ladybird_build_env
        ${CMAKE_COMMAND} -E env
        "CC=${CMAKE_C_COMPILER}"
        "CXX=${CMAKE_CXX_COMPILER}"
    )

    function(run_ladybird_step)
        execute_process(
            COMMAND ${_ladybird_build_env} ${ARGN}
            WORKING_DIRECTORY "${_ladybird_source_dir}"
            RESULT_VARIABLE result
            OUTPUT_VARIABLE output
            ERROR_VARIABLE error
        )
        if (NOT result EQUAL 0)
            message(FATAL_ERROR "Failed to build Ladybird.\n${output}\n${error}")
        endif()
    endfunction()

    run_ladybird_step(python3 Meta/ladybird.py vcpkg --preset Release)

    if (NOT EXISTS "${LADYBIRD_OUT_DIR}/build.ninja")
        set(_ladybird_configure_args
            --preset Release
            -S "${_ladybird_source_dir}"
            -B "${_ladybird_source_dir}/Build/release"
            "-DCMAKE_C_COMPILER=${CMAKE_C_COMPILER}"
            "-DCMAKE_CXX_COMPILER=${CMAKE_CXX_COMPILER}"
        )
        # Ladybird needs Qt 6.10 or newer to configure, although the app uses
        # none of its Qt interface. Where the system's is older, as on Ubuntu
        # 24.04, it builds Qt with its other dependencies, as its releases do.
        find_package(PkgConfig REQUIRED)
        execute_process(
            COMMAND ${PKG_CONFIG_EXECUTABLE} --atleast-version=6.10 Qt6Core
            RESULT_VARIABLE _ladybird_system_qt
        )
        if (NOT _ladybird_system_qt EQUAL 0)
            list(APPEND _ladybird_configure_args -DLADYBIRD_BUILD_QT=ON)
        endif()
        run_ladybird_step(${CMAKE_COMMAND} ${_ladybird_configure_args})
    endif()

    run_ladybird_step(${CMAKE_COMMAND} --build "${_ladybird_source_dir}/Build/release")
endif()

set(LADYBIRD_USE_VULKAN_DMABUF_IMAGES OFF)
set(LADYBIRD_CACHE_FILE "${LADYBIRD_OUT_DIR}/CMakeCache.txt")
if (EXISTS "${LADYBIRD_CACHE_FILE}")
    file(STRINGS "${LADYBIRD_CACHE_FILE}" _ladybird_dmabuf_cache_line REGEX "^USE_VULKAN_DMABUF_IMAGES:BOOL=(ON|OFF)$")
    if (_ladybird_dmabuf_cache_line MATCHES "^USE_VULKAN_DMABUF_IMAGES:BOOL=ON$")
        set(LADYBIRD_USE_VULKAN_DMABUF_IMAGES ON)
    endif()
endif()

# LibWebView changes the layout of WebView::Application, which the engine
# subclasses, when it is built with update checks (it adds a virtual and a
# member). Upstream marks LADYBIRD_HAS_UPDATE_CHECK as a PUBLIC definition of
# the LibWebView target, but the engine links the built libraries by name and so
# does not inherit it. Without the same definition the engine and LibWebView
# disagree on the vtable, and the engine's overrides are called through the
# wrong slots. Upstream builds with update checks unless told otherwise.
set(LADYBIRD_HAS_UPDATE_CHECK ON)
if (EXISTS "${LADYBIRD_CACHE_FILE}")
    file(STRINGS "${LADYBIRD_CACHE_FILE}" _ladybird_update_check_cache_line REGEX "^LADYBIRD_ENABLE_UPDATE_CHECK:BOOL=(ON|OFF)$")
    if (_ladybird_update_check_cache_line MATCHES "^LADYBIRD_ENABLE_UPDATE_CHECK:BOOL=OFF$")
        set(LADYBIRD_HAS_UPDATE_CHECK OFF)
    endif()
endif()

if (APPLE)
    set(VCPKG_TRIPLET "arm64-osx-dynamic")
elseif (ANDROID)
    set(VCPKG_TRIPLET "arm64-android")
elseif (WIN32)
    # Whichever Windows triplet Ladybird's build installed into.
    file(GLOB _ladybird_windows_triplets LIST_DIRECTORIES true "${LADYBIRD_OUT_DIR}/vcpkg_installed/x64-windows*")
    list(GET _ladybird_windows_triplets 0 _ladybird_windows_triplet)
    get_filename_component(VCPKG_TRIPLET "${_ladybird_windows_triplet}" NAME)
else()
    set(VCPKG_TRIPLET "x64-linux-dynamic")
endif()

# Whether the compositor shares Direct3D textures, which changes the layout of
# Gfx::SharedImageBuffer, so the engine has to be built to match.
set(LADYBIRD_HAS_DIRECTX OFF)
if (WIN32 AND EXISTS "${LADYBIRD_CACHE_FILE}")
    file(STRINGS "${LADYBIRD_CACHE_FILE}" _ladybird_directx_cache_line REGEX "^HAS_DIRECTX:BOOL=(ON|OFF)$")
    if (_ladybird_directx_cache_line MATCHES "^HAS_DIRECTX:BOOL=ON$")
        set(LADYBIRD_HAS_DIRECTX ON)
    endif()
endif()

if (WIN32)
    add_library(engine SHARED
        engine.cpp
        platform/view_backend.cpp
        platform/windows_view_backend.cpp
    )
    target_compile_definitions(engine PRIVATE
        NOMINMAX
        WIN32_LEAN_AND_MEAN
        _CRT_SECURE_NO_WARNINGS
        _CRT_NONSTDC_NO_WARNINGS
    )
    if (LADYBIRD_HAS_DIRECTX)
        target_compile_definitions(engine PRIVATE USE_DIRECTX=1)
    endif()
    # Ladybird compiles with /Zc:dllexportInlines- (Meta/CMake/compile_options.cmake),
    # so its DLLs do not export inline members (operator new/delete,
    # RefCounted::unref, Application::profile, ...). The engine has to use the same
    # flag, so that those are compiled into it instead of imported, while the
    # exported data (Application::s_the, s_ladybird_resource_root) stays imported.
    target_compile_options(engine PRIVATE /Zc:dllexportInlines-)
else()
    add_library(engine SHARED
        engine.cpp
        platform/view_backend.cpp
        platform/linux_view_backend.cpp
        platform/macos_view_backend.cpp
    )
endif()

# The Ladybird headers intentionally use unqualified std casts and literal
# suffixes that trigger strict Clang warnings; keep engine builds resilient
# when dmabuf paths pull in those headers.
if (CMAKE_CXX_COMPILER_ID MATCHES "Clang")
    target_compile_options(engine PRIVATE
        -Wno-unqualified-std-cast-call
        -Wno-user-defined-literals
    )
endif()

target_compile_definitions(engine PRIVATE LADYBIRD_ENGINE_EXPORTS)

if (LADYBIRD_USE_VULKAN_DMABUF_IMAGES)
    target_compile_definitions(engine PRIVATE USE_VULKAN_DMABUF_IMAGES=1)
endif()

if (LADYBIRD_HAS_UPDATE_CHECK)
    target_compile_definitions(engine PRIVATE LADYBIRD_HAS_UPDATE_CHECK)
endif()

target_include_directories(engine PRIVATE
    ${LADYBIRD_DIR}
    ${LADYBIRD_DIR}/Libraries
    ${LADYBIRD_DIR}/Userland/Libraries
    ${LADYBIRD_DIR}/Services
    ${LADYBIRD_OUT_DIR}
    ${LADYBIRD_OUT_DIR}/Libraries
    ${LADYBIRD_OUT_DIR}/Services
    ${LADYBIRD_OUT_DIR}/Lagom
    ${LADYBIRD_OUT_DIR}/Lagom/Libraries
    ${LADYBIRD_OUT_DIR}/Lagom/Services
    ${LADYBIRD_OUT_DIR}/vcpkg_installed/${VCPKG_TRIPLET}/include
)

if (NOT WIN32)
    if (EXISTS "${LADYBIRD_OUT_DIR}/lib64")
        file(COPY "${LADYBIRD_OUT_DIR}/lib64/" DESTINATION "${CMAKE_CURRENT_BINARY_DIR}")
    endif()
    if (EXISTS "${LADYBIRD_OUT_DIR}/lib")
        file(COPY "${LADYBIRD_OUT_DIR}/lib/" DESTINATION "${CMAKE_CURRENT_BINARY_DIR}")
    endif()
    if (EXISTS "${LADYBIRD_OUT_DIR}/vcpkg_installed/${VCPKG_TRIPLET}/lib")
        file(GLOB VCPKG_LIBS "${LADYBIRD_OUT_DIR}/vcpkg_installed/${VCPKG_TRIPLET}/lib/*")
        list(FILTER VCPKG_LIBS EXCLUDE REGEX "libz\\.so")
        list(FILTER VCPKG_LIBS EXCLUDE REGEX "libharfbuzz\\.so")
        file(COPY ${VCPKG_LIBS} DESTINATION "${CMAKE_CURRENT_BINARY_DIR}")
    endif()
endif()

target_link_directories(engine PRIVATE 
    ${LADYBIRD_OUT_DIR}/lib
    ${LADYBIRD_OUT_DIR}/lib64
    ${LADYBIRD_OUT_DIR}/vcpkg_installed/${VCPKG_TRIPLET}/lib
)

if (WIN32)
    # Ladybird's shared libraries have import libraries of the same names in lib/.
    set(LADYBIRD_LIBS_SO)
else()
    file(GLOB LADYBIRD_LIBS_SO
        "${LADYBIRD_OUT_DIR}/lib64/liblagom-*.so"
        "${LADYBIRD_OUT_DIR}/lib/liblagom-*.so"
    )
endif()

target_link_libraries(engine PRIVATE
    ${LADYBIRD_LIBS_SO}
    lagom-webview
    lagom-webcommon
    lagom-web
    # LibJS is folded into LibWeb now (Libraries/CMakeLists.txt:
    # LIBJS_FOLDED_INTO_LIBWEB), so there is no lagom-js to link.
    # HTTP::HeaderList, which the engine uses to ask the search engine for
    # suggestions, is here, and LibRequests does not hand it on.
    lagom-http
    lagom-requests
    lagom-url
    lagom-ipc
    lagom-core
    lagom-database
    lagom-ak  
    lagom-gfx
)

if (WIN32)
    # vcpkg's dynamic Skia ships its import library as skia.dll.lib, so the
    # bare name "skia" (which the linker turns into skia.lib) is not found.
    target_link_libraries(engine PRIVATE skia.dll.lib)
else()
    target_link_libraries(engine PRIVATE skia)
endif()

if (APPLE)
    target_link_libraries(engine PRIVATE
        "-framework CoreFoundation"
        "-framework CoreVideo"
        "-framework IOSurface"
        "-framework Metal"
        "-framework Foundation"
    )

    set_target_properties(engine PROPERTIES
        PREFIX "lib"
        SUFFIX ".dylib"
        BUILD_WITH_INSTALL_RPATH TRUE
        INSTALL_RPATH "@loader_path/ladybird_libs"
        INSTALL_NAME_DIR "@rpath"
    )

    set(BUNDLE_DIR "${CMAKE_BINARY_DIR}/LadybirdBundle")
    set(BUNDLE_STAMP "${CMAKE_BINARY_DIR}/LadybirdBundle.stamp")

    # The engine's own copy rides on its link, but everything else in the bundle
    # comes out of the Ladybird build tree: hashing it means a rebuilt Ladybird
    # (a new pinned revision, an upstream change) reaches the app even when no
    # line of engine.cpp moved and the engine therefore never relinks.
    # ICU ships without its data, in one file every Ladybird process maps before
    # main(). Upstream puts it in its app's Resources/icu; the helpers the engine
    # spawns look for it as ../Resources/icu relative to their own directory, so
    # it has to travel with the bundle under the same name.
    set(LADYBIRD_ICU_SOURCE "${LADYBIRD_OUT_DIR}/bin/Ladybird.app/Contents/Resources/icu")

    file(GLOB LADYBIRD_BUNDLE_INPUTS
        "${LADYBIRD_OUT_DIR}/lib/*"
        "${LADYBIRD_OUT_DIR}/vcpkg_installed/${VCPKG_TRIPLET}/lib/*"
        "${LADYBIRD_OUT_DIR}/bin/Ladybird.app/Contents/MacOS/*"
        "${LADYBIRD_OUT_DIR}/bin/Ladybird.app/Contents/Resources/icu/*"
        "${LADYBIRD_DIR}/Base/res/*"
    )

    set(LADYBIRD_BUNDLE_ICU_COMMANDS)
    if (EXISTS "${LADYBIRD_ICU_SOURCE}")
        set(LADYBIRD_BUNDLE_ICU_COMMANDS
            COMMAND ${CMAKE_COMMAND} -E make_directory "${BUNDLE_DIR}/icu"
            COMMAND ${CMAKE_COMMAND} -E copy_directory "${LADYBIRD_ICU_SOURCE}" "${BUNDLE_DIR}/icu"
        )
    endif()

    add_custom_command(
        OUTPUT "${BUNDLE_STAMP}"
        COMMAND ${CMAKE_COMMAND} -E make_directory "${BUNDLE_DIR}/libraries"
        COMMAND ${CMAKE_COMMAND} -E make_directory "${BUNDLE_DIR}/binaries"
        COMMAND ${CMAKE_COMMAND} -E copy_directory "${LADYBIRD_OUT_DIR}/lib" "${BUNDLE_DIR}/libraries"
        COMMAND ${CMAKE_COMMAND} -E copy_directory "${LADYBIRD_OUT_DIR}/vcpkg_installed/${VCPKG_TRIPLET}/lib" "${BUNDLE_DIR}/libraries"
        # Every executable Ladybird puts in its own bundle's MacOS directory is a
        # helper the UI process may spawn (WebContent, RequestServer, ImageDecoder,
        # WebWorker, Compositor, AudioServer, MediaServer, VideoDecoderServer,
        # ProcessReaper, ...) plus the ladybird binary itself. Copying the whole
        # directory keeps up with upstream gaining or renaming helpers, which
        # enumerating them here silently did not.
        COMMAND ${CMAKE_COMMAND} -E copy_directory "${LADYBIRD_OUT_DIR}/bin/Ladybird.app/Contents/MacOS" "${BUNDLE_DIR}/binaries"
        COMMAND ${CMAKE_COMMAND} -E copy_directory "${LADYBIRD_DIR}/Base/res" "${BUNDLE_DIR}/res"
        ${LADYBIRD_BUNDLE_ICU_COMMANDS}
        COMMAND ${CMAKE_COMMAND} -E touch "${BUNDLE_STAMP}"
        DEPENDS ${LADYBIRD_BUNDLE_INPUTS}
        COMMENT "Refreshing LadybirdBundle from the Ladybird build tree"
    )

    add_custom_target(ladybird_bundle ALL DEPENDS "${BUNDLE_STAMP}")
    add_dependencies(ladybird_bundle engine)

    add_custom_command(TARGET engine POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${BUNDLE_DIR}"
        COMMAND ${CMAKE_COMMAND} -E copy "$<TARGET_FILE:engine>" "${BUNDLE_DIR}/"
    )
elseif (WIN32)
    # engine.dll, with engine.lib to link the plugin against; the functions
    # engine.h marks LADYBIRD_API are the ones it exports.
    set_target_properties(engine PROPERTIES
        PREFIX ""
        OUTPUT_NAME "engine"
    )
else()
    set_target_properties(engine PROPERTIES
        PREFIX "lib"
        SUFFIX ".so"
        BUILD_WITH_INSTALL_RPATH TRUE
        INSTALL_RPATH "$ORIGIN"
    )
endif()
