# ---------------------------------------------------------------------------
# Vulkan backend (T7.1): opt-in, SDK-free via volk.
#
# When NEON_ENABLE_VULKAN=ON the backend is compiled and the app's
# `--backend vulkan` flag works. The built-in shaders are precompiled to SPIR-V
# at build time by a vendored glslang (third_party/glslang_tool) into
# engine/generated/vk_shaders.hpp (a committed generated header, so tool-less
# builds still work). When OFF the Vulkan backend is not compiled; requesting
# `--backend vulkan` falls back to OpenGL with a log.
# ---------------------------------------------------------------------------
option(NEON_ENABLE_VULKAN "Build the Vulkan render backend (volk, SDK-free)" OFF)
if(NEON_ENABLE_VULKAN)
  add_library(neon_volk STATIC third_party/volk/volk.c)
  target_include_directories(neon_volk PUBLIC
    third_party/volk
    third_party/vulkan_headers/include
  )
  target_compile_definitions(neon_volk PRIVATE VK_USE_PLATFORM_WIN32_KHR)
  # Vendored C loader - silence warnings from foreign code.
  if(MSVC)
    target_compile_options(neon_volk PRIVATE /W3)
  elseif(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(neon_volk PRIVATE -w)
  endif()
  target_link_libraries(neon_gfx PRIVATE neon_volk)
  target_include_directories(neon_gfx PUBLIC
    third_party/volk
    third_party/vulkan_headers/include
  )
  target_compile_definitions(neon_gfx PUBLIC NEON_ENABLE_VULKAN=1)
  target_sources(neon_gfx PRIVATE engine/src/gfx/vulkan/vk_backend.cpp)
  target_include_directories(neon_gfx PRIVATE engine/src/gfx/vulkan)

  # Build-time SPIR-V generation (glslang vendored in third_party/glslang_tool).
  # Only re-runs when a shader source is newer than the committed header; the
  # header itself is committed so builds without the tool keep working.
  set(VK_GLSLANG ${CMAKE_SOURCE_DIR}/third_party/glslang_tool/bin/glslang.exe)
  set(VK_SHADER_DIR ${CMAKE_SOURCE_DIR}/engine/src/gfx/vulkan/shaders)
  set(VK_SHADER_OUTPUT ${CMAKE_SOURCE_DIR}/engine/generated/vk_shaders.hpp)
  # Every shader source is a build dependency. CONFIGURE_DEPENDS re-globs when
  # a shader is added, so a new pass cannot silently keep using a stale header.
  file(GLOB VK_SHADER_SOURCES CONFIGURE_DEPENDS
    ${VK_SHADER_DIR}/*.vert ${VK_SHADER_DIR}/*.frag ${VK_SHADER_DIR}/*.glsl)

  add_custom_command(
    OUTPUT ${VK_SHADER_OUTPUT}
    COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File
      ${CMAKE_SOURCE_DIR}/tools/gen_vk_shaders.ps1
      -Glslang ${VK_GLSLANG}
      -ShaderDir ${VK_SHADER_DIR}
      -SpvDir ${CMAKE_CURRENT_BINARY_DIR}/vk_spv
      -OutputHeader ${VK_SHADER_OUTPUT}
    DEPENDS
      ${CMAKE_SOURCE_DIR}/tools/gen_vk_shaders.ps1
      ${VK_GLSLANG}
      ${VK_SHADER_SOURCES}
    COMMENT "Generating embedded Vulkan SPIR-V (vk_shaders.hpp)..."
    VERBATIM
  )
  add_custom_target(neon_vk_shaders ALL DEPENDS ${VK_SHADER_OUTPUT})
  add_dependencies(neon_gfx neon_vk_shaders)
endif()

# ---------------------------------------------------------------------------
# Build-time OpenGL shader generation. The engine authors each shader once in
# the Vulkan-flavoured GLSL files (tools/gen_gl_shaders.ps1 transforms them into
# loose-uniform GL sources), so GL and VK share a single source of truth. The
# generated header is committed, so builds without PowerShell still work.
# ---------------------------------------------------------------------------
set(GL_SHADER_DIR ${CMAKE_SOURCE_DIR}/engine/src/gfx/vulkan/shaders)
set(GL_SHADER_OUTPUT ${CMAKE_SOURCE_DIR}/engine/generated/gl_shaders.hpp)
file(GLOB GL_SHADER_SOURCES CONFIGURE_DEPENDS
  ${GL_SHADER_DIR}/*.vert ${GL_SHADER_DIR}/*.frag ${GL_SHADER_DIR}/*.glsl)
add_custom_command(
  OUTPUT ${GL_SHADER_OUTPUT}
  COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File
    ${CMAKE_SOURCE_DIR}/tools/gen_gl_shaders.ps1
    -ShaderDir ${GL_SHADER_DIR}
    -OutputHeader ${GL_SHADER_OUTPUT}
  DEPENDS
    ${CMAKE_SOURCE_DIR}/tools/gen_gl_shaders.ps1
    ${GL_SHADER_SOURCES}
  COMMENT "Generating embedded OpenGL shaders (gl_shaders.hpp)..."
  VERBATIM
)
add_custom_target(neon_gl_shaders ALL DEPENDS ${GL_SHADER_OUTPUT})
add_dependencies(neon_gfx neon_gl_shaders)

