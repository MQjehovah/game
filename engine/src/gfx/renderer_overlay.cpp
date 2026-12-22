#include "neon/gfx/renderer.hpp"

#include <algorithm>
#include <cmath>

#include "neon/gfx/font.hpp"

// Overlay / debug primitives split out of renderer.cpp: 2D immediate-mode
// forwarders, text/billboards, viewport mapping, and debug lines/trails.
// They remain Renderer members (same private state), just compiled in their
// own translation unit so the 3D pipeline file stays focused.
namespace neon::gfx {

void Renderer::DrawLines(const LineVertex* vertices, uint32_t count, const math::Mat4& model) {
    if (!vertices || count == 0) return;
    Flush2D();
    backend_->SetBlendMode(BlendMode::Alpha);
    backend_->SetDepthTest(sceneState_.DepthAvailable(), false);
    backend_->SetCullMode(CullMode::None);
    backend_->UseShader(Program("lines"));
    backend_->SetUniformMat4("uMVP", sceneState_.ViewProjection() * model);
    backend_->DrawPrimitives(vertices, count, 28, nullptr, 0, PrimitiveTopology::Lines);
}

namespace {
// Appends one camera-facing ribbon (points oldest-first) to the shared vertex /
// index streams. `tailWidthScale` tapers the width towards the oldest point so
// a trail dissolves into a point instead of ending in a blunt rectangle.
void AppendRibbon(std::vector<Renderer::LineVertex>& verts, std::vector<uint16_t>& idx,
                  const math::Vec3* points, uint32_t count, float width,
                  float tailWidthScale, const Color& head, const Color& tail,
                  const math::Vec3& eye) {
    const uint16_t base = static_cast<uint16_t>(verts.size());
    for (uint32_t i = 0; i < count; ++i) {
        const math::Vec3 p = points[i];
        math::Vec3 dir = (i + 1 < count) ? (points[i + 1] - p) : (p - points[i - 1]);
        if (dir.LengthSq() < 1e-8f) dir = {0.0f, 0.0f, 1.0f};
        dir = dir.Normalized();
        // Perpendicular in the view plane: cross(segment, toEye).
        math::Vec3 side = math::Cross(dir, eye - p);
        if (side.LengthSq() < 1e-8f) side = math::Cross(dir, {0.0f, 1.0f, 0.0f});
        // i = 0 is the oldest point (tail); fade + taper tail -> head.
        const float t = static_cast<float>(i) / static_cast<float>(count - 1);
        side = side.Normalized() * (width * 0.5f * math::Lerp(tailWidthScale, 1.0f, t));
        const Color c{tail.r + (head.r - tail.r) * t, tail.g + (head.g - tail.g) * t,
                      tail.b + (head.b - tail.b) * t, tail.a + (head.a - tail.a) * t};
        verts.push_back({p - side, c});
        verts.push_back({p + side, c});
    }
    for (uint32_t i = 0; i + 1 < count; ++i) {
        const uint16_t a = static_cast<uint16_t>(base + i * 2);
        const uint16_t b = static_cast<uint16_t>(base + i * 2 + 1);
        const uint16_t c = static_cast<uint16_t>(base + (i + 1) * 2);
        const uint16_t d = static_cast<uint16_t>(base + (i + 1) * 2 + 1);
        idx.push_back(a); idx.push_back(c); idx.push_back(b);
        idx.push_back(b); idx.push_back(c); idx.push_back(d);
    }
}
} // namespace

void Renderer::DrawTrail(const math::Vec3* points, uint32_t count, float width,
                         const Color& head, const Color& tail, float tailWidthScale) {
    TrailDraw d;
    d.points = points;
    d.count = count;
    d.width = width;
    d.tailWidthScale = tailWidthScale;
    d.head = head;
    d.tail = tail;
    DrawTrails(&d, 1);
}

void Renderer::DrawTrails(const TrailDraw* draws, uint32_t drawCount) {
    if (!backend_ || !draws || drawCount == 0) return;
    const math::Vec3 eye = sceneState_.ActiveCamera().position;
    trailVerts_.clear();
    trailIndices_.clear();
    bool any = false;
    auto flush = [&]() {
        if (trailIndices_.empty()) return;
        Flush2D();
        backend_->SetBlendMode(BlendMode::Additive);
        backend_->SetDepthTest(sceneState_.DepthAvailable(), false);
        backend_->SetCullMode(CullMode::None);
        backend_->UseShader(Program("lines"));
        backend_->SetUniformMat4("uMVP", sceneState_.ViewProjection());
        backend_->DrawPrimitives(trailVerts_.data(), static_cast<uint32_t>(trailVerts_.size()),
                                 28, trailIndices_.data(),
                                 static_cast<uint32_t>(trailIndices_.size()),
                                 PrimitiveTopology::Triangles);
        ++stats_.drawCalls;
        stats_.triangles += static_cast<uint32_t>(trailIndices_.size() / 3);
        trailVerts_.clear();
        trailIndices_.clear();
    };
    for (uint32_t i = 0; i < drawCount; ++i) {
        const TrailDraw& d = draws[i];
        if (d.points == nullptr || d.count < 2 || d.width <= 0.0f) continue;
        // 16-bit indices: flush before the next ribbon would overflow.
        if (trailVerts_.size() + static_cast<size_t>(d.count) * 2 > 65000) flush();
        AppendRibbon(trailVerts_, trailIndices_, d.points, d.count, d.width, d.tailWidthScale,
                     d.head, d.tail, eye);
        any = true;
    }
    if (any) flush();
}

void Renderer::DrawBox(const math::AABB& box, const Color& color) {    math::Vec3 c[8] = {
        {box.min.x, box.min.y, box.min.z}, {box.max.x, box.min.y, box.min.z},
        {box.max.x, box.max.y, box.min.z}, {box.min.x, box.max.y, box.min.z},
        {box.min.x, box.min.y, box.max.z}, {box.max.x, box.min.y, box.max.z},
        {box.max.x, box.max.y, box.max.z}, {box.min.x, box.max.y, box.max.z}};
    const uint8_t edges[12][2] = {
        {0, 1}, {1, 2}, {2, 3}, {3, 0},
        {4, 5}, {5, 6}, {6, 7}, {7, 4},
        {0, 4}, {1, 5}, {2, 6}, {3, 7}};
    LineVertex verts[24];
    for (int i = 0; i < 12; ++i) {
        verts[i * 2] = {c[edges[i][0]], color};
        verts[i * 2 + 1] = {c[edges[i][1]], color};
    }
    DrawLines(verts, 24, math::Mat4::Identity());
}

void Renderer::DrawSphere(const math::Vec3& center, float radius, const Color& color, int segments) {
    std::vector<LineVertex> verts;
    auto ring = [&](const math::Vec3& axisA, const math::Vec3& axisB) {
        for (int i = 0; i < segments; ++i) {
            float a0 = static_cast<float>(i) / segments * math::kTwoPi;
            float a1 = static_cast<float>(i + 1) / segments * math::kTwoPi;
            math::Vec3 p0 = center + (axisA * std::cos(a0) + axisB * std::sin(a0)) * radius;
            math::Vec3 p1 = center + (axisA * std::cos(a1) + axisB * std::sin(a1)) * radius;
            verts.push_back({p0, color});
            verts.push_back({p1, color});
        }
    };
    ring({1, 0, 0}, {0, 1, 0});
    ring({1, 0, 0}, {0, 0, 1});
    ring({0, 1, 0}, {0, 0, 1});
    DrawLines(verts.data(), static_cast<uint32_t>(verts.size()), math::Mat4::Identity());
}

void Renderer::DrawQuad(const math::Vec2& pos, const math::Vec2& size, const Color& color,
                        TextureHandle texture, const math::Vec2& uv0, const math::Vec2& uv1,
                        BlendMode blend) {
    draw2d_.DrawQuad(pos, size, color, texture, uv0, uv1, blend);
}

void Renderer::DrawRect(const math::Vec2& pos, const math::Vec2& size, const Color& color) {
    draw2d_.DrawRect(pos, size, color);
}

void Renderer::DrawRectOutline(const math::Rect2& rect, float thickness, const Color& color) {
    draw2d_.DrawRectOutline(rect, thickness, color);
}

void Renderer::DrawSpriteRounded(const math::Vec2& pos, const math::Vec2& size,
                                 TextureHandle texture, const Color& color, float radius,
                                 const math::Vec2& uv0, const math::Vec2& uv1) {
    draw2d_.DrawSpriteRounded(pos, size, texture, color, radius, uv0, uv1);
}

void Renderer::DrawSpriteCircle(const math::Vec2& pos, const math::Vec2& size,
                                TextureHandle texture, const Color& color,
                                const math::Vec2& uv0, const math::Vec2& uv1) {
    draw2d_.DrawSpriteCircle(pos, size, texture, color, uv0, uv1);
}

void Renderer::DrawTriangle2D(const math::Vec2& a, const math::Vec2& b, const math::Vec2& c,
                              const Color& color) {
    draw2d_.DrawTriangle2D(a, b, c, color);
}

void Renderer::DrawTriangle2DColored(const math::Vec2& a, const math::Vec2& b,
                                     const math::Vec2& c, const Color& ca, const Color& cb,
                                     const Color& cc) {
    draw2d_.DrawTriangle2DColored(a, b, c, ca, cb, cc);
}

void Renderer::DrawText(const Font& font, const std::string& text, const math::Vec2& pos,
                        float size, const Color& color, bool centerX, bool centerY) {
    draw2d_.DrawText(font, text, pos, size, color, centerX, centerY);
}

void Renderer::DrawBillboard(const math::Vec3& worldPos, float size, const Color& color,
                             TextureHandle texture, BlendMode blend) {
    draw2d_.DrawBillboard(worldPos, size, color, texture, blend, sceneState_.ActiveCamera(),
                          sceneState_.ViewProjection());
}

math::Vec2 Renderer::ScreenToUI(const math::Vec2& screenPixels) const {
    return draw2d_.ScreenToUI(screenPixels);
}

math::Vec2 Renderer::ToScreen(const math::Vec2& design) const {
    return draw2d_.ToScreen(design);
}

void Renderer::Set2DViewport(float x, float y, float w, float h, float zoom,
                             const math::Vec2& pan, float aspect) {
    draw2d_.Set2DViewport(x, y, w, h, zoom, pan, aspect);
}

void Renderer::Reset2DViewport() {
    draw2d_.Reset2DViewport();
}

void Renderer::Set2DViewportPixels(float x, float y) {
    draw2d_.Set2DViewportPixels(x, y);
}


} // namespace neon::gfx
