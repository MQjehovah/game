# 引擎优化基线与阶段记录

> 范围：整个 NeonEngine（engine + editor + game 运行时），按“先立基线 → 运行时性能 → 结构 → 构建效率”分阶段推进。
> 本文件记录每一阶段的测量方式、改动与回归结果；待办项仍以 `docs/TODO.md` 为准。

---

## 测量方式

```bat
:: 单测（当前 869 个）
build-msvc\Release\neon_tests.exe

:: 编辑器内 Play + 每 60 帧统计 + 退出时 Profiler 分解
build-msvc\Release\neon_editor.exe --project projects\rv --play --bench --frames 180 --log-level info
build-msvc\Release\neon_editor.exe --project projects\fps --play --bench --frames 180 --log-level info
```

`--bench` 退出时会额外输出 `BENCH-PROFILE`（最近一帧的 `runtime.* / draw.*` 分阶段耗时）。
`draw.terrainUpd` 为地形流式更新（切块生成/上传），`draw.terrain` 为地形提交，
`draw.main` 为主绘制循环（含逐项视锥剔除），`draw.batch` 为原批量预剔除阶段。

---

## 阶段 0：基线（2026-12-20）

| 项目 | 结果 |
| --- | --- |
| 单测 | 869 / 869 通过 |
| FPS Demo（editor Play，180–240 帧） | avg 6.15 ms，max 27.8–30.0 ms；主要受 GPU/编辑器合成限制，运行时自身 < 0.2 ms |
| Nomad Caravan / RV（editor Play，180 帧） | avg 71.8–88.1 ms，max 128–152 ms |
| RV 稳态单帧分解（优化前） | total 65.2–71.5 ms；`runtime.tick` 3.0–5.1；`runtime.scripts` 2.5–4.3；`runtime.draw` 59–67.5 |
| RV 内部分解 | `draw.terrainUpd` **47.8 ms**；`draw.batch` **4.2 ms**；`draw.setup` 2.5 ms；`draw.main` 2.6 ms；`draw.terrain` 0.25 ms |

结论：RV 的主要瓶颈不是渲染提交，而是每帧同步重建 6 个地形块；其次是每帧重建批量物品 BVH 并对同一批物品重复解析/LOD 选择。

---

## 阶段 1：运行时热路径（已完成本批）

### 1.1 地形块生成：网格化采样 + 共享高度/群系权重

位置：
- `engine/include/neon/world/terrain_world.hpp`
- `engine/src/world/terrain_world.cpp`
- `engine/src/world/terrain_chunk.cpp`

改动：
- 新增 `TerrainWorld::HeightAndWeights(x, z, outWeights)`：一次气候/群系噪声同时返回高度和权重。
- `BuildTerrainChunkData` 在块外扩 1 格的 halo 网格上统一采样（`(cells+3)^2` 个点），
  顶点法线用网格中心差分求取，不再对每个顶点调用 `Normal()`（原先隐含 4 次额外 `Height()`）。
- 顶点 tint 直接复用同一次采样得到的群系权重，去掉逐顶点第二次 `Weights()`。
- 预分配 `indices` 容量；`TerrainStreamer::Update` 跨块复用 CPU 数据/顶点临时缓冲。

等价性：
- 顶点 `position.y` 仍等于 `world.Height(x, z)`（相邻块边的 1e-3 对齐测试保持）。
- 法线改为 1 格中心差分（原先 0.5 m）；法线长度与光照方向一致。已通过截图检查与
  `TerrainChunkMeshMatchesHeightAndHasSkirt` / `TerrainChunkAdjacentEdgesMatch`。

### 1.2 批量预剔除：移除每帧 BVH，改为内联 AABB 测试

位置：
- `engine/src/scene/systems/draw_system.cpp`
- `engine/include/neon/scene/systems/draw_system.hpp`

改动：
- 删除每帧 `drawBvh_.Insert(...)` + `QueryFrustum(...)` 预扫描（该扫描还会对每个可批量物品
  先 `ResolveOrSkip` + `SelectLodMesh` 一次，主循环再重复一次）。
- 主循环在批量分支内直接对物品 AABB 做与 `Renderer::DrawMesh` 相同的视锥测试；
  不可见时仍调用 `RecordShadowCaster` 保持 CSM 剔除集合不随镜头旋转跳变。
- 移除不再使用的 `drawBvh_ / bvhVisible_` 成员与头文件依赖。

### 1.3 排序与临时缓冲

- 两处 `std::stable_sort` 改为 `std::sort` + 显式索引 tie-break（等价稳定顺序，避免每帧分配 merge buffer）。
- 地形块构建临时数据跨块复用。

### 1.4 可观测性

- `DrawSystem::Draw` 内置 8 个分阶段计时（`draw.setup/terrainUpd/terrain/build/sort/shadow/batch/main/veg/2d`）。
- 编辑器 `--bench` 退出时输出 `BENCH-PROFILE`，无需附加采样 profiler 即可定位回归。

### 阶段 1 结果

| 指标 | 优化前 | 优化后 |
| --- | --- | --- |
| RV avgMs（180 帧，3 次运行） | 71.8–88.1 ms | **20.4–24.6 ms** |
| RV 稳态单帧 total | 65.2–71.5 ms | **13.6–14.5 ms** |
| `draw.terrainUpd` | 47.8 ms | **0.06–0.08 ms** |
| `draw.batch` | 4.2 ms | **0 ms**（并入 `draw.main` 内联测试） |
| `runtime.draw` | 59–67.5 ms | **9.1–10.4 ms** |
| FPS Demo avgMs | 6.15 ms | 6.18 ms（无回退，GPU 边界） |
| 单测 | 869 / 869 | 869 / 869 |

说明：RV 的 avg 仍包含开场逐块流式加载的尖峰；稳态帧已进入 ~70–100 FPS 区间。
地形块构建预算、LOD 规则、剔除可见集合均未改变。

---

## 阶段 2：渲染管线、架构与游戏性（本轮已做的部分）

### 2.1 阴影管线：逐级联裁剪 + 深度路径跳过排序

位置：`engine/src/gfx/shadow_system.cpp`、`engine/include/neon/gfx/shadow_system.hpp`

- `CasterKey` 保存每 caster 的世界 AABB；每个级联用 `Frustum::FromViewProjection(lightViewProj_[i])`
  做一次轻量 AABB 测试，只提交真正落在该级联光锥里的 caster。
  （蒙皮 casters 保留保守提交，避免骨骼把肢体带出静止 AABB 后丢影子。）
- 深度贴图路径（现代 GL）逐 texel 取最近表面，提交顺序无关，直接跳过
  “extent 分桶 + 光空间排序”的每级联排序；无深度回退路径仍保留原 painter 顺序。
- 结果：RV `draw.setup`（SetCamera 内含 CSM pass）从 2.5–3.7 ms 降到 **~1.0–1.9 ms**，
  180 帧 avg 从 20.4–24.6 ms 进一步降到 **14.6 ms**（本轮单次运行），稳态 **~8.4 ms**。
- 附带：`BuildCasterKeys` 每个模型只做一次 `TransformAABB`（原为 4 次）；阴影 dump 的
  `getenv` 提升为静态缓存；`post.composite / post.graph` 加入 Profiler 分解
  （RV 实测 CPU 提交仅 ~0.03 ms，主要耗时仍在 GPU/呈现）。

### 2.2b 绘制主循环小项

- `DrawSystem::Draw` 在 `hiddenEntities` / `entityHighlights` 为空时跳过逐 item 的红黑树
  查找（RV 场景两表常态为空，每帧省约 2×1400 次 map/set 查找）。
- `DrawSystem::Build` 的 `drawKeys_` 改为**增量维护**：只有确实有 draw item 死亡时才重建
  hash 索引，新增 item 在 append 点插入 key；稳态不再每帧 clear + 重新插入 ~1400 个
  `unordered_set` 节点（RV `draw.build` 约 0.8 → 0.5–0.8 ms，且无每帧节点分配）。
- `ScriptRuntime::Tick` 复用同一 `args` vector，并给每个 `ScriptInst` 缓存实体 handle
  table（`entityArg`），去掉每脚本每帧一次的 vector + Lua table 堆分配。
- `post.composite` / `post.graph` 阶段计时进入 `--bench` 的 `BENCH-PROFILE`。

### 2.3q MOBA 地图坐标重标定：真实防御塔基座 / 基地 / 队伍配色 / 泉水（projects/moba）

- **防御塔位置按地图真实石质基座重标定**（通过 GLB 贴图/顶点与顶视投影反算世界坐标）：
  - 蓝方：外塔 `(-5.1,-13.4)`、内塔 `(-0.5,-23.0)`、高地塔 `(0.3,-37.5)`（对应地图基地入口塔座）
  - 红方：外塔 `(2.9,11.6)`、内塔 `(-1.5,24.7)`、高地塔 `(-0.5,36.9)`
  - 每方由 2 塔改为 **外塔/内塔/高地塔 3 塔**，均落在 `sr_map.glb` 的圆形塔座上；
    NavBlock 同步更新，塔名层级显示为“外塔/内塔/高地塔”。
- **基地/泉水/兵营对齐真实基地石台**：基地（nexus）`z=±58`，出生泉水移到后方台阶高台 `z=±66`
  （站在符文圆台上），兵营位于 `z=±44`（高地塔与 nexus 之间）；小兵从泉水出发沿中路推进，
  `NavBlock` 随新坐标生成。
- **队伍配色修正**：新增 `tools/recolor_moba_team_assets.py`，重写 GLB 内嵌贴图的色相：
  `TurretBlue` 红色水晶→蓝色、`TurretRed`/`NexusRed`/`InhibitorRed` 绿色水晶→红色，
  蓝/红方防御塔与基地水晶不再反色。
- **LoL 机制补充**：己方泉水 5m 内每秒恢复 16% 最大生命/法力（单机与服务器侧）；新增
  防御塔摧毁计数（记分板底部显示“防御塔 蓝X:Y红”），塔毁播报带层级名称。
- 验证：standalone MOBA 820 / 1500 tick 自动对局 0 脚本错误；截图确认蓝方双塔与高地塔落在
  地图石质圆环塔座上、蓝色水晶配色正确、泉水符文台与基地/小兵行进正常；引擎单测 884/884。

### 2.3p 修复：MOBA 地图投射出大片未知阴影（projects/moba）

- 现象：对局中路面出现与附近物体对不上的大块锐边暗影（截图位于中路 Riven 附近）。
- 根因：`sr_map.glb` 把地形、岩壁与低模树冠合并为一个网格实体；场景默认
  `castShadow=true`，整张地图参与 CSM 阴影投射，低角度太阳（36° 仰角）把远处/高处
  树冠与岩壁拉成长达 ~1.4× 高度的多边形大阴影覆盖到中路。
- 修复：`moba.json` 的 `SummonersRift` 网格设置 `"castShadow": false`（仅作为接收面，
  保留贴图明暗），英雄/防御塔/小兵/野怪仍正常投射落地阴影；地图环境不再出现未知大阴影。
- 验证：standalone MOBA 820 tick 自动对局 0 脚本错误；截图确认空地/中路无异常阴影，
  单位与防御塔阴影仍贴合地面。

### 2.3o 修复：MOBA 人物/防御塔/地面指示器悬空（engine + projects/moba）

- 根因：`separateUnits()` 每帧统一调用 `SetPosition(u.ent, { x=px, y=0, z=pz })`，把
  `spawnHero/spawnStructure/spawnMinion/spawnNeutral` 以及移动逻辑里用 `groundY(x,z)` 烘焙出的
  真实地面高度全部覆盖回 `y=0`；而地图可行走面在 `y≈-1.3~-1.7`，所以所有单位、防御塔和小兵
  实际都被渲染在 `y=0`，整体悬空约 1.3m（小兵还叠了 bob 偏移）。
- 修复：`separateUnits` 改为 `groundY(px,pz) + bob`，单位/防御塔/小兵/野怪重新贴合烘焙地面。
- 同步修正所有依赖 `y=0/0.05` 平面假设的世界效果与交互：
  - 引擎 `HudSystem::GroundPickPlane` + `PickGround(x,y[,planeY])`；MOBA `groundPick` 对烘焙高度
    迭代求交（3 次），点击移动/技能瞄准在真实地形表面落点，不再偏向镜头一侧。
  - `DrawGroundDisc/Ring/Line` 新增可选尾参 `y`（默认 0.05 保持兼容）；MOBA `groundRing/groundLine`
    传入 `groundY()+0.05`，攻击范围/技能预警/回城法阵贴地。
  - 地面贴花 `spawnGroundDecal/Quad`、粒子 `fxRing/fxBurst/fxSlash`、投射物/拖尾/命中火花、
    AOE 爆发、升级/回城/信号粒子、`SpawnFloatText`、目标拾取 `WorldToScreen` 均叠加 `groundY`。
- 验证：MSVC Release 构建通过；单测 884/884；编辑器 smoke 0 FAIL；RV selftest 436 项 0 FAIL；
  standalone MOBA 820 tick 自动对局 0 脚本错误，出生点人物/防御塔与地面阴影贴合。

### 2.3n 修复：MOBA 地图与防御塔/基地位置错位（projects/moba）

- 根因：`5141b42c` 调整光照时误将 `moba.json` 中 `SummonersRift` 的 Y 轴 -45° 旋转变换清成单位四元数，
  而导航网格（`summoners_rift.navgrid.json`）与地面高度网格（`moba_ground.lua`，`bake_moba_ground.py` 的
  `YAW=-45°`）以及玩法坐标（蓝方 -Z / 红方 +Z 中路）都是按旋转后的地图烘焙的，导致视觉地图与碰撞/建筑错开 45°：
  出生点落在林地边缘、防御塔/基地不在石质基座上。
- 修复：恢复 `moba.json` 中地图实体旋转 `[0,-0.3826799988746643,0,0.9238799810409546]`（-45°），
  地图、地面高度、导航网格与基地/防御塔/野区坐标重新对齐；防御塔重新落在中路石质基座上。
- 相机朝向：`CAM.yaw` 由 135° 改为 45°，主视角下地图方块与屏幕轴对齐、蓝方基地在左下 / 红方基地在右上、
  中路由左下向右上延伸，方向与小地图一致（不再背对己方基地/与地图 180° 反向）。
- 顺带修正两个落在非可行走格上的坐标：蓝 BUFF 营地 `(-20,-34)→(-21,-35)`、草丛 `(-7,26)→(-6,26)`。
- 验证：standalone `neon_game` 820 tick 自动对局 0 脚本错误（1280×720 全分辨率截图）；出生点石质基地、
  中路两座防御塔均位于石质基座、蓝/红基地方向与小地图一致；其余 `moba_*` 预览场景原本即保留 -45° 旋转。

### 2.3m 本轮新增：MOBA 目标计时/小地图信号/防御塔警示/推荐出装/选人提示（projects/moba）

- 小地图交互：`左键`平移镜头、`G + 左键`或`右键`在小地图任意位置发出信号（联机走
  `moba_cmd` ping 广播）；小地图信号增加 3 秒 “!” 标记；野区/视野框/英雄头像保持。
- 目标与野区计时：新增 `objectiveStatus()` 统一读取巨龙/男爵存活与刷新倒计时；
  顶部比分条下方新增目标计时条（存活脉冲/倒计时/双方击杀数），小地图阵亡目标显示刷新倒计时，
  Tab 记分板底部汇总双方巨龙/男爵击杀数与下次刷新时间；击杀大龙/小龙时计入队伍统计并给出
  中央播报（区分己方/敌方）与击杀播报措辞。
- 防御塔仇恨警示：英雄被敌方防御塔锁定时，屏幕边缘出现呼吸式红色暗角，顶部显示
  “防御塔正在攻击你！”倒计时警示条（与 LoL 越塔提示一致）。
- 回城/召唤师技能反馈：回城引导期间英雄脚下出现蓝色法阵与扩散光圈、周身螺旋上升粒子，
  完成时蓝屏闪光 + 光环 + “回城完成”；闪现/治疗补充对应屏幕闪光，回城读条与地面法阵同步。
- 商店增强：新增“推荐”页签（按英雄定位给出出装顺序，带推荐角标并默认打开）；
  详情面板新增“购买”按钮（左键悬停物品后点击购买），保留点击图标购买与右键 60% 出售。
- 选人界面：新增红方 AI 对手预览卡（头像/英雄/定位/对线提示）、`R` 键与“随机英雄”按钮；
  悬停技能/被动图标显示名称、冷却/消耗与自动换行说明 tooltip。
- 验证：MSVC Release 构建通过；编辑器 MOBA 默认 820 帧自动对局 0 脚本错误；选人/对局 HUD/
  目标计时/防御塔警示/信号/回城/推荐商店/记分板截图检查通过；无引擎层改动。

### 2.3l 本轮新增：UI 图元能力 + MOBA 高仿 LoL HUD/选人/商店/结算（engine + projects/moba）

- 2D 脚本画布新增 `DrawSpriteUV`（图集裁切）、`DrawSpriteRounded` / `DrawSpriteCircle`
  （几何裁切圆角/圆形贴图，用于 LoL 圆形头像与技能图标）与 `DrawRingArc`（经验环/环形进度）；
  `DrawBatch2D` 新增纹理扇形批处理，继续复用同一 2D overlay 批次。
- MOBA 对局 HUD 全面重做：
  - 底部英雄控制台：圆形头像 + 经验环 + 等级徽章、带受伤残影/护盾的生命条与法力条、
    QWER 技能槽（冷却扇形压暗/倒计时、等级圆点、法力消耗、+ 加点按钮与悬停详情）、
    被动槽、召唤师技能 D/F、2×3 装备栏、金币/补刀/KDA/属性摘要、Buff 图标行（图集图标 + 剩余时间）、
    技能点提示与回城读条。
  - 顶部比分与计时、左上目标框（头像/血蓝条/距离/双抗）、LoL 风格世界血条（等级框、
    受伤拖尾、护盾、控制状态图标、防御塔锁定警示）、带英雄头像的击杀播报与中央大播报
    （第一滴血/击杀/阵亡/推塔/水晶）。
  - 小地图移至右下：圆形英雄头像 + 朝向环、建筑/小兵/野怪/草丛/信号、相机视野框，
    支持点击小地图平移镜头。
- 玩法/交互增强：新增召唤师技能 D=闪现、F=治疗（单机/服务器/客户端指令同步、AI 低血自动治疗、
  冷却广播）；商店重做（分类页签、右侧详情、已购装备、右键 60% 出售）；选人界面改为
  LoL 式英雄网格 + 大图/属性条/技能组预览 + 锁定按钮与倒计时；加载界面卡片化 + 轮换提示；
  Tab 记分板补全 KDA/补刀/金币/伤害/装备/属性；终局结算卡（EOD/EoG 统计）；
  HUD 点击不穿透、点击 + 加点与小地图点击平移均接入输入处理。
- 验证：单测 884/884；编辑器 smoke 0 失败；MOBA 选人/加载/对局 HUD/商店/记分板/胜负结算
  截图检查通过且无脚本错误；RV selftest 436 项 0 FAIL。

### 2.3k 本轮新增：HUD 视觉强化 + 文字垂直居中/默认自适应（engine + projects/rv）

- 2D 脚本画布新增 `DrawRectGradient` / `DrawRoundedRect` / `DrawRoundedRectOutline`
  三个图元（新增 `Draw2DCmd` Kind，`ScriptCanvas::Flush` 用三角形/圆角扇面细分实现，
  仍走同一 2D 批次）；支持渐变玻璃面板、圆角卡片与圆角描边。
- RV HUD 统一 `drawPanel` / `drawGaugeBar` / `drawRow` / `drawHotbarSlot` / `drawToast`：
  圆角玻璃面板 + 双层投影 + 顶部高光 + 金色角标；状态/进度条加分段刻度、渐变、末端高光与
  告警呼吸；交互提示 E 键帽滑入、toast 下滑淡入淡出、模态面板入场、小地图雷达环/房车光环、
  罗盘刻度带、物品条与生存警告胶囊、菜单行高亮与列表圆角化；`updateUiAnim(dt)` 驱动动画时钟。
- 修复文字垂直不居中根因：`DrawBatch2D::DrawText` 默认坐标统一为文字行顶部（与
  `Font::Measure` / 脚本画布一致），新增 `Font::MeasureInkVertical` 按真实字形墨迹做
  `centerY` 居中；RV `drawTextCentered` / `drawTextRight` 改为墨迹居中。
  `UiDocument` 的 Label/Button 改用墨迹居中并新增 `ui::FitFontSize` 默认自动缩放适配节点矩形；
  修复 `UiDocument::Layout` 记忆化未区分无字体 HitTest，导致 `width/height:auto` 文本首次 Draw
  仍使用 0 宽布局的问题。
- RV bench（180 帧，wet）：avg 13.02ms、稳态 total 7.03ms / scripts 1.30ms / draw.2d 0.53ms；
  引擎单测 884/884；RV selftest 436 项 0 FAIL；GL smoke 0 失败。

### 2.3j 本轮新增：房车游戏性/导航与生存反馈（projects/rv）

- 导航：`drawCompass` 泛化为驾驶/步行共用（原点/朝向/步行标记），新增 `compassMarkerX`
  方位投影；罗盘始终以绿色方块标出营地，步行时蓝色圆点标出房车，低油/低血沿用青色/红色三角，
  罗盘下方读出行车/步行到营地距离（步行同时显示到房车距离）。
- 地图：小地图营地绿色双环（超出范围贴边指向）；世界地图营地双环 + “安全区”标注，
  底部摘要显示当前距营地距离。
- 生存反馈：新增 `survivalAlertLines` / `drawSurvivalAlerts`，低血 / 口渴 / 饥饿 / 体力见底时
  在罗盘下方持续显示可执行提示（按背包实际物品直接给出 `[1]`水瓶、`[2]`罐头等数字快捷键）；
  `lowHealthHintText` 支持传入当前坐标按步行位置计算诊所距离；安全状态下早退不建表；
  有货运合同时低油量提示下移避免与追踪条文字重叠。
- 交互/快捷物品：`QUICK_ITEM_KEYS` / `QUICK_ITEM_BY_ID` 统一物品条、背包面板与 `handleQuickItem`
  键位，物品条显示 `[1]水x2`；驾驶中也可用 1-0 快捷吃喝；所有可交互目标均显示世界空间 `E` 标记。
- 自测新增 `compass marker projection` / `quick item keys` / `survival alerts`；
  项目自测 436 项 0 FAIL（help 面板 22/22 行布局仍适配 720p）。

### 2.3i 本轮新增：房车项目脚本热路径优化（projects/rv）

- `lc_scenery.lua` 野生动物/风车/营火动画降为 30Hz 累加 dt 更新（运动速度不变），
  可见性切换只在状态变化时调用 `SetVisible`；兔子/鹿/野鸭/蝴蝶的 `terrainHeight`
  采样缓存到 4Hz，消除每帧约 20+ 次地形高度查询；营火熄灭时早退。
- `lc_weather.lua` 雨滴/雾缕/萤火虫粒子复用参数表，避免每粒子构造 5 个临时表；
  `lc_flow.lua` 预缓存 timer/tick 累加器 key，`tick()` 不再每帧拼接字符串；
  `garage.lua` 仅在炮塔模块状态变化时更新 flow 变量。
- `lc_terrain.lua` 轮胎物理循环复用点/冲量/扭矩临时表与 4 轮结果数组，
  `tireRibStep` 在热路径复用内部三张表（自测调用仍返回独立表）。
- RV bench（180 帧，wet 驾驶起始）：稳态 `runtime.scripts` 1.86→1.29ms，
  avg 13.81→12.95ms，max 94.7→88.8ms；项目自测 0 FAIL。

### 2.3h 本轮新增：渲染热路径去分配 + AOI 网格重建优化

- `Renderer::ApplySceneUniforms` 点光/聚光/点阴影 uniform 名称改为静态表，消除每个
  program 每帧构造大量 `std::string` 的分配；`sceneUniformProgramStamps_` 改为按
  shader id 直接索引的 vector，draw 热路径不再查 `unordered_map`。
- `AoiGrid::Update` 用临时 vector + `stable_sort` 去重替代 `std::map` 节点分配，
  单元网格改用 `unordered_map` 存储；`InterestSet` 仍按固定偏移遍历保持输出顺序
  确定性。单测 884/884、编辑器 smoke 0 失败。

### 2.3g 本轮新增：网络 delta 快照（B13，协议 v8）

- 协议 v8 新增 `MsgSnapshotDelta{tick, baseTick, removedIds, entities}`：只发自
  `baseTick` 以来变化/新增的实体与离开兴趣集的 id（沿用实体量化 varint 编码）。
- 服务端 `Config::deltaSnapshots`（CLI `--delta-snapshots`，可靠快照模式下生效）为每个
  客户端维护 `lastSentState/lastSentSnapshotTick` 基线：首帧/基线缺失/超帧上限时回退
  完整（可分片）`MsgSnapshot`；只有发送成功/所有分片发送成功才推进基线，发送窗口满时
  不推进，保证重传/丢包下一条 delta 的基线仍与客户端一致。
- 客户端 `ClientSync::OnSnapshotDelta` 在已缓冲快照中找到 `baseTick` 合并 removed/
  changed 后按原 `OnSnapshot` 路径入队（过期/缺失基线直接忽略等待完整快照）；
  Player 消息分发与 `snapshotsReceived_` 计数接入。
- 新增协议往返、ClientSync 合并、服务端端到端 delta 三项单测：单测 884/884。

### 2.3f 本轮新增：音频总线音量实时生效 + Profiler 槽位扩展

- `MixVoice` 记录 busIndex 与 baseVolume（不含总线/主音量），`MiniAudioBackend`
  在每个混音回调 `UpdateVoiceMixLocked` 统一重算所有 voice 的 bus/master gain 及
  3D 距离/声像：运行中调用 `SetBusVolume` 会立即影响已在播放的 SFX/音乐/3D 音效。
- `Profiler::kMaxSlots` 16 → 32，避免新增 draw/post scope 在繁忙帧被丢弃。
- 构建与全量单测通过（881/881，随后 delta 批次 884/884）。

### 2.3e 本轮新增：Vulkan 多命令缓冲异步提交 + 稠密句柄表

- 每帧分配 96 个 command buffer + 对应 fence：目标切换时 `BindTarget` 结束当前
  command buffer 后用 `SubmitQueueAsync` 提交（保留 progress semaphore 链），CPU
  不再等待每条 mid-frame submission 的 fence，直接切到下一 command buffer；
  所有异步 fence 在下一帧起始统一等待，池耗尽/需要同步的路径（回读、销毁）回退等待。
- `programs_` / `meshes_` / `textures_` 从 `unordered_map` 换成按 id 索引的 dense
  vector 表（显式 alive 标记），热路径 draw/texture/program 查找变为直接索引。
- Vulkan RV bench（180 帧）：avg 42→24.6ms，稳态 total 12.7ms、draw.setup 2.67ms、
  draw.main 4.93ms、post.graph 0.19ms、BENCH-GPU scene 9.45ms post 0.86ms；
  Vulkan smoke 0 失败。

### 2.3d 本轮新增：Vulkan 帧内缓冲上传批处理 + 网格销毁延迟 + 地形层 shader 补齐

- `Renderer::BeginFrame` 转发 `backend_->BeginFrame()`；Vulkan `inAppFrame_` 期间
  `CreateDeviceBuffer` 改用当前帧 command buffer：数据写入 per-frame host scratch ring，
  `vkCmdCopyBuffer` + `transfer→vertex-input` barrier 原地记录，取消每缓冲
  `vkQueueSubmit + fence wait`；帧外/scratch 满时回退原同步上传。
- `DestroyMesh` / `UpdateMeshVertices` 不再 `vkDeviceWaitIdle`：旧 VBO/IBO 进入
  deferred 列表，下一帧 fence 完成后统一释放，减少地形流式换块卡顿。
- 缓存 `VkPhysicalDeviceMemoryProperties`（`FindMemoryType` 不再每次分配查询驱动）。
- `gen_vk_shaders.ps1` 补 `lit_terrain_layers` 变体并重新生成 `vk_shaders.hpp`，
  Vulkan 启动不再报缺 SPIR-V。
- Vulkan RV bench（180 帧）稳态 `draw.terrainUpd=0.06ms`、`draw.main=6.56ms`、
  `BENCH-GPU scene=13.91ms post=1.84ms`；单测 881/881、GL smoke 0 失败、Vulkan smoke 0 失败。

### 2.3c 本轮新增：文档 UI 按键焦点导航 + 按下/聚焦视觉

- `UiDocument` 新增按下态/聚焦态绘制：按钮按下时填充变暗+边框提亮，聚焦时 3px 焦点环；
  `DocumentUiSystem` 追踪点击按下态并同步焦点。
- `IUiSystem` 新增可选 `MoveFocus(delta)` / `ActivateFocused()` / `Focused()`（默认不支持），
  `DocumentUiSystem` 按文档顺序遍历可见 Button（隐藏子树跳过）循环移动焦点，
  `ActivateFocused` 走与点击相同的 `Clicked` 锁存/`ConsumeClicks` 语义。
- 新增 `UiDocumentFocusNavigation` 单测：单测 881/881；编辑器 smoke 0 失败。

### 2.3b 本轮新增：3D 音频监听者追踪

- `audio.hpp` 抽出 `ComputeSpatialMix(pos, listenerPos, listenerForward)` 共享空间混音
  数学（1/(1+d²) 衰减 + 监听者右轴声像），`IAudioBackend::UpdateListener` 默认 no-op。
- `MixVoice` 增加空间追踪字段（源位置、基础音量）；`MiniAudioBackend` 在每个混音回调
  按当前监听者重算所有 3D voice 的音量与声像，`Play3D` 同时记录初始监听者状态。
- `PlayerApp` 接入 `setAudioListener` 回调并在 `OnUpdate` 每帧用相机位置/朝向更新监听者。
- 新增 `AudioSpatialMixTracking` 单测：单测 880/880；编辑器 smoke 0 失败。

### 2.3a 本轮新增：快照实体量化 + 变长编码（B13 带宽）

- 协议 v7：`MsgSnapshot` 实体不再固定 8B id + 4×f32（24B）：id 相对上一实体做
  zigzag varint 增量；x/y/z 以 1e5 定点、yaw 以 1e6 定点量化后 zigzag varint 编码
  （误差 ≤5e-6 / ≤5e-7，满足 1e-5 游戏精度，NaN 归零、越界饱和），典型实体降到
  ~10–18 字节；解码保留最大 10 字节 varint 上限防畸形输入。
- 服务端碎片化估算按新最坏情况 32B/实体更新，保持超帧上限分片不丢包。
- 新增 `ProtocolSnapshotQuantizedCompact` 单测（32 实体帧 < 旧格式 3/4 + 往返精度）：
  单测 879/879（连续两次）；编辑器 smoke 0 失败。

### 2.2z 本轮新增：流式 BGM 解码 + 测试稳定性修复

- `IAudioBackend::PlayMusicStreamFromMemory`（默认返回 false 兼容旧后端）：
  `MiniAudioBackend` 用 `ma_decoder_init_memory` + 44.1kHz mono s16 输出配置在音频回调中
  按 buffer 增量解码（循环时 seek 回 0），与普通 voice 混音后统一过主总线效果链；
  `PlayMusic`/`StopAll`/`Shutdown` 会停止流；`PlayerApp` 打包/散装音频读取优先
  流式 BGM，失败回退预解码 `SoundFx` 路径。
- 修复 `test_profiler.cpp` 的悬空指针 flake：`FindSample` 之前返回 `Ring()` 临时
  vector 内元素地址，改为拷贝 sample；连续 5 次全量单测 878/878 通过，编辑器 smoke 0 失败。

### 2.2y 本轮新增：Vulkan GPU 显存查询 + uniform 脏值/快照缓存（对等 GL）

- `VkBackend::GpuMemory()`：启用 `VK_EXT_memory_budget`（设备支持时）并汇总
  device-local heap 的 budget/usage，编辑器 GPU 显存面板在 Vulkan 后端有真实数据；
  不支持时回退为 device-local heap 总容量。
- Vulkan uniform setter 先比较旧值再写入（矩阵转置到栈临时缓冲比较），未变化不置脏；
  `PrepareDraw` 在 uniform 块未变化时复用上一份 UBO snapshot offset，跳过 7.9KB
  UBO memcpy；帧起始失效缓存。
- Vulkan 配置编译通过；`--backend vulkan --smoke-test 120` 0 失败；RV bench
  `BENCH-GPU scene=42.83ms post=2.45ms`。

### 2.2x 本轮新增：主场景 RT 生命周期全面纳入 RenderTargetCache（C4 续）

- HDR 颜色、MSAA、resolved depth、velocity 四个主场景 RT 也迁移到
  `transientTargets_`（`kTargetHdr/HdrMsaa/HdrDepth/Velocity`），删除对应成员字段；
  `RebuildHdrTargets` 改为描述符声明式 Acquire：尺寸/渲染比例/MSAA 变化自动销毁重建，
  MSAA 关闭或 TAA 关闭时 Release；失败路径统一释放。
- `DestroyHdrTargets` 仅做各 key Release + postGraph Destroy，不再手写 target 清理。
- 单测 878/878（重跑一次确认 profiler 计时测试非确定性波动）；编辑器 smoke 0 失败。

### 2.2w 本轮新增：网络登录 HMAC-SHA256 挑战应答 + 防重放（D3）

- 新增 `neon/net/auth.hpp/.cpp`：纯 C++ SHA-256 / HMAC-SHA256、常量时间比较、
  登录规范消息与标签生成/校验（RFC 4231 向量单测覆盖）。
- 协议 v6：`MsgLogin` 追加 `authTag`/`authNonce`，新增 `MsgAuthChallenge{nonce}`；
  服务端 `Config::authSecret` 非空时强制挑战应答：每次下发一次性 nonce（30s 过期），
  校验 HMAC 成功即消费 nonce，重放捕获的响应被拒绝；空 secret 保持匿名登录兼容。
- 服务端/客户端 CLI 新增 `--auth-secret S`；`neon_server --auth-secret` 与
  `neon_game --auth-secret` 自动完成挑战应答。
- 新增 4 项单测（HMAC 向量、标签校验、协议往返、服务端错误密钥+重放拒绝）：
  单测 878/878；编辑器 smoke 0 失败。

### 2.2v 本轮新增：音频主总线效果链 + 2D 定点声道

- `mixer.hpp` 新增 `MixEffectParams` / `MixEffectProcessor`：主总线可选一阶低通 +
  交叉反馈延迟混响（默认参数逐位直通），纯 CPU 可单测。
- `IAudioBackend` 新增 `Play2D(sound, pan, volume)` 与 `SetMasterEffect/MasterEffect`
  （默认 no-op 兼容旧后端）；`MiniAudioBackend` 实现固定声像 2D 播放与主总线效果链，
  `Mix` 回调在立体声混音后串接效果处理器。
- 新增低通衰减与混响衰减 2 项单测：单测 874/874。

### 2.2u 本轮新增：Vulkan 异步 GPU 计时（与 GL 对等）

- `VkBackend` 实现 `SupportsGpuTiming / GpuTimerBegin / GpuTimerEnd / GpuTimerLastMs`：
  每个 in-flight Frame 持有 `VkQueryPool`（64 个 timestamp query），Begin/End 用
  `TOP_OF_PIPE` / `BOTTOM_OF_PIPE` 写入时间戳，帧起始 fence 等待后异步 harvest 上一帧结果
  并按物理设备 `timestampPeriod` 换算 ms，不引入额外 GPU stall。
- 设备创建时检查所选队列族 `timestampValidBits`（不支持时自动禁用，返回 -1）。
- 新增独立 Vulkan 配置（`build-msvc-vk`，`NEON_ENABLE_VULKAN=ON`）编译通过；
  `neon_editor --backend vulkan` smoke 0 失败；RV bench 输出 `BENCH-GPU scene=41.77ms post=1.64ms`。

### 2.2t 本轮新增：RenderTargetCache + FrameGraph 执行计划缓存（C4 部分）

- 新增 `RenderTargetCache`（`neon/gfx/render_target_cache.hpp/.cpp`）：以稳定整数 key
  声明式管理辅助 RT（描述符 = 宽高/浮点/MSAA/深度），首次使用创建、描述符变化自动
  销毁+重建并回报 `recreated`，`BeginFrame` 自动回收连续两帧未使用的 target（保留一帧
  宽限以支持跨帧采样，如平面反射/折射 grab）；支持 `Get/ColorTexture/Release/DestroyAll`。
- Renderer 的平面水体反射目标与不透明场景颜色 grab 迁移到 `transientTargets_`，
  删除手写 `reflectionRT_/reflectionTex_/reflectionW_/reflectionH_` 与
  `sceneColorCopy_/sceneColorTex_/sceneColorW_/sceneColorH_` 及 Shutdown 手工释放。
- `FrameGraph::Execute` 缓存拓扑排序与每资源最后使用索引：`AddPass`/`SetPassEnabled`
  递增版本号，仅结构变化时重算；每帧不再重建依赖图/执行顺序。
- 新增 3 项单测（缓存生命周期/回收、描述符变化/深度目标、计划缓存与开关切换）：
  单测 872/872；编辑器 smoke 0 失败；RV bench `draw.setup=0.99ms draw.main=2.12ms`。

### 2.2s 本轮新增：性能面板阶段时间线

- 编辑器性能面板在阶段耗时表下方新增 scope 选择器 + 时间线曲线（最近 120 帧），
  与“复制报告 / 重置采样”共同构成 profiler 时间线雏形。
- 单测 869/869、编辑器 smoke 0 失败。

### 2.2r 本轮新增：网络每帧收包上限（D3 部分）

- `GameServer::PumpNetwork` 与 `PlayerApp::PumpNetwork` 每帧最多处理 512 个 UDP 数据报，
  其余留在 socket 缓冲区后续帧继续排空；洪水包不再能把整帧模拟/渲染卡死。
- 单测 869/869 通过（后续继续：会话鉴权 / HMAC 防重放 / 快照量化）。

### 2.2q 本轮新增：Vulkan uniform 查找缓存 + UI 悬停反馈

- Vulkan 后端 `FindUniformCached`：64 槽 thread-local 直映缓存（FNV-1a 哈希 +
  名称副本），`SetUniform*` 与 texture-set 检查不再逐次对 `kUniformOffsets`
  做线性 `strcmp`；临时数组元素名同样安全。
- `UiDocument` 支持悬停态：`DocumentUiSystem::Update` 每 tick 解析指针命中的 Button
  祖先并调用 `SetHovered`；`UiDocument::Draw` 对悬停按钮做轻微提亮填充 + 描边。
- 单测 869/869、编辑器 smoke 0 失败。

### 2.2p 本轮新增：CMake 模块化拆分

- `CMakeLists.txt` 从 900+ 行收敛为 66 行的入口：顶层选项 + 按依赖顺序 `include`
  5 个模块 + MinGW runtime DLL 复制。
- 新增 `cmake/Engine.cmake`（三层引擎目标）、`cmake/Shaders.cmake`（Vulkan/GL shader 生成）、
  `cmake/RuntimeModules.cmake`（平台/音频/Jolt/game/ImGui/Lua/QuickJS）、
  `cmake/ServerEditor.cmake`（服务端/编辑器）、`cmake/Tests.cmake`（测试目标）。
- 所有 target 名称、选项与链接关系保持不变；CMake 重新 configure 与构建通过。

### 2.2o 本轮新增：Lua 参数推送快路径 + 相机编辑撤销

- `LuaHost::PushValue` 增加标量快路径（Nil/Number/Bool/String）与扁平表快路径
  （实体 handle `{id,gen}`、纯标量 var 表）：不再为每个参数构造
  `unordered_set` 环检测集合，也不再为标量参数预留 2000 级 Lua 栈。
- Inspector 相机“正交尺寸 / 画面比例”接入 `EditPropertyCommand` 撤销栈。
- 单测 869/869、编辑器 smoke 0 失败。

### 2.2n 本轮新增：灯光/环境编辑撤销覆盖

- `EditLightCommand` / `EditEnvironmentCommand`：inspector 在“光源”和“环境 / 天空盒”
  区域渲染前抓取组件快照，渲染后比较并推入撤销栈；同一区域连续拖动通过 `Merge`
  合并为一个撤销步骤（覆盖类型、方向、强度、颜色、雾、曝光、HDRI 路径等全部控件）。
- 单测 869/869、编辑器 smoke 0 失败。

### 2.2m 本轮新增：Profiler 环形缓冲 O(1) 写入

- `Profiler` 内部改为真正的环形缓冲（`head_` + 计数），满 512 帧后 `PushSample`
  直接覆盖最旧样本，不再每帧 `erase(begin)` memmove 整个 ring。
- 新增 `Recent(n)` 返回最近 n 帧的时间顺序快照；编辑器性能面板改用 `Recent(120)`，
  不再复制完整 512 样本。`Ring()` 保留为兼容的时间顺序快照接口。
- 单测 869/869 通过。

### 2.2l 本轮新增：分脚本耗时诊断

- `ScriptRuntime::Tick` 为每个 `ScriptInst` 记录最近一次 `on_update` 耗时与 0.9/0.1 EMA；
  `GameRuntime::Scripts()` 暴露实例列表，编辑器上下文新增 `playScriptTimings` 回调。
- 编辑器性能面板新增“脚本耗时（EMA，前 8）”表，按脚本路径聚合排序，
  可直接区分慢 Lua 脚本与引擎调用开销。
- 单测 869/869、编辑器 smoke 0 失败。

### 2.2k 本轮新增：GPU 计时查询

- `IRenderBackend` 新增可选 GPU 计时接口（`SupportsGpuTiming / GpuTimerBegin /
  GpuTimerEnd / GpuTimerLastMs`），并提供 RAII `GpuTimerScope`；Vulkan/无支持后端保持 no-op。
- GL 后端用 `GL_TIME_ELAPSED` 查询对象 + 3 槽环形异步回读（不阻塞管线）实现，
  在 Shutdown 时销毁 query。
- 插桩范围：`gpu.scene`（`DrawSystem::Draw`）与 `gpu.post`（`CompositeSceneToBackbuffer`）。
- 编辑器性能面板显示 GPU 场景/后处理耗时；`--bench` 退出输出 `BENCH-GPU`。
- RV 实测：**GPU scene ≈ 5.2 ms，GPU post ≈ 0.28 ms**（此前只有 CPU 提交时间，无法区分 GPU 成本）。

### 2.2j 本轮新增：ECS 结构版本驱动增量建表

- `ecs::World` 新增 `StructureVersion()`，在 Create/Destroy/Clear 与组件 Add/Remove
  时递增；`DrawSystem::Build` 仅在结构版本变化时执行死项清理与
  SceneMesh/Sprite/Tilemap/Decal 视图重扫，稳态帧 `draw.build` 进一步降到 **约 0.42 ms**。
- 最新 RV 180 帧 bench：avg **12.89 ms**、稳态 **约 7.7 ms**；单测 869/869。

### 2.2i 本轮新增：完整性修复与资产质量

- **编辑器 smoke 全绿**：修复 11 个失败——插件发现只扫一层导致 `plugins/examples/asset_vault`
  不可见（现支持一层嵌套）、脚本列表 smoke 假定最后一个实体干净（现选空脚本实体）、
  项目切换后资产目录为绝对路径而 smoke 只接受相对路径。
- **BC1 压缩纹理 mipmap**：`CreateTextureCompressed` 上传后生成 mip 链并使用
  trilinear 过滤；若驱动不支持压缩格式 GenerateMipmap 则回退 base-level linear。
- **材质 Key 单一来源**：`SameMaterial` 与 `MaterialHash` 统一放在
  `game_runtime_priv.hpp`，`draw_system` 的批量材质缓存直接调用 `MaterialHash`，
  删除 `game_runtime.cpp` 中未使用的重复 `SameMaterial`。
- 编辑器 smoke `--smoke-test 240`：**exit 0 / 0 FAIL**；单测 869/869。

### 2.2h 本轮新增：GL uniform 值缓存

- GL `Program::UniformSlot` 增加最近上传值缓存（float/vec2/vec3/vec4/int/mat4）；
  连续 draw 设置相同 uniform 值时跳过 `glUniform*` 调用。
- 缓存按 program+slot 存储，随 `DestroyShader` 清空；`UseShader` 切换无需失效。
- 最新 RV 180 帧 bench：avg **13.16 ms**、稳态 **7.33 ms**；`draw.main` **约 2.0 ms**；
  单测 869/869。

### 2.2g 本轮新增：Profiler 名称驻留零分配

- `core/profiler.cpp` 的 `InternProfileName` 索引改为 `unordered_map<string_view, size_t>`
  （键指向稳定 deque 字符串），`AddTiming` 每帧十余次 scope 查找不再构造临时 `std::string`
  （作用域名普遍超过 SSO，此前每次都会堆分配）。
- 编辑器性能面板新增“复制报告 / 重置采样”：导出最近 120 帧的 `Profiler::Report` 到剪贴板，
  或清空采样重新记录。

### 2.2f 本轮新增：绘制 scratch 复用 + 编辑器能力

- `DrawSystem::Draw` 的 HUD anchor 列表与蒙皮 pose cache 改为成员 scratch（`anchorEnts_ /
  poseCache_`），避免每帧 `reserve(draws_.size())` 与 map 重新构造成堆分配。
- 编辑器性能面板新增 **阶段耗时表**（最近 120 帧的 `Profiler` scope：平均 / 峰值 / 最近 ms，
  按平均耗时排序），可直接看到 `runtime.tick/scripts`、`draw.setup/build/main`、`post.*`。
- 编辑器新增 **F 聚焦选中实体**（`FocusSelected`）：透视视图设置 orbit target/distance，
  正交视图同步设置 `orthoSize`，并写入日志；播放模式与文本输入时不触发。
- 编辑器资产面板新增 **名称搜索框**（大小写不敏感子串匹配，同时过滤列表/网格视图，
  与类型页签 AND 组合）。
- 最新 RV 180 帧 bench：avg **14.37 ms**、稳态 **7.33 ms**；`draw.build` ~0.53 ms。

### 2.2e 本轮新增：uniform 扁平缓存 + 动画绑定缓存

- GL `Program` 的 uniform location 缓存从 `unordered_map<string,int>` 改为
  open-addressing 扁平表（FNV-1a 哈希 + 空槽探测，负载 >0.7 时翻倍），
  `GetUniformLocation` 不再做 thread-local string 拷贝 / 节点跳转；
  每 draw 约 30 次 uniform 绑定因此走更短路径。
- `AnimationSystem::State` 缓存 `ModelBinding*`（`unordered_map` 节点指针在 rehash 后
  仍稳定），`Tick` 不再为每个动画实体做一次 `bindings_.find(key)`。
- 最新 RV 180 帧 bench：avg **13.9–14.3 ms**、稳态单帧 **7.56 ms**；
  `draw.main` 约 2.1–2.25 ms；单测 869/869。

### 2.2d 本轮新增：GL 句柄表与批量键缓存

- `gl_backend.cpp` 的 `shaders_` / `textures_` 从 `unordered_map` 改为按 handle 索引的
  dense vector：`UseShader`、`GetUniformLocation`（每 draw ~30 次）、`BindTexture`
  （每 draw ~8 次）不再做 hash 查找；`DestroyShader/DestroyTexture` 置空槽位以保持
  handle 语义不变。
- `DrawItem` 缓存批量相关材质的 64-bit hash（材质 resolve 后固定），每帧只混入
  mesh VAO；批量查找不再逐 item 重算 17 个材质字段。
- 最新 RV 180 帧 bench：avg **14.36 ms**、稳态 **约 8.7 ms**；
  `draw.build` ~0.55 ms，`draw.main` 约 2.6–3.2 ms；单测 869/869。

### 2.2c 本轮新增（继续优化）

- `drawKeys_` 增量维护 + 脚本参数缓冲复用（见上）。
- RV 最新 180 帧 bench：avg **14.4 ms**、稳态单帧 **8.0–9.0 ms**；
  `draw.build` 约 0.5–0.8 ms，`runtime.scripts` 约 1.6 ms；单测 869/869。

### 2.2 渲染提交与代码结构

- `Renderer::RecordShadowCasters(caster, material)`：合并三处重复的 CSM/SSAO caster
  记录逻辑（`DrawMesh / DrawSkinnedMesh / DrawMeshInstanced`），并保留
  “先记录 caster、再做主相机视锥剔除”的语义。
- 新增 `engine/src/gfx/renderer_overlay.cpp`：把 2D 立即模式转发、文字/billboard、
  视口映射、调试线框与拖尾（trail）从 2800 行的 `renderer.cpp` 拆出；
  renderer 仍是同一 facade/同一私有状态，纯机械拆分，无行为变化。
- 新增 `engine/src/gfx/renderer_material.cpp`：把 `ApplyMaterial` / `ApplySceneUniforms`
  （逐 draw 材质与场景 uniform 绑定）从 `renderer.cpp` 拆出，renderer.cpp 只保留
  pass 编排、RT 生命周期与后处理入口。
- `DrawMeshInstanced` 的前到后排序改用 `std::sort`（等距实例可互换，省去稳定排序缓冲）。

### 2.3 FPS 游戏性（`projects/fps/assets/scripts/game.lua`）

- **跳跃手感**：增加 0.12s 跳跃缓冲、0.10s coyote time、松键提前截断上升速度
  （可变跳高）；不再依赖按住空格连跳。
- **拾取物**：4.8m 内磁吸靠近玩家；击杀掉落改为“按当前血量/备弹缺口加权”
  （低血量优先医疗、低备弹优先弹药），避免满状态掉落废拾取。
- **霰弹枪命中反馈**：多弹丸伤害逐弹立即结算，但命中音效、粒子、伤害飘字
  合并为一次触发（显示总伤害），不再一发 8 个重叠加成音和 8 个飘字。
- **开镜 / 冲刺 FOV**：`cameraFov` GameVar 接入 FPS 相机；开镜平滑收窄
  （步枪 50°、狙击 38°），冲刺平滑拉到 74°，默认 65°。
- **波次节奏**：清空当前已出场敌人后立即结算 `WAVE CLEAR +100×N`（世界飘字 + 分数），
  并把下一波等待压缩到最多 3 秒，不再让玩家清场后干等原始 16–56 秒间隔。
- **动画同步快路径**：`DrawSystem::Build` 在 `AnimationSystem` 没有任何状态时跳过
  逐 draw 的 `SceneAnimOverride` 同步（避免无效 hash 查找）。
- **视觉反馈与画面**：敌人出生加入余烬粒子 + 闪光预警（重甲/Boss 更明显）；
  爆头伤害飘字走暴击色；拾取医疗/弹药弹出 `+25 HP` / `+AMMO`；新增 `cameraRoll`
  相机横移倾角（冲刺/横移时最大 ±1.2°，开镜抑制）；第一人称补光从冷蓝改为暖中性，
  与场景和战术 UI 色温一致。

### 2.4 后续架构项（待排期）

优先级沿用 `docs/TODO.md`：
1. `C4 Renderer 拆分 + render graph` 的剩余部分：pass 描述与 RT 生命周期自动化（caster helper 已先抽）。
2. `C9 UI 四轨收敛`：文档 UI / 立即模式 / 控件树共享文本测量与主题来源。
3. `C7 脚本绑定注册表驱动`：减少 Lua/JS/反射三处重复的 native 声明。
4. `C5 字符串 key 句柄化`：从 GameVars / 冷却表等热路径开始。
5. `C8 线程基建收口`：parallel / async_loader / log 共用任务图。

验收方式：每项先给出 profile/规模指标，再改结构；保持 869 个单测与 FPS/RV 两个 bench 不回退。

---

## 阶段 3：构建与工程效率（本批已开始）

已完成：
- `neon_editor_common`、`neon_editor_lib`、`neon_tests` 接入已有 `NEON_LAYER_PCH`
  （仅标准库头，不改编译选项/语义），减少编辑器与测试的重复解析。
- 引擎/编辑器/测试目标维持按层拆分（`neon_core → neon_gfx → neon_scene → neon_engine` facade）。

后续：
- 将 `CMakeLists.txt` 按模块拆为 `add_subdirectory`（C12），保持现有 target 名称与链接关系不变。
- 增量构建基线：记录全量与单文件改动后的构建时长（MSVC Release）。
- CI 增加 MinGW + sanitizer 任务与 `--bench` 阈值的软门禁（D5）。
