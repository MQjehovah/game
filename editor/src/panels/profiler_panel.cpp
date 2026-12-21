#include "panels/profiler_panel.hpp"

// 性能面板实现 = 原 EditorApp::BuildProfilerPanel（panels_debug.inc:7-62）方法体
// 逐行迁移：EditorApp 成员（showProfiler_/renderer_/profiler_/profilerDrawn_/
// playActive_/play_/entities_/assetMgr_）改本类 visible_ / ctx 指针 / ctx 回调。
// 行为零变化。kProfilerSamples 随 ProfilerState 提升为 ProfilerState::kSamples。

#include "editor.hpp"
#include "imgui.h"
#include "neon/core/mem_stats.hpp"
#include "neon/core/profiler.hpp"

#include <algorithm>
#include <vector>

namespace neon::editor {

void ProfilerPanel::Draw(EditorContext& ctx) {
    if (!visible_ || !*visible_) return;
    if (ImGui::Begin("性能", visible_)) {
        const float ms = ctx.time->delta * 1000.0f;
        const gfx::Renderer::RenderStats& st = ctx.renderer->Stats();
        ctx.profiler->ms[ctx.profiler->msHead] = ms;
        ctx.profiler->msHead = (ctx.profiler->msHead + 1) % ProfilerState::kSamples;

        ImGui::Text("帧时间 %.2f ms | %.1f FPS", ms, ctx.time->Fps());
        ImGui::Text("Draw 调用 %u | 三角形 %u | 实例 %u", st.drawCalls, st.triangles,
                    st.instances);

        const bool playing = ctx.playActive && *ctx.playActive;
        const size_t sceneEnts = ctx.entities->size();
        const size_t playEnts = playing ? ctx.playEntityCount() : 0;
        const size_t bodies = playing ? ctx.playBodyCount() : 0;
        const size_t trees = playing ? ctx.playBtCount() : 0;
        const size_t scripts = playing ? ctx.playScriptCount() : 0;
        ImGui::Text("实体 %zu (播放 %zu) | 物理刚体 %zu", sceneEnts, playEnts, bodies);
        ImGui::Text("行为树 %zu | 脚本 %zu", trees, scripts);

        const assets::AssetStats a = ctx.assetMgr->Stats();
        ImGui::Text("资产 %zu | 网格 %zu | 三角形 %zu", a.textures, a.meshes, a.meshTriangles);
        ImGui::Text("纹理内存 %.2f MB",
                    static_cast<double>(a.textureBytes) / (1024.0 * 1024.0));

        // G6-3: global heap tracking (operator new/delete overrides).
        const core::MemStats::Snapshot heap = core::MemStats::SnapshotNow();
        ImGui::Text("堆: 存活 %.2f MB | 峰值 %.2f MB | 分配 %llu 次",
                    static_cast<double>(heap.liveBytes) / (1024.0 * 1024.0),
                    static_cast<double>(heap.peakLiveBytes) / (1024.0 * 1024.0),
                    static_cast<unsigned long long>(heap.allocCount));

        // G6-1: driver-reported GPU memory budget/usage (0 = not reported).
        const gfx::IRenderBackend::GpuMemStats gpu = ctx.renderer->GpuMemory();
        if (gpu.totalBytes > 0) {
            ImGui::Text("GPU 显存: 总 %.2f GB | 已用 %.2f MB",
                        static_cast<double>(gpu.totalBytes) / (1024.0 * 1024.0 * 1024.0),
                        static_cast<double>(gpu.usedBytes) / (1024.0 * 1024.0));
        } else {
            ImGui::Text("GPU 显存: 驱动未报告 (GL_NVX_gpu_memory_info / GL_ATI_meminfo 不可用)");
        }

        // GPU-side pass timing from backend timer queries (async; -1 until a
        // result is available or when the backend has no timer support).
        gfx::IRenderBackend* backend = ctx.renderer->Backend();
        const float gpuScene = backend ? backend->GpuTimerLastMs("gpu.scene") : -1.0f;
        const float gpuPost = backend ? backend->GpuTimerLastMs("gpu.post") : -1.0f;
        if (gpuScene >= 0.0f || gpuPost >= 0.0f) {
            ImGui::Text("GPU 场景 %.2f ms | GPU 后处理 %.2f ms", gpuScene, gpuPost);
        } else {
            ImGui::TextDisabled("GPU 计时: 等待回读或后端不支持");
        }

        ImGui::Separator();
        // Plot the ring buffer in chronological order (oldest = profiler.msHead)
        // so the graph reads left-to-right instead of jumping when the head
        // wraps around the fixed array.
        float wrapped[ProfilerState::kSamples];
        for (int i = 0; i < ProfilerState::kSamples; ++i)
            wrapped[i] = ctx.profiler->ms[(ctx.profiler->msHead + i) % ProfilerState::kSamples];
        ImGui::PlotLines("##frame_ms", wrapped, ProfilerState::kSamples, 0, "帧时间 (ms)",
                         0.0f, 40.0f, ImVec2(-1.0f, 88.0f));

        // Per-scope breakdown over the most recent Profiler frames: shows which
        // engine stage (runtime scripts/tick, draw setup/main/terrain, post)
        // dominates without switching to an external sampling profiler.
        ImGui::Separator();
        const std::vector<core::Profiler::Sample> ring = core::Profiler::Get().Recent(120);
        const size_t window = ring.size();
        ImGui::Text("阶段耗时（最近 %zu 帧）", window);
        struct StageRow {
            const char* name = nullptr;
            double avg = 0.0;
            double max = 0.0;
            double last = 0.0;
        };
        std::vector<StageRow> rows;
        if (window > 0) {
            for (size_t fi = 0; fi < window; ++fi) {
                const core::Profiler::Sample& sample = ring[fi];
                for (int k = 0; k < sample.slotCount; ++k) {
                    const char* name = sample.slots[k].name;
                    if (!name) continue;
                    StageRow* row = nullptr;
                    for (StageRow& r : rows)
                        if (r.name == name) { row = &r; break; }
                    if (!row) {
                        rows.push_back({name, 0.0, 0.0, 0.0});
                        row = &rows.back();
                    }
                    row->avg += sample.slots[k].ms;
                    row->max = std::max(row->max, sample.slots[k].ms);
                    row->last = sample.slots[k].ms;
                }
            }
            for (StageRow& r : rows) r.avg /= static_cast<double>(window);
            std::sort(rows.begin(), rows.end(),
                      [](const StageRow& a, const StageRow& b) { return a.avg > b.avg; });
        }
        if (rows.empty()) {
            ImGui::TextDisabled("暂无采样（播放或操作视图后出现）");
        } else if (ImGui::BeginTable("##stage_breakdown", 4,
                                     ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg |
                                         ImGuiTableFlags_SizingStretchProp)) {
            ImGui::TableSetupColumn("阶段", ImGuiTableColumnFlags_WidthStretch);
            ImGui::TableSetupColumn("平均 ms", ImGuiTableColumnFlags_WidthFixed, 64.0f);
            ImGui::TableSetupColumn("峰值 ms", ImGuiTableColumnFlags_WidthFixed, 64.0f);
            ImGui::TableSetupColumn("最近 ms", ImGuiTableColumnFlags_WidthFixed, 64.0f);
            ImGui::TableHeadersRow();
            for (const StageRow& r : rows) {
                ImGui::TableNextRow();
                ImGui::TableSetColumnIndex(0);
                ImGui::TextUnformatted(r.name);
                ImGui::TableSetColumnIndex(1);
                ImGui::Text("%.3f", r.avg);
                ImGui::TableSetColumnIndex(2);
                ImGui::Text("%.3f", r.max);
                ImGui::TableSetColumnIndex(3);
                ImGui::Text("%.3f", r.last);
            }
            ImGui::EndTable();
        }
        if (ImGui::SmallButton("复制报告")) {
            const std::string report = core::Profiler::Get().Report(120);
            ImGui::SetClipboardText(report.c_str());
        }
        ImGui::SameLine();
        if (ImGui::SmallButton("重置采样")) core::Profiler::Get().Reset();

        // Per-scope timeline over the same 120-frame window: pick a stage from
        // the breakdown table and see its frame-by-frame curve.
        if (!rows.empty() && window > 0) {
            static int timelineScope = 0;
            if (timelineScope >= static_cast<int>(rows.size())) timelineScope = 0;
            ImGui::SetNextItemWidth(220.0f);
            if (ImGui::BeginCombo("##scope_timeline", rows[static_cast<size_t>(timelineScope)].name)) {
                for (int i = 0; i < static_cast<int>(rows.size()); ++i) {
                    const bool selected = i == timelineScope;
                    if (ImGui::Selectable(rows[static_cast<size_t>(i)].name, selected))
                        timelineScope = i;
                }
                ImGui::EndCombo();
            }
            const char* wanted = rows[static_cast<size_t>(timelineScope)].name;
            std::vector<float> values(window, 0.0f);
            float peak = 0.0f;
            for (size_t fi = 0; fi < window; ++fi) {
                const core::Profiler::Sample& sample = ring[fi];
                for (int k = 0; k < sample.slotCount; ++k) {
                    if (sample.slots[k].name == wanted) {
                        values[fi] = static_cast<float>(sample.slots[k].ms);
                        if (values[fi] > peak) peak = values[fi];
                        break;
                    }
                }
            }
            ImGui::PlotLines("##scope_ms", values.data(), static_cast<int>(values.size()), 0,
                             wanted, 0.0f, peak > 0.0f ? peak * 1.1f : 1.0f,
                             ImVec2(-1.0f, 72.0f));
        }

        // Per-script update timing (EMA, aggregated by script path) so a slow
        // Lua gameplay script is immediately distinguishable from engine cost.
        if (ctx.playScriptTimings) {
            std::vector<std::pair<std::string, float>> timings = ctx.playScriptTimings();
            if (!timings.empty()) {
                std::sort(timings.begin(), timings.end(),
                          [](const auto& a, const auto& b) { return a.second > b.second; });
                ImGui::Separator();
                ImGui::Text("脚本耗时（EMA，前 8）");
                if (ImGui::BeginTable("##script_timings", 2,
                                      ImGuiTableFlags_Borders | ImGuiTableFlags_RowBg |
                                          ImGuiTableFlags_SizingStretchProp)) {
                    ImGui::TableSetupColumn("脚本", ImGuiTableColumnFlags_WidthStretch);
                    ImGui::TableSetupColumn("ms", ImGuiTableColumnFlags_WidthFixed, 64.0f);
                    ImGui::TableHeadersRow();
                    const size_t count = std::min<size_t>(timings.size(), 8);
                    for (size_t i = 0; i < count; ++i) {
                        ImGui::TableNextRow();
                        ImGui::TableSetColumnIndex(0);
                        ImGui::TextUnformatted(timings[i].first.c_str());
                        ImGui::TableSetColumnIndex(1);
                        ImGui::Text("%.3f", timings[i].second);
                    }
                    ImGui::EndTable();
                }
            }
        }
        *ctx.profilerDrawn = true;
    }
    ImGui::End();
}

} // namespace neon::editor
