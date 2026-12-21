# ---------------------------------------------------------------------------
# Engine layers (P3): a strict three-layer split with dependency edges enforced
# by the build system (not convention):
#
#   neon_core  (L0/L1) math + core + io + ecs + net + nav + platform + plugin-core
#   neon_gfx   (L2)    rendering (GL / Vulkan)
#   neon_scene (L3)    assets + scene + script + bt + anim + physics + ui + audio
#                      + plugin runtime/backend
#
# Dependency direction: core <- gfx <- scene. Each target links only the layer
# below it; a layer reaching upward is a compile/link error.
# ---------------------------------------------------------------------------

# Shared compile options + PCH list for the three layer targets.
set(NEON_LAYER_COMPILE_OPTIONS "")
if(MSVC)
  list(APPEND NEON_LAYER_COMPILE_OPTIONS /W4 /permissive- /utf-8)
elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  list(APPEND NEON_LAYER_COMPILE_OPTIONS -Wall -Wextra
    -finput-charset=UTF-8 -fexec-charset=UTF-8)
endif()
# C12: precompiled headers cut rebuild time on the hot engine + editor + test
# translation units (MSVC /FI, GCC -include). Standard-library only so no TU is
# forced to compile an umbrella header.
set(NEON_LAYER_PCH
  <algorithm> <atomic> <cassert> <cmath> <cstdint> <cstdio> <cstring>
  <map> <memory> <string> <unordered_map> <vector>
)

# --- neon_core (L0/L1): platform-independent foundation ----------------------
add_library(neon_core STATIC
  engine/src/core/app.cpp
  engine/src/core/config.cpp
  engine/src/core/crash.cpp
  engine/src/core/log.cpp
  engine/src/core/mem_stats.cpp
  engine/src/core/profiler.cpp
  engine/src/io/vfs.cpp
  engine/src/core/json.cpp
  engine/src/core/localization.cpp
  engine/src/core/serialize.cpp
  engine/src/core/pack.cpp
  engine/src/ecs/world.cpp
  engine/src/ecs/parallel.cpp
  engine/src/ecs/task_graph.cpp
  engine/src/ecs/system_scheduler.cpp
  engine/src/net/protocol.cpp
  engine/src/net/auth.cpp
  engine/src/net/socket.cpp
  engine/src/net/reliable.cpp
  engine/src/nav/nav_grid.cpp
  engine/src/world/noise.cpp
  engine/src/world/biome.cpp
  engine/src/world/world_features.cpp
  engine/src/world/terrain_world.cpp
  engine/src/world/terrain_chunk.cpp
  engine/src/kernel/registry.cpp
  engine/src/plugin/plugin.cpp
  engine/src/plugin/native.cpp
  engine/src/platform/input.cpp
)
if(MSVC OR CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_precompile_headers(neon_core PRIVATE ${NEON_LAYER_PCH})
endif()
target_include_directories(neon_core
  PUBLIC engine/include
  PRIVATE engine/generated)
target_compile_options(neon_core PRIVATE ${NEON_LAYER_COMPILE_OPTIONS})

# --- neon_gfx (L2): rendering -------------------------------------------------
# meshoptimizer: mesh simplification + vertex cache optimization (MIT, vendored).
# Only the files required by meshopt_simplify are compiled; header exposed so
# neon_scene/neon_gfx can build LOD meshes for scanned glTF geometry.
add_library(neon_meshopt STATIC
  third_party/meshoptimizer/src/simplifier.cpp
  third_party/meshoptimizer/src/indexgenerator.cpp
  third_party/meshoptimizer/src/allocator.cpp)
target_include_directories(neon_meshopt PUBLIC third_party/meshoptimizer/src)

add_library(neon_gfx STATIC
  engine/src/gfx/color.cpp
  engine/src/gfx/csm.cpp
  engine/src/gfx/draw_batch2d.cpp
  engine/src/gfx/upload_thread.cpp
  engine/src/gfx/threaded_backend.cpp
  engine/src/gfx/font.cpp
  engine/src/gfx/frame_graph.cpp
  engine/src/gfx/render_target_cache.cpp
  engine/src/gfx/post_graph.cpp
  engine/src/gfx/ibl.cpp
  engine/src/gfx/mesh.cpp
  engine/src/gfx/scene_props.cpp
  engine/src/gfx/scene_state.cpp
  engine/src/gfx/shadow_system.cpp
  engine/src/gfx/terrain.cpp
  engine/src/gfx/terrain_streamer.cpp
  engine/src/gfx/light_probe.cpp
  engine/src/gfx/particles.cpp
  engine/src/gfx/trail.cpp
  engine/src/gfx/taa.cpp
  engine/src/gfx/renderer.cpp
  engine/src/gfx/renderer_material.cpp
  engine/src/gfx/renderer_overlay.cpp
  engine/src/gfx/gl/gl_loader.cpp
  engine/src/gfx/gl/gl_backend.cpp
)
if(MSVC OR CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_precompile_headers(neon_gfx PRIVATE ${NEON_LAYER_PCH})
endif()
target_include_directories(neon_gfx
  PRIVATE engine/include engine/generated third_party/stb third_party/meshoptimizer/src)
target_link_libraries(neon_gfx PUBLIC neon_core)
target_link_libraries(neon_gfx PRIVATE neon_meshopt)
target_compile_options(neon_gfx PRIVATE ${NEON_LAYER_COMPILE_OPTIONS})

# --- neon_scene (L3): content/runtime ----------------------------------------
add_library(neon_scene STATIC
  engine/src/assets/asset_db.cpp
  engine/src/assets/asset_importer.cpp
  engine/src/assets/asset_manager.cpp
  engine/src/assets/async_loader.cpp
  engine/src/assets/bc1.cpp
  engine/src/assets/fbx_loader.cpp
  engine/src/assets/mesh_format.cpp
  engine/src/anim/anim.cpp
  engine/src/audio/audio.cpp
  engine/src/audio/miniaudio/ma_audio.cpp
  engine/src/physics/physics.cpp
  engine/src/scene/scene_file.cpp
  engine/src/scene/environment.cpp
  engine/src/scene/component_schema.cpp
  engine/src/scene/type_registry.cpp
  engine/src/scene/data_table.cpp
  engine/src/scene/scene_manager.cpp
  engine/src/scene/game_manifest.cpp
  engine/src/scene/fog_of_war.cpp
  engine/src/scene/game_runtime.cpp
  engine/src/scene/terrain_layers.cpp
  engine/src/scene/game_runtime_combat.cpp
  engine/src/scene/game_runtime_content.cpp
  engine/src/scene/systems/animation_system.cpp
  engine/src/scene/systems/bt_runtime.cpp
  engine/src/scene/systems/draw_system.cpp
  engine/src/scene/systems/projectile_system.cpp
  engine/src/scene/systems/hud_system.cpp
  engine/src/scene/systems/lagcomp_system.cpp
  engine/src/scene/systems/prefab_system.cpp
  engine/src/scene/systems/plugin_system.cpp
  engine/src/scene/systems/physics_bridge.cpp
  engine/src/scene/systems/scene_particle_system.cpp
  engine/src/scene/systems/scene_tree_system.cpp
  engine/src/scene/systems/script_canvas.cpp
  engine/src/scene/systems/script_runtime.cpp
  engine/src/scene/systems/spatial_index.cpp
  engine/src/scene/systems/status_system.cpp
  engine/src/scene/systems/tween_system.cpp
  engine/src/scene/systems/ui_system.cpp
  engine/src/scene/skinned_model.cpp
  engine/src/scene/status.cpp
  engine/src/scene/world_chunk.cpp
  engine/src/script/lua_host.cpp
  engine/src/script/script_manager.cpp
  engine/src/script/gamevars.cpp
  engine/src/script/bindings.cpp
  engine/src/script/input_map.cpp
  engine/src/bt/behavior_tree.cpp
  engine/src/ui/ui.cpp
  engine/src/ui/system.cpp
  engine/src/ui/document.cpp
  engine/src/ui/layout_solver.cpp
  engine/src/ui/ui_system.cpp
  engine/src/plugin/runtime_plugin.cpp
  engine/src/plugin/backend.cpp
  engine/src/mcp/mcp_server.cpp
)
if(NEON_ENABLE_JS)
  target_sources(neon_scene PRIVATE engine/src/script/js_host.cpp)
endif()
if(MSVC OR CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
  target_precompile_headers(neon_scene PRIVATE ${NEON_LAYER_PCH})
endif()
target_include_directories(neon_scene
  PRIVATE engine/include engine/generated third_party/stb third_party/ufbx)
target_link_libraries(neon_scene PUBLIC neon_core neon_gfx)
target_compile_options(neon_scene PRIVATE ${NEON_LAYER_COMPILE_OPTIONS})

# FBX model loading via the vendored single-file ufbx library (MIT). It is a
# C library; keep it in its own target so it is compiled as C (not C++).
add_library(neon_ufbx STATIC third_party/ufbx/ufbx.c)
target_include_directories(neon_ufbx PUBLIC third_party/ufbx)
target_link_libraries(neon_scene PRIVATE neon_ufbx)
target_link_libraries(neon_scene PRIVATE neon_meshopt)

# neon_engine stays as a facade so every existing consumer links the full
# layered stack unchanged (neon_game / neon_server / neon_editor / neon_tests).
# New code can depend on a specific layer instead.
add_library(neon_engine INTERFACE)
target_link_libraries(neon_engine INTERFACE neon_core neon_gfx neon_scene)

