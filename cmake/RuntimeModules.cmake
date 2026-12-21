# ---------------------------------------------------------------------------
# Platform backends: one window/input implementation per OS
# ---------------------------------------------------------------------------
if(WIN32)
  # winmm stays compiled as the Windows fallback when miniaudio cannot open a
  # device (see engine/src/audio/audio.cpp backend selection).
  target_sources(neon_core PRIVATE engine/src/platform/win32/win32_window.cpp
                                   engine/src/platform/win32/win32_threading.cpp)
  target_sources(neon_scene PRIVATE engine/src/audio/winmm/winmm_audio.cpp)
  target_compile_definitions(neon_core PUBLIC NEONRUSH_PLATFORM_WINDOWS)
  # Platform window/input + sockets on the core layer; GL + audio on their layers.
  target_link_libraries(neon_core PUBLIC user32 gdi32 shell32 ole32 imm32 ws2_32)
  target_link_libraries(neon_gfx PUBLIC opengl32)
  target_link_libraries(neon_scene PRIVATE winmm)
elseif(APPLE)
  target_sources(neon_core PRIVATE engine/src/platform/cocoa/cocoa_window.mm
                                   engine/src/platform/posix/posix_threading.cpp)
  set_source_files_properties(engine/src/platform/cocoa/cocoa_window.mm PROPERTIES LANGUAGE OBJCXX)
  target_compile_definitions(neon_core PUBLIC NEONRUSH_PLATFORM_MACOS)
  target_link_libraries(neon_core PUBLIC "-framework Cocoa")
  target_link_libraries(neon_gfx PUBLIC "-framework OpenGL")
else()
  find_package(X11 REQUIRED)
  target_sources(neon_core PRIVATE engine/src/platform/x11/x11_window.cpp
                                   engine/src/platform/posix/posix_threading.cpp)
  target_compile_definitions(neon_core PUBLIC NEONRUSH_PLATFORM_LINUX)
  target_link_libraries(neon_core PUBLIC ${X11_LIBRARIES} pthread)
  target_link_libraries(neon_gfx PUBLIC GL)
endif()

# ---------------------------------------------------------------------------
# miniaudio (T5.1): vendored single header compiled once (implementation lives
# in ma_impl.cpp), mirroring how neon_lua is built. The engine's cross-platform
# IAudioBackend (engine/src/audio/miniaudio/ma_audio.cpp) links it. Windows
# needs no extra libs (WASAPI/DirectSound/WinMM are runtime-linked); POSIX
# builds need libm/libdl for miniaudio's internal use.
# ---------------------------------------------------------------------------
add_library(neon_miniaudio STATIC
  engine/src/audio/miniaudio/ma_impl.cpp
)
target_include_directories(neon_miniaudio PUBLIC third_party/miniaudio)
# Vendored C — do not police its warnings as if it were our code.
if(MSVC)
  target_compile_options(neon_miniaudio PRIVATE /W3)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_miniaudio PRIVATE -w)
endif()
if(UNIX)
  target_link_libraries(neon_miniaudio PRIVATE m dl)
endif()
target_link_libraries(neon_scene PRIVATE neon_miniaudio)

# ---------------------------------------------------------------------------
# Jolt physics (P0-1): optional rigid-body backend, vendored at third_party/jolt.
# The deterministic custom physics::World stays compiled as the server fallback;
# NEON_ENABLE_JOLT adds JoltWorld behind the same interface (game/playtest use
# it by default when available).
# ---------------------------------------------------------------------------
option(NEON_ENABLE_JOLT "Build the Jolt rigid-body physics backend (vendored)" ON)
if(NEON_ENABLE_JOLT)
  # Jolt build knobs (see third_party/jolt/Jolt/Jolt.cmake). Keep the baseline
  # x86-64 instruction set so packaged builds run on any modern CPU.
  set(DOUBLE_PRECISION OFF)
  set(CROSS_PLATFORM_DETERMINISTIC OFF)
  set(OBJECT_LAYER_BITS 16)
  set(USE_SSE4_1 ON)
  set(USE_SSE4_2 ON)
  set(USE_AVX OFF)
  set(USE_AVX2 OFF)
  set(USE_AVX512 OFF)
  set(USE_LZCNT ON)
  set(USE_TZCNT ON)
  set(USE_F16C ON)
  set(USE_FMADD OFF)
  # Use the CRT allocator everywhere: the engine/editor mix Jolt objects with
  # their own new/delete, and Jolt's custom operator new hooks conflict with
  # that (a null allocator call crashes at JoltWorld construction).
  set(DISABLE_CUSTOM_ALLOCATOR ON)
  set(ENABLE_ALL_WARNINGS OFF)
  set(INTERPROCEDURAL_OPTIMIZATION OFF)
  set(PHYSICS_REPO_ROOT ${CMAKE_SOURCE_DIR}/third_party/jolt)
  include(${PHYSICS_REPO_ROOT}/Jolt/Jolt.cmake)
  # Foreign library: do not police its warnings as if it were our code.
  target_compile_options(Jolt PRIVATE
    $<$<CXX_COMPILER_ID:GNU,Clang>:-w>
    $<$<CXX_COMPILER_ID:MSVC>:/W3>)
  target_compile_definitions(neon_scene PUBLIC NEON_ENABLE_JOLT=1)
  target_include_directories(neon_scene PUBLIC third_party/jolt)
  target_link_libraries(neon_scene PRIVATE Jolt)
  target_sources(neon_scene PRIVATE engine/src/physics/jolt_world.cpp)
endif()

# ---------------------------------------------------------------------------
# Generic data-driven player (T4.7): loads a game.pack and runs it with no
# hardcoded gameplay. Reuses the engine renderer + GameRuntime.
# ---------------------------------------------------------------------------
# C15: neon_game 库化——核心逻辑（Player/ClientSync）抽成 neon_game_core，
# exe 变薄壳（只含 main），测试/工具可链接库而非抓源码。
# ---------------------------------------------------------------------------
add_library(neon_game_core STATIC
  game/src/player.cpp
  game/src/client_sync.cpp
)
target_include_directories(neon_game_core PUBLIC game/src PRIVATE engine/generated third_party/stb)
target_link_libraries(neon_game_core PUBLIC neon_engine)
if(MSVC)
  target_compile_options(neon_game_core PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_game_core PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

add_executable(neon_game
  game/src/player_main.cpp
)
target_include_directories(neon_game PRIVATE engine/generated third_party/stb)
target_link_libraries(neon_game PRIVATE neon_engine neon_game_core)
if(WIN32)
  # P2-5: Windows app icon + version resource (windres / rc).
  target_sources(neon_game PRIVATE platform/win32/neon.rc)
endif()
if(MSVC)
  target_compile_options(neon_game PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_game PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# ---------------------------------------------------------------------------
# Dear ImGui tool UI (optional module; only the editor links it)
# ---------------------------------------------------------------------------
add_library(neon_imgui STATIC
  third_party/imgui/imgui.cpp
  third_party/imgui_textedit/TextEditor.cpp
  third_party/imgui/imgui_draw.cpp
  third_party/imgui/imgui_tables.cpp
  third_party/imgui/imgui_widgets.cpp
  third_party/imgui/imgui_demo.cpp
  third_party/ImGuizmo/ImGuizmo.cpp
  engine/src/gfx/imgui_neon.cpp
)
target_include_directories(neon_imgui
  PUBLIC third_party/imgui
  PUBLIC third_party/imgui_textedit
  PUBLIC third_party/ImGuizmo
  PRIVATE engine/include
)
# Dear ImGui 1.92+ defaults to the FreeType rasterizer; use the bundled
# stb_truetype backend instead (zero external dependencies).
target_compile_definitions(neon_imgui PRIVATE IMGUI_ENABLE_STB_TRUETYPE)
if(MSVC)
  target_compile_options(neon_imgui PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_imgui PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# ---------------------------------------------------------------------------
# Lua 5.4 scripting runtime (optional module; only scripting targets link it)
# ---------------------------------------------------------------------------
set(LUA_SOURCES
  third_party/lua/lapi.c
  third_party/lua/lauxlib.c
  third_party/lua/lbaselib.c
  third_party/lua/lcode.c
  third_party/lua/lcorolib.c
  third_party/lua/lctype.c
  third_party/lua/ldblib.c
  third_party/lua/ldebug.c
  third_party/lua/ldo.c
  third_party/lua/ldump.c
  third_party/lua/lfunc.c
  third_party/lua/lgc.c
  third_party/lua/linit.c
  third_party/lua/liolib.c
  third_party/lua/llex.c
  third_party/lua/lmathlib.c
  third_party/lua/lmem.c
  third_party/lua/loadlib.c
  third_party/lua/lobject.c
  third_party/lua/lopcodes.c
  third_party/lua/loslib.c
  third_party/lua/lparser.c
  third_party/lua/lstate.c
  third_party/lua/lstring.c
  third_party/lua/lstrlib.c
  third_party/lua/ltable.c
  third_party/lua/ltablib.c
  third_party/lua/ltm.c
  third_party/lua/lundump.c
  third_party/lua/lutf8lib.c
  third_party/lua/lvm.c
  third_party/lua/lzio.c
)

add_library(neon_lua STATIC ${LUA_SOURCES})
target_include_directories(neon_lua PUBLIC third_party/lua)
# Lua ships strict-C sources; pin gnu99 so glibc exposes gmtime_r/localtime_r
# (used by loslib.c) and silence the -Wpedantic noise around Lua's macros.
# -Wno-cast-function-type covers MinGW's FARPROC-style cast warnings.
set_target_properties(neon_lua PROPERTIES
  C_STANDARD 99
  C_STANDARD_REQUIRED ON
  C_EXTENSIONS ON
)
if(MSVC)
  target_compile_options(neon_lua PRIVATE /W3)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_lua PRIVATE -Wall -Wextra -Wno-cast-function-type)
endif()
if(APPLE)
  target_compile_definitions(neon_lua PRIVATE LUA_USE_MACOSX)
elseif(UNIX)
  target_compile_definitions(neon_lua PRIVATE LUA_USE_LINUX)
  # loadlib.c needs dlopen/dlsym; lmathlib.c needs libm.
  target_link_libraries(neon_lua PRIVATE m dl)
endif()
# The script backend is part of the scene layer; consumers inherit neon_lua's
# include dirs and link flow (PUBLIC because neon_lua's include dir is PUBLIC).
target_link_libraries(neon_scene PUBLIC neon_lua)

# ---------------------------------------------------------------------------
# QuickJS (ES2020 JavaScript runtime): the second script backend (JS host).
# Same vendored-source pattern as Lua; quickjs.c + cutils/libregexp/libunicode/
# libbf are compiled as C99 and the JS host (engine/src/script/js_host.cpp)
# implements the same IScriptHost interface as LuaHost.
# ---------------------------------------------------------------------------
if(NEON_ENABLE_JS)
  set(QUICKJS_SOURCES
    third_party/quickjs/quickjs.c
    third_party/quickjs/cutils.c
    third_party/quickjs/libregexp.c
    third_party/quickjs/libunicode.c
    third_party/quickjs/libbf.c
  )

  add_library(neon_quickjs STATIC ${QUICKJS_SOURCES})
  target_include_directories(neon_quickjs PUBLIC third_party/quickjs)
  set_target_properties(neon_quickjs PROPERTIES
    C_STANDARD 99
    C_STANDARD_REQUIRED ON
    C_EXTENSIONS ON
  )
  target_compile_definitions(neon_quickjs PRIVATE
    CONFIG_VERSION="2024-01-13"
    CONFIG_BIGNUM
  )
  if(MSVC)
    target_compile_definitions(neon_quickjs PRIVATE _CRT_SECURE_NO_WARNINGS)
    target_compile_options(neon_quickjs PRIVATE /W3)
  elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(neon_quickjs PRIVATE -w)
  endif()
  target_link_libraries(neon_scene PUBLIC neon_quickjs)
  target_compile_definitions(neon_scene PUBLIC NEON_ENABLE_JS=1)
endif()

