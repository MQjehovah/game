# NeonOps

一个面向“可上线规模”展示的第一人称射击游戏样例，不是功能验证 demo。它把引擎的数据驱动、UI、输入映射、音频、存档、场景切换、投射物、敌人生成、HUD 和完整游戏流程串成一条可验收的产品切片。

## 游戏循环

- 主菜单：开始任务、设置（鼠标灵敏度、音乐、音效）、持久化到 `save.json`
- 准备场景（Loadout）：`START MISSION` 后先进入军械准备舱，职业化 UI 展示武器数据与玩法定位；
  1-4 / Q / A-D 切换主武器，转台实时旋转展示所选枪械模型，`DEPLOY` 带着选择进入任务
  （暂停菜单也可 `CHANGE LOADOUT`，通关后进入下一关前同样会回到准备场景）
- 三个关卡：`Perimeter Breach` -> `Sector Hold` -> `Command Core`，各配昼夜主题氛围
  （黎明 / 黄昏 / 夜战 + 四角信标塔点光 + 围墙），由场景 `environment.useAtmosphere` 驱动
- 武器系统：突击步枪 / 战术 SMG / 霰弹枪 / 狙击枪，弹药、换弹、散布、射速、伤害均由 `assets/data/weapons.json` 驱动；
  第一人称模型由 `tools/gen_fps_models.py` 程序生成，走写实军械风格：AR 系机匣 + M-LOK 护木 + LPVO、微冲消音器 + 折叠托、
  泵动霰弹枪 + 散热护罩 + 侧挂弹架、栓动狙击枪 + 重型枪管 + 大型瞄镜 + 两脚架；材质区分哑光铝、磷化钢、聚合物、FDE、黄铜与镜片，
  倒角机加工边、皮卡汀尼齿、弹匣底板等细节；每把枪的弹匣/备弹独立保存，切换武器不会补满子弹
- 第一人称手部 IK：`game.lua` 用双骨骼解析 IK 驱动上臂/前臂，左右手分别锁定枪械握把与护木/前握把；
  支持武器摆动滞后、呼吸/行走摇摆、落地缓冲、开镜过渡、后坐力抬枪、换弹时副手抓弹匣、切枪抬枪动画
  与近景补光；手部与手臂模型同样由 `tools/gen_fps_models.py` 生成
- 敌人系统：无人机 / 炮台 / 重型单位 / 自爆 Sapper / 精英 Juggernaut，属性由 `assets/data/enemies.json` 驱动；低模机器人军团（`enemy_*.obj`：四旋翼无人机、双管哨炮、自爆球、双足重甲、攻城 Juggernaut）
- 敌人 AI：群体分离（不堆叠）、绕掩体转向、朝向玩家；炮台三连发点射并转向瞄准；Boss 35% 血量狂暴（提速 + 射速加快）
- 波次导演：`assets/data/levels.json` 定义每关掩体（科技箱 + 护墩混排）、敌人生成节奏（最终关有 Boss 波）
- 打击感：枪口点光 + 曳光弹、爆头判定 ×2 伤害、命中伤害飘字、命中/受击反馈音、连杀 COMBO 倍率、击杀粒子/浮字
- 拾取物：敌人概率掉落医疗包 / 弹药箱（程序化模型）
- 暂停、重开、任务失败、通关、主菜单返回
- 最高分和设置持久化

## 操作

- WASD / 方向键：移动
- 鼠标：视角（右键瞄准）
- 左键：射击
- R：换弹
- 1/2/3/4 或 Q：切换武器（Q 循环并从最后一把回绕到第一把）
- Space：跳跃
- Shift：冲刺
- P：暂停（结算界面按 Enter 重开 / 继续）
- 准备场景：1-4 / Q / A-D 选择武器，Enter 或 `DEPLOY` 出发，P 返回主菜单

## 运行

```bat
.\build\neon_editor.exe --project projects\fps
```

在编辑器里如果直接按播放，会从主菜单场景开始；点击 `START MISSION` 进入准备场景，选好武器后 `DEPLOY` 进入第一关。若只想直接验证射击，先打开 `assets/scenes/level_01.json`，再按 `F5` 播放；只想验证准备场景，打开 `assets/scenes/loadout.json` 按 `F5`。

> 枪口随视角俯仰、手部 IK 依赖当前引擎的 `SetLook` 绑定。若日志出现
> `engine build lacks SetLook; ...`，说明运行的是旧引擎二进制，请用仓库当前源码重新构建
> `neon_editor` / `neon_game`；旧构建会自动退化为只水平旋转、不显示手臂。

打包运行（上线路径）：

```bat
.\build\neon_editor.exe --package projects\fps build\fps_out
.\build\fps_out\neon_game.exe --pack build\fps_out\game.pack
```

打包后的游戏是完整可玩切片：miniaudio 音频（全部音效/音乐随 pack 经 VFS 内存解码）、主菜单/HUD/暂停/结算 UI、三关波次、最高分存档均可用。命令行冒烟验证：

```bat
.\build\fps_out\neon_game.exe --pack build\fps_out\game.pack --smoke-test 300
.\build\fps_out\neon_game.exe --pack build\fps_out\game.pack --screenshot menu.png 90
```

## 音频

`assets/audio/*.wav` 为 16-bit PCM（44.1 kHz 由加载器统一重采样）。`tools/gen_fps_sfx.py`
可再生成程序合成的 shoot/click/wave/win 四个音效；替换为录音素材时保持同名即可。
打包播放由 `neon_game` 内置音频后端驱动（`ResolveSfx`：VFS → 磁盘兜底 → 缓存）。

## 美术资产管线

敌人/武器/掩体/拾取物模型与地面/墙面纹理均由脚本程序化生成（可再生成、可整批替换）：

```bat
python tools\gen_fps_models.py     &REM projects/fps/assets/models/*.obj + .mtl
python tools\gen_fps_textures.py   &REM projects/fps/assets/textures/*.png
python tools\update_fps_scenes.py  &REM 三关场景：纹理/围墙/信标塔/主题氛围
```

模型为低多边形 OBJ+MTL 多材质（每部件 Kd 颜色，加载器平面着色）。地面单位模型
脚底创作在 y=-1（实体生成于 y=1，脚底贴地）；飞行单位以原点为体心。
第一人称枪械枪口朝 -Z、握把靠近原点；手臂段是沿 -Z 的单位长度管体（脚本用
`SetScale` 的 Z 分量拉伸到 IK 解出的骨长），手掌以握把为中心造型。
换真实美术资产时保持文件名与朝向（muzzle/-Z、模型正面 +Z）即可无缝替换。

## UI 视觉规范

战术终端风格（暖黑 + 米白 + 橄榄沙色）的配色 token、字号层级、组件规则、
页面落地与验收清单见 [`docs/fps-ui-style-guide.md`](../../docs/fps-ui-style-guide.md)。

## 结构

- `assets/scenes/menu.json`：主菜单场景
- `assets/scenes/loadout.json`：军械准备舱（转台展示 + 换枪）
- `assets/scenes/level_01.json` 等：三个关卡场景
- `assets/scripts/menu.lua`：菜单、设置、存档
- `assets/scripts/loadout.lua`：准备场景、武器选择、转台展示、部署
- `assets/scripts/game.lua`：FPS 核心玩法、双骨骼手部 IK 与第一人称动画
- `assets/data/*.json`：武器（含握把/枪口/后坐力参数）、敌人、关卡数据
- `assets/ui/*.ui.json`：菜单、准备场景、HUD、暂停、结算界面
- `assets/prefabs/*.json`：敌人、掩体、拾取物、武器、手臂/手掌预制体
