# NeonEngine 待办与优化方向（TODO）

> 唯一待办事实源。状态：`[ ]` 待办 · `[~]` 部分完成。
> **已完成项不再逐条保留**（一行式存档见文末；完整历史在 git log）。
> 修复/落地时请带上验证方式（单测名 / 冒烟命令 / 截图）。

---

## 一、接下来的优化方向（2026-09-21 重新评估）

### 0. 先决条件：把 GPU 画面验证做成可回归
近两次渲染改动（V1 上屏雾遮罩、B4 深度复用、编辑器 play 世界构建）都因**只能靠肉眼截图**而反复卡住/无法判定。
优先补一个最小「GPU 像素验证基线」，否则下面所有渲染项都难以收口：

- 新增 `--capture <png> <frame>`（已有截图）+ `tools/pixel_diff`（同场景两次运行/黄金图逐像素比对，容差 + 差异占比）。
- 冒烟脚本把「截图 + 阈值」纳入 CI；关键 pass（雾/SSAO/环境/后处理）各留一张黄金图。
- 收益：B3/B4/C4/C10/G2-4 全部可自动验收。**建议第一件做这个。**
- **进度**：`tools/pixel_diff.cpp`（`neon_pixel_diff`）+ `tools/render_regression.ps1` + `tests/golden/sandbox_900.png`
  已落地并验证（PASS/FAIL 分支均通过；同场景 run-to-run 约 0.00–0.005% 像素差）。
  待做：接入 CI、为雾/SSAO/环境各留黄金图。

### P0 · 渲染管线深化（画面收益最高，做完 0 后不再阻塞）
1. **B4 已完成：SSAO 复用主深度（几何 pass 减半）**。主 pass 后 `ResolveDepth` 把 MSAA 深度解析成单采样
   深度纹理；post 图的 depth pass 改为**全屏编码**该深度（`kDepthEncodeFragmentShader`）写入消费端
   读取的彩码深度，不再 `DrawSsaoDepthCasters` 重画全部 caster。`ResolveDepth` 不支持（无 MSAA/驱动）时
   自动回退旧 caster 路径。实测 depth pass 走 encode 分支、AO 效果保留（与旧路径 17.7% 像素差，因真实最近
   深度优于旧的 painter's-order 深度），像素回归 PASS；当前单测 869/869 全过。
   - 遗留小项：`ssaoCasters_` 仍在收集（B4 路径下只浪费少量 CPU，可后续按 `depthResolved_` 关掉）。
   - **SSAO 修复（已落地）**：根因有三——① 深度顶点 shader 写 `vViewDepth = -clip.w`；GL 下 `clip.w`
     才是正的视图距离，`-clip.w` 为负 → `clamp(...,0,1)` 全变 0（几何深度恒 0，天空=clear=1）；
     ② AO shader 用归一化深度比世界单位 `uRadius/uBias`；③ AO pass 没设 `uFar`（解码乘 0）。
     修法：`vViewDepth = clip.w`；AO 用世界单位（`centre = RawDepth*uFar`）、按 `uProjScale` 把半径投到
     屏幕空间；post_graph 给 AO pass 补 `uFar`/`uProjScale`；新增 `kSsaoBiasWorld=0.4`（世界单位）与
     `kSsaoBias=0.05`（CPU 镜像用归一化）分离。实测 SSAO 开关 53.8% 像素变化、接触处有 AO；
     沙盒场景启用 renderstack(ssao) 并更新黄金图，像素回归 PASS。
2. **C4 Renderer 拆分 + render graph**：`renderer.cpp` ~2800 行、17 个 RT 手工生命周期、三份近似 caster
   提交（CSM/SSAO 深度/点光）。先抽 caster 提交 helper + pass 描述 + RT 自动生命周期。
3. **C10 shader 资产化**：全部内嵌 C++ 字符串 → 源文件 + 产物缓存 + 变体；VK 端 `CreateShader`
   按 debugName 查表导致**自定义 shader 在 VK 静默无效**（同一接口两种语义）。
4. **B3 透明/不透明排序 + 静态合批**：opaque 前到后（early-z）、透明按距离；同材质/网格合并 caster。
5. **G2-4 GI/DDGI**：探针场 + atlas 已有；接 shader 间接光 / 动态更新（并入 C4 的 pass 体系）。
6. **B7 收尾**：pose 缓存已做（主+HUD）；阴影/SSAO 两遍仍各自 `BindPose→Sample→ComputeBoneMatrices`，
   让各 pass 复用同一缓存。

### P1 · 编辑器产能（内容创作杠杆）
- **D6 undo 覆盖洞**：灯光/相机参数、地形笔刷、UI 文档不入撤销栈（`editor_scene.cpp`、`panels.cpp`、
  `editor_viewport.cpp`）。
- **动画多轨时间线**（动画/事件/混合的可视化编辑）。
- **profiler 时间线 + GPU 捕获**（当前仅环形计时）。
- **C3 续拆**：gizmo/BT/UI-editor 面板状态（PanelDef 已铺路）。

### P1 · 脚本工具链
- **C7 注册表驱动绑定**：90+ 手写 native ×3 处（名字/参数 schema/错误上报）→ 单表驱动；键名表单一来源。
- **JS 调试器**、Lua 完整调用栈、悬停文档/补全、远程调试（§9.3）。
- Python 宿主运行时绑定（CPython C-API + 沙箱，`NEON_ENABLE_PYTHON` 门控）。

### P1/P2 · 网络规模化与安全（本引擎差异化赛道，长期投入）
- **B13 后半**：快照 delta/量化；突破 **48 实体/帧**上限（分片已做，量化未做）。
- **D3**：session token + 管理命令鉴权 + HMAC 防重放；`PumpNetwork` 每帧收包上限。
- **G3-4**：分区分服（world/instance）、断线重连/会话恢复、服务器负载压测基线。

### P2 · ECS / 并行
- **G2-2** archetype 存储（调度器已落地，接口已预留）。
- **G5-2** job 读写区域自动分析 / lock-free 队列。
- **C8** 线程基建三份复制（parallel/async_loader/log）收口到任务图。

### P2 · 动画 / UI / 音频 / 2D
- **C2** 动画状态从 DrawItem 迁到 ECS 组件（服务器 `draws_` 空导致动画空转、客户端/服务器分叉）。
- 动画重定向、>64 骨骼上限、BlendSpace 相位漂移（`B3b` 已落地 BlendSpace1D）。
- **C9** UI 四轨并存收敛（控件树/文档 UI/立即模式/ImGui）；TextField 光标/选择（IME 远期）；主题/文本测量单一来源。
- 音频：流式 BGM、效果器（低通/混响）、3D 追踪；2D 光照/2D 物理工具。
- **G3-5** UI 图标/链接/内嵌图片。

### P2 · 平台 / 工程化
- 平台：macOS/Linux **实机**验证、WASM/WebGPU、TLS/WebSocket。
- **D5** CI：Vulkan 进 CI、MinGW/sanitizer 跨平台、server/game 联机与打包 e2e。
- **C12** 按模块 `add_subdirectory` + PCH；**C1/C14/C15** GameRuntime 余下簇拆分、server/game 库化。
- **C5** 字符串 key 句柄化（热路径先行：GameVars/冷却表；资源 GUID 贯通列大项）。
- **C6**/反射：字段级 codec（条件省略/校验交给 `kFields`）。

### 明确搁置（低优先，除非需求变化）
- G1-1 D3D12/Metal 后端（保留注册机制即可）、G5-1 运行时切后端（依赖 D3D12）。
- G3-1 LLM 集成、G3-2 PCG 节点图、G3-3 视频编解码、G8-2 C++ 热替换（原生插件重载足够）、
  G8-4 分布式打包农场。
- D2 插件 permissions 强制（安全基线，非当前痛点）。

---

## 二、与主流引擎差距速查（2026-09-21 更新）

| 领域 | 差距 | 对标要点 | 对应项 |
|---|---|---|---|
| 渲染架构 | 大→中 | RenderStack 数据驱动 + **Environment 资源** + 深度 resolve 已落地；缺 FrameGraph/shader 资产化/合批/GI | B3/B4/C4/C10, G2-4 |
| Vulkan 成熟度 | 中→大 | descriptor/内存子分配/串行提交/伪 HDR/自定义 shader 语义 | A1/A2/B5/C10 |
| 物理 | 中 | **触发器/角色/形状查询/旋转/CCD/关节/可配置池+多线程**已补；缺胶囊/凸包、约束限位/马达、去隐式地面 | Jolt 封装扩展 |
| 动画 | 中 | ASM + BlendSpace1D + 事件已做；缺重定向、>64 骨骼、相位漂移、状态组件化 | C2, B3b 收尾 |
| 网络 | 强项 + 硬上限 | 确定性+lag comp+AOI+分片强；缺 delta/量化、48 实体上限、认证/加密、重连、分区分服 | B13/D3/G3-4 |
| ECS/并行 | 中 | 调度器+任务图；缺 archetype、job 依赖分析 | G2-2/G5-2/C8 |
| 资产管线 | 中 | GUID 库/VFS/Mod/变体/异步/LOD 已做；缺 USD、GUID 贯通场景引用、显存预算 | C5/G6-1/G6-2 |
| UI | 中 | 三轨+9-slice+富文本；缺锚点/容器深化、TextField 可用 | C9/G3-5 |
| 脚本工具链 | 中→小 | 反射字段访问/多宿主/Lua 预算已做；缺注册表驱动、JS 调试器、补全 | C7/E |
| 音频 | 中 | 一次性播放；缺流式、效果器、3D 追踪 | 音频项 |
| 编辑器 | 中 | 面板拆分/UI 编辑器/打包已做；缺 undo 覆盖、时间线、profiler 时间线/GPU 捕获 | C3/D6 |
| 平台 | 大 | Windows 实机；mac/X11 未实机、无 Web/移动 | 平台项 |

---

## 三、已完成存档（一行式；详情见 git log）

- **正确性 A1–A13**：Vulkan descriptor 泄漏/真 HDR+采样自检/动态纹理、Json UB+精度、ParallelFor 异常、
  Lua 预算、脚本 vars 隔离、Jolt 碰撞快照、SetPosition 物理回写 + Raycast 结果、资源变体释放/热重载 retire、
  客户端 Ping、world.hash 字符串化、OBJ 索引上限、glTF 多 buffer。
- **每帧性能 B**：B1 uniform 分层、B2 SetUniform 无分配、B6 BuildDrawList 增量、B8 Lua 调试钩子按需、
  B9 Lua 边界 fast path + native 指针缓存、B10 每帧堆分配、B11 撤销命令、B12 UI 布局 dirty、
  B13 快照分片、B14 物理脏标记、B15 日志热路径。
- **结构 C**：C1 拆 content/combat/draw、C6 序列化收敛、C7 反射字段访问、C11 ECS Pool 防护、C13 scene↔script 解耦。
- **工程 D**：D4 JSON 缩进、D7 服务器时基。
- **G 系列历史**：G1-2 动态 BVH、G1-3 场景树、G1-4 资源依赖图、G1-5 SSAO+体积光+GPU 粒子、
  G2-1 反射体系、G2-3 地形 splat+chunked LOD+植被、G3-4 lag comp、G3-5 9-slice+富文本、
  G4-1 原生插件、G5-2 任务图、G7-1 VFS、G7-3 输入时序、G8-1 profiler+崩溃落盘、G8-3 调试覆盖层、
  G8-4 增量打包、G6-1/2/3 变体表/异步网格/堆监控、BC1 离线烘焙。
- **视觉批**：颜色分级、法线贴图（导数 TBN）、半球光 + 光探针场 GI、程序化天空盒（太阳/月亮/FBM 云）、
  自动曝光 + 暗角、RenderStack 运行时接线。
- **玩法/工具批**：NavGrid 寻路、DataTable、动画事件、BlendSpace1D 运行时。
- **2026-09-20/21 引擎优化批**：
  - 战斗空间索引 BVH（重叠查询 ~22×）、静态 glTF 节点空间切块（三角形 −56%）、多节点视锥剔除。
  - 脚本可用 GPU 地面贴花（`SpawnDecal/SetDecal`）、`DrawTrail` 拖尾、蒙皮姿势缓存。
  - 雾：网格+LOS 顶点 alpha 柔化、`BuildMask`、绘制 scratch 复用。
  - **物理封装扩展**：触发器（含 `CharacterVirtual`）、`SphereCast`/`OverlapSphere`/`OverlapBox`、
    旋转 get/set、CCD、固定/铰链/距离关节、可配置池 + 可选多线程、Lua 绑定、
    `projects/physics_sandbox` 沙盒 demo+回归场景。
  - **Environment 资源**（`environments/*.env.json`）+ 场景引用（单一读取器消除镜像漂移）。
  - `IRenderBackend::ResolveDepth`（B4 前置）。
- **2026-12-20 引擎优化批（阶段 0/1）**：`--bench` 增加 `BENCH-PROFILE` 分阶段输出；
  地形块改为 halo 网格采样 + `HeightAndWeights` 共享群系权重（RV `draw.terrainUpd` 47.8→0.08 ms）；
  移除每帧批量物品 BVH，改为主循环内联 AABB 视锥测试（`draw.batch` 4.2→0 ms，且不再重复
  resolve/LOD）；绘制排序用 `std::sort`+索引 tie-break；地形/块构建临时缓冲复用；
  `neon_editor_common / neon_editor_lib / neon_tests` 接入标准库 PCH。
  RV 稳态单帧 65–72→14 ms；单测 869/869。详见 `docs/engine-optimization.md`。
- **2026-12-20 引擎优化批（阶段 2）**：CSM 每级联按光锥 AABB 裁剪 caster、深度路径
  跳过 painter 排序（RV `draw.setup` 2.5–3.7→1.0–1.9 ms，180 帧 avg 14.6 ms、稳态 8.4 ms）；
  `Renderer::RecordShadowCasters` 收口三处重复提交，2D/调试/拖尾拆到
  `renderer_overlay.cpp`；阴影 caster AABB 一次变换、空 hidden/highlight 表跳过逐项查找、
  `post.composite/post.graph` 纳入 bench；FPS 增加跳跃缓冲 + coyote + 可变跳高、
  拾取磁吸与按需掉落、霰弹多弹丸命中反馈合并（总伤害一次飘字/一次音效）、
  开镜/冲刺 FOV 平滑（`cameraFov`）、清场波次奖励与 3s 快捷下一波、
  `AnimationSystem` 空状态跳过 override 同步、`renderer_material.cpp` 拆出材质/uniform
  提交、敌人出生预警粒子、爆头暴击色飘字、拾取提示、横移相机 roll；
  `drawKeys_` 增量维护 + `ScriptRuntime::Tick` 复用参数缓冲/缓存实体表
  （RV 180 帧 avg 14.4 ms、稳态 8–9 ms）。单测 869/869、FPS 冒烟通过。
- **2026-12-20 引擎优化批（GL 后端热路径）**：GL `shaders_`/`textures_` 改 dense vector
  （每 draw 的 GetUniformLocation / BindTexture 去 hash）；`DrawItem` 缓存批量材质 hash；
  RV 180 帧 avg 14.36 ms；单测 869/869。
- **2026-12-20 引擎优化批（uniform / 动画）**：GL uniform location 缓存改 open-addressing
  扁平表；`AnimationSystem::State` 缓存 `ModelBinding*` 省去每动画实体每帧 map 查找；
  RV 180 帧 avg 13.9–14.3 ms、稳态 7.56 ms；单测 869/869。
- **2026-12-20 引擎 + 编辑器能力批**：`DrawSystem` anchor/pose scratch 复用；
  性能面板增加最近 120 帧阶段耗时表（平均/峰值/最近）；编辑器 F 键聚焦选中实体；
  RV 180 帧 avg 14.37 ms、稳态 7.33 ms；单测 869/869。
- **2026-12-21 引擎 + 编辑器批**：资产面板名称搜索（列表/网格，大小写不敏感）；
  `Profiler::InternProfileName` 改 string_view 索引，消除每次 AddTiming 的字符串堆分配；
  单测 869/869。
- **2026-12-21 GL uniform 值缓存**：`UniformSlot` 缓存最近上传值，相同值跳过 glUniform*；
  RV 180 帧 avg 13.16 ms、稳态 7.33 ms、draw.main 约 2.0 ms；单测 869/869。
- **2026-12-21 完整性与资产质量**：编辑器 smoke 修复 11 项失败（插件嵌套发现、脚本列表
  测试顺序、项目资产目录绝对路径判定）；BC1 压缩纹理生成 mipmap（失败回退 linear）；
  `SameMaterial`/`MaterialHash` 单一来源并删除重复实现。
- **2026-12-21 ECS 结构版本**：`World::StructureVersion()` 驱动 DrawSystem 增量扫描，
  稳态 `draw.build` 约 0.42 ms；RV 180 帧 avg 12.89 ms；单测 869/869。
- **2026-12-21 编辑器性能面板**：新增复制 120 帧 Profiler 报告到剪贴板、重置采样按钮。
- **2026-12-21 GPU 计时查询**：GL `GL_TIME_ELAPSED` 环形异步查询，`gpu.scene` / `gpu.post`
  进入性能面板与 `--bench` 的 `BENCH-GPU`；RV 实测 GPU scene≈5.2ms、post≈0.28ms；单测 869/869。
- **2026-12-21 分脚本耗时诊断**：`ScriptInst` 记录 frameMs/EMA，编辑器性能面板显示
  “脚本耗时（EMA，前 8）”；单测 869/869、编辑器 smoke 0 失败。
- **2026-12-21 Profiler 环形缓冲 O(1)**：满 512 帧后覆盖最旧样本不再 memmove；
  新增 `Recent(n)`，性能面板改用最近 120 帧；单测 869/869。
- **2026-12-21 编辑器撤销覆盖**：灯光 / 环境全部 inspector 控件接入
  `EditLightCommand` / `EditEnvironmentCommand` 并支持拖动合并；smoke 0 失败。
- **2026-12-21 Lua 参数快路径**：`PushValue` 标量/扁平表不再构造环检测集合；
  inspector 相机正交尺寸/画面比例接入撤销栈；单测 869/869。
- **2026-12-21 CMake 模块化（C12）**：`CMakeLists.txt` 拆为 `cmake/Engine|Shaders|
  RuntimeModules|ServerEditor|Tests.cmake`，根文件仅保留入口与 MinGW 收尾；configure/build 通过。
- **2026-12-21 Vulkan/UI 批**：Vulkan `FindUniformCached` 直映区 uniform 名称缓存；
  `UiDocument` 按钮悬停态（每 tick hover 命中 + 提亮填充/描边）；单测 869/869、
  编辑器 smoke 0 失败。
- **2026-12-21 网络收包上限（D3）**：服务端/客户端 `PumpNetwork` 每帧最多 512 包。
- **2026-12-21 性能面板阶段时间线**：选择任一 Profiler scope 绘制最近 120 帧曲线；
  编辑器 smoke 0 失败。
- **2026-12-21 RT 生命周期/图计划（C4 部分）**：新增 `RenderTargetCache` 自动创建/
  重建/回收辅助 RT，Renderer 的水体反射与场景颜色 grab 迁移；`FrameGraph` 缓存
  拓扑计划仅在 pass/开关变化时重算；单测 872/872、smoke 0 失败。
- **2026-12-21 Vulkan GPU 计时**：`VkBackend` 时间戳查询池 + 帧级异步 harvest，
  `BENCH-GPU` 在 Vulkan 后端输出 scene/post ms；Vulkan 配置编译与 smoke/bench 验证通过。
- **2026-12-21 音频效果链/2D 声像**：`MixEffectProcessor`（主总线低通 + 反馈混响）+
  `Play2D` 固定声像 API 接入 miniaudio 后端；单测 874/874。
- **2026-12-21 网络登录鉴权（D3）**：HMAC-SHA256 挑战应答 `MsgAuthChallenge` +
  `MsgLogin` 标签/nonce；服务端一次性 nonce 消费防重放，`--auth-secret` 开关；
  单测 878/878、smoke 0 失败。
- **2026-12-21 主场景 RT 生命周期（C4 续）**：HDR/MSAA/Depth/Velocity 四个主 RT 迁移
  `RenderTargetCache`，删除手写字段与释放逻辑；smoke 0 失败。
- **2026-12-21 Vulkan 显存/uniform 缓存**：`GpuMemory()` 通过 `VK_EXT_memory_budget`
  汇报显存预算/用量；uniform setter 值比较 + 未变状态复用 UBO snapshot；Vulkan smoke 0 失败。
- **2026-12-22 流式 BGM**：`PlayMusicStreamFromMemory` 增量解码（miniaudio decoder），
  Player 优先流式音乐并回退预解码；修复 `test_profiler` 悬空指针 flake；单测 878/878。
- **2026-12-22 快照量化压缩（B13）**：协议 v7 实体 id 增量 varint + 位置/yaw 定点
  zigzag varint；服务端碎片估算更新；单测 879/879、smoke 0 失败。
- **2026-12-22 3D 音频追踪**：`ComputeSpatialMix` + `UpdateListener`，miniaudio 每回调
  重算 3D voice 衰减/声像，Player 用相机每帧更新监听者；单测 880/880。
- **2026-12-22 文档 UI 焦点/按下态**：`MoveFocus/ActivateFocused/Focused` 键盘导航 +
  按钮按下/聚焦绘制；单测 881/881、smoke 0 失败。
- **2026-12-22 Vulkan 上传批处理（V2）**：帧内 scratch copy 上传、延迟网格缓冲销毁、
  缓存显存属性、补 `lit_terrain_layers` SPIR-V；Vulkan bench GPU scene 13.9ms、
  单测 881/881、双后端 smoke 0 失败。
- **2026-12-22 Vulkan 多命令缓冲/稠密句柄**：帧内异步提交取消 mid-frame fence 等待，
  programs/meshes/textures dense 表；Vulkan RV bench avg 24.6ms、GPU scene 9.45ms。
- **2026-12-22 音频实时总线音量 + Profiler 32 槽**：混音回调按当前 bus/master 重算 voice
  增益与空间声像；`SetBusVolume` 对已在播声音立即生效；单测 884/884。
- **2026-12-22 网络 delta 快照（B13）**：协议 v8 `MsgSnapshotDelta`，服务端基线管理
  + 完整/分片回退，客户端合并；`--delta-snapshots` 开关；单测 884/884。
- **2026-12-22 渲染热路径/AOI**：scene uniform 名称静态表、shader stamp dense 表；
  AOI 网格重建 vector 去重 + unordered_map 单元；单测 884/884、smoke 0 失败。
- **2026-12-22 房车脚本热路径**：野生动物/风车/营火 30Hz+可见性缓存+地形高度缓存、
  天气粒子表复用、flow key 预缓存、轮胎物理临时表复用；RV scripts 1.86→1.29ms，
  项目自测 0 FAIL。
- **2026-12-22 房车玩法/导航 QoL**：步行罗盘 + 营地/房车方位与距离、地图营地双环/
  距营地距离、低血/饥渴/体力持续快捷提示、物品条键位 + 驾驶中快捷吃喝、全交互 E 标记；
  项目自测 436 项 0 FAIL。
- **2026-12-22 HUD 视觉/文字排版**：2D 画布渐变/圆角图元；RV HUD 玻璃面板、渐变状态条、
  胶囊与滑入/呼吸动效；DrawText 默认行顶语义 + `MeasureInkVertical` 墨迹垂直居中；
  UiDocument 默认文字自动缩放 + 无字体 HitTest 布局缓存修复；单测 884/884、smoke 0 失败。
- **2026-12-22 UI 图元 + MOBA 高仿 LoL**：DrawSpriteUV/Rounded/Circle + DrawRingArc；
  MOBA 底部控制台/圆形头像经验环/技能加点与冷却/召唤师技能 D F/目标框/头像击杀播报/
  右下小地图(可点击平移)/商店分类与右键出售/选人大图预览/加载卡/记分板/EOG 结算；
  单测 884/884、smoke 0 失败。
- **2026-12-23 MOBA 地图坐标重标定**：防御塔改落地图真实圆形石质塔座（蓝外塔 -5.1,-13.4 /
  蓝内塔 -0.5,-23 / 蓝高地塔 0.3,-37.5；红侧镜像），每方 3 塔；“外塔/内塔/高地塔”层级名；
  基地/兵营/泉水对齐真实基地石台（z=±58 / ±44 / ±66 符文台）；新增 `recolor_moba_team_assets.py`
  重写 GLB 贴图色相修正蓝/红方塔与水晶配色；泉水 5m 快速回复、防御塔摧毁计数；820/1500 tick 0 错。
- **2026-12-23 修复 MOBA 未知阴影**：`sr_map.glb` 地形/树冠整体投射低角度长阴影，覆盖中路
  形成大片锐边暗影；`moba.json` 的 `SummonersRift` 设置 `castShadow:false`（仅接收阴影），
  单位/防御塔/小兵阴影保留；MOBA 820 tick 0 脚本错误。
- **2026-12-23 修复 MOBA 单位/防御塔悬空**：根因 `separateUnits()` 每帧把单位 `y` 重置为 0，
  覆盖了 `groundY` 烘焙高度；改为 `groundY+bob` 贴地。引擎新增 `PickGround(...,planeY)` 与
  `DrawGround*` 可选高度参数，MOBA 地面圈/贴花/粒子/投射物/飘字/点击拾取统一按地面高度偏移；
  单测 884/884、smoke 0 失败、RV selftest 436 项 0 FAIL、MOBA 820 tick 0 脚本错误。
- **2026-12-23 修复 MOBA 地图/防御塔错位**：恢复 `moba.json` 地图实体 -45° 旋转（`5141b42c` 误清为
  单位四元数，地面高度/导航/玩法坐标均按 -45° 烘焙，导致视觉地图与基地/防御塔错开）；相机 yaw 135°→45°
  使主视角与小地图方向一致（蓝方左下/红方右上）；蓝 BUFF/草丛坐标移入可行走区；820 tick 自动对局 0 错。
- **2026-12-23 MOBA 目标/信号/警示/推荐出装**：小地图右键或 G+左键发信号（含联机广播）；
  巨龙/男爵存活与刷新倒计时（顶部计时条/小地图/记分板/播报）；防御塔锁定红色暗角+警示条；
  回城法阵粒子与完成反馈；商店推荐出装页签+详情购买按钮；选人 AI 对手预览/随机英雄/技能 tooltip；
  MOBA 默认对局 0 脚本错误、各界面截图检查通过。

---

## 四、编号索引（保持跨文档引用有效）

> 其他文档（DEVELOPMENT.md / reflection.md / plans/*）按下述编号引用；此处给一行式状态，
> 详细正文已随完成删除（见 git 历史）。`✔` 完成 · `~` 部分完成 · `·` 待办 · `-` 搁置。

**A 正确性**：A1 ✔ VK descriptor 泄漏 · A2 ✔ VK 伪 HDR + 动态纹理更新 · A3 ✔ Json UB/健壮性 ·
A4 ✔ ParallelFor 异常安全 · A5 ✔ Lua 失控保护 · A6 ✔ per-entity vars 命名空间 · A7 ✔ Jolt Collisions 有界 ·
A8 ✔ SetPosition 回写物理 + Raycast 结果 · A9 ✔ 资源引用计数 key/热重载 UAF · A10 ✔ 客户端 Ping ·
A11 ✔ world.hash 精度 · A12 ✔ JsonWriter 精度 · A13 ✔ OBJ/glTF 导入损坏。

**B 每帧性能**：B1 ✔ uniform 分层 · B2 ✔ SetUniform 无分配 · B3 ~ 绘制队列/排序/合批 ·
B4 ~ 主深度可采样（`ResolveDepth` 已落地，SSAO 接线待做）· B5 ~ VK 提交合并 ·
B6 ✔ BuildDrawList 增量 · B7 ~ 蒙皮多遍重算（pose 缓存已做；阴影/SSAO 复用待做）· B8 ✔ Lua 调试钩子按需 ·
B9 ✔ Lua 边界 fast path + native 指针缓存 · B10 ✔ 每帧堆分配 · B11 ✔ 编辑器撤销 JSON 往返 ·
B12 ✔ UI 布局 dirty · B13 ~ 网络快照 delta/量化 + 48 实体上限（分片已做）· B14 ✔ 物理脏标记 · B15 ✔ 日志热路径。

**C 结构**：C1 ~ GameRuntime 拆分（content/combat/draw 已拆）· C2 · 动画状态出 DrawItem ·
C3 ~ EditorApp/panels 拆分 · C4 · Renderer 拆分 + render graph · C5 · 字符串 key 句柄化 ·
C6 ~ 序列化收敛（字段级 codec 待做）· C7 ~ 脚本绑定注册表驱动（反射字段访问已做）· C8 · 线程基建收口 ·
C9 · UI 四轨收敛 · C10 · shader 资产化/变体 · C11 ✔ ECS Pool 防护 · C12 ~ CMake 按模块 ·
C13 ✔ scene↔script 解耦 · C14 ~ 玩法下沉（并入 C1）· C15 ~ server/game 库化（editor 已库化）。

**D 安全/工程化**：D1 ~ 插件版本门/路径 · D2 · 插件 permissions 强制 · D3 · 网络认证/加密/防重放 ·
D4 ✔ 场景 JSON 缩进 · D5 ~ CI（Vulkan/MinGW/sanitizer/server e2e）· D6 ~ 编辑器 undo/静默失败 · D7 ✔ 服务器时基。

**G 遗留**：G1-1 - D3D12/Metal · G2-1 ✔ 反射体系 · G2-2 · ECS archetype · G2-2 ~ 组件类型注册 ·
G2-4 ~ 动态 GI · G2-5 · VK 自定义 shader 热重载（并入 C10）· G3-1 - LLM · G3-2 - PCG · G3-3 - 视频 ·
G3-4 ~ 网络栈（分区分服/重连/压测）· G3-5 ~ UI 控件 · G4-1 ~ 原生插件 · G5-1 - 运行时切后端 ·
G5-2 ~ 任务图 · G5-3 ~ 确定性（跨平台 bit 一致 CI）· G6-1 ~ 变体表/显存预算 · G6-2 ~ 异步加载/LOD 默认开 ·
G6-3 ~ 堆监控/relocating 分配器 · G7-2 · shader IL 层（并入 C10）· G7-3 ~ 输入时序（触屏）·
G8-2 - C++ 热替换 · G8-4 ~ 增量打包（分布式搁置）· G-收尾 ~ GameRuntime 分解里程碑。
