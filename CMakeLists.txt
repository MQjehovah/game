cmake_minimum_required(VERSION 3.15)
project(NeonEngine VERSION 0.1.0 LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Optional backends. QuickJS is a vendored C99 codebase that does not compile
# with the MSVC compiler, so the JS backend follows the same opt-in pattern as
# Jolt: on MSVC it defaults to OFF (scene scripts fall back to Lua;
# CreateJsHost() returns nullptr). GCC/Clang toolchains keep it ON.
if(CMAKE_CXX_COMPILER_ID STREQUAL "MSVC")
  option(NEON_ENABLE_JS
         "Build the QuickJS (ES2020) JavaScript script backend (vendored QuickJS does not compile with MSVC)" OFF)
else()
  option(NEON_ENABLE_JS "Build the QuickJS (ES2020) JavaScript script backend" ON)
endif()

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release CACHE STRING "Build type" FORCE)
endif()

# MSVC: use the conforming preprocessor (/Zc:preprocessor). The legacy MSVC
# preprocessor mishandles variadic macros with token-paste (it collapses
# __VA_ARGS__ into a single argument), which breaks the NEO_ENUM reflection
# macro in enum_reflect.hpp (G2-1). The conforming preprocessor is the modern
# MSVC default and is required here.
if(MSVC)
  add_compile_options(/Zc:preprocessor)
endif()


# C12: build definition split by module; included in dependency order so
# all targets/variables remain in the same directory scope.
include(cmake/Engine.cmake)
include(cmake/Shaders.cmake)
include(cmake/RuntimeModules.cmake)
include(cmake/ServerEditor.cmake)
include(cmake/Tests.cmake)

# ---------------------------------------------------------------------------
# MinGW runtime DLLs next to each executable (launch robustness)
#
# The exe is built against C:/msys64/mingw64 (GCC 16.2). Machines that also
# have an OLD MinGW earlier on PATH (e.g. D:\mingw64 with GCC 8.1) would load
# its stale libstdc++-6.dll and fail to start with STATUS_ENTRYPOINT_NOT_FOUND
# (0xC0000139) from a terminal. Windows loads DLLs from the exe's directory
# FIRST, so copying the three runtime DLLs next to every target makes launch
# independent of PATH.
# ---------------------------------------------------------------------------
if(MINGW)
  get_filename_component(NEON_MINGW_BIN "${CMAKE_CXX_COMPILER}" DIRECTORY)
  function(neon_copy_runtime_dlls target)
    add_custom_command(TARGET ${target} POST_BUILD
      COMMAND ${CMAKE_COMMAND} -E copy_if_different
        "${NEON_MINGW_BIN}/libstdc++-6.dll"
        "${NEON_MINGW_BIN}/libgcc_s_seh-1.dll"
        "${NEON_MINGW_BIN}/libwinpthread-1.dll"
        $<TARGET_FILE_DIR:${target}>
      VERBATIM)
  endfunction()
  neon_copy_runtime_dlls(neon_editor)
  neon_copy_runtime_dlls(neon_tests)
  neon_copy_runtime_dlls(neon_server)
endif()

