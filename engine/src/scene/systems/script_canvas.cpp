#include "neon/scene/systems/script_canvas.hpp"

#include <algorithm>
#include <cmath>

namespace neon::scene {

namespace {

constexpr float kTau = 6.2831853072f;
constexpr float kPi = 3.14159265358979323846f;

// Thick line segment as two triangles (crisp at any angle, unlike rects).
void DrawThickLine(gfx::Renderer& renderer, const math::Vec2& a, const math::Vec2& b,
                   float thickness, const gfx::Color& col) {
    const math::Vec2 d = b - a;
    const float len = d.Length();
    if (len < 1e-4f || thickness <= 0.0f) return;
    const math::Vec2 n{-d.y / len, d.x / len};
    const math::Vec2 off = n * (thickness * 0.5f);
    const math::Vec2 p0 = a + off, p1 = a - off, p2 = b + off, p3 = b - off;
    renderer.DrawTriangle2D(p0, p1, p2, col);
    renderer.DrawTriangle2D(p1, p3, p2, col);
}

// Filled rounded rectangle: centre cross of four quads + four quarter-circle
// corner fans. Screen space is y-down, so angle 0 = right, pi/2 = down.
void FillRoundedRect(gfx::Renderer& renderer, float x, float y, float w, float h,
                     float radius, const gfx::Color& col) {
    if (w <= 0.0f || h <= 0.0f) return;
    const float r = std::fmin(radius, std::fmin(w * 0.5f, h * 0.5f));
    if (r <= 0.25f) {
        renderer.DrawQuad({x, y}, {w, h}, col);
        return;
    }
    renderer.DrawQuad({x + r, y}, {w - 2.0f * r, h}, col);
    renderer.DrawQuad({x, y + r}, {r, h - 2.0f * r}, col);
    renderer.DrawQuad({x + w - r, y + r}, {r, h - 2.0f * r}, col);
    const math::Vec2 centers[4] = {
        {x + r, y + r}, {x + w - r, y + r},
        {x + w - r, y + h - r}, {x + r, y + h - r}};
    const float starts[4] = {kPi, kPi * 1.5f, 0.0f, kPi * 0.5f};
    const int seg = 8;
    for (int c = 0; c < 4; ++c) {
        const math::Vec2 ctr = centers[c];
        float prevA = starts[c];
        math::Vec2 prev{ctr.x + std::cos(prevA) * r, ctr.y + std::sin(prevA) * r};
        for (int k = 1; k <= seg; ++k) {
            const float a =
                starts[c] + (kPi * 0.5f) * (static_cast<float>(k) / seg);
            const math::Vec2 cur{ctr.x + std::cos(a) * r,
                                 ctr.y + std::sin(a) * r};
            renderer.DrawTriangle2D(ctr, prev, cur, col);
            prev = cur;
        }
    }
}

// Rounded-rectangle stroke: four straight quads + quarter-circle arcs along
// the centre line of the stroke.
void StrokeRoundedRect(gfx::Renderer& renderer, float x, float y, float w, float h,
                       float radius, float thickness, const gfx::Color& col) {
    if (w <= 0.0f || h <= 0.0f || thickness <= 0.0f) return;
    const float t = std::fmin(thickness, std::fmin(w, h) * 0.5f);
    const float r = std::fmin(radius, std::fmin(w * 0.5f, h * 0.5f));
    if (r <= 0.25f) {
        renderer.DrawRectOutline({x, y, w, h}, t, col);
        return;
    }
    if (w - 2.0f * r > 0.0f) {
        renderer.DrawQuad({x + r, y}, {w - 2.0f * r, t}, col);
        renderer.DrawQuad({x + r, y + h - t}, {w - 2.0f * r, t}, col);
    }
    if (h - 2.0f * r > 0.0f) {
        renderer.DrawQuad({x, y + r}, {t, h - 2.0f * r}, col);
        renderer.DrawQuad({x + w - t, y + r}, {t, h - 2.0f * r}, col);
    }
    const float rc = std::fmax(0.0f, r - t * 0.5f);
    if (rc <= 0.01f) return;
    const math::Vec2 centers[4] = {
        {x + r, y + r}, {x + w - r, y + r},
        {x + w - r, y + h - r}, {x + r, y + h - r}};
    const float starts[4] = {kPi, kPi * 1.5f, 0.0f, kPi * 0.5f};
    const int seg = 6;
    for (int c = 0; c < 4; ++c) {
        const math::Vec2 ctr = centers[c];
        float prevA = starts[c];
        math::Vec2 prev{ctr.x + std::cos(prevA) * rc, ctr.y + std::sin(prevA) * rc};
        for (int k = 1; k <= seg; ++k) {
            const float a =
                starts[c] + (kPi * 0.5f) * (static_cast<float>(k) / seg);
            const math::Vec2 cur{ctr.x + std::cos(a) * rc, ctr.y + std::sin(a) * rc};
            DrawThickLine(renderer, prev, cur, t, col);
            prev = cur;
        }
    }
}

// Circular ring arc stroke (degrees, 0 = +X, clockwise in screen space).
void DrawRingArc(gfx::Renderer& renderer, float cx, float cy, float radius,
                 float thickness, float startDeg, float endDeg,
                 const gfx::Color& col) {
    if (radius <= 0.0f || thickness <= 0.0f) return;
    float span = endDeg - startDeg;
    if (std::fabs(span) < 0.01f) return;
    if (std::fabs(span) > 360.0f) span = span > 0.0f ? 360.0f : -360.0f;
    const int seg = std::max(2, std::min(96, static_cast<int>(std::ceil(std::fabs(span) / 5.0f))));
    const float deg2rad = kPi / 180.0f;
    float prevA = startDeg * deg2rad;
    math::Vec2 prev{cx + std::cos(prevA) * radius, cy + std::sin(prevA) * radius};
    for (int i = 1; i <= seg; ++i) {
        const float a = (startDeg + span * (static_cast<float>(i) / seg)) * deg2rad;
        const math::Vec2 cur{cx + std::cos(a) * radius, cy + std::sin(a) * radius};
        DrawThickLine(renderer, prev, cur, thickness, col);
        prev = cur;
    }
}

} // namespace

void ScriptCanvas::Begin() {
    draw2d_.clear();
}

void ScriptCanvas::Flush(gfx::Renderer& renderer, const gfx::Font& font2d) {
    for (const script::Draw2DCmd& c : draw2d_) {
        switch (c.kind) {
            case script::Draw2DCmd::Kind::Rect:
                // Textured quads use downward-v UVs (top row = v0): DrawQuad's
                // DEFAULT is the GL bottom-up convention, which drew every
                // script-canvas DrawSprite upside down.
                renderer.DrawQuad({c.x, c.y}, {c.w, c.h}, {c.r, c.g, c.b, c.a},
                                  c.texture, {0.0f, 0.0f}, {1.0f, 1.0f});
                break;
            case script::Draw2DCmd::Kind::RectOutline:
                renderer.DrawRectOutline({c.x, c.y, c.w, c.h}, c.thickness,
                                         {c.r, c.g, c.b, c.a});
                break;
            case script::Draw2DCmd::Kind::Text:
                if (font2d.Valid())
                    renderer.DrawText(font2d, c.text, {c.x, c.y}, c.size,
                                      {c.r, c.g, c.b, c.a}, c.centerX, c.centerY);
                break;
            case script::Draw2DCmd::Kind::Line:
                DrawThickLine(renderer, {c.x, c.y}, {c.x2, c.y2}, c.thickness,
                              {c.r, c.g, c.b, c.a});
                break;
            case script::Draw2DCmd::Kind::Circle: {
                const gfx::Color col{c.r, c.g, c.b, c.a};
                const math::Vec2 ctr{c.x, c.y};
                const float radius = c.w;
                const int seg = 48;
                if (radius <= 0.0f) break;
                if (c.filled) {
                    for (int k = 0; k < seg; ++k) {
                        const float a0 = static_cast<float>(k) / seg * kTau;
                        const float a1 = static_cast<float>(k + 1) / seg * kTau;
                        const math::Vec2 p0{ctr.x + std::cos(a0) * radius,
                                            ctr.y + std::sin(a0) * radius};
                        const math::Vec2 p1{ctr.x + std::cos(a1) * radius,
                                            ctr.y + std::sin(a1) * radius};
                        renderer.DrawTriangle2D(ctr, p0, p1, col);
                    }
                } else {
                    const float t = c.thickness > 0.0f ? c.thickness : 2.0f;
                    const float ri = std::fmax(0.0f, radius - t * 0.5f);
                    const float ro = radius + t * 0.5f;
                    for (int k = 0; k < seg; ++k) {
                        const float a0 = static_cast<float>(k) / seg * kTau;
                        const float a1 = static_cast<float>(k + 1) / seg * kTau;
                        const math::Vec2 in0{ctr.x + std::cos(a0) * ri,
                                             ctr.y + std::sin(a0) * ri};
                        const math::Vec2 in1{ctr.x + std::cos(a1) * ri,
                                             ctr.y + std::sin(a1) * ri};
                        const math::Vec2 ou0{ctr.x + std::cos(a0) * ro,
                                             ctr.y + std::sin(a0) * ro};
                        const math::Vec2 ou1{ctr.x + std::cos(a1) * ro,
                                             ctr.y + std::sin(a1) * ro};
                        renderer.DrawTriangle2D(in0, in1, ou0, col);
                        renderer.DrawTriangle2D(in1, ou1, ou0, col);
                    }
                }
                break;
            }
            case script::Draw2DCmd::Kind::Triangle:
                renderer.DrawTriangle2D({c.x, c.y}, {c.x2, c.y2}, {c.w, c.h},
                                        {c.r, c.g, c.b, c.a});
                break;
            case script::Draw2DCmd::Kind::TriangleGradient:
                renderer.DrawTriangle2DColored({c.x, c.y}, {c.x2, c.y2}, {c.w, c.h},
                                               {c.r, c.g, c.b, c.a}, {c.r2, c.g2, c.b2, c.a2},
                                               {c.r3, c.g3, c.b3, c.a3});
                break;
            case script::Draw2DCmd::Kind::RectGradient: {
                const gfx::Color c1{c.r, c.g, c.b, c.a};
                const gfx::Color c2{c.r2, c.g2, c.b2, c.a2};
                const math::Vec2 p0{c.x, c.y};
                const math::Vec2 p1{c.x + c.w, c.y};
                const math::Vec2 p2{c.x + c.w, c.y + c.h};
                const math::Vec2 p3{c.x, c.y + c.h};
                if (c.horizontal) {
                    renderer.DrawTriangle2DColored(p0, p1, p2, c1, c2, c2);
                    renderer.DrawTriangle2DColored(p0, p2, p3, c1, c2, c1);
                } else {
                    renderer.DrawTriangle2DColored(p0, p1, p2, c1, c1, c2);
                    renderer.DrawTriangle2DColored(p0, p2, p3, c1, c2, c2);
                }
                break;
            }
            case script::Draw2DCmd::Kind::RoundedRect:
                FillRoundedRect(renderer, c.x, c.y, c.w, c.h, c.radius,
                                {c.r, c.g, c.b, c.a});
                break;
            case script::Draw2DCmd::Kind::RoundedRectOutline:
                StrokeRoundedRect(renderer, c.x, c.y, c.w, c.h, c.radius,
                                  c.thickness, {c.r, c.g, c.b, c.a});
                break;
            case script::Draw2DCmd::Kind::SpriteUV:
                renderer.DrawQuad({c.x, c.y}, {c.w, c.h}, {c.r, c.g, c.b, c.a},
                                  c.texture, {c.u0, c.v0}, {c.u1, c.v1});
                break;
            case script::Draw2DCmd::Kind::SpriteRounded:
                renderer.DrawSpriteRounded({c.x, c.y}, {c.w, c.h}, c.texture,
                                           {c.r, c.g, c.b, c.a}, c.radius,
                                           {c.u0, c.v0}, {c.u1, c.v1});
                break;
            case script::Draw2DCmd::Kind::SpriteCircle:
                renderer.DrawSpriteCircle({c.x, c.y}, {c.w, c.h}, c.texture,
                                          {c.r, c.g, c.b, c.a},
                                          {c.u0, c.v0}, {c.u1, c.v1});
                break;
            case script::Draw2DCmd::Kind::RingArc:
                DrawRingArc(renderer, c.x, c.y, c.w, c.thickness, c.angle0,
                            c.angle1, {c.r, c.g, c.b, c.a});
                break;
        }
    }
}

} // namespace neon::scene
