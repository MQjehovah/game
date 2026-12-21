#include <string>
#include <vector>

#include "neon/gfx/frame_graph.hpp"
#include "neon/gfx/post_graph.hpp"
#include "neon/gfx/render_target_cache.hpp"
#include "helpers.hpp"
#include "test_backend.hpp"

using namespace neon;

namespace {

// NullBackend's CreateRenderTarget always returns the same handle, so it cannot
// tell pooled reuse from fresh allocation. This subclass hands out distinct ids
// and counts the create/destroy calls so the pool tests can assert reuse.
class CountingNullBackend : public test::NullBackend {
public:
    int createCount = 0;
    int destroyCount = 0;

    gfx::RenderTargetHandle CreateRenderTarget(int, int, bool, int) override {
        ++createCount;
        return {static_cast<uint32_t>(createCount)};
    }
    void DestroyRenderTarget(gfx::RenderTargetHandle) override { ++destroyCount; }
};

// Records the samples argument passed to CreateRenderTarget so the descriptor
// -> backend samples translation can be asserted.
class SamplesRecordingBackend : public test::NullBackend {
public:
    std::vector<int> sampleArgs;
    int createCount = 0;

    gfx::RenderTargetHandle CreateRenderTarget(int, int, bool, int samples) override {
        sampleArgs.push_back(samples);
        ++createCount;
        return {static_cast<uint32_t>(createCount)};
    }
};

// Records render-target cache allocations (descriptor fields + destroy/depth
// counts) so lifecycle tests can distinguish reuse from re-creation.
class CacheRecordingBackend : public test::NullBackend {
public:
    struct CreateCall {
        int w, h;
        bool floatColor;
        int samples; // -1 = CreateDepthTarget
    };
    std::vector<CreateCall> creates;
    int depthCreates = 0;
    int destroys = 0;
    uint32_t nextId = 1000;

    gfx::RenderTargetHandle CreateRenderTarget(int w, int h, bool floatColor,
                                               int samples) override {
        creates.push_back({w, h, floatColor, samples});
        return {++nextId};
    }
    gfx::RenderTargetHandle CreateDepthTarget(int w, int h) override {
        ++depthCreates;
        creates.push_back({w, h, false, -1});
        return {++nextId};
    }
    void DestroyRenderTarget(gfx::RenderTargetHandle) override { ++destroys; }
    gfx::TextureHandle RenderTargetColorTexture(gfx::RenderTargetHandle rt) const override {
        return {rt.id + 100000u};
    }
};

} // namespace

// A writes r1 -> B reads r1 writes r2 -> C reads r2. Execute() must run them in
// dependency order and chain the transient targets: B's input is A's output.
TEST(FrameGraphTopologicalOrder) {
    CountingNullBackend backend;
    gfx::FrameGraph graph;

    const gfx::ResourceId r1 = graph.AddResource({320, 240, 0, 1});
    const gfx::ResourceId r2 = graph.AddResource({320, 240, 0, 1});

    std::vector<std::string> order;
    gfx::RenderTargetHandle aOut, bIn, bOut, cIn;

    gfx::FramePass a;
    a.name = "A";
    a.writes = {r1};
    a.execute = [&](gfx::FrameGraphContext& ctx) {
        order.push_back("A");
        aOut = ctx.GetOutput(r1);
    };
    CHECK(graph.AddPass(std::move(a)));

    gfx::FramePass b;
    b.name = "B";
    b.reads = {r1};
    b.writes = {r2};
    b.execute = [&](gfx::FrameGraphContext& ctx) {
        order.push_back("B");
        bIn = ctx.GetInput(r1);
        bOut = ctx.GetOutput(r2);
    };
    CHECK(graph.AddPass(std::move(b)));

    gfx::FramePass c;
    c.name = "C";
    c.reads = {r2};
    c.execute = [&](gfx::FrameGraphContext& ctx) {
        order.push_back("C");
        cIn = ctx.GetInput(r2);
    };
    CHECK(graph.AddPass(std::move(c)));

    CHECK_EQ(graph.PassCount(), 3u);
    CHECK_EQ(graph.ResourceCount(), 2u);

    CHECK(graph.Execute(backend));
    graph.ResetFrame();

    CHECK_EQ(order.size(), 3u);
    CHECK_EQ(order[0], std::string("A"));
    CHECK_EQ(order[1], std::string("B"));
    CHECK_EQ(order[2], std::string("C"));

    // The resource chain flows through the context: B sees A's r1 target and C
    // sees B's r2 target. Each target is a distinct allocation.
    CHECK(aOut.Valid());
    CHECK_EQ(aOut.id, bIn.id);
    CHECK_EQ(bOut.id, cIn.id);
    CHECK_EQ(backend.createCount, 2);
}

// Ping-pong: A writes r1 -> B reads r1 writes r2 -> C reads r2 writes r1 -> D
// reads r1. Each read binds to the version produced by the most recent PRIOR
// writer, so a later overwrite (C writing r1, which A also wrote) creates no
// edge: the chain must sort to A,B,C,D instead of deadlocking on a "cycle"
// between B (reads r1) and C (writes r1).
TEST(FrameGraphPingPongVersionedReads) {
    CountingNullBackend backend;
    gfx::FrameGraph graph;

    const gfx::ResourceId r1 = graph.AddResource({16, 16, 0, 1});
    const gfx::ResourceId r2 = graph.AddResource({16, 16, 0, 1});

    std::vector<std::string> order;
    gfx::RenderTargetHandle aOut, bIn, bOut, cIn, cOut, dIn;

    gfx::FramePass a;
    a.name = "A";
    a.writes = {r1};
    a.execute = [&](gfx::FrameGraphContext& ctx) { order.push_back("A"); aOut = ctx.GetOutput(r1); };
    CHECK(graph.AddPass(std::move(a)));

    gfx::FramePass b;
    b.name = "B";
    b.reads = {r1};
    b.writes = {r2};
    b.execute = [&](gfx::FrameGraphContext& ctx) {
        order.push_back("B");
        bIn = ctx.GetInput(r1);
        bOut = ctx.GetOutput(r2);
    };
    CHECK(graph.AddPass(std::move(b)));

    gfx::FramePass c;
    c.name = "C";
    c.reads = {r2};
    c.writes = {r1}; // overwrites r1 (the ping-pong write-back)
    c.execute = [&](gfx::FrameGraphContext& ctx) {
        order.push_back("C");
        cIn = ctx.GetInput(r2);
        cOut = ctx.GetOutput(r1);
    };
    CHECK(graph.AddPass(std::move(c)));

    gfx::FramePass d;
    d.name = "D";
    d.reads = {r1};
    d.execute = [&](gfx::FrameGraphContext& ctx) {
        order.push_back("D");
        dIn = ctx.GetInput(r1);
    };
    CHECK(graph.AddPass(std::move(d)));

    // The ping-pong chain must sort instead of reporting a cycle.
    CHECK(graph.Execute(backend));
    graph.ResetFrame();

    CHECK_EQ(order.size(), 4u);
    CHECK_EQ(order[0], std::string("A"));
    CHECK_EQ(order[1], std::string("B"));
    CHECK_EQ(order[2], std::string("C"));
    CHECK_EQ(order[3], std::string("D"));

    // Each reader binds to its immediate producer's target: B sees A's r1, C
    // sees B's r2, and D sees C's r1 (the second write, not A's).
    CHECK(aOut.Valid());
    CHECK_EQ(bIn.id, aOut.id);
    CHECK_EQ(cIn.id, bOut.id);
    CHECK_EQ(dIn.id, cOut.id);
    // Only two distinct allocations exist: the transient pool recycles r1's
    // target for C's overwrite (same descriptor).
    CHECK_EQ(backend.createCount, 2);
    CHECK_EQ(backend.destroyCount, 0);
}

// Two passes with same-sized targets across two frames: the transient pool must
// reuse the single allocation, never creating a second GPU target.
TEST(FrameGraphTransientPoolReuse) {
    CountingNullBackend backend;
    gfx::FrameGraph graph;

    const gfx::ResourceId r1 = graph.AddResource({640, 480, 0, 1});
    const gfx::ResourceId r2 = graph.AddResource({640, 480, 0, 1});

    std::vector<gfx::RenderTargetHandle> aHandles, bHandles;

    gfx::FramePass a;
    a.name = "A";
    a.writes = {r1};
    a.execute = [&](gfx::FrameGraphContext& ctx) { aHandles.push_back(ctx.GetOutput(r1)); };
    CHECK(graph.AddPass(std::move(a)));

    gfx::FramePass b;
    b.name = "B";
    b.writes = {r2};
    b.execute = [&](gfx::FrameGraphContext& ctx) { bHandles.push_back(ctx.GetOutput(r2)); };
    CHECK(graph.AddPass(std::move(b)));

    for (int frame = 0; frame < 2; ++frame) {
        CHECK(graph.Execute(backend));
        graph.ResetFrame();
    }

    CHECK_EQ(aHandles.size(), 2u);
    CHECK_EQ(bHandles.size(), 2u);
    // Exactly one target was ever created; every pass in every frame received
    // that same recycled allocation.
    CHECK_EQ(backend.createCount, 1);
    CHECK_EQ(backend.destroyCount, 0);
    CHECK(aHandles[0].Valid());
    CHECK_EQ(aHandles[0].id, aHandles[1].id);
    CHECK_EQ(aHandles[0].id, bHandles[0].id);
    CHECK_EQ(bHandles[0].id, bHandles[1].id);
}

// A pass referencing an undeclared resource id must be rejected without
// corrupting the graph (later passes still build and execute).
TEST(FrameGraphUnknownResourceRejected) {
    test::NullBackend backend;
    gfx::FrameGraph graph;

    const gfx::ResourceId ok = graph.AddResource({4, 4, 0, 1});

    gfx::FramePass badRead;
    badRead.name = "bad-read";
    badRead.reads = {ok + 1};
    CHECK(!graph.AddPass(std::move(badRead)));

    gfx::FramePass badWrite;
    badWrite.name = "bad-write";
    badWrite.writes = {999};
    CHECK(!graph.AddPass(std::move(badWrite)));

    gfx::FramePass good;
    good.name = "good";
    good.writes = {ok};
    good.execute = [&](gfx::FrameGraphContext& ctx) { CHECK(ctx.GetOutput(ok).Valid()); };
    CHECK(graph.AddPass(std::move(good)));

    CHECK_EQ(graph.PassCount(), 1u); // the two rejected passes left no trace
    CHECK(graph.Execute(backend));
    graph.ResetFrame();
}

// FrameGraphResourceDesc uses the convention "samples > 1 = multisampled,
// 1 = single-sample", while IRenderBackend::CreateRenderTarget uses "samples >
// 0 = multisampled, 0 = single-sample". AcquireTarget must translate: a
// single-sample (1) target must NOT reach the backend as a 1x MSAA target
// (which has no sampleable colour texture and would break every post pass).
TEST(FrameGraphSamplesConventionTranslation) {
    SamplesRecordingBackend backend;
    gfx::FrameGraph graph;

    const gfx::ResourceId single = graph.AddResource({64, 64, 1, 1}); // single-sample
    const gfx::ResourceId msaa = graph.AddResource({64, 64, 1, 4});   // 4x MSAA

    gfx::FramePass a;
    a.name = "single";
    a.writes = {single};
    a.execute = [](gfx::FrameGraphContext&) {};
    CHECK(graph.AddPass(std::move(a)));

    gfx::FramePass b;
    b.name = "msaa";
    b.writes = {msaa};
    b.execute = [](gfx::FrameGraphContext&) {};
    CHECK(graph.AddPass(std::move(b)));

    CHECK(graph.Execute(backend));
    graph.ResetFrame();

    // single (desc 1) -> backend 0 (sampleable colour); msaa (desc 4) -> 4.
    CHECK_EQ(backend.sampleArgs.size(), 2u);
    CHECK_EQ(backend.sampleArgs[0], 0);
    CHECK_EQ(backend.sampleArgs[1], 4);
}

namespace {

// All 10 post shaders + composite + the white fallback texture, distinct
// handles so the Build() wiring can be sanity-checked via LastTrace.
gfx::PostGraph::Shaders MakeTestShaders() {
    gfx::PostGraph::Shaders s;
    s.ssaoShader = {1};
    s.ssaoBlur = {2};
    s.volumetricShader = {3};
    s.ssrShader = {4};
    s.brightPass = {5};
    s.blur = {6};
    s.downsample = {7};
    s.upsampleAdd = {8};
    s.compositeShader = {9};
    s.white = {1}; // TextureHandle
    return s;
}

// Builds a fully-enabled PostGraph (depth + ssao + vol + ssr + bloom +
// composite) at 640x360 and a depth-caster callback that counts invocations.
gfx::PostGraph BuildFullPostGraph(int& depthCasterCalls, int& gbufferCasterCalls) {
    gfx::PostGraph post;
    post.Build(MakeTestShaders(), gfx::MeshHandle{1, 1, 1, 6}, 640, 360,
               [&] { ++depthCasterCalls; }, [&] { ++gbufferCasterCalls; });
    // 19 post/bloom passes + 3 auto-exposure passes ... plus the G-buffer pass
    // (indirect radiance + roughness for SSAO/SSR) = 22 declared passes.
    CHECK_EQ(post.PassCount(), 22u);
    return post;
}

gfx::PostGraph::FrameParams PostFrameParams(int w, int h, bool depth, bool ssao, bool vol,
                                            bool ssr, bool bloom = false) {
    gfx::PostGraph::FrameParams p;
    p.hdrScene = {100};
    p.hdrW = w;
    p.hdrH = h;
    p.depthPass = depth;
    p.ssaoPass = ssao;
    p.volumetricPass = vol;
    p.ssrPass = ssr;
    p.gbufferPass = ssao || ssr;
    p.bloomPass = bloom;
    p.camPos = {0.0f, 3.0f, 10.0f};
    p.sunDir = {-0.4f, -1.0f, -0.3f};
    p.viewProj = neon::math::Mat4::Identity();
    p.camera = {};
    p.composite.white = {1};
    return p;
}

} // namespace

// The full post chain (depth -> ssao -> blur -> volumetric -> blur -> ssr ->
// blur -> bloom pyramid -> composite) as ONE FrameGraph: 18 passes must execute
// in EXACTLY the order of the hand-written chain, with each reader wired to its
// immediate producer's target (the ping-pong versions), the scene HDR injected
// as the external input, and the terminal composite pass consuming every chain
// final in-graph (scene depth, raw AO, blurred vol/SSR, accumulated bloom).
TEST(PostGraphPassOrderAndWiring) {
    CountingNullBackend backend;
    int depthCasterCalls = 0;
    int gbufferCasterCalls = 0;
    gfx::PostGraph post = BuildFullPostGraph(depthCasterCalls, gbufferCasterCalls);

    CHECK(post.Execute(backend, PostFrameParams(640, 360, true, true, true, true, true)));
    CHECK(post.Ran());
    CHECK(post.DepthRan());
    CHECK(post.SsaoRan());
    CHECK(post.VolumetricRan());
    CHECK(post.SsrRan());
    CHECK(post.BloomRan());
    CHECK(post.CompositeRan());
    CHECK_EQ(depthCasterCalls, 1); // the depth pass drew the casters exactly once

    const auto& trace = post.LastTrace();
    CHECK_EQ(trace.size(), 19u);
    const char* expected[] = {
        "post.depth",          "post.gbuffer",    "post.ssao",        "post.ssaoBlurH",
        "post.ssaoBlurV",      "post.volumetric", "post.volBlurH",    "post.volBlurV",
        "post.ssr",            "post.ssrBlurH",   "post.ssrBlurV",    "bloom.bright",
        "bloom.blurHalfH",     "bloom.blurHalfV", "bloom.downsample", "bloom.blurQuarterH",
        "bloom.blurQuarterV",  "bloom.upsampleAdd", "post.composite"};
    for (size_t i = 0; i < 19; ++i) CHECK_EQ(trace[i].name, std::string(expected[i]));

    // The depth pass has NO inputs (casters are drawn directly) and writes the
    // scene depth; the gbuffer pass likewise draws casters and writes the
    // indirect+roughness target. ssao/ssr bind those as inputs.
    CHECK_EQ(trace[0].inputs.size(), 0u);
    CHECK_EQ(trace[0].outputs.size(), 1u);
    CHECK_EQ(trace[1].inputs.size(), 0u);                 // gbuffer: no graph inputs
    CHECK_EQ(trace[1].outputs.size(), 1u);                // gbuffer: writes gbuffer_
    CHECK_EQ(trace[2].inputs[0].target.id, trace[0].outputs[0].target.id); // ssao <- depth

    // AO ping-pong: ao -> aoBlurA -> aoBlurB.
    CHECK_EQ(trace[2].outputs[0].target.id, trace[3].inputs[0].target.id); // blurH <- ao
    CHECK_EQ(trace[3].outputs[0].target.id, trace[4].inputs[0].target.id); // blurV <- aoBlurA

    // Volumetric reads the external HDR, blurs vol -> volBlurA -> volBlurB.
    CHECK_EQ(trace[5].inputs[0].target.id, 100u); // external hdrScene
    CHECK_EQ(trace[5].outputs[0].target.id, trace[6].inputs[0].target.id);
    CHECK_EQ(trace[6].outputs[0].target.id, trace[7].inputs[0].target.id);

    // SSR reads the external HDR, scene depth AND the gbuffer, blurs ssr ->
    // ssrBlurA -> ssrBlurB.
    CHECK_EQ(trace[8].inputs.size(), 3u);
    CHECK_EQ(trace[8].inputs[0].target.id, 100u);                            // external hdrScene
    CHECK_EQ(trace[8].inputs[1].target.id, trace[0].outputs[0].target.id);   // scene depth
    CHECK_EQ(trace[8].inputs[2].target.id, trace[1].outputs[0].target.id);   // gbuffer
    CHECK_EQ(trace[8].outputs[0].target.id, trace[9].inputs[0].target.id);
    CHECK_EQ(trace[9].outputs[0].target.id, trace[10].inputs[0].target.id);

    // Bloom chain: bright <- hdr, blur ping-pong on the half res, downsample,
    // quarter blur ping-pong, upsample-add reading halfA + quarterA.
    CHECK_EQ(trace[11].inputs[0].target.id, 100u);                          // bright <- hdr
    CHECK_EQ(trace[12].inputs[0].target.id, trace[11].outputs[0].target.id); // blurH <- bright
    CHECK_EQ(trace[13].inputs[0].target.id, trace[12].outputs[0].target.id); // blurV <- blurH
    CHECK_EQ(trace[14].inputs[0].target.id, trace[13].outputs[0].target.id); // downsample <- blurV
    CHECK_EQ(trace[15].inputs[0].target.id, trace[14].outputs[0].target.id); // blurQH <- downsample
    CHECK_EQ(trace[16].inputs[0].target.id, trace[15].outputs[0].target.id); // blurQV <- blurQH
    CHECK_EQ(trace[17].inputs.size(), 2u);
    // upsample-add reads halfA (blurV's output) and quarterA (blurQV's output).
    CHECK_EQ(trace[17].inputs[0].target.id, trace[13].outputs[0].target.id);
    CHECK_EQ(trace[17].inputs[1].target.id, trace[16].outputs[0].target.id);

    // Composite is the last pass and consumes every chain final IN-GRAPH: the
    // external HDR, the scene depth (volumetric fog), the raw AO, the blurred
    // volumetric / SSR, the accumulated bloom and the indirect gbuffer.
    CHECK_EQ(trace[18].inputs.size(), 7u);
    CHECK_EQ(trace[18].inputs[0].target.id, 100u);                           // hdrScene
    CHECK_EQ(trace[18].inputs[1].target.id, trace[0].outputs[0].target.id);  // sceneDepth
    CHECK_EQ(trace[18].inputs[2].target.id, trace[4].outputs[0].target.id);  // raw ao (blurV)
    CHECK_EQ(trace[18].inputs[3].target.id, trace[7].outputs[0].target.id);  // volBlurB
    CHECK_EQ(trace[18].inputs[4].target.id, trace[10].outputs[0].target.id); // ssrBlurB
    CHECK_EQ(trace[18].inputs[5].target.id, trace[17].outputs[0].target.id); // bloomAcc
    CHECK_EQ(trace[18].inputs[6].target.id, trace[1].outputs[0].target.id);  // gbuffer

    // The whole chain allocates 10 pooled targets (full-res depth + full-res
    // gbuffer + full-res float SSR chain + half-res float pyramid reused
    // aggressively + quarter-res float); composite itself writes nothing (it
    // draws to the backbuffer), so all are pooled.
    CHECK_EQ(backend.createCount, 10);
    CHECK_EQ(backend.destroyCount, 0);

    post.ResetFrame();
    CHECK(!post.CompositeRan()); // latch cleared at the frame boundary
}

// Disabled chains must neither run nor produce: with only the ssao chain on,
// just depth + ao + blurH + blurV + composite execute, the depth-caster callback
// still runs once, and the composite receives only the live finals (hdr, depth,
// raw AO) - the vol/ssr/bloom inputs are absent. A second frame running ssr +
// bloom wires the composite to those finals instead.
TEST(PostGraphChainDisabling) {
    CountingNullBackend backend;
    int depthCasterCalls = 0;
    int gbufferCasterCalls = 0;
    gfx::PostGraph post = BuildFullPostGraph(depthCasterCalls, gbufferCasterCalls);

    // Only the SSAO chain requested (renderer: ssaoEnabled && casters present).
    CHECK(post.Execute(backend, PostFrameParams(640, 360, true, true, false, false)));
    CHECK(post.Ran());
    CHECK(post.DepthRan());
    CHECK(post.SsaoRan());
    CHECK(!post.VolumetricRan());
    CHECK(!post.SsrRan());
    CHECK(!post.BloomRan());
    CHECK(post.CompositeRan());
    CHECK_EQ(depthCasterCalls, 1);

    const auto& trace = post.LastTrace();
    CHECK_EQ(trace.size(), 6u);
    CHECK_EQ(trace[0].name, std::string("post.depth"));
    CHECK_EQ(trace[1].name, std::string("post.gbuffer"));
    CHECK_EQ(trace[2].name, std::string("post.ssao"));
    CHECK_EQ(trace[3].name, std::string("post.ssaoBlurH"));
    CHECK_EQ(trace[4].name, std::string("post.ssaoBlurV"));
    CHECK_EQ(trace[5].name, std::string("post.composite"));
    // Composite reads hdr + depth + raw ao + the indirect gbuffer.
    CHECK_EQ(trace[5].inputs.size(), 4u);
    CHECK_EQ(trace[5].inputs[0].target.id, 100u);
    CHECK_EQ(trace[5].inputs[1].target.id, trace[0].outputs[0].target.id);
    CHECK_EQ(trace[5].inputs[2].target.id, trace[4].outputs[0].target.id);
    CHECK_EQ(trace[5].inputs[3].target.id, trace[1].outputs[0].target.id);
    post.ResetFrame();

    // Next frame: SSR + bloom run; depth still needed for the depth read. The
    // composite now receives the blurred SSR, the bloom accumulation and the
    // gbuffer (roughness).
    CHECK(post.Execute(backend, PostFrameParams(640, 360, true, false, false, true, true)));
    CHECK(post.DepthRan());
    CHECK(!post.SsaoRan());
    CHECK(post.SsrRan());
    CHECK(post.BloomRan());
    CHECK(post.CompositeRan());
    const auto& trace2 = post.LastTrace();
    CHECK_EQ(trace2.size(), 13u); // depth + gbuffer + ssr chain + bloom chain + composite
    CHECK_EQ(trace2[0].name, std::string("post.depth"));
    CHECK_EQ(trace2[1].name, std::string("post.gbuffer"));
    CHECK_EQ(trace2[2].name, std::string("post.ssr"));
    CHECK_EQ(trace2[11].name, std::string("bloom.upsampleAdd"));
    CHECK_EQ(trace2[12].name, std::string("post.composite"));
    CHECK_EQ(trace2[12].inputs.size(), 5u); // hdr + depth + ssrBlurB + bloomAcc + gbuffer
    CHECK_EQ(trace2[12].inputs[0].target.id, 100u);
    CHECK_EQ(trace2[12].inputs[1].target.id, trace2[0].outputs[0].target.id);
    CHECK_EQ(trace2[12].inputs[2].target.id, trace2[4].outputs[0].target.id); // ssrBlurV
    CHECK_EQ(trace2[12].inputs[3].target.id, trace2[11].outputs[0].target.id); // upsampleAdd
    CHECK_EQ(trace2[12].inputs[4].target.id, trace2[1].outputs[0].target.id); // gbuffer
    post.ResetFrame();
}

// depthPass=false but a chain that needs the depth is on: the graph must still
// run the depth pre-pass (the depth is only needed when ssao/ssr sample it).
TEST(PostGraphDepthDrivenByConsumers) {
    CountingNullBackend backend;
    int depthCasterCalls = 0;
    int gbufferCasterCalls = 0;
    gfx::PostGraph post = BuildFullPostGraph(depthCasterCalls, gbufferCasterCalls);

    // ssr on, depthPass flag missed (defensive path): depth still executes.
    CHECK(post.Execute(backend, PostFrameParams(640, 360, false, false, false, true)));
    CHECK(post.DepthRan());
    CHECK(post.SsrRan());
    CHECK_EQ(depthCasterCalls, 1);
    CHECK_EQ(post.LastTrace().size(), 6u); // depth + gbuffer + ssr chain + composite
    post.ResetFrame();
}

// Everything disabled: the graph runs no chain (no casters drawn, no transient
// targets allocated) but the terminal composite still executes (drawing the
// raw HDR to the backbuffer) and reports CompositeRan() until ResetFrame.
TEST(PostGraphAllDisabled) {
    CountingNullBackend backend;
    int depthCasterCalls = 0;
    int gbufferCasterCalls = 0;
    gfx::PostGraph post = BuildFullPostGraph(depthCasterCalls, gbufferCasterCalls);

    CHECK(post.Execute(backend, PostFrameParams(640, 360, false, false, false, false)));
    CHECK(!post.Ran());
    CHECK(!post.DepthRan());
    CHECK(!post.SsaoRan());
    CHECK(!post.VolumetricRan());
    CHECK(!post.SsrRan());
    CHECK(!post.BloomRan());
    CHECK(post.CompositeRan());
    CHECK_EQ(depthCasterCalls, 0);
    CHECK_EQ(post.LastTrace().size(), 1u);
    CHECK_EQ(post.LastTrace()[0].name, std::string("post.composite"));
    CHECK_EQ(post.LastTrace()[0].inputs.size(), 1u); // just the external HDR
    CHECK_EQ(post.LastTrace()[0].inputs[0].target.id, 100u);
    CHECK_EQ(backend.createCount, 0); // nothing ran, nothing allocated
    post.ResetFrame();
    CHECK(!post.CompositeRan());
}

// The full chain allocates a handful of pooled transient targets (the AO/blur/
// vol/ssr/bloom descriptors are all identical half-res float, so they share one
// pool bucket and get recycled aggressively), and a rebuild releases every
// target. A second frame reuses the same pooled targets: no new allocations.
TEST(PostGraphTransientPoolAndRebuild) {
    CountingNullBackend backend;
    int depthCasterCalls = 0;
    int gbufferCasterCalls = 0;
    gfx::PostGraph post = BuildFullPostGraph(depthCasterCalls, gbufferCasterCalls);

    CHECK(post.Execute(backend, PostFrameParams(640, 360, true, true, true, true, true)));
    post.ResetFrame();
    const int created = backend.createCount;
    // 1 full-res depth + 1 full-res gbuffer + full-res float SSR (own pool
    // bucket) + half-res float (recycled) + quarter-res float.
    CHECK_EQ(created, 10);

    // A second frame reuses the same pooled targets: no new allocations.
    CHECK(post.Execute(backend, PostFrameParams(640, 360, true, true, true, true, true)));
    post.ResetFrame();
    CHECK_EQ(backend.createCount, created);
    CHECK_EQ(backend.destroyCount, 0);

    // Rebuild at a new resolution: Destroy releases everything first.
    post.Destroy(backend);
    CHECK_EQ(backend.destroyCount, created);
}

// RenderTargetCache: Acquire creates once per descriptor, reuses the same
// handle on repeated calls, keeps a target one grace frame after its last use
// (so a pass can sample last frame's output) and sweeps it after that.
TEST(RenderTargetCacheLifecycleAndSweep) {
    CacheRecordingBackend backend;
    gfx::RenderTargetCache cache;
    gfx::RenderTargetDesc desc;
    desc.width = 320;
    desc.height = 180;
    desc.floatColor = true;

    cache.BeginFrame(backend); // frame 1
    bool recreated = false;
    const gfx::RenderTargetHandle a = cache.Acquire(backend, 1, desc, &recreated);
    CHECK(a.Valid());
    CHECK(recreated);
    CHECK_EQ(cache.LiveCount(), 1u);
    CHECK_EQ(backend.creates.size(), 1u);
    CHECK_EQ(backend.creates[0].w, 320);
    CHECK_EQ(backend.creates[0].h, 180);
    CHECK(backend.creates[0].floatColor);
    CHECK_EQ(backend.creates[0].samples, 0);
    CHECK(cache.Contains(1));
    CHECK(cache.ColorTexture(1).Valid());

    // Same descriptor reuses the handle; no new allocation or recreate flag.
    recreated = true;
    const gfx::RenderTargetHandle again = cache.Acquire(backend, 1, desc, &recreated);
    CHECK(!recreated);
    CHECK_EQ(again.id, a.id);
    CHECK_EQ(backend.creates.size(), 1u);

    // Frame 2 without acquiring: target survives one grace frame and stays
    // readable (previous-frame reflection / refraction grab).
    cache.BeginFrame(backend);
    CHECK(cache.Contains(1));
    CHECK_EQ(backend.destroys, 0);
    CHECK_EQ(cache.Get(1).id, a.id);
    CHECK(cache.ColorTexture(1).Valid());

    // Frame 3: unused during frame 2 -> swept.
    cache.BeginFrame(backend);
    CHECK(!cache.Contains(1));
    CHECK_EQ(backend.destroys, 1);
    CHECK_EQ(cache.LiveCount(), 0u);
}

// A descriptor change (resize / render-scale switch) destroys the old target
// and creates a fresh one with the new dimensions; depth targets use
// CreateDepthTarget and expose no colour texture.
TEST(RenderTargetCacheDescriptorChange) {
    CacheRecordingBackend backend;
    gfx::RenderTargetCache cache;
    gfx::RenderTargetDesc desc;
    desc.width = 640;
    desc.height = 360;
    desc.floatColor = true;

    cache.BeginFrame(backend);
    const gfx::RenderTargetHandle first = cache.Acquire(backend, 7, desc);
    CHECK(first.Valid());

    desc.width = 800;
    desc.height = 450;
    bool recreated = false;
    const gfx::RenderTargetHandle second = cache.Acquire(backend, 7, desc, &recreated);
    CHECK(recreated);
    CHECK(second.Valid());
    CHECK(second.id != first.id);
    CHECK_EQ(backend.creates.size(), 2u);
    CHECK_EQ(backend.creates[1].w, 800);
    CHECK_EQ(backend.destroys, 1);
    CHECK_EQ(cache.LiveCount(), 1u);

    desc.depth = true;
    const gfx::RenderTargetHandle depth = cache.Acquire(backend, 7, desc);
    CHECK(depth.Valid());
    CHECK_EQ(backend.depthCreates, 1);
    CHECK_EQ(backend.destroys, 2);
    CHECK(!cache.ColorTexture(7).Valid());

    // Invalid descriptors drop any existing target instead of allocating.
    desc.width = 0;
    CHECK(!cache.Acquire(backend, 7, desc).Valid());
    CHECK(!cache.Contains(7));
    CHECK_EQ(backend.destroys, 3);

    // DestroyAll releases what remains.
    CHECK(cache.Acquire(backend, 8, gfx::RenderTargetDesc{64, 64, false, 0, false}).Valid());
    cache.DestroyAll(backend);
    CHECK_EQ(cache.LiveCount(), 0u);
    CHECK_EQ(backend.destroys, 4);
}

// FrameGraph caches its execution plan across frames; changing an enabled flag
// invalidates the plan and the next Execute reflects the new pass selection
// (including returning to the original order when re-enabled).
TEST(FrameGraphCachedPlanAndToggle) {
    CountingNullBackend backend;
    gfx::FrameGraph graph;
    const gfx::ResourceId r1 = graph.AddResource({64, 64, 0, 1});
    const gfx::ResourceId r2 = graph.AddResource({64, 64, 0, 1});
    std::vector<std::string> order;

    auto add = [&](const char* name, std::vector<gfx::ResourceId> reads,
                   std::vector<gfx::ResourceId> writes) {
        gfx::FramePass p;
        p.name = name;
        p.reads = std::move(reads);
        p.writes = std::move(writes);
        const std::string label = name;
        p.execute = [&order, label](gfx::FrameGraphContext&) { order.push_back(label); };
        CHECK(graph.AddPass(std::move(p)));
    };
    add("A", {}, {r1});
    add("B", {r1}, {r2});
    add("C", {r2}, {});

    auto run = [&]() {
        order.clear();
        CHECK(graph.Execute(backend));
        graph.ResetFrame();
    };

    run();
    CHECK_EQ(order.size(), 3u);
    CHECK_EQ(order[0], std::string("A"));
    CHECK_EQ(order[1], std::string("B"));
    CHECK_EQ(order[2], std::string("C"));
    const int allocations = backend.createCount;

    // Second frame reuses the cached plan and the pooled targets.
    run();
    CHECK_EQ(order.size(), 3u);
    CHECK_EQ(order[2], std::string("C"));
    CHECK_EQ(backend.createCount, allocations);

    // Disable B: plan recomputed, A then C only.
    graph.SetPassEnabled(1, false);
    run();
    CHECK_EQ(order.size(), 2u);
    CHECK_EQ(order[0], std::string("A"));
    CHECK_EQ(order[1], std::string("C"));

    // Re-enable B: original dependency order returns.
    graph.SetPassEnabled(1, true);
    run();
    CHECK_EQ(order.size(), 3u);
    CHECK_EQ(order[0], std::string("A"));
    CHECK_EQ(order[1], std::string("B"));
    CHECK_EQ(order[2], std::string("C"));
}
