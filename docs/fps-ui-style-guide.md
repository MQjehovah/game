# NeonOps — FPS UI 视觉规范

参考基调：《光华行动 / CAMPUS OPS》主菜单。目标不是复刻，而是抽出可复用的
“战术终端”语言：低饱和暖黑底、米白信息层、橄榄/沙色强调、极细描边、无圆角、
大字号标题 + 小型大写标签，用版式而不是发光效果建立层级。

适用文件：

- `projects/fps/assets/ui/main_menu.ui.json`
- `projects/fps/assets/ui/loadout.ui.json`
- `projects/fps/assets/ui/game_hud.ui.json`
- `projects/fps/assets/scripts/menu.lua`
- `projects/fps/assets/scripts/loadout.lua`
- `projects/fps/assets/scripts/game.lua`（Lua 直接绘制的准星 / 小地图 / 连杀等）

---

## 1. 设计关键词

| 关键词 | 落地方式 |
| --- | --- |
| 战术终端 | 等宽感的全大写小标签、编号 `01 / 02`、分隔线、状态读数 |
| 低饱和 | 只允许暖黑、米白、橄榄沙色、警示红四种色相 |
| 信息优先 | 标题 44→26→18→13→10 的明确层级，不用花哨边框 |
| 硬边 | 直角、1px 面板线、2px 按钮线、3px 强调条 |
| 留白 | 8px 网格；面板内边距 16/20；栏目间距 32 |
| 状态色 | 选中=深橄榄底 + 沙色左条；危险=暗红底 + 红褐线 |

禁止：霓虹青、蓝紫渐变、圆角卡片、发光外阴影、彩色进度条彩虹、居中大段正文。

---

## 2. 色彩 Token

引擎颜色是 0–1 浮点，下表同时给出 hex 与可直接写入 UI JSON 的浮点值。

| Token | Hex | RGB 0–1 | 用途 |
| --- | --- | --- | --- |
| `ink-000` | `#0B0C09` | `0.043, 0.047, 0.035` | 全屏底色 |
| `ink-050` | `#10110D` | `0.063, 0.067, 0.051` | 顶栏 / 底栏 |
| `ink-100` | `#161710` | `0.086, 0.090, 0.063` | 低层卡片 |
| `ink-200` | `#1D1E16` | `0.114, 0.118, 0.086` | 主面板（建议 alpha 0.82–0.92） |
| `ink-300` | `#27281E` | `0.153, 0.157, 0.118` | 次级按钮 / 悬停底 |
| `ink-400` | `#34352A` | `0.204, 0.208, 0.165` | 选中底 / 输入框 |
| `line-weak` | `#E8E6DD @ 14%` | `0.910, 0.902, 0.867, 0.14` | 面板 1px 外框、分隔线 |
| `line-mid` | `#E8E6DD @ 30%` | `0.910, 0.902, 0.867, 0.30` | 次级按钮 2px 框 |
| `line-strong` | `#E8E6DD @ 55%` | `0.910, 0.902, 0.867, 0.55` | 焦点框、主面板边界 |
| `text-hi` | `#F2F0E6` | `0.949, 0.941, 0.902` | 标题、主数值 |
| `text-mid` | `#B9B8AB` | `0.725, 0.722, 0.671` | 正文、元信息 |
| `text-low` | `#949685` | `0.580, 0.584, 0.525` | 说明、脚注、禁用 |
| `accent` | `#CFC596` | `0.812, 0.773, 0.588` | 强调条、 eyebrow、选中边框 |
| `accent-dim` | `#8F8965` | `0.561, 0.537, 0.396` | 次级强调、进度条 |
| `accent-ink` | `#1A1B14` | `0.102, 0.106, 0.078` | 浅色底上的文字（当前 UI 系统按钮文字固定白色，尽量不用浅底按钮） |
| `success` | `#8FA36B` | `0.561, 0.639, 0.420` | 完成、系统正常、生命高 |
| `alert` | `#C8553D` | `0.784, 0.333, 0.239` | 失败、低血量、敌人 |
| `alert-dim` | `#5A271E` | `0.353, 0.153, 0.118` | 危险按钮底 |
| `selected` | `#4A4A33` | `0.290, 0.290, 0.200` | 列表选中底（白字可读） |

规则：

- 一屏最多一个高饱和色块；`alert` 只用于失败/低血量/敌人，不做装饰。
- 半透明只用于覆盖层和 HUD，菜单主面板 alpha ≥ 0.82。
- 进度条统一 `accent`；只有生命条在低血量时切 `alert`。

---

## 3. 字体与字号

运行时字体是系统中文字体（Windows 微软雅黑）。不使用额外字体文件。

| 角色 | 字号 | 字重（近似） | 用法 |
| --- | --- | --- | --- |
| Display | 40–44 | Bold | 页面主标题 `MULTIPLAYER` / `PAUSED` |
| H1 | 28–32 | Bold | 卡片主标题、武器名、任务名 |
| H2 | 22–26 | Bold | 区块标题、弹药读数 |
| H3 | 16–18 | Semibold | 按钮、列表项 |
| Body | 13–15 | Regular | 描述、设置项 |
| Small | 11–12 | Regular | 元信息、状态 |
| Micro | 9–10 | Regular | eyebrow、栏目名、键位提示、脚注 |

规则：

- Micro 标签一律全大写；英文文案优先，中文只用于说明文档。
- 主标题与数值用 `text-hi`；说明用 `text-mid`；脚注用 `text-low`。
- 不模拟字间距（引擎不支持 tracking），用全大写 + 短词建立“终端感”。
- 一行正文尽量 ≤ 44 字符；超出就拆行或缩短文案。

---

## 4. 版式与间距

- 设计基准：`1280 × 720`，高度固定 720，宽度随窗口比例变化。
- 安全边距：左右 40，顶部 20，底部 16。
- 栅格：8px；常用 `8 / 12 / 16 / 20 / 24 / 32 / 40`。
- 顶栏高 68；底栏高 44–56；主内容从 y=96 开始。
- 两栏：左栏 x=40、宽 728；右栏 x=800、宽 440；栏间距 32。
- 面板内边距：16（紧凑）/ 20（标准）/ 28（模态）。
- 分隔线 1px；强调条 3px；按钮描边 2px。
- 阴影、圆角、渐变一律为 0。

---

## 5. 组件规范

### 5.1 面板 Panel

- 填充 `ink-200`，alpha 0.82–0.92；描边 `line-weak` 1px。
- 重要面板可用 `line-strong`，但不要超过一屏两个。
- 禁止给面板加 2px 以上边框；按钮才用 2px。
- 面板标题结构：`— CURRENT LOADOUT / PRIMARY`（Micro + accent）→ 主标题 → 1px 分隔线。

### 5.2 强调条 Accent Bar

- 3px 宽，贴在选中卡片左侧，高度 100%。
- 或 2px 高，贴在模态卡片顶部。
- 颜色 `accent`；不得同时使用左右两条。

### 5.3 按钮 Button（引擎固定：文字白色、文字居中、描边 2px）

| 变体 | 底色 | 描边 | 适用 |
| --- | --- | --- | --- |
| Primary | `selected` / `ink-400` | `accent` | 出发、继续、恢复 |
| Secondary | `ink-300` | `line-mid` | 设置、返回、重开 |
| Danger | `alert-dim` | `alert` | 退出到主菜单、放弃任务 |
| Keycap | `ink-200` | `line-weak` | `ESC` / `LMB` / `ENTER` 提示 |

- 主按钮高度 52–56；次按钮 44–48；键帽 20–24。
- 主按钮文字 18–22；次按钮 15–18。
- 选中态（列表/分段）：`selected` 底 + 左侧 3px accent 条 + 白字。
- Hover / Pressed：引擎当前不暴露 hover，文档先定义目标态——
  hover 底色 `ink-400`、描边 `line-strong`；pressed 底色 `ink-500`、整体下移 1px。
- Disabled：整体 alpha 0.4，禁止描边高亮。

### 5.4 列表项 / 模式卡

- 结构：编号 + 类别（Micro）→ 标题（28）→ 元信息（11）→ 描述（12）→ 右侧动作按钮。
- 高度 108–136；卡片之间间距 16。
- 选中卡：底色 `ink-300`，左 3px accent；未选中卡：`ink-200` + `line-weak`。
- 不要在卡片里放多个竞争性按钮；一张卡只留一个主动作。

### 5.5 数据行 Stat Row

- 左：Micro 标签 `DAMAGE`；右：数值（H2 或 Small）。
- 行高 34；行间 1px 分隔线可选。
- 数值右对齐，单位用小写/大写统一（`140 M`，`30 RND`）。

### 5.6 进度条 Bar

- 轨道由引擎固定为近黑；填充色由节点 `color` 控制。
- 高度 5–7；不要圆角；右端不加速率光效。
- 统一 `accent`；生命条 > 30% 用 `text-hi`，≤ 30% 用 `alert`。

### 5.7 键位提示 Keycap

- 20–24 高，1px `line-weak`，内部 9–10 号字。
- 形式：键帽 + 右侧动作词，如 `[ESC] QUIT`、`[LMB] SELECT`。
- 底部一排最多 3 组，避免变成说明书。

### 5.8 模态 Modal

- 全屏遮罩：`ink-000` alpha 0.72–0.80。
- 卡片：宽 440–600，`ink-200` alpha 0.97，`line-strong`，顶部 2px accent 条。
- 结构：eyebrow → 大标题 → 副标题 → 分隔线 → 按钮组 → 底部按键提示。
- 危险模态顶部条改 `alert`；成功模态改 `success`。

### 5.9 HUD

- 放弃左上角大信息框；改为四角分布：
  - 左上：任务、波次、分数（透明容器 + 1px 下划线，不加大底板）。
  - 左下：生命（深色底板 300×86，含 6px 血条）。
  - 右下：弹药（276×86，数值右对齐，30 号字）。
  - 右上：小地图（Lua 绘制，170×170，1px 线框 + 沙色玩家点）。
- 准星：米白细线 + 中心沙色点；开镜时缩短间隙。
- 敌人血条：暗色轨道 + `alert` 填充；名字米白 11–13。
- 连杀/命中：`accent`；受击/低血：`alert`。禁止回到青色。

---

## 6. 页面落地

### 6.1 主菜单 `main_menu.ui.json`

- 顶栏：Logo + `MISSION / ARMORY / INTEL / SETTINGS`（当前页 `MISSION` 高亮 + 下划线），右侧 `LOCAL SESSION`。
- 左栏：eyebrow `— MULTIPLAYER / OPERATIONS` → 标题 `COMBAT OPERATIONS`（44）→ 副标题 → 1px 分隔线。
  - `01 / CAMPAIGN` 模式卡：`PERIMETER BREACH` + 元信息 + 描述 + `DEPLOY`（节点 `Start`）。
  - `02 / SYSTEM` 模式卡：`SETTINGS` + 元信息 + `CONFIGURE`（节点 `OptionsBtn`）。
  - `FIELD MANUAL` 信息卡：移动 / 战斗 / 系统三列键位说明。
- 右栏：`CURRENT LOADOUT`（动态武器名/定位/伤害/弹匣/射程）、
  `NEXT OPERATION`（任务名 + 最高分 + 威胁等级）、`SYSTEM STATUS`（构建号/存档）。
- 底栏：`[ESC] QUIT`、`[LMB] SELECT`、右侧 `READY // ALL SYSTEMS NOMINAL`。
- 背景（`menu.lua on_render`）：暖黑底、右栏 64px 网点/网格（alpha 0.03）、
  右下的超大幽灵字 `NEONOPS`（alpha 0.035）、左栏纵向暗带。

### 6.2 装备页 `loadout.ui.json`

- 顶栏：`— ARMORY / LOADOUT` + `LOADOUT`（30）+ `BACK`（节点 `BackLoadout`）。
- 左：`PRIMARY WEAPON` 列表（4 项，`Pick_*`），选中项 `selected` 底 + 3px 标记（`Mark_*`）。
- 中：保留 3D 转台展示，不放任何 UI。
- 右：`WEAPON PLATFORM`，武器名 26、定位 accent、描述、四条属性条、
  `MODE / RELOAD / PELLETS` 读数、`NEXT: <MISSION>`（节点 `MissionLabel`）。
- 底：`DEPLOY` 主按钮（节点 `Deploy`）+ 键位提示。
- 动态文本节点保持原名：`WeaponName / WeaponRole / WeaponDesc / DamageLabel /
  RateLabel / MagLabel / RangeLabel / DamageBar / RateBar / MagBar / RangeBar /
  ModeLabel / ReloadLabel / PelletsLabel / BestScoreLabel / MissionLabel`。

### 6.3 HUD / 暂停 / 结算 `game_hud.ui.json`

- 节点名保持不变，避免破坏 `game.lua`：
  `Hud / HealthLabel / HealthBar / AmmoLabel / WeaponLabel / ScoreLabel /
  WaveLabel / ObjectiveLabel / PauseMenu / Resume / RestartLevel /
  ChangeLoadout / QuitToMenu / GameOverPanel / FinalScoreLabel / Retry /
  GameOverMenu / VictoryPanel / VictoryScoreLabel / NextLevel / VictoryMenu`。
- `PauseMenu / GameOverPanel / VictoryPanel` 改为“全屏容器 + 遮罩 + 卡片”结构。
- HUD 文本改为短、硬、全大写：`SCORE 0`、`WAVE 1 / 3`、
  `<MISSION> // HOSTILES 12`。
- 生命值 ≤ 30% 时，`game.lua` 用 `UISetColor` 把 `HealthBar` 与 `HealthLabel`
  切到 `alert`。

---

## 7. 引擎约束与实现约定

当前 UI 文档系统（`engine/src/ui/document.cpp`）：

1. **Label 水平居中**。需要左对齐时，使用 `"width": "auto"` + `"left"`：
   auto 宽度=文本自然宽度，居中即等于左对齐。
2. **右对齐**：`"width": "auto"` + `"right"`，不要同时写 `left`。
3. **Button 文字固定白色且居中**，`color` 只作用于背景；因此主按钮用深底+沙色描边，
   不要用浅沙色底（白字不可读）。
4. 面板描边固定 1px；按钮描边固定 2px；无圆角/渐变/阴影/tracking。
5. 动态节点只改 `text / fill / color / visible`，不要用脚本改位置。
6. `UISetText` / `UISetVisible` 会让布局失效并在下一帧重新测量 auto 尺寸，
   因此动态文本可以安全使用 `width:auto` + `left/right`。
7. 需要“选中标记”时，增加独立 3px 面板（如 `Mark_rifle`），用
   `UISetVisible` 切换，而不是试图在脚本里移动节点。
   - 文字排版默认行为：Label/Button 按真实字形墨迹水平+垂直居中，文本超出节点矩形时
     自动缩小字号（`FitFontSize`）；HitTest 不会再用无字体布局覆盖 Draw 的 auto 尺寸结果。
8. 所有交互节点名保持与脚本一致；新增装饰节点不得覆盖按钮命中区域。
9. `bar` 的轨道色由 `document.cpp` 固定为深蓝黑；如需完全中性，需后续扩展
   UI 文档字段（当前只在装备页低强度出现，不影响主视觉）。

---

## 8. 状态与动效

- 菜单切换：不做整页淡入；用 1–2 帧硬切，符合终端气质。
- 卡片选中：accent 条 + 底色变化即可，不加缩放。
- 数字变化（分数、弹药）：允许 80–120ms 的轻微上浮/变色，不做滚动数字。
- 低血警示：1Hz 呼吸的 `alert` 边框，幅度 ≤ 8% alpha；不要整屏红闪。
- 受击反馈：屏幕四角 4 个短角标闪一下，优先于全屏红晕。

---

## 9. 验收清单

- [ ] 1280×720 下无文字溢出、无按钮重叠、右栏贴右边缘。
- [ ] 21:9 下顶栏/底栏通栏，左右栏仍保持 40px 安全边距。
- [ ] 所有原有交互节点名存在且可点击：`Start / OptionsBtn / Back / Sens* /
      Music* / Sfx* / Deploy / BackLoadout / Pick_* / Resume / RestartLevel /
      ChangeLoadout / QuitToMenu / Retry / GameOverMenu / NextLevel / VictoryMenu`。
- [ ] 动态文本仍可被 `UISetText` 更新；生命条/属性条仍可被 `UISetFill` 更新。
- [ ] 选中列表项有可见标记；低血量生命条变红。
- [ ] 全屏截图无霓虹青残留（除 3D 场景本身）。
- [ ] 中英文混排不破版；按钮文案不超过按钮宽度。
