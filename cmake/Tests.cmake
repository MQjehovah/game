# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
enable_testing()
if(NEON_ENABLE_JS)
  set(NEON_JS_TEST tests/test_script_js.cpp)
endif()
# G4-1 native binary plugin demo: a self-contained physics module built as a
# DLL/SO. Loaded at runtime by the engine's plugin::NativePlugin loader. G5-1:
# the plugin also compiles the engine's real deterministic solver into the DLL,
# so the runtime can use this DLL as a drop-in physics *middleware* backend.
add_library(neon_plugin_physics SHARED plugins/physics_plugin/plugin.cpp
  engine/src/physics/physics.cpp)
target_include_directories(neon_plugin_physics PRIVATE engine/include plugins)
if(MSVC)
  target_compile_options(neon_plugin_physics PRIVATE /utf-8)
endif()
set_target_properties(neon_plugin_physics PROPERTIES
  OUTPUT_NAME "neon_plugin_physics"
  PREFIX "")
if(NOT WIN32)
  set_target_properties(neon_plugin_physics PROPERTIES
    POSITION_INDEPENDENT_CODE ON)
endif()

# G5-1 audio middleware plugin (Windows: the engine's WinMM waveOut mixer is
# compiled into the DLL, so the runtime can take audio from a native plugin).
# winmm is Windows-only, so the target is skipped elsewhere.
set(NEON_AUDIO_TEST "")
if(WIN32)
  set(NEON_AUDIO_TEST tests/test_plugin_audio.cpp)
  add_library(neon_plugin_audio SHARED plugins/audio_plugin/plugin.cpp
    engine/src/audio/winmm/winmm_audio.cpp engine/src/core/log.cpp)
  target_include_directories(neon_plugin_audio PRIVATE engine/include plugins)
  if(MSVC)
    target_compile_options(neon_plugin_audio PRIVATE /utf-8)
  endif()
  set_target_properties(neon_plugin_audio PROPERTIES
    OUTPUT_NAME "neon_plugin_audio"
    PREFIX "")
  target_link_libraries(neon_plugin_audio PRIVATE winmm)
endif()

add_executable(neon_tests tests/test_main.cpp tests/test_serialize.cpp tests/test_pack.cpp
  tests/test_physics.cpp tests/test_protocol.cpp tests/test_obj.cpp tests/test_gltf.cpp tests/test_json.cpp
  tests/test_ui_document.cpp
  tests/test_vfs.cpp
  tests/test_scene_tree.cpp
  tests/test_asset_deps.cpp
  tests/test_asset_db.cpp
  tests/test_asset_importer.cpp
  tests/test_bvh.cpp
  tests/test_terrain.cpp
tests/test_world_noise.cpp
tests/test_biome.cpp
tests/test_world_features.cpp
tests/test_terrain_world.cpp
tests/test_terrain_chunk.cpp
tests/test_terrain_material.cpp
tests/test_terrain_streamer.cpp
  tests/test_light_probe.cpp
  tests/test_ssao.cpp
  tests/test_volumetric.cpp
  tests/test_ssr.cpp
  tests/test_fog.cpp
tests/test_fog_of_war.cpp
  tests/test_pvz_project.cpp
  tests/test_profiler.cpp
  tests/test_task_graph.cpp
  tests/test_script.cpp tests/test_script_bindings.cpp tests/test_script_determinism.cpp
  ${NEON_JS_TEST}
  tests/test_plugin.cpp
  tests/test_plugin_native.cpp
  tests/test_input_map.cpp
  tests/test_mem_stats.cpp
  tests/test_gpu_memory.cpp
  tests/test_frame_graph.cpp
  ${NEON_AUDIO_TEST}
  tests/test_bt.cpp tests/test_scene_file.cpp tests/test_scene_export.cpp tests/test_manifest.cpp
  tests/test_nav.cpp
  tests/test_localization.cpp
  tests/test_game_runtime.cpp tests/test_game_runtime_m1.cpp tests/test_gltf_skin.cpp tests/test_anim.cpp
  tests/test_animation_system.cpp
  tests/test_bt_runtime.cpp
  tests/test_kernel.cpp
  tests/test_modules.cpp
  tests/test_combat.cpp
  tests/test_lagcomp.cpp
  tests/test_skinned.cpp tests/test_shadow.cpp   tests/test_log.cpp
  tests/test_reflect.cpp
  tests/test_mcp.cpp
  tests/test_script_host.cpp
  tests/test_spatial.cpp tests/test_post.cpp tests/test_ibl.cpp tests/test_history.cpp
  tests/test_bt_editor.cpp tests/test_script_panel.cpp tests/test_packager.cpp
  tests/test_panel_registry.cpp
  tests/test_player.cpp
  tests/test_audio.cpp
  tests/test_async.cpp
  tests/test_lod.cpp
  tests/test_world_chunk.cpp
  tests/test_ecs_parallel.cpp
  tests/test_system_scheduler.cpp
  tests/test_reliable.cpp
  tests/test_server.cpp
  tests/test_client_sync.cpp
  tests/test_determinism.cpp
  tests/test_aoi.cpp
  tests/test_asset_lifecycle.cpp
  tests/test_jolt.cpp
  tests/test_gltf_multimesh.cpp
  tests/test_meshopt_lod.cpp
  tests/test_gltf_async.cpp)
# C15: link the editor/server/game core libs instead of compiling their
# .cpp sources directly (game_server.cpp/aoi.cpp/client_sync.cpp were previously
# "grabbed" into the test binary).
target_link_libraries(neon_tests PRIVATE neon_engine neon_editor_common
  neon_server_core neon_game_core)
if(MINGW)
  # test_main.cpp's crash handler calls SymInitialize (dbghelp.h), which
  # MSVC's #pragma comment(lib) does not carry over to MinGW links.
  target_link_libraries(neon_tests PRIVATE dbghelp)
endif()
# server/game headers via the core libs' PUBLIC include dirs.
target_include_directories(neon_tests PRIVATE third_party/stb plugins)
target_precompile_headers(neon_tests PRIVATE ${NEON_LAYER_PCH})
if(WIN32)
  target_compile_definitions(neon_tests PRIVATE
    NEON_PLUGIN_PHYSICS_PATH="$<TARGET_FILE:neon_plugin_physics>"
    NEON_PLUGIN_AUDIO_PATH="$<TARGET_FILE:neon_plugin_audio>")
else()
  target_compile_definitions(neon_tests PRIVATE
    NEON_PLUGIN_PHYSICS_PATH="$<TARGET_FILE:neon_plugin_physics>")
endif()
if(MSVC)
  target_compile_options(neon_tests PRIVATE /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_compile_options(neon_tests PRIVATE -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()
add_test(NAME unit COMMAND neon_tests)
# ctest runs the binary from the build dir by default; run it from the source
# root so tests that load repo-relative assets (assets/...) resolve identically
# to ./build/neon_tests.exe invoked from the repo root.
set_tests_properties(unit PROPERTIES WORKING_DIRECTORY "${CMAKE_SOURCE_DIR}")

if(NOT WIN32)
  find_package(Threads REQUIRED)
  target_link_libraries(neon_core PUBLIC Threads::Threads)
endif()

