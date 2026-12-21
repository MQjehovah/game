# ---------------------------------------------------------------------------
# Headless authoritative server (T6.3): binds a UDP socket, runs the data-driven
# scene at a fixed 60Hz step and replicates MsgSnapshot streams. No window, no
# GL, no audio — the engine's platform/gfx code is linked (static lib) but never
# called. C15: 核心逻辑（GameServer/AoiGrid）抽成 neon_server_core，exe 变薄壳，
# neon_tests 链接库而非把 game_server.cpp 重复编译进测试。
# ---------------------------------------------------------------------------
add_library(neon_server_core STATIC
  server/src/game_server.cpp
  server/src/aoi.cpp
)
target_include_directories(neon_server_core PUBLIC server/src)
target_link_libraries(neon_server_core PUBLIC neon_engine)
if(MSVC)
  target_compile_options(neon_server_core PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_server_core PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

add_executable(neon_server
  server/src/main.cpp
)
target_link_libraries(neon_server PRIVATE neon_engine neon_server_core)
if(MSVC)
  target_compile_options(neon_server PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_server PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# D: standalone MCP stdio server (list/get/set component on a scene file via the
# reflection schema). Links the engine (scene_file + TypeRegistry reflection).
add_executable(neon_mcp tools/neon_mcp.cpp)
target_link_libraries(neon_mcp PRIVATE neon_engine)
if(MSVC)
  target_compile_options(neon_mcp PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_mcp PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# pixel_diff: render-regression helper. Compares a committed golden PNG with a
# fresh --screenshot capture (tolerance + differing-pixel ratio) and exits
# non-zero past the threshold, so CI can gate on rendered output.
add_executable(neon_pixel_diff tools/pixel_diff.cpp)
target_link_libraries(neon_pixel_diff PRIVATE neon_engine)
target_include_directories(neon_pixel_diff PRIVATE third_party/stb)
if(MSVC)
  target_compile_options(neon_pixel_diff PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_pixel_diff PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# navbake: headless mesh -> .navgrid.json baker. Reuses the engine's# nav::BakeFromTriangles (the exact bake the editor nav panel runs), so CI and
# the editor produce identical grids for the same mesh.
#   neon_navbake --mesh <in.glb> --out <out.navgrid.json> [--yaw-deg -45 ...]
add_executable(neon_navbake tools/navbake.cpp)
target_link_libraries(neon_navbake PRIVATE neon_core)
if(MSVC)
  target_compile_options(neon_navbake PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_navbake PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# ---------------------------------------------------------------------------
# Editor
# ---------------------------------------------------------------------------
# Editor utilities reused by neon_tests (generic undo stack + packager): a
# dedicated target so tests link the library instead of compiling the .cpp
# sources directly (C15). Self-contained — no EditorApp / ImGui dependency.
add_library(neon_editor_common STATIC
  editor/src/history.cpp
  editor/src/packager.cpp
  editor/src/panel_registry.cpp
)
target_include_directories(neon_editor_common PUBLIC editor/src)
target_link_libraries(neon_editor_common PUBLIC neon_engine)
target_precompile_headers(neon_editor_common PRIVATE ${NEON_LAYER_PCH})
if(MSVC)
  target_compile_options(neon_editor_common PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_editor_common PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

# The editor body as a library (C3/C15): all editor logic lives in
# neon_editor_lib; neon_editor is a thin main() that links it.
add_library(neon_editor_lib STATIC
  editor/src/editor.cpp
  editor/src/editor_viewport.cpp
  editor/src/editor_scene.cpp
  editor/src/editor_ui.cpp
  editor/src/editor_assets.cpp
  editor/src/editor_util.cpp
  editor/src/editor_play.cpp
  editor/src/editor_smoke.cpp
  editor/src/editor_plugin.cpp
  editor/src/editor_plugins.cpp
  editor/src/panels.cpp
  editor/src/panels/scene_panel.cpp
  editor/src/panels/asset_panel.cpp
  editor/src/panels/inspector_panel.cpp
  editor/src/panels/log_panel.cpp
  editor/src/panels/resource_panel.cpp
  editor/src/panels/model_preview_panel.cpp
  editor/src/panels/plugins_panel.cpp
  editor/src/panels/nav_panel.cpp
  editor/src/panels/debug_overlay_panel.cpp
  editor/src/panels/loc_panel.cpp
  editor/src/panels/profiler_panel.cpp
  editor/src/panels/input_map_panel.cpp
  editor/src/panels/terrain_panel.cpp
  editor/src/panels/tilemap_panel.cpp
  editor/src/panels/package_panel.cpp
  editor/src/panels/script_editor_panel.cpp
  editor/src/panels/ui_editor_panel.cpp
  editor/src/panels/anim_editor_panel.cpp
  editor/src/panels/asm_editor_panel.cpp
  editor/src/panels/viewport_panel.cpp
  editor/src/panels/bt_panel.cpp
  editor/src/panels/flow_panel.cpp
  editor/src/panels/asset_library_panel.cpp
  editor/src/bt_editor.cpp
)
target_include_directories(neon_editor_lib
  PRIVATE editor/src engine/generated third_party/stb)
target_link_libraries(neon_editor_lib
  PUBLIC neon_editor_common neon_imgui
  PRIVATE neon_engine)
target_precompile_headers(neon_editor_lib PRIVATE ${NEON_LAYER_PCH})
if(MSVC)
  target_compile_options(neon_editor_lib PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_editor_lib PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

add_executable(neon_editor editor/src/main.cpp)
target_include_directories(neon_editor PRIVATE editor/src engine/generated third_party/stb)
target_link_libraries(neon_editor PRIVATE neon_editor_lib)
if(WIN32)
  # Native open-file dialog for the asset panel's 导入 action.
  target_link_libraries(neon_editor PRIVATE comdlg32 ole32)
  # P2-5: Windows app icon + version resource.
  target_sources(neon_editor PRIVATE platform/win32/neon.rc)
endif()
if(MSVC)
  target_compile_options(neon_editor PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_editor PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()

