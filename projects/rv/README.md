# Nomad Caravan（房车生存）

第一人称房车生存模拟，改造自原《Last Caravan》俯视网格沙盒。

## 核心循环

```
搜刮公路地点 / 湖边钓鱼 → 带回食材、水、咖啡、种子、材料
        ↓
车里做饭、煮咖啡、喝水、睡觉、种菜、修车
        ↓
第一人称自由摆放家具（B）→ 上路（T）→ 发现下一个地点
        ↓
天气/昼夜变化；夜里偶发零散感染者（低强度威胁，不强制撤离）
```

## 操作

| 按键 | 作用 |
|---|---|
| W A S D | 第一人称移动（A/D 横移） |
| 鼠标 | 视角 |
| Shift | 疾跑 |
| E | 交互：搜物资箱 / 用家具 / 钓鱼 / 篝火烤鱼 / 驾驶房车 |
| 左键 | 有感染者时射击；靠近物资箱时搜索；摆放模式下放置家具 |
| B | 进入/退出**第一人称自由摆放** |
| T | 在房车旁上路 |
| 空格 | 驾驶时停车 |
| C | 驾驶席 / 追逐视角 |
| M | 公路地图 |
| 1-0 | 快速使用物品（驾驶/步行可用；摆放模式下切换家具） |
| I | 打开/关闭背包面板（物品、效果、材料） |
| F5 / F9 | 保存 / 读取（`saves/layout.json`） |

### 自由摆放模式（B）

- 准星对准车内地面/车顶，显示家具预览（绿=可放，红=冲突/越界/材料不足）。
- 左键放置，右键或 `X` 拆除准星指向的家具。
- `R` 每次旋转 15°，`滚轮`/`1-0` 切换家具，`Tab` 切换地板/车顶。
- `B` 或 `E` 退出。家具不再吸附网格，位置/角度按准星自由摆放。

## 导航与即时提示

- **驾驶/步行罗盘**：顶部刻度带显示 N/E/S/W 与货运目标（金色）；绿色方块始终标出营地，
  蓝色圆点标出步行时的房车方位，低油量时青色三角指向最近加油站、低血时红色三角指向诊所；
  罗盘下方直接读出行车/步行到营地的距离（步行时同时显示到房车距离）。
- **关键生存警告**：生命 <30%、口渴/饥饿 <20%、体力 <15% 时在罗盘下方持续提示，
  有可用物品会直接给出快捷键（如 `[1]` 瓶装水、`[2]` 罐头、`[3]` 热饭），
  低血提示按当前位置计算到诊所的距离（`survivalAlertLines` / `compassMarkerX`）。
- **快捷物品条**：屏幕底部随身物资带数字键标记 `[1]水x2`；驾驶中也可按 `1-0` 快捷吃喝。
- **交互定位**：所有可交互目标（家具、物资箱、笔记、邮箱、油泵、房车等）靠近时
  都会在画面中显示圆点与 `E` 标记，而不仅是家具/钓鱼/篝火。
- **小地图/世界地图**：营地用绿色双环标出（小地图超出范围时贴边指向，世界地图标注“安全区”），
  世界地图底部显示当前距营地距离。
- 自检 `compass marker projection` / `quick item keys` / `survival alerts` / `help layout`。
- **HUD 视觉**：圆角玻璃面板 + 双层投影/顶部高光/金色角标；状态与进度条带分段刻度、渐变、
  末端高光与告警呼吸；交互提示带 E 键帽滑入、toast 下滑淡入淡出、菜单行高亮与入场动画；
  小地图雷达环/房车呼吸光环；文字按真实字形墨迹垂直居中（CJK/拉丁混排一致），长文本默认
  按可用宽度自动缩放（`ui::FitFontSize`）。

## 生存系统

- **生命 / 饥饿 / 口渴 / 体力 / 卫生**：随时间衰减；饿/渴归零会掉血。
- **背包面板（I）**：显示食物/水/材料数量与效果，数字键快速使用；种子/咖啡豆/修理包需去对应家具；物品超过 9 种时自动切两栏并压缩行高，720p 下不会溢出（`inventoryPanelLayout`）；截图 `start_mode=invall`，自检 `inventory layout`。
- **做饭**：灶台打开配方菜单：`1` 热饭（生食材+水）、`2` 鱼汤（烤鱼+水）、`3` 大餐（热饭+生食材+水）、`4` 浆果酱（野浆果 x3 + 水）、`5` 浆果炖肉（生食材 + 野浆果 x2 + 水，吃下回暖 40 分钟）。
- **喝水**：水槽（水箱或瓶装水）；水箱低于 10% 时会提示补水
  （营地免费、雨天接雨、风车取水，`waterLowText`）；自检 `low water hint`。
- **咖啡**：咖啡机（咖啡豆 + 水 + 电）→ 热咖啡，恢复体力并暖和 20 分钟（`warm coffee`）。
- **睡觉**：床边按 `E` 打开床铺菜单：`1` 睡到早上 07:00（恢复最多，弹晨报），
  `2` 小睡 2 小时（少量恢复、不弹晨报，适合等天气/等截止），
  `3` 睡到傍晚 19:00（为夜间跑单/夜间加成调整作息）；车内舒适度
  （床/取暖器/电视等）会额外提高恢复量（`comfortSleepBonus`，最多 +15%）；
  截图 `start_mode=bedmenu`，自检 `comfort sleep bonus` / `nap in bed` /
  `sleep until evening`。
- **种植**：种植箱播种 → 浇水/等待 → 收获生食材；雨天生长 ×1.25、
  雪天 ×0.5（`plantGrowthScale`），天气也会影响收成节奏；
  自检 `weather plant growth`。
- **洗漱**：卫生间消耗水，恢复卫生与少量体力。卫生 <20 会提示洗漱，
  长期太脏会轻微掉血，且睡眠恢复只按 `hygieneEnergyFactor`（脏到 0 只剩 60%）；
  自检 `hygiene effect`。
- **修车/升级**：工作台打开菜单：`1` 车体、`2` 引擎、`3` 轮胎、`4` 电瓶、`5` 货架、`6` 鱼竿、`7` 制作修理包、`8` 制作防雨篷布、`9` 升级水箱、`0` 升级油箱、`A` 升级车体装甲；零件修满后，引擎/轮胎/货架/鱼竿/水箱/油箱/装甲可继续升级 Lv1–3（引擎每级 +4% 性能/-2% 油耗、货架每级 +300kg 载重上限、鱼竿每级 +7% 上钩率/+4cm 尺寸、水箱每级 +30L、油箱每级 +10L、装甲每级 -15% 碰撞耐久损失），消耗金属/电子件/布料/木材；修理包消耗金属 2 + 布料 1，防雨篷布消耗金属 2 + 布料 3（带在身上可保护易碎货不受雨水，自检 `tarp protects cargo` / `armor damage scale`）。
- **现场维修（R）**：在房车旁按 `R` 消耗 1 个修理包，修复当前最差的部件
  （车体/引擎/轮胎/电瓶，+35）；若修的是轮胎会同时充气并清除爆胎，
  适合野外爆胎/过热后应急，不必一路龟速回营地；
  **爆胎时若背包里有备胎，会优先直接换备胎**（不消耗修理包；备胎可从
  仓库/加油站搜到）；自检 `field repair` / `spare tire`。
- **油/水补给**：在营地停靠免费补满油/水；在废弃加油站加油按油量缺口收金属
  （每 15L 1 金属，至少 1；跑单越多老顾客折扣越低，熟客 -5% / 可靠 -10% /
  老手 -15% / 传奇 -20%，`fuelLoyaltyDiscount`），金属不足则不加油并提示，
  水箱仍免费补满；
  低胎压时停靠还会花 1 金属把轮胎充回 2.4bar 并清除爆胎；
  最差部件 <70% 时停靠还会按缺失收金属快速维修 +25%（`serviceRepairAtGasstop`）；
  机油与快速维修也享受同一套老顾客折扣（`discountedServiceCost`）；
  加油站旁有一台**自动售货机**，走近按 `E` 花 1 金属买一份食物/水
  （`buyVendingSnack`）；联机时客机按 `E` 由服务端购买；
  自检 `gas station refuel cost` / `fuel loyalty discount` /
  `service loyalty discount` / `tire air service` / `gas station repair` /
  `vending machine`。
- **浑浊水净化**：水塘边按 `Q` 取 2 份浑浊水，回营地篝火按 `E` 打开烹饪菜单，
  自选烤鱼/鱼汤/煮水/浆果炖肉/热饭/热咖啡/烟熏鱼/全部烹饪
  （`campfireRecipeList`，材料不足的条目变暗，菜单键位随条目数自动显示 1-N）；
  选“全部烹饪”会把背包里的生鱼和生食材一次性做熟，每份耗 10 分钟燃料；
  1 份浑水换 **+15L** 净水；
  若同时有生食材和 2 份野浆果，可炖成 `浆果炖肉`（饥饿 -50、回暖 40 分钟）；
  生水不能直接喝（`raw water blocked`，会提示去篝火煮沸且不消耗）；
  没有食材但有咖啡豆 + 15L 净水时，篝火还能煮一壶热咖啡（无电也能提神保暖）；
  烤鱼 x1 + 20L 水可煮成**鱼汤**（饥饿 -35、口渴 -20）；
  生鱼 x2 可熏成**烟熏鱼**（耗 20 分钟燃料），不会腐败，适合长途储备；
  联机时客机走近篝火按 `E` 由服务端自动烹饪（`campfire_cook`）；
  截图 `start_mode=campfiremenu`，自检 `dirty water purification` /
  `raw water blocked` / `campfire menu` / `campfire soup` /
  `campfire smoked fish` / `campfire cook all` / `campfire roasts food` /
  `campfire stew` / `campfire coffee`。
- **野浆果丛**：营地附近有 4 丛浆果，农场与湖边营地各 1 丛；靠近按 `E` 采到
  2 份野浆果（可直接吃，饥饿 -12 / 口渴 -4）；采完约 12 秒再生，
  是早期稳定的食物来源；联机时客机按 `V` 采集（服务端权威）；
  自检 `berry bushes` / `nearest berry bush`。
- **燃油罐**：搜刮能捡到燃油罐，走到房车旁按 `E` 加注 10L（油箱满时不会浪费，
  自动退回背包）；长途跑单前多囤两罐；自检 `fuel can refuel`。
- **睡醒晨报**：在床上睡觉后弹出 5s 晨报卡（天数、天气/预报、油量、累计货运单数、
  今日目标进度、笔记收集进度与机油寿命），把“睡一觉→新的一天”变成有反馈的循环；
  在**营地**睡觉额外回血（+14，野外 +8）并提高体力恢复；
  篝火燃着时睡觉再 +5% 恢复并获得 120 分钟保暖（`campfire sleep`）；
  晨报标题显示“营地清晨”；自检 `morning report` / `camp rest bonus` /
  `campfire sleep`，截图 `start_mode=morning`。
- **旅行日志（J）**：把完成/超时/放弃货运、里程碑、钓鱼纪录、首次探索等事件
  记成带“第 N 天 HH:MM”的日志，最多保留 30 条并随存档保存；
  按 `J` 打开/关闭面板，用颜色区分事件类型；顶部摘要显示天数、货运、里程、
  钓鱼、探索、笔记与连送（`journalSummaryText`）；
  自检 `journey log` / `journal summary`，截图 `start_mode=journal`。
- **车辆保养（O）**：打开保养面板，一屏查看车体/引擎/轮胎/电瓶/机油/冷却液/
  水温/刹车热量/清洁度的状态（异常项变红），并列出四轮胎压、胎温、磨损与维护建议，
  底部还会给出加油站下一次服务的金属花费（含机油/冷却液/充气/洗车，
  `maintenanceCostText`），以及当前老顾客折扣文案（`loyaltyStatusText`）；
  任一系统异常时顶部状态条会显示 `保养!`（`maintenanceWarningActive`）；
  截图 `start_mode=maintview`，自检 `maintenance panel` / `maintenance cost` /
  `maintenance warning`。
- **车身积灰/洗车**：行驶时按里程积灰（泥泞 ×3、泥土 ×1.8、碎石 ×1.6、
  雨天 ×1.3，`dirtGainPerMeter`），最高让油耗 +4%（`dirtFuelScale`）；
  积灰 ≥60% 时加油站停靠花 1 金属洗车，营地停靠花 5L 水洗车
  （`serviceWashAtGasstop` / `washAtCampWithWater`）；驾驶 HUD 与保养面板显示
  `清洁 x%`，积灰 ≥80% 时弹一次洗车提示（`dirtWarningText`）；
  自检 `vehicle dirt` / `dirt warning`。
- **生食材会腐败**：`rawfood` / `rawfish` 累计 2 游戏天（约 16 现实分钟）会整批放坏；
  通电冰箱（`powerOk()`）把腐败速度降到 1/3（约 48 分钟），雪天低温再减半。
  剩 25% 时会提示“快坏了”，提醒及时做饭；
  自检 `raw food spoilage` / `snow preserves food`。
- **钓鱼**：走到水塘边按 `E` 抛竿，等 5–9 秒；不要走动，否则收线。钓到的是**生鱼**，回营地篝火按 `E` 烤成烤鱼。鱼种按权重抽取（鲫鱼/鲤鱼/鲶鱼/白鲢/鳊鱼/黑鱼/狗鱼/鲟鱼，夜间鳗鱼、雪天冰鱼），尺寸 12–110cm；≥55cm 多给一条，破个人纪录会提示“新纪录!”，纪录与累计条数随存档保存，并显示在世界地图底部（`钓鱼纪录 63cm · 12 条`）。搜索能捡到**鱼饵**，抛竿时自动消耗 1 个：必上钩、尺寸 +10cm 且多给一条；工作台第 6 项可升级**鱼竿**（每级上钩率 +7%、尺寸 +4cm）。每个水塘都有**木栈桥**（桥板/立柱/桥头小凳），站桥上抛竿上钩率 +10%、尺寸 +4cm；雨天 +8% 上钩、尺寸 +3cm，晨昏（05–07 / 17–19 点）再 +6%、+2cm，深夜（21–05 点）−10%；鱼种还有天气/时段偏好：雨天和夜间鲶鱼、黑鱼更活跃，晴天鲫鱼、鳊鱼略多（`fishWeight`）；首次钓到 ≥60cm 大鱼会一次性奖励金属+5、鱼饵+2（`bigFishRewardDone`，随存档保存）；截图 `start_mode=pondview`，自检 `fishing docks` / `dock fishing` / `fishing conditions` / `fish weather preferences` / `fish roster` / `conditional fish species` / `fish species records` / `big fish reward`。各鱼种的最大尺寸与累计条数都会记录（随存档保存），地图底部显示最大鱼种。
- **咬钩收线**：抛竿倒计时结束后进入 **1.2s 咬钩窗口**，按 `E` 收线可稳定上钩；
  抛竿时水面出现浮漂（上下浮动），咬钩时收起浮漂、溅起水花并浮字“咬钩!”，
  错过窗口仍按原概率结算，走动会惊跑鱼；自检 `fishing bite window` /
  `fishing bobber`。
- **湖边鱼笼**：在水塘边按 `Z` 消耗金属 2 + 木材 1 放鱼笼（岸边会出现可见的
  小鱼笼实体），约 60 游戏分钟后回来按 `Z` 收 2 条生鱼；收鱼时若背包有鱼饵，
  会自动消耗 1 个并多收 1 条（共 3 条）；
  捕鱼期间交互提示会显示进度；小地图/世界地图会标出鱼笼位置，
  成熟时青色高亮 `鱼笼（可收）`；截图 `start_mode=trapmap`，
  自检 `pond trap` / `trap bait bonus`。
- **鱼类图鉴（K）**：按 `K` 打开图鉴，列出全部鱼种的纪录尺寸、累计条数、
  尺寸区间与未发现状态，并显示总体纪录；鳗鱼标注「夜间」、冰鱼标注「雪天」
  （`fishSpeciesHint`），面板高度随鱼种数量自动调整；首次钓到某鱼种会写入旅行日志；
  集齐全部鱼种会一次性奖励金属+8、电子件+3、鱼饵+3（状态随存档保存）；
  截图 `start_mode=fishbook`，自检 `fish encyclopedia` / `fish book hints` /
  `first catch journal` / `fish collection reward`。
- **操作说明（P）**：按 `P` 打开四栏说明（驾驶 / 步行营地 / 界面 / 工作台）
  和生存提示，`P`/`E` 关闭；已覆盖新增按键（O 保养、A 装甲、4 小睡、
  篝火烹饪菜单）；两栏按内容自动累计高度，章节不再互相覆盖
  （`helpPanelLayout`）；新玩家不必记全部按键；截图 `start_mode=help`，
  自检 `help sections` / `help layout`。
- **首次进入提示**：没有存档的新旅程会在顶部横幅下方显示 12 秒
  “P 操作说明 · J 旅行日志 · K 鱼类图鉴 · M 地图”，降低上手门槛；
  截图 `start_mode=newgame`。
- **天气**：晴 / 阴 / 雨 / 雾 / 雪，随游戏时间变化；雨雾雪天驾驶极速下降，雨天有 3D 雨丝、太阳能降到 25%、水箱缓慢接雨水，雪天有飘落雪花与地面积雪斑块、太阳能降到 30%。雨天路面抓地 ×0.82、雪天 ×0.78（`weatherGripScale`；带防滑链提高到 0.95/0.92，但干燥铺装路上车速 ×0.95 作为权衡），湿滑时刹车/过弯更容易推头；雪天没开取暖器时体力额外 -0.02/游戏分钟（吃热饭/热汤获得 30–45 分钟保暖可免疫，状态面板显示 `暖和 xx 分钟`）；下雪且未带防滑链时，天气提示会建议去营地兑换（`snowChainHint`）；雪地局部积雪斑块上再 -0.08 抓地（`onSnowPatch`）；雪地步行速度 ×0.85、雨天 ×0.95（`walkSpeedScale`），雪地脚步换成踩雪声（`step_snow.wav`，`footstepSfx`）；带上防滑链后，步行按 `C` 可取下/装上，取下后雨雪抓地不再加成、干路也不再减速（`chainsOn`；联机客机按 `J` 由服务端切换）；自检 `wet road grip` / `snow weather` / `snow patches` / `snow patch slip` / `snow chains` / `snow chain hint` / `snow cold` / `warm meal` / `warmth status` / `chains tradeoff` / `chains toggle` / `walk weather speed` / `snow footsteps`。
- **潮湿/烘干**：在车外淋雨会湿透（雨天 +1.4/游戏分钟，雪天 +0.55），
  有掩体/在车内不湿；湿透超过 30% 后体力消耗额外增加（最多 +0.012/游戏分钟），
  60% 时提示去烘干；站在点燃的篝火旁烘干最快（4.0/min），取暖器次之（1.6/min，
  只在你回到车内时生效），晴天自然晾干 0.5/min；湿着睡觉恢复也打折
  （`sleepRecoveryScale`，最低 72%），睡醒会提示“湿着睡不踏实”；
  顶部状态条显示 `湿透 xx%`，联机也会同步；
  截图 `start_mode=wet`，自检 `wetness model` / `wetness sleep penalty`。
- **真实昼夜**：场景太阳光的强度/颜色随游戏时间变化（黄昏变暖、夜晚变暗），不是单纯屏幕遮罩。
- **零件磨损**：引擎/轮胎/电瓶按里程磨损；引擎影响极速与加速，轮胎影响转向；引擎低于 10% 只能龟速，轮胎低于 10% 转向严重迟钝，并弹出警告；电瓶低于 40% 时动力略降（0% 时 ×0.85，`batteryPowerScale`），低于 15% 会提示去工作台修电瓶。

## 公路与地点

- 公路是**世界固定**的：营地南侧主路 + 各地点之间的连接路，车头转向不会带着路面转。
- 公路由 10m 分段 + 独立黄色虚线组成，可开离公路越野；主路两侧有 Blender 建模的
  木电线杆（横担/绝缘子/变压器/脚钉，`rv_utility_pole.gltf`）和两条电线。
- **路面材质**：主路/连接路使用 1024×1024 可平铺沥青 albedo + normal + ORM，
  包含轮胎磨痕、补丁、裂缝和边缘尘土；路肩换成碎石材质；草地地形贴图也更新为
  更细的 1024 草/干草/泥土/碎石混合纹理。生成脚本
  `tools/gen_rv_terrain_textures.py`，截图 `start_mode=chase` / `night_drive`，
  自检 `road surface textures`。
- **车道线烘焙**：黄色车道虚线直接画进 `rv_asphalt_albedo.png` 的每个 5m
  路板贴图，不再生成抬高的黄色立方体；掠射角不会再出现巨大的黄色条带，
  也没有路面/车漆 z-fighting。路板首尾相接、路肩按坡度俯仰，
  自检 `road lane paint`。
- **地形贴图回退**：2K 地形纹理数组在当前 GL 后端会整片采样成黄褐色块；
  暂时改用 `lit_terrain_layers` 的 grass/rock/snow 程序化调色板
  （`terrainAlbedoArray` 清空），并跳过 8×2K 数组上传（约 400 MB VRAM）。
  地形恢复绿色可读；后续修复 `TexSubImage3D` slice 顺序后再开回 2K 数组。
- 开局一次性生成固定地点（加油站/废宅/农场/诊所/商场/仓库/营地/湖边营地），并自动铺连接到最近地点的路；行驶中不再新增/改向公路。程序化地点有 11 种类型（含新增的林间木屋/废弃邮局/林间护林站），各有危险度与战利品表；木屋门口会堆柴并带烟囱，护林站旁边有木制瞭望塔，首次抵达会用地形图揭示附近 90m 内未探索地点（`revealNearbyPoisAt`），邮局门口的邮箱可走近按 `E` 翻找一次（金属+随机补给，`lootMailbox`），旁边散落包裹箱（`poiDecorStyle`）；自检 `poi kinds` / `poi decor style` / `ranger map reveal` / `mailbox loot`。
- 非营地停靠时，物资箱刷新在地点建筑内；废宅/商店的 6 个箱子固定落在店内货架/柜台旁，
  玩家必须从正门进入搜刮；其他地点仍散落在屋外。
- 地点带危险度、材料与物品战利品表、节点标记柱和简易废弃建筑：加油站有雨棚/油泵，仓库是大厂房，农场是红顶谷仓，商场是更大的废弃商铺；湖边地点额外生成水塘。
- **Blender 建模的普通 POI**：普通程序化地点不再用立方体拼墙，统一改用
  `rv_roadhouse.gltf`（`tools/gen_rv_roadhouse_blender.py`，Blender 3.1.2 生成）：
  6.2×5.2m 木结构、门廊、坡屋顶、窗框/百叶、烟囱和室内柜台/桌子，
  正门仍对齐脚本碰撞门洞；护林站旁的瞭望塔也改为
  `rv_ranger_tower.gltf`（`tools/gen_rv_ranger_tower_blender.py`，通过 Blender MCP 执行）：
  石基、四柱、横梁/斜撑、平台/护栏、坡屋顶、爬梯和旗杆；
  截图 `start_mode=roadhouse` / `start_mode=ranger`。
- **可进入的废宅商店**（`rv_store.gltf`）：实心墙体（内外两面可见）、1.6m 门洞 +
  门框/雨棚/红招牌、两扇透明可破碎橱窗（窗内展示商品）；店内四层商品墙（成排彩色货盒 +
  价签）、中央双层货架、玻璃门冷柜、果蔬木箱、带屏幕/键盘/小票的收银机、挂式价牌、
  壁钟、购物篮堆、地毯、吊灯（真实点光源）和物资箱；侧/后墙与门洞由
  `collidePoiWalls()` 阻挡，玩家只能从正门进出。`coop_ruin.txt` + `coop_poiview.txt`
  可复现双人进门搜刮。
- **可进入的废弃加油站**（`rv_gasstation.gltf`）：实心墙体、1.6m 门洞、两扇透明可破碎橱窗
  （窗内展示商品），四柱雨棚 + 两台加油机；店内四层商品墙（成排彩色货盒 + 价签）、
  中央双层零食货架、玻璃门冷柜、咖啡机 + 杯堆 + 调料架、带屏幕/键盘/小票的收银机、
  挂式价牌、壁钟、购物篮堆、2 盏点光源和 6 个物资箱，同样由 `collidePoiWalls()`
  限制只能从正门进出。`coop_gas.txt` + `coop_poiext.txt` 可复现双人进出和店外全景。
- **可破碎橱窗**（`rv_window_glass.gltf` / `rv_glass_frag1..12.gltf`）：商店/加油站/仓库/
  商场/湖边木屋/诊所的橱窗都是独立半透明玻璃面板（BLEND 材质，可透出店内陈设）；
  破碎时按 seed 选一个**冲击点**，再从该点向外生长 4–6 条**径向裂纹轨迹**：
  每条裂纹逐环游走、在内环按 seed 分裂出分支裂纹，面板被这些裂纹切成
  4 个同心环带内的楔形碎片（裂纹角度/长度/分支由 seed 决定）。
  越靠近冲击点的环带越密、碎片越小，离冲击点越远碎片越大 —— 用简单的
  `stress = 1 / (1 + 3.2·dist)` 衰减驱动碎片数量、初速与自旋；
  再从 **12 种预生成碎片网格**池中取网格并按碎片包围盒缩放、沿径向旋转。
  碎片带向外 + 重力速度，落地弹跳后**永久留在地面成为碎屑**（不清除）。
  服务器在玩家进入 POI 时选一个 seed，权威地打破并广播 `glass=<id>:<seed>`，
  两个客户端用同一 seed 重建完全相同的裂纹网络（不做本地预测）。日志
  `[glass] broke windows at ruin/... (enter, N stress shards, M cracks, seed=N)`；
  `coop_glassview.txt` 提供门窗特写镜头。
- **商品包装图集**（`rv_products.png`）：`tools/gen_rv_product_atlas.py` 生成 4×4
  包装图集（品牌条/标签文字/色带/条码）；`tools/rv_atlas.py` 为每个商品盒提供 UV，
  商店/加油站/商场的商品墙、仓库的托盘/散货、谷仓的货架木箱、诊所的药盒、湖边木屋的
  货架与补给箱都显示为带包装/标签的商品而非纯色块（`coop_propview.txt` 提供道具特写镜头）。
- **可进入的物流仓库**（`rv_warehouse.gltf`）：高棚 + 宽装卸门/月台（黄色警示线、红白防撞柱、
  钢制升降台板）、**可开合卷帘门**（玩家靠近月台时服务器权威开门、离开关门，双端同步
  缩放卷起动画；未完全打开时门洞参与碰撞，玩家会被挡住）、两扇可破碎前橱窗、
  店内两侧 + 后墙钢制货架与黄底白字货架标识、
  标签托盘堆（带包装图集的彩色货箱 + 胶带封箱 + 发货标签）、
  叉车（车身/护顶架/门架/货叉/车轮/警灯）、发货台（显示器 + 标签打印机 + 键盘 + 凳子）、
  带包装图集的散装货箱、地面黄色通道线、顶部高窗、2 盏点光源和 6 个物资箱；
  墙体碰撞与门洞限制同商店。`coop_depot.txt` + `coop_poiview/poiext` 可复现双人进出。
- **可进入的旧农场**（`rv_barn.gltf`）：红谷仓 + 山墙屋顶 + 干草阁楼、**可开合滑动门**
  （玩家靠近谷仓门口时服务器权威开门、离开关门，双端同步横向滑动；未完全滑开时门洞
  参与碰撞，玩家会被挡住）、
  内部白灰墙衬、左右畜栏（前挂干草槽 + 饮水桶 + 栏号牌）、干草堆、饲料槽、工作台
  （红色工具箱 + 台钳 + 挂板工具）、马具墙（木挂板 + 挂钩 + 缰绳 + 马蹄铁）、
  马鞍架、两只奶桶、粮袋、带白色标签的木箱、后墙货架与**带包装图集的货箱**
  （3 层货架摆绿/品红/琥珀/蓝色包装箱），4 盏点光源和 6 个物资箱；
  门外有干草堆/水槽/木栅栏。`coop_farm.txt` + `coop_poiview/poiext` 可复现双人进出。
- **可进入的购物中心**（`rv_mall.gltf`）：高挑可破碎玻璃店面、红蓝 `MALL` 招牌、收银台
  （收银机屏幕/键盘/小票 + 刷卡器 + 购物袋）、四层商品墙（成排彩色商品 + 价签条）、
  折叠衣物展示台、配件展示台、左侧挂衣架（衣架 + SALE 吊牌）、右侧圆形挂衣架、
  穿色衣的橱窗模特、商场导视牌、悬挂 SALE 牌、入口指示牌、屋顶空调、门外花箱/
  长椅/购物车、4 盏点光源和 6 个物资箱。`coop_mall.txt` + `coop_poiview/poiext`
  可复现双人进出。
- **可进入的湖边木屋**（`rv_cabin.gltf`）：原木墙 + 山墙屋顶 + 带柱门廊、两扇可破碎窗、
  壁炉/烟囱、
  床与蓝被、餐桌椅、厨房柜台、**三层货架与带包装图集的补给箱**（货架商品 + 叠放木箱）、
  门廊补给箱、地毯、2 盏点光源和 6 个物资箱；门外有柴堆/
  木桶/鱼箱/灯柱，旁边生成水塘。`coop_lake.txt` + `coop_poiview/poiext` 可复现双人进出。
- **可进入的路边诊所**（`rv_clinic.gltf`）：白/青色外墙 + 平屋顶、玻璃双开门 + 红十字，
  两扇可破碎橱窗与青色墙裙；店内接待台（蓝图显示器/键盘/电话/单据）、候诊椅、诊床（床单/
  枕头/纸卷）、带玻璃门和白色标签的三层药柜（**带包装图集的药盒**）、X 光/检查壁灯、
  生命体征监护仪、输液架、器械托盘、隐私窗帘、`RECEPTION` 与 `EXAM` 标识、壁钟、
  3 盏点光源（含药柜前补光）和 6 个物资箱；门外有长椅/花箱/轮椅推车。
  生命低于 70% 时把房车停在诊所旁会自动包扎：花 1 布料 + 2L 水恢复 +30 生命
  （`serviceClinicAtRv`，联机由服务器结算并写入日志）；自检 `clinic treatment`。
  `coop_clinic.txt` + `coop_poiview/poiext` 可复现双人进出。
- `M` 地图动态显示所有已发现地点。

## 低强度威胁

- 搜索物资箱时，夜里或危险地点有小概率惊动 1 只感染者。
- 营地是安全区：营地内以及营地 40m 范围内不会随机刷游荡感染者
  （袭击事件仍由 raid 流程单独触发）；自检 `camp safe zone`。
- 场上最多 3 只；不刷新波次、不强制撤离、不抢搜获袋。
- 靠近会攻击玩家；左键射击，武器架让伤害翻倍，炮塔会自动防御。

## 表现

- 车内补了内墙板、车顶、仪表台、A 柱、暖色点光源，驾驶席视角隐藏车头盒体。
- 房车外壳由 `tools/gen_rv_body.py` 生成：倒角车顶/门槛、带窗框的内凹侧窗、
  前后轮拱（20 段圆弧 + 双层轮拱唇）+ 轮拱内衬、前后保险杠、侧防擦条、
  车顶行李架/空调/爬梯/遮阳篷盒、后视镜、灯组、格栅、排气管；
  车内新增多段式仪表台、方向盘、驾驶席（座垫/靠背/侧翼/头枕/滑轨）与两侧吊柜
  （柜门 + 把手）+ 驾驶室顶架。门洞/座椅/碰撞保持不变。
- **倒角几何**：`tools/rv_geom.bevel_box()` 把每个盒体替换为
  6 个内缩面 + 12 条 45° 棱边条 + 8 个角三角（小件/薄板自动回退为普通盒），
  `gen_rv_body.py` 与 `gen_rv_furniture.py` 的 `box()` 默认走它，
  所以车身、家具的轮廓都有可见的倒角高光，而不是硬直角。
- 可摆放家具**全部 20 类**改由 `tools/gen_rv_furniture.py` 生成多部件 glTF：
  单人/双人床（木框/床垫/被子/枕头）、灶台（烤箱门/玻璃窗/旋钮/双灶头）、
  冰箱（双门/把手/散热格栅）、水槽（柜体/台面/内嵌水盆/龙头）、工作台
  （桌面/腿/抽屉/挂板工具/台钳/工具箱）、储物箱（板条/包角/箱盖/提手/标签）、
  电视柜（柜门/电视/屏幕/天线/音箱）、卫浴间（底盆/围板/马桶/洗手盆/镜子/花洒）、
  药柜（玻璃门/层板/彩色药盒/红十字）、武器架（背板/立柱/两支步枪/弹药箱）、
  暖器（机身/格栅/顶部散热片/旋钮/指示灯）、净水箱（阶梯箱体/加注口/绑带/液位窗/
  阀门/标签）、电池组（双壳体/极柱/压条/线缆/标签）、发电机（框架/机身/红色油箱/
  控制面板/排气管/散热格栅/提手）、炮塔（底板/立柱/炮塔壳/双枪管/护盾/弹药箱）、
  太阳能板（边框/蓝色电池片/栅线/支架/接线盒）、通风扇（法兰/扇框/防护网/顶盖/
  摇柄）、咖啡机（机身/水箱/冲煮头/滴水盘/杯子/蒸汽棒/按键）、种植箱（木箱/土壤/
  幼苗/果实/支架）；预制体名与 `use` 交互钩子保持不变。
- **表面细节贴图**：`tools/gen_rv_surfaces.py` 为 12 种表面各生成 **3 张** 256×256 贴图
  （浅/深木纹、拉丝金属、深色金属、织物编织、塑料、玻璃、轮胎橡胶、车顶面板、
  车身横向瓦楞、太阳能栅格、叶片斑驳）：
  `rv_tex_<name>.png` 中性灰度底色细节、`rv_tex_<name>_n.png` 由高度场 Sobel 得到的
  切线空间法线图、`rv_tex_<name>_orm.png`（R=AO、G=粗糙度、B=金属度）；
  另有两张自发光贴图 `rv_tex_lamp.png` / `rv_tex_tail.png` 点亮大灯与尾灯。
  `tools/rv_surfaces.py` 为每个盒体面提供平面投影 UV（按面法线选轴、世界尺度平铺），
  glTF 材质同时追加 `baseColorTexture` / `normalTexture` / `metallicRoughnessTexture` /
  `occlusionTexture` / `emissiveTexture`，由原 `baseColorFactor` 着色 ——
  车体与全部 20 类家具因此有了木纹/拉丝/编织/瓦楞的表面明暗与凹凸，而调色板不变。
- 车内保留独立内饰板/仪表台/暖光点光源；驾驶席视角隐藏外壳，追逐视角显示完整车体。
- 公路改为 20 段 10m 深灰立方体 + 独立黄色虚线几何体：抬高路面并加 polygon offset，
  避免远距离 z-fighting 导致的整条路发白；不再依赖贴图/深度投影。
- **画风：低多边形草甸 + 起伏地形**：`tools/gen_rv_ground.py` 生成可平铺的
  `rv_ground_meadow.png`（草绿基底 + 深浅草丛条纹 + 泥土斑块 + 小花点）与
  `rv_dirt.png`，场景 `Ground` 改为 `albedoTex` + `uvRepeat 160`，从沙地变为草地；
  `tools/gen_rv_terrain.py` 生成营地级高度场（见下），其中保留了
  主路右侧 5–38m、z -24–46m 的土坡（近路侧泥土斜坡 + 顶部草地，
  高度沿 z 起伏、两端收口），对应参考图里的土坡/路肩。
  `tools/gen_rv_vegetation.py` 生成 `rv_meadow_a/b/c`（6×6m 草甸拼块，每块含
  18 簇草 + 2 丛花）、`rv_grass_tuft` / `rv_grass_tuft_b` / `rv_fern` /
  `rv_flower_white/blue/yellow/red` / `rv_bush`；`lc_config.MEADOW` 用 60 个
  拼块 + 约 130 株近景草花 + 34 丛灌木铺满营地与公路两侧（避免路面、水塘、
  POI 与土坡），并按 RV 位置回收复用。
  **植被风摆是逐顶点的**：植被 prefab 的 `mesh.windSway`（草/花/草甸 1.0、
  灌木 0.5）由场景解析进 `Material.windSway`，引擎 `lit` 与 `lit_instanced`
  顶点着色器按局部高度（`h * 0.18 * sway`，根部不动）和“实例世界位置 + 顶点
  自身 x/z”的相位弯曲顶点，所以同一丛里的每片叶子相位都略有差异；
  多 primitive 的 glTF 植被会把该标志传给每个 sub-material。
  `updateMeadowWind()` 只推进风时钟，不再对整株做 yaw 旋转。
  土坡顶部另种 90 株草花灌木。
- **营地级高度场 + 四轮接地 / 车身俯仰侧倾**：`tools/gen_rv_terrain.py` 生成
  **288×288m** 的通用高度场（73×73、4m 网格，JSON 约 30KB、网格 14k 顶点），
  同时写出 `assets/data/rv_terrain.json` 和可见网格，两者出自同一
  高度函数：保留原土坡截面，并在营地四周加 16 处草丘/高地
  （西高地、东岭、北草甸、东南丘等）。
  **地形可见网格按 4×4 分块，LOD 由屏幕空间误差驱动**：每块 72m，生成 4m / 8m /
  12m 三套网格与 prefab（`rv_terrain_{ix}{iz}[_lod2|_lod3]`），网格顶点以块中心
  为局部原点、UV 仍按世界坐标对齐，所以接缝处纹理连续；每块四周有一圈 1.5m 的
  “裙边”遮住 LOD 边界的 T 型接缝。
  `terrainLodLevel()` 把各档几何误差按
  `px = error·(screenH / (2·tan(fov/2))) / distance` 投影成像素：
  下一档 ≤2px 时降档，当前档 >2.5px 时升档（2–2.5px 是**滞回带**，避免抖动）。
  实测 51m→4m、114m→8m、152m→12m。
  `updateTerrainLod()` 每 0.2s 更新一次；距离超过 **210m** 的块整体隐藏
  （`unload`），回到 **190m** 内再重新加载（`load`，滞回半径），
  并打印 `[terrain-lod] near=4 mid=8 far=4 loaded=16 unloaded=0 changes=N`。
  典型视野约 12.1k 顶点，全细节是 23.7k。
  营地、水塘、**worldmap 全部固定公路连接**与所有 POI 占地都压平，
  因此道路和建筑仍然水平；`spawnPonds()` 改为只播种一次，
  POI 自带的水塘不会再把营地/湖边固定水塘挤掉。
- **程序化地形渲染预算**：`garage.json` 里 `TerrainWorld` 使用
  `terrainViewDistance=512`、`terrainCellSize=2.0`；地形流式器现在对每个
  chunk 做**视锥剔除**，只提交相机视野内的块。1m 单元会把 RTX 2060 的营地
  视角压到约 12 FPS；2m/512m 在保持细节和完整视野的同时，营地静态约 54 FPS、
  夜间驾驶约 75 FPS。自检 `terrain render budget` 锁定 512m / ≥2m 的预算。
- **视角稳定性**：地形 chunk 的视锥测试给 AABB 留 8m 余量，避免裙边在屏幕边缘
  被过早剔除；新块 `buildsPerFrame=6`（原 2）填环更快，`maxResident=512` 防止
  驾驶时前沿缺块；草/岩石场整场提交（700/58 个实例，不做逐实例视锥剔除），
  转头时不会出现植被整片闪没。
- **渲染管线顺序（编辑器 playtest）**：`GameRuntime::Draw` 现在先解析脚本相机、
  应用场景 Sun/Ambient/PointLight，再调用 `SetCamera` 触发 CSM；编辑器不再在
  `play_->Draw` 前重复 `SetCamera`/`ApplySceneEnvironment`（原来会先跑一遍
  阴影 pass、重复画天空、并把模型预览/缩略图的相机和灯光状态带给主场景）。
  被相机视锥预剔除的 batch/glTF 子节点仍通过 `RecordShadowCaster` 进入阴影
  caster 列表，CSM 的 caster 边界和深度范围不再随转头跳变；草/岩石不再投射
  阴影。编辑器默认关闭物理碰撞体线框（F3 里再开）。
- **地形/道具阴影与时序稳定性**：程序化地形、草簇和岩石不接收投影
  （`receiveShadow=false`）；`ambientStrength` 从 0.58 提到 0.8；关闭 SSAO、
  TAA 和点光 cube shadow；`shadowSoftness=1.8`、`shadowNormalOffset=8`。
  低太阳角或雨天时桌面、箱体和车厢背光面不再出现黑块，也不再因 TAA/点光
  阴影产生闪烁和“阴影乱跳”。截图 `start_mode=tableview`。
- **程序化植被/岩石散布**：`DrawProceduralScatter` 在程序化地形上按世界网格
  哈希生成草簇和岩石，重建放到后台线程（约 25 ms 的采样不占主线程），
  相机移动超过 12m 才换新场，避免行驶时周期卡顿。水塘矩形会跳过，
  公路和建筑核心区按 `world_features` 排除，外围场地仍长草。草用 64×64
  透明草叶贴图 + alpha cutout + 顶点风摆；岩石用低模 boulder。两层都是
  GPU instancing，视锥剔除和前后排序由 renderer 统一处理。
  引擎回归测试 `TerrainWorldFlattenWeightMarksRoadsAndPads`。
  `lc_terrain.lua` 对 JSON 做双线性采样，`terrainHeight(x,z)` 给出任意点
  高度、`terrainSlope(x,z)` 给出梯度；公路段按高度抬升并按坡度倾斜
  （5m 分段、坡度限幅 10°，像切进坡里的土路），新生成的地点会拒绝落在
  坡面上。步行时 `player.groundY`、眼高、角色模型与枪械都跟随地形；
  驾驶/驻车时**四轮独立刚体 + 物理悬挂、抓地、转向**：
  单机与客户端创建**圆柱形轮胎刚体**（`PhysicsAddCylinder`，半径 0.40、
  宽 0.24，300kg、无重力），用**6DOF 车轮关节**
  （引擎新增 `PhysicsAddWheelJoint`：沿车体上方向软限位弹簧 8Hz/1.0，
  绕车轴自由旋转，其余平移/旋转锁定）连接到车体；
  每个车轮用 `terrainHeight` 采样地面并施加弹簧/阻尼冲量
  （k=90000 N/m、c=11000 N·s/m、力限幅 12kN），
  车体高度/俯仰/侧倾通过四个约束由求解器自然产生。
  车体碰撞盒缩短到半高 0.64（底面离地约 0.26m），由轮胎而不是地面支撑，
  轮胎弹簧才能承担车重、牵引力不再被车体与地面的摩擦抵消。
  **车轮旋转由摩擦产生**：后轮按油门需求施加驱动力矩
  （`PhysicsAddAngularImpulse`，1100 N·m/轮），四轮按制动需求施加反向力矩；
  轮胎力按**滑移率** `wheelSlipRatio(omega, vLong, 0.40)` 计算并施加在**接地面**
  （不是轮心），同一冲量既推动车体、也给车轮反向力矩，
  所以起步会出现轮速高于车速的打滑（`slip≈0.12`）、挂上后收敛到 `slip≈0.01`，
  刹车时出现抱死；视觉滚动角 `rv.wheelSpinI` 直接由车轮角速度积分。
  **ABS / 牵引力控制**：制动/驱动扭矩按当前路面峰值滑移削减（沥青峰值约
  0.12、泥地约 0.32），超过峰值后线性降扭，低速自动禁用；HUD 在触发时显示
  `ABS` / `TC`。纯函数 `absBrakeScale` / `tractionControlScale` 可自检。
  **四轮都从自己的滑移产生纵向力**（前轴系数 0.8、制动时 1.0），
  自由滚动的前轮因此会被地面摩擦带到正确转速，而不是长期锁死；
  这也让前/后轴的胎温与磨损出现真实差异。
  **单机、合作服务器和客户端使用同一套圆柱轮胎 + 6DOF 车轮关节**
  （车体放在独立碰撞组 `layer=4, mask=0xFD`，避免与重叠的轮胎互相挤压）；
  `coop_drive` 验证服务器把房车开到 `z≈48.7`、`p/r≈0`、`gy≈0.00`。
  轮胎力直接作用在车轮刚体上（内侧前轮 0.55rad / 外侧 0.45rad 的阿克曼角），
  再由约束把牵引/横向力传给车体；`PhysicsActivate` 保持车体与车轮不休眠。
  **轮胎抓地按路面材质表**：`SURFACES` 有 6 种材质
  （沥青 0.98 / 混凝土 0.92 / 碎石 0.80 / 土坡 0.72 / 草地 0.60 / 泥地 0.42），
  `surfaceInfo(x,z)` 按道路板、路肩、土坡、水塘、POI 铺装、草甸给出材质与
  滑移曲线形状；每个接地点用自身 μ 计算摩擦圆。
  纵向/侧向力改用 **Pacejka 魔术公式**：
  `F = D·sin(C·atan(B·s − E·(B·s − atan(B·s))))`（`tirePacejka()`），
  纵向在 `slip≈0.12` 达到峰值、之后按 15% 平台回落；
  侧向以滑移角（`atan(latV/max(1,|v|))`）为输入、峰值约 0.10rad。
  **胎压**：每轮有 `rv.tirePressureCold`，热压按
  `p = p0·(1+0.0037·(T−20))` 随胎温上升（实测草地后轮 80°C 时 2.94 bar）；
  `tirePressureMuScale()` 在 2.4bar 最优、偏离时降 μ（1.4bar→0.90），
  `tirePressurePeakScale()` 让低压时峰值滑移后移。
  **冷胎压会随里程缓慢下降**（`pressureAfterMeters`，约 0.02bar/1000m），
  胎压不足还会让油耗上升（`tirePressureFuelScale`，1.6bar 时 ×1.20）、
  极速略降（`tirePressureSpeedScale`，1.6bar 时 ×0.925）、
  抓地下降（`tirePressureGripScale`，1.6bar 时 μ ×0.85）；
  低于 1.95bar 时会提前提示充气（`tirePressureLow`）；
  左右胎压不均会让车向低压侧轻微跑偏（`tirePullSteer`，最大 ±0.06）；
  到工作台修轮胎会充回 2.4bar；HUD 显示 `胎温 x°C · 胎压 x.xbar`，
  自检 `tire pressure maintenance` / `tire pressure fuel` /
  `tire pressure speed` / `tire pressure warning` /
  `tire pressure grip` / `tire pull steer`。
  **爆胎**：轮胎 <18% 或胎压 <1.8bar 时有持续风险（`blowoutRisk`），
  车速 >5m/s 后风险再上升，最高 ×2.2（`speedBlowoutScale`）；
  胎温 >100°C 后风险也上升，最高 ×3（`tireTempBlowoutScale`）；
  爆胎后最高车速被限制在 2.2m/s 且 HUD 红字提示，同时播放程序合成的
  爆裂声 `bang.wav` 并喷出尘屑（`triggerBlowout`）；最差的轮胎先爆
  （磨损高、胎压低优先），车会向爆胎一侧跑偏，前轮比后轮更明显
  （`blowoutPullSteer`，需反打方向）；到工作台修轮胎
  （修理包或材料）会充气并清除爆胎状态，自检 `tire blowout` /
  `speed blowout risk` / `tire temp blowout risk` / `blowout pull steer` /
  `blowout bang`。
  **联合滑移（friction ellipse）+ 载荷敏感**：`tireCombinedForce()` 先算纵向需求
  `fx` 与侧向需求 `fy`，再按
  `√((fx/μN)² + (fy/μN)²)` 统一缩放，使合力始终落在摩擦椭圆内；
  `tireLoadMuScale(load)` 让 μ 随载荷上升略降（1500N→1.06、6000N→0.93），
  重载过弯时先饱和。两股力都施加在接地点。
  **四轮独立胎温/磨损（每轮 4 条胎面带）**：每个车轮有
  `rv.tireRibs[i] = {t1, t2, t3, t4}`（1–2 内侧、3–4 外侧）、
  `rv.tireRibWear[i]`，以及平均值 `rv.tireTemps[i]` / `rv.tireWear[i]`；
  `tireRibStep()` 用**纵向滑移**主要加热内侧带（权重 0.34/0.28/0.22/0.16）、
  **侧向滑移**主要加热外侧带（0.14/0.22/0.30/0.34），
  再按 `0.6/s` 在相邻带之间做**横向热传导**，最后按该轮车速迎风冷却
  （`0.15+0.02·v`，上限 150°C）；冷却目标是环境温度
  （`tireAmbientC`，昼夜/天气，夹在 5..30°C，雪天胎温更低）；
  每条带独立磨损
  （`tireWearStep()`，纵向 + 一半侧向滑移，按路面 `wear` 系数）。
  抓地也分侧：`tireRibMu(mu, ribs, wears, 1, 2)` 给纵向（驱动/制动），
  `tireRibMu(..., 3, 4)` 给侧向（过弯），分别传入 `tireCombinedForce()`；
  `parts.tires` 仍作为四轮平均耐久（修理时整体重置）。
  HUD 显示 `胎温 前左/前右/后左/后右°C`，
  `tire_log.txt` 输出 `T=(...)/P=(...)/W=(...)/ribsRL=(4 条带)` 逐秒对比日志。
- **燃油模型**：`fuelBurnRate(speed, loadRatio, throttle)` = 怠速基线 0.010 L/s +
  `burn·(0.30+0.70·车速比)·载重系数`；低速巡航比全速省油，载货/超载再叠一层，
  没油只能龟速挪窝。自检 `rv fuel burn curve`（idle 0.010 < low 0.067 <
  high 0.136 < loaded 0.158 L/s）。
  **路面滚动阻力**：草地 ×1.15 / 泥土 ×1.10 / 泥泞 ×1.25 更费油
  （`surfaceFuelScale`），铺装路保持基准；非铺装路还会压低极速/加速
  （泥泞 ×0.82、草地 ×0.90、碎石 ×0.97，`surfaceSpeedScale`）；
  **坡度**也会影响油耗：
  上坡最高 ×1.60、下坡最低 ×0.65（`slopeFuelScale`）。
  坡度同时影响车速/加速：上坡最高车速 ×0.70、下坡 ×1.12
  （`slopeSpeedScale` / `slopeAccelScale`）；**天气**也会增加油耗：
  雨 ×1.05、雪 ×1.12、雾 ×1.03（`weatherFuelScale`）；
  自检 `surface fuel scale` / `surface speed scale` / `slope fuel scale` /
  `slope speed scale` / `weather fuel scale`。
  **转向助力 / 自动回正**：A/D 只给前轮转角，`updateSteeringCommand()`
  把输入按 3.5 rad/s 限速推向目标，松开后按
  `steeringReturnRate() = (0.5 + 2.5·speedFactor)·|angle|` 回正；
  最大转角由 `steeringMaxAngle()` 随车速收窄（静止 ±0.55rad → ≥10m/s ±0.30rad），
  低速停车不打手、高速变线不敏感，合作服务器的驾驶输入走同一条曲线。
  内侧/外侧前轮再由 `ackermannAngles()` 分成 0.55/0.45rad 的阿克曼角。
  偏航由前后轮横向力矩积分得到，5% 角速度阻尼抑制摩擦极限附近的抖动；
  每帧从刚体四元数用 `rvYawPitchRollFromQuat()` 读回 yaw/pitch/roll。
  视觉车轮直接读取各自车轮刚体的位置，滚动角由车轮角速度积分
  （`rv.wheelSpinI`）。
  `steer_log.txt` / `steer_demo.txt` 可输出/演示转向扫掠日志。
  **合作服务器运行同一套四轮刚体物理**：服务器为车轮建刚体并求解
  加速/转向/坡面姿态；`game_state`（5Hz，包含需求/库存/家具/门/玻璃）
  与紧凑的 **`game_pose`（20Hz）** 分开广播，后者只带
  `x/z/yaw/speed/gy/pitch/roll`，避免大包体挤掉姿态流。
  客户端用 `game_pose` 的连续两帧估算速度/偏航角速度，按
  `coopPredictPose()` 外推当前权威姿态，再用
  `coopAngleDelta()` + 自适应混合做**服务器对账**：
  误差 ≤0.25m 直接采用外推（无滞后），中等误差在 ~30ms 内平滑收敛，
  >2m 视为传送/碰撞立即吸附。车体用预测位姿渲染，
  四个车轮仍由 `updateWheelPrediction()` 本地预测悬挂行程/滚动。
  故客户端看到的是“领先于最后一个快照”的平滑运动，而不是
  以 12/s 一阶跟随造成的约 `v/12`（7m/s→0.6m）滞后。
  因此加速、刹车、转向、侧滑与不同路面的附着力都由物理产生。
  没有物理后端时回退到 `updateRvSuspension()` 的四点平面拟合与脚本偏航
  （±0.35rad 限幅、10Hz 平滑；刚性车身只能三点着地时抬高平面避免穿模）。
  **四个车轮是独立实体**（`rv_wheel.gltf`，由
  `tools/gen_rv_wheel.py` 生成，车身网格不再烘焙车轮）：每个车轮按
  「采样地面 + 自身行程」单独定位，前轮按 Ackermann 左右转角偏转
  （`rv.steerLeft/steerRight`），轮毂上的五个深色孔让滚动可见（`rv.wheelSpin`）。
  `applyRvTransform()` 用 `rvOffset()` 对每个部件的局部偏移做
  roll→pitch→yaw 三维旋转并用
  **引擎新增的 `SetRotationEuler(entity,pitch,roll,yaw)`** 设置朝向，
  外壳/车门/内饰/家具/网格与物理刚体一起倾斜，房车不再插进坡体。
  车内第一人称站立高度由 `rvFloorOffset()` 取倾斜地板高度，镜头随车厢一起
  俯仰/侧倾。合作模式把每个槽位的 `gy` 与房车 `rv.gy` 写入 `game_state`
  （量化到 3 位小数），两端各自用同一高度场计算 `pitch/roll`，
  服务器代理、客户端预测、旁观相机都一致。
- **操作**：A/D 横移已修正为 A 向左、D 向右（右向量取 `forward × up`）；
  驾驶时 A 左转、D 右转，合作模式服务器转向方向同步修正。
- 新增做饭、倒水、咖啡、修理、拾取、钓鱼、受伤、枪声、脚步、开关车门等音效。
- **驾驶罗盘**：顶部 ±60° 刻度带标出 N/E/S/W 与 10° 刻度，当前航向居中
  （`compassHeading`：+Z 北、+X 东，A 左转朝西）；有货运合同时用金色三角
  标出目标方位，不用频繁开地图；自检 `compass heading`。
- **定速巡航（V）**：车速 >2 m/s 时按 `V` 锁定当前车速，自动补油维持；
  再按 `V`、踩 W/S、手刹或空格停车都会退出；顶部状态条显示 `定速 xx km/h`；
  长途跑单省腿也省油；自检 `cruise throttle`。
- **路面类型提示**：驾驶时顶部状态条显示当前路面（沥青/水泥/碎石/泥土/草地/泥泞，
  `surfaceInfo` + `surfaceLabel`），配合抓地差异让玩家知道为什么打滑；
  雨雪天还会显示 `抓地 0.82/0.95 · 防滑链`（`tractionStatusText`）；
  自检 `surface labels` / `traction hint`。
- **雨雪侧风**：雨雪天车速 ≥3 m/s 时会有阵风轻微推动方向（`windSteerAmount`，
  雪天更强，幅度 ≤0.05），顶部状态条显示 `侧风`；自检 `crosswind`。
- **步行回房车箭头**：下车走远（>12m）后，屏幕边缘出现指向房车的浅蓝箭头
  与距离（`rvBearingDelta`），在荒野/夜间也能找回房车；
  自检 `rv bearing hint`。
- **右下角小地图**：150×150 的局部地图（半径 140m），标出附近地点（危险度着色）、
  未知 POI（灰圈）、当前货运目标（金圈，超出范围贴边）、未读笔记，
  未搜刮补给箱（琥珀点）与鱼笼（青绿点，可收时实心，`minimapMarkers`），
  以及路边事件（搭车客青点 / 抛锚车橙点）与 RV 朝向（北在上），
  并画出附近路网连线（`minimapRoadPairs`）与到目标的金色路线；
  大地图地点旁还会显示服务标签（营/油/医/仓/商/农/湖/镇，`mapServiceTag`），
  标题旁显示
  `天气 晴 → 雨（约 1.9h） · 气温 14°C`（`weatherForecastText` /
  `ambientTempC`，雪天明显更低），开车时不用频繁切大地图；
  截图 `start_mode=map` / `start_mode=lowfuelview`，
  自检 `minimap roads` / `minimap markers` / `map service tags` /
  `road event markers` / `weather forecast text` / `ambient temperature`。
- **环境音乐**：驻车/荒野风声、上路引擎声、雨天步行雨声、雪天步行雪风声
  （`snowwind.wav`）、营地收音机，由 `desiredMusic()` 按驾驶/天气/收音机开关
  自动切换，只在轨道变化时重播；
  音乐总线默认循环（引擎侧修复 `PlayMusic` 不循环导致风声/引擎声播完即静音的问题），
  引擎音量随车速在 0.60–1.15 之间变化（`engineAudioGain` + `SetBusVolume`）；
  营地木桌上的收音机按 `E` 循环切换：电台 1 → 电台 2 → 电台 3（天气/短波台）
  → 电台 4（数字台）→ 关闭（只影响驻车/步行；四个电台各有独立循环曲目），
  自检 `ambient music` / `radio stations`。**驾驶时按 `R`** 可切换车载电台：
  开启后用当前电台（radio/radio2/radio3/radio4）取代引擎声，HUD 显示
  `车载电台 N（R）`，自检 `car radio`。
  **收音机广播**：开启后每 90–150 游戏分钟播报一条路况/天气/生存提示，
  同时写入旅行日志；关闭时不触发，自检 `radio broadcast`。
  调到**电台 3（天气台）**时改为每 40–70 分钟优先播报当前/下一段天气
  （`天气台：现在…，稍后转…`），自检 `weather radio`。
  广播还会按玩家进度播报（恢复中继 / 货运单数 / 钓鱼数 / 探索数 / 全车升级），
  自检 `radio progress line`。
  修好无线电塔前，约 35% 的广播会被杂音盖住（`radioSignalLossChance`），
  修塔/中继后恢复清晰，自检 `radio signal loss`。
  修好无线电塔后会切换为“信号恢复”广播池（`radioBroadcastPool`），
  自检 `radio post-repair`；完成信号中继后再切换为“救援队回应”广播池，
  自检 `radio post-relay`。有下一段雨/雪/雾时，会优先播报路况警告
  （`radioWeatherWarning`），自检 `radio weather warning`。
- **太阳能昼夜出力**：`solarFactor()` 让太阳能在夜间为 0、日出/日落线性过渡、
  白天满发；昼夜每 10 游戏分钟重算电力，夜间只能靠电池/发电机。
  自检 `solar night output`（白天 1.8kW / 夜间 0.0kW）。
- **电池充放电**：房车自带 1.5kWh 基础电池（电池模块再叠加），
  `batteryStep()` 按 `净功率 × 游戏小时` 充放电并夹在 `[0, 容量]`；
  行驶且油量 >0 时发电机会额外充 0.6kW（`alternatorPower`），停车/没油不充；
  `powerOk()` 在净功率为负时看余量，夜间咖啡机等会提示“电力不足”；
  电瓶余量 <20% 且净功率为负时会提示“开车充电或开发电机”（`batteryLowText`）；
  自检 `alternator charging` / `battery low hint`。
  电力不足时，电暖器/娱乐柜/通风扇的舒适加成也会失效（`comfortWithPower`）；
  状态面板显示 `±kW · 电 x.x/x.x kWh`；自检 `battery charge model` /
  `powered comfort`。
  **辅助用电**：车内灯 0.04kW、夜间大灯 0.12kW 也会从电池净功率里扣除
  （`auxPowerDraw`），夜间开灯不再免费；自检 `aux power draw`。
- **天气持续 1.5–3 游戏小时**（`weatherDuration`，约 30–60 现实秒），
  HUD 顶部显示 `晴（1.7h）→ 雨`（当前 + 下一段预报），方便决定先送货还是先修整；
  自检 `weather duration` / `weather forecast`。
- **行程电脑**：左侧仪表底部显示累计里程、百公里油耗（`tripL100`）与
  剩余续航（`rangeEstimateM`：有实测油耗按实测，否则按 1.6L/100m 基准），
  直接反映“开多快/载多重”对油耗的影响；里程不足 20m 时用基准油耗估算，
  避免怠速把数字拉爆。自检 `rv trip economy` / `range estimate`。
- **低油量导航**：油量低于 20% 时，屏幕上方显示续航、最近加油站名字与距离
  （`lowFuelHintText`）；金属不够加油时还会提示营地距离（营地免费补给）；
  油量低于 5% 时每 8 秒响一声警告音（`lowFuelBeepInterval`）；
  油量真正耗尽时弹出一次“没油了”提示并音效（`fuelEmptyWarn`），
  提示用燃油罐或叫拖车；油表最后 2% 供油不稳、动力下降
  （`fuelStarvationScale`）；油量 <20% 时罗盘会用青色小三角标出最近加油站
  （`lowFuelCompassActive`，截图 `start_mode=lowfuelview`）；
  自检 `fuel stop hint` / `low fuel hint` / `low fuel compass` /
  `low fuel beep` / `fuel empty warning` / `fuel starvation`。
- **生命垂危导航**：生命低于 30% 时弹一次提示并指向最近诊所，罗盘用红色
  小三角标出诊所方向（`lowHealthHintText` / `lowHealthCompassActive`）；
  停到诊所旁可花 1 布料 + 2L 水包扎 +30 生命；自检 `low health hint`。
- **呼叫拖车（Y）**：野外抛锚时在驾驶中按 `Y`，花 4 金属把房车拉回营地
  （不修车、不补油，回营地后可免费补给）；已在营地或金属不足会提示，
  自检 `emergency tow`。
- **自动挡位/转速**：5 挡按车速自动升挡（1.8/3.4/5.2/7.0 m/s），挡内把车速
  映射到 850–2600rpm，HUD 显示 `挡位 4` 与实时转速；换挡时播放轻微“咔哒”声
  （`updateGearShiftFx`）；自检 `rv gearbox` / `gear shift fx`。
- **引擎启动声**：上路时播放程序合成的打火/着车声（`engine_start.wav`），
  让“上车出发”有听觉反馈；自检 `engine start cue`。
- **倒车提示音**：挂倒挡（速度 < -0.5）后每 0.8s 响一声提示音（`beep.wav`），
  前进/停车自动停止；自检 `reverse beep`。
- **引擎水温**：高速/重载升温、低速/怠速散热（`stepEngineTemp`）；
  超过 110°C 时 HUD 变红、最高车速 ×0.65，并缓慢磨损引擎，
  松油门滑行或停车散热；冷车（水温 <60°C）动力逐步受限、20°C 时 ×0.85，
  油耗也最高 +12%（`engineColdPowerScale` / `engineColdFuelScale`），
  HUD 水温标蓝并显示 `冷车`；起步别急着飙；停车后引擎也会自然降温
  （`updateEngineTemp` 在驻车阶段继续调用）；雨/雪/雾天环境温度低，
  引擎升温更慢（`weatherEngineHeatScale`，雪天 ×0.85）；自检
  `engine temperature` / `parked engine cool` / `weather engine heat` /
  `cold engine power` / `cold engine fuel`。
- **机油保养**：机油寿命随里程下降（约 1%/100m），低于 20% 时动力 ×0.88、
  油耗最高 +8%（`engineOilPowerScale` / `engineOilFuelScale`），
  低于 15% 还继续行驶会加速发动机磨损（`oilEngineWearRate`），
  并在 HUD 显示红色 `机油 x%`；到**加油站**停靠会按缺失比例自动换机油
  （每 25% 收 1 金属，至少 1），读档保留机油状态；联机客机按
  `game_state.oil` 同步（`setOilLife`）；
  自检 `engine oil service` / `oil fuel penalty` / `oil engine wear` /
  `oil sync`。
- **冷却液**：随里程缓慢消耗（约 1%/500m），过热时额外泄漏；低于 30% 时
  升温更快（`coolantHeatScale`，最高 ×1.5）；低于 20% 时弹一次提示
  （`coolantLowText`）；HUD 显示 `冷却液 x%`，
  到加油站停靠会花 1 金属补满（`serviceCoolantAtGasstop`），读档保留；
  联机客机按 `game_state.coolant` 同步，联机加油站停靠同样会补冷却液；
  自检 `coolant service` / `coolant low hint`。
- **路面障碍**：行驶中可能遇到落石/废弃车堵住半幅路（`spawnDriveRoadblock`），
  约 40% 是倒下的枯树 + 落石（`roadblockLayout`），其余是废弃车 + 落石；
  带静态碰撞盒、必须打方向绕过；通过后自动清理，不留隐形墙；
  自检 `drive roadblock` / `roadblock layout`，截图 `start_mode=roadblock`。
- **野生动物横穿**：鹿/野兔会从路侧冲向另一侧（`spawnDriveDeer`），
  撞上会掉车体耐久并损伤货况，但同时掉落 1 份野味（生食材，可做熟食）——
  风险换食物；不追车、离开后自动清理；自检 `drive deer crossing` /
  `deer roadkill`。
- 车内两盏暖光灯可用 **L** 开关：灯带点光，关灯时直接 Despawn（`SetVisible`
  只藏网格、灯仍亮），再开会按原局部坐标重生并继续随车身倾斜。同机位夜间
  车内截图平均亮度 68.9 → 28.7（差 40.3），自检 `rv interior light toggle`。
- **夜间手电（F）**：下车步行且天黑时自动点亮一盏跟随视角的聚光灯
  （`rv_flashlight`，隐藏自身网格避免糊住视野），照亮前方 20m 的路面/建筑；
  回到车内或天亮自动移除。同机位对比平均亮度 48.4 → 67.9（差 19.6），
  自检 `rv flashlight`。
- **合作模式手电**：客户端用 `coop.localPos`/`lookYaw+lookPitch` 驱动同一盏灯，
  夜间、未上车时自动点亮；自检 `rv coop flashlight`，合作 smoke 通过。
- 雨天自带 3D 雨丝：步行围绕玩家、驾驶围绕房车（追逐视角也有雨幕），
  叠加屏幕雨线与 0.82 倍极速惩罚，湿滑路面手感更明显。
- **地面薄雾**：雾天（6/s）与深夜（2/s）在玩家/房车周围生成大颗粒、低透明度
  的缓慢漂移雾团，配合屏幕雾层，夜里开车有能见度压力；自检 `rv fog wisps`。
- **挡风玻璃水珠**：雨天切到驾驶席视角时，屏幕上有 18 组缓慢下滑的水珠/水痕
  （`windshieldDropCount`），与 3D 雨丝、屏幕雨线叠加；追逐视角不显示；
  自检 `windshield rain drops`，截图 `start_mode=raincab`。
- **挡风玻璃积雪**：雪天驾驶席视角下挡风玻璃上会有 14 组白色雪点
  （`windshieldSnowCount`），雨刷来回扫过；自检 `windshield snow drops`。
- **挡风玻璃裂纹**：车体耐久 <50% 后驾驶席视角出现裂纹线条，越低越多
  （`windshieldCrackCount`，最多 9 条）；自检 `windshield cracks`。
- **挡风玻璃泥点**：车身积灰 ≥40% 后驾驶席视角出现棕色泥点，越脏越多
  （`windshieldDirtCount`，最多 9 组），洗车后消失；驾驶中按 `G` 可喷玻璃水
  （消耗 1L 水、清洁度 +30%，`useWindshieldWasher`），不用停车也能清视野；
  车身积灰还会遮挡车顶太阳能板，最多损失 25% 发电（`solarDirtScale`）；
  截图 `start_mode=dirtycab`，自检 `windshield dirt` / `windshield washer` /
  `solar dirt scale`。
- **挡风玻璃起雾**：雨雪天或衣服湿透时驾驶席挡风玻璃会出现白雾，湿得越透越
  明显（`windshieldFogAlpha`）；打开车内取暖器会快速吹散（雾量降到约 18%），
  截图 `start_mode=wet`，自检 `windshield fog`。
- **雨刷**：雨天/雪天驾驶席视角下，两根雨刷在挡风玻璃下沿来回摆动
  （`wiperAngle`，1.8s 一个来回），只在画面底部约 20% 高度，不遮挡视线；
  自检 `rain wipers` / `wipers active`。
- **雨后积水**：下雨时在房车周围 4–19m 随机铺 7 块反光水洼
  （`rv_puddle`，高金属度/低粗糙度），雨停自动清除；房车开远 32m 会
  在新位置重新铺设，不会一路留在身后；自检 `rain puddles`。
- **雨天闪电**：雨中每 8–20s 触发一次全屏冷白闪光（0.5s 内衰减，HUD 层绘制，
  不影响光照状态），同时播放程序合成的低沉雷声（`thunder.wav`），
  给雨夜驾驶加节奏；自检 `rv lightning flash`。
- **雨停彩虹**：雨转晴/阴的白天，天空出现 6 色彩虹，约 10s 内淡出；
  截图 `start_mode=rainbow`，自检 `rainbow after rain`。
- **夜间萤火虫**：深夜且非雨天在玩家/房车周围 3–13m 生成暖绿微光（6/s，
  加法混合、2–4s 生命），营地草甸有细碎的夜间生气；自检 `rv fireflies`。
- **夜间蟋蟀声**：晴天/阴天的夜晚每 3.5–6.5s 播放一次程序合成的蟋蟀鸣叫
  （`cricket.wav`），雨雪天和白天自动安静；自检 `night crickets`。
- **白天鸟鸣**：晴天/阴天的白天每 4–9s 播放一次程序合成的鸟叫
  （`birds.wav`），雨雪天和夜晚自动安静；自检 `day birds`。
- **远处狼嚎**：夜晚、非雨雪且离营地超过 80m 时，每 45–90s 传来一次
  低沉的狼嚎（`howl.wav`），营地附近安全；自检 `night howls`。
- **夜间猫头鹰**：晴朗/阴天夜晚每 35–75s 传来两声低鸣（`owl.wav`），
  雨雪天和白天安静；自检 `night owls`。
- **夜空星星/月亮**：深夜（`starAlpha`）在屏幕上方绘制 90 颗确定性星点 +
  带柔光的月亮，星点会缓慢闪烁；每 14s 还会划过一颗流星
  （`shootingStar`）；截图 `start_mode=campnight`，
  自检 `night sky stars` / `shooting stars`。
- **白天太阳/云层**：太阳沿 `sunArc` 从东到西划过天空（06:00 东、12:00 最高、
  18:00 西），带两层柔光；4 团云随时间缓慢横移；雨天/雾天自动淡出，
  截图 `start_mode=campview`，自检 `day sky sun arc`。
- **日出/日落暖色**：`skyWarmth` 在清晨 5–8 点、傍晚 16–20 点把太阳/云染成
  暖橙色，并加一层地平线辉光；截图 `start_mode=sunset`，自检 `sunset tint`。
- **POI 门头招牌**：每个可进入地点在门头上方挂一块暖光招牌，夜间点亮、白天
  隐藏（`updatePoiSigns`），雨夜远处也能认出建筑；自检 `poi night signs`
  （14 块），截图 `start_mode=poinight`。
- **白天鸟群**：7 只 Blender 建模的低多边形鸟 `rv_bird.gltf`
  （`tools/gen_rv_wildlife_blender.py`，通过 MCP 生成：身体/头/喙/尾羽/双翼），
  绕当前区域飞行，带高度起伏与轻微翅膀起伏，夜间自动隐藏（`birdsActive`）；
  飞行朝向已修正为朝速度方向；截图 `start_mode=birdview`，自检 `birds day cycle`。
- **白天野兔**：5 只 Blender 建模的野兔 `rv_rabbit.gltf`（耳朵/眼睛/尾巴/四足）
  绕当前区域缓慢移动并蹦跳，朝向跟随移动方向，夜间自动隐藏
  （`rabbitsActive`）；用准星对准 22m 内的野兔开枪即可猎取，获得 1 份野味
  （生食材），种群约每 12 秒补回 1 只；截图 `start_mode=rabbitview`，
  自检 `rabbits day cycle` / `rabbit hunting` / `wildlife models`。
- **农场鹿群**：旧农场附近有 2 只 Blender 建模的鹿 `rv_deer.gltf`
  （躯干/脖颈/鹿角/四腿/白腹），绕谷仓缓慢游走，
  白天可见、夜间自动隐藏（`deerActive`）；按喇叭会惊走附近鹿群 20 秒
  （`scareAmbientDeer`）；用准星对准 26m 内的鹿开枪可猎取，获得 2 份野味
  （`huntAmbientDeer`）；公路横穿事件也使用同一模型；
  截图 `start_mode=deerview`，自检 `farm deer` / `scare farm deer` / `hunt deer`。
- **水塘野鸭**：最近的水塘上有 3 只 Blender 建模的野鸭 `rv_duck.gltf`
  （绿头/白颈环/黄喙/折叠翅膀）绕圈缓慢游动并轻微起伏，
  白天可见、夜间自动隐藏（`ducksActive`）；按喇叭同样会惊走它们
  （`scarePondDucks`）；截图 `start_mode=duckview`，
  自检 `pond ducks` / `scare pond ducks`。
- **白天蝴蝶**：6 只低多边形蝴蝶在草甸/花丛附近成对扇翅飞舞，
  夜晚与雨天自动隐藏（`butterfliesActive`）；自检 `butterflies day cycle`。
- **野生动物锚点**：鸟/兔/蝶停留在某一区域，不再绕着行驶中的房车转；
  停车后离锚点超过 45m 时会迁移到新区域重新出现；自检 `wildlife anchor`。
- **glTF 多材质修正**：prefab 未显式设置 `colorHex` 时，不再用默认白色覆盖
  glTF 第一个 primitive 的材质颜色；否则兔/鹿的身体、水塔首段钢架等会被洗白。
  修改在 `engine/src/scene/systems/draw_system.cpp`，野生动物截图可直接验证。
- 公路电线杆换成 Blender 建模的木杆 `rv_utility_pole.gltf`（锥形杆身、混凝土底座、
  横担、4 个陶瓷绝缘子、变压器、交替脚钉和警示牌），再用 `SetRotationY` 对齐路向；
  杆间补上 **两条电线**（沿横担两端、略低于杆顶），配合
  反光轮廓桩和路肩土色，让主路在荒野里有纵深；截图 `start_mode=poleview`，
  自检 `roadside power wires` / `roadside utility poles`。
- 营火新增一盏**轻微跳动的暖光**（隐藏灯罩网格、只保留点光，位置抖动模拟火苗），
  并叠加 **3 层递减的自发光火苗**（橙→黄、缩放/摆动随火光节奏），
  夜里营地/遮阳棚有视觉中心；自检 `campfire glow`（flames=3）。
- **篝火边休息**：夜里在营地篝火 3.4m 内步行停驻，体力按
  0.10/游戏分钟缓慢恢复（比睡觉慢，但不用回床上），并持续取暖
  （至少 20 分钟保暖，雪天免疫寒冷消耗）；任何时段站在点燃的篝火 4m 内
  也会持续保暖（`campfireWarmthNear`）；自检 `campfire rest` /
  `campfire warmth` / `campfire warmth near`。
- **篝火噼啪声**：走到火堆 14m 内，每隔 2.2–3.6s 播放一次程序合成的
  3D 柴火声（`fire.wav`，随距离衰减）；自检 `campfire audio`。
- **营火炊烟**：营火持续冒出一缕灰白炊烟（4/s，3–5s 生命，缓慢上升），
  白天远处也能看见营地；夜里守在点燃的篝火 35m 内会招来零星感染者
  （每 180 秒 25% 概率，`campfireSmokeRisk`，提示躲进车里或远离）；
  自检 `campfire smoke` / `campfire smoke risk`。
- **篝火火星**：燃烧时持续升起橙色小火星（6/s，加法混合），
  与火光/炊烟/噼啪声一起构成营地氛围；自检 `campfire embers`。
- **篝火燃料**：篝火初始约 12 游戏小时燃料，会随时间烧尽（火苗/暖光/炊烟/
  噼啪声一起熄灭）；走到火堆旁按 `G` 消耗 1 木材补充约 8 小时并重新点燃，
  燃料上限约 36 小时；雨/雪天消耗 ×1.4/×1.6（`campfireFuelScale`）；
  熄火时不能烤鱼/煮水/篝火边休息；每次烹饪还会消耗 10 游戏分钟燃料
  （`COOK_FUEL_MIN`，燃料耗尽自动熄火）；靠近时低燃料/熄灭会在
  屏幕底部提示添柴（`campfireHintText`）；篝火旁的**柴堆**每 60 游戏分钟
  可按 `E` 取 1 个木材（`gatherCampWoodpile`；联机客机按 `E` 由服务端补给）；
  自检 `campfire fuel` / `campfire hint` / `campfire wood at position` /
  `campfire weather` / `campfire cook fuel` / `camp woodpile`。
  联机时燃料由服务器推进，
  客机按 `game_state.fire` / `fireFuel` 同步点燃状态与剩余燃料
  （`setCampfireLit` / `setCampfireFuel`），客机按 `T` 也可添柴（服务端权威），
  自检 `campfire sync` / `campfire fuel sync`。保暖状态也通过 `game_state.warm`
  同步（`setWarmth`），睡饱状态通过 `game_state.rest` 同步（`setRested`），
  自检 `warmth sync` / `rested sync`。
- 营地陈设补上**两把木椅**（座面/靠背/四腿）、**篝火旁柴堆**、**晾衣绳**、
  **水桶**与**木箱堆**，和遮阳棚、木桌、物资箱、营地灯一起组成完整的生活区；
  自检 `camp props`（38 件）。
- 主路两侧铺 **1.4m 窄土肩**（避开营地/建筑），沥青边缘不再直接切草地，
  从远处看有碎石/泥土过渡；自检 `main road shoulders`。
- 主路两侧每隔约 46m 交错摆废弃车/石块（避开营地与建筑），
  增加“有人来过又废弃”的公路氛围；这些障碍物带静态碰撞盒（不挡主路），
  撞上会掉耐久；自检 `roadside debris`（debris=8 colliders=8）。
- 旧农场谷仓外摆 5 捆干草（避开正门与侧墙），强化农场地点辨识度；
  自检 `farm hay bales`。
- **农场风车**：谷仓东侧立一座 Blender 建模风车
  `rv_windmill_tower.gltf` + `rv_windmill_blade.gltf`
  （`tools/gen_rv_windmill_blender.py`，通过 MCP 生成；7m 格构塔 + 4 片 2.8m 叶片），
  叶片以 0.55 rad/s 持续旋转；走近按 `E` 可用风车水泵接 **30L** 水，
  每 60 游戏分钟一次；按 `R` 花金属 3 + 木材 2 升级水泵，冷却缩短到 30 分钟
  （升级状态随存档保存）；联机时客机走近按 `E` 同样由服务端接水；
  截图 `start_mode=windmillview`，
  自检 `farm windmill` / `windmill water` / `windmill upgrade`。
- **农场稻草人**：谷仓外农田里立一个低多边形稻草人（立柱/横杆/布身/草头/帽子，
  共 5 件）；自检 `farm scarecrow`。
- **农田作物**：谷仓西侧 4 行 × 6 列成排的低多边形作物，尺寸/朝向随机，
  让旧农场有可辨认的农田；截图 `start_mode=farmfield`，自检 `farm crops`。
- **小镇水塔**：小镇建筑群侧面立一座 Blender 建模的钢结构水塔
  `rv_water_tower.gltf`（`tools/gen_rv_water_tower_blender.py`，通过 MCP 生成）：
  石基、四柱、横梁/斜撑、服务平台/护栏、圆柱水箱、锥形顶盖、爬梯和落水管；
  远处可作地标；走到塔下按 `E`，消耗金属 5 + 木材 4 修好水塔，修好时水箱 +20L，
  之后把房车停到镇上会自动补满水（`repairWaterTower`，联机客机按 `U`）；
  截图 `start_mode=townview` / `start_mode=watertower`，
  自检 `town water tower` / `water tower repair`。
- **长线目标 · 修加油站油泵**：走到加油站油泵旁按 `E`，消耗金属 5 + 电子件 2
  修好油泵；之后加油永久 7 折（与老顾客折扣叠乘，`repairFuelPumpAt`），
  修好状态随存档保存；自检 `fuel pump repair`。
- **仓库无线电塔**：物流仓库旁立一座 Blender 建模的 13.6m 三角格构无线电塔
  `rv_radio_mast.gltf`（`tools/gen_rv_radio_mast_blender.py`，通过 MCP 生成：
  锥形三腿、横撑/斜撑、检修平台/护栏、微波天线、爬梯和地面设备柜），
  顶端红色信标夜间每 1.6s 闪烁一次（0.55s 亮）、白天熄灭；截图
  `start_mode=mastview`（夜间）/ `start_mode=mastday`（白天），自检 `radio mast`。
- **长线目标 · 修无线电塔**：走到塔下按 `E`，消耗金属 6 + 电子件 3 修好，
  顶端红灯从此常亮（白天也能远距离定位仓库），**地图上所有地点标记解锁**
  （不改变已探索计数），并收到应急补给（燃油罐 + 修理包）；
  材料不足会提示，修好后状态随存档保存；自检 `radio mast repair` /
  `mast reveals map`。
- **长线收尾 · 信号中继**：修好无线电塔后，HUD 顶部提示
  `▶ 信号中继：废弃小镇`；把房车停到小镇会触发一次“信号中继已恢复”总结卡
  （天数/货运/里程/钓鱼/探索 + 奖励：金属 10、电子件 5、燃料 30L），
  并随存档记录；完成后每天还会收到一次救援补给（金属+3 电子件+1 燃料+10L，
  `grantRelaySupply`，状态随存档）；截图 `start_mode=relay`，
  自检 `signal relay` / `relay daily supply`。
- **终局目标 · 荒原恢复**：当无线电塔、信号中继、小镇水塔、加油站油泵全部修好后，
  一次性发放终局补给（金属 15、电子件 6、布料 5、木材 8、燃料 30L、水 30L），
  并写入旅行日志；状态随存档保存；顶部状态条会显示 `基建 1/4` 的进度，
  完成后显示 `荒原已恢复`（`infrastructureStatusText`）；
  自检 `wasteland restored` / `infrastructure status`。
- **受损冒烟**：车体耐久 <40% 起灰烟、<20% 加浓，引擎 <25% 再加一层；
  烟从车头引擎舱升起，让“该修车了”先于数值出现；自检 `rv damage smoke`。
- **过热白汽**：水温 >105°C 时引擎舱冒出白色蒸汽（`engineSteamRate`），
  温度越高越浓，提醒松油门/停车散热；自检 `engine steam`。
- **尾气**：行驶/怠速时车尾排出淡灰烟（`rvExhaustRate`），冷车和车况差时更浓；
  自检 `rv exhaust`。
- **撞击反馈**：速度骤降 >1.5m/s 时车头爆出尘屑 + 少量橙色火花，并给驾驶
  相机 0.12–0.50s 的短促抖动（不影响驻车/步行镜头），同时播放受击音效；
  速度骤降 >4m/s 的重撞还会伤引擎/轮胎（`impactPartDamage`，引擎最多 -3、
  轮胎最多 -4）；自检 `rv impact shake`（shakeT + sfx=hurt）/
  `impact part damage`。
- HUD 中文文本改为手动 UTF-8 宽度居中/右对齐，避免非 1280 宽窗口下偏左/被裁。
- 车内墙板内缩、车窗改哑光深色并移除重叠侧门，消除墙板交会 z-fighting 与视角变色。

## 顺路货运合同

把已有节点变成可跑的日常目标，不新增地图：营地新增一块**货运板**（E 打开，
1–3 接单 / 0 放弃 / E 关闭）。每张合同给出目的地、货物、箱数、总重、
材料/燃料报酬、**预计往返油耗**（`jobFuelEstimate`）；距离越远、危险度越高，
报酬越高；约 20% 的合同还会额外奖励一件实用物品（修理包/鱼饵/燃油罐/防滑链），
结算卡显示 `物品+X`，自检 `job bonus item`。

- 接单后货物直接压进 `stats.weight`（载重条同步），加速/极速下降、
  超载油耗上升；**刹车也受影响**：`brakeRate()` 让载重 1.4 时减速度从
  9.0 降到 7.3 m/s²，满载下坡要提前点刹；**轮胎磨损也随载重加快**
  （`tireWearScale`，超载最高 ×2.2），粗糙路面磨得更快（碎石 ×1.25、
  泥泞 ×1.35，`surfaceTireWearScale`），急转弯/打滑也会额外磨胎
  （`slipTireWear`）。自检 `loaded braking` / `load tire wear` /
  `surface tire wear` / `slip tire wear`。
- **手刹（Shift）**：驾驶时按住 Shift 以 1.55× 脚刹减速度（空载 14.0 m/s²）
  减速，刹车灯亮；配合载重衰减，重载下坡更可控。自检 `handbrake rate`。
- **刹车热衰减**：连续重刹（踩 S 或手刹且车速 >2.5）会累积热量，
  制动力最低降到 70%（`brakeFadeScale`），松开后缓慢冷却；载重越大热得越快
  （`brakeHeatLoadScale`，超载最高 ×1.6），雨雪天散热更快
  （`brakeCoolScale`，雪 ×1.8 / 雨 ×1.5）；过热时顶部
  显示 `刹车过热 x%` 并提示松刹车，同时偶发刹车尖叫（`brakeSquealActive`）；
  雨/雪天刹车效率再降至 92%/95%（`weatherBrakeScale`）；
  自检 `brake fade` / `brake squeal` / `wet brakes` / `brake heat scales`。
- 车顶生成对应的货物箱（`rv_cargo_crate`），**按货物类型换颜色**：
  医疗箱白色、机械件深灰、电子件蓝色、粮袋木色（`jobCargoPrefab`），
  跟随车身俯仰/侧倾；接单时车顶会喷一次装货尘屑并浮字“装货 N 箱”
  （`jobLoadFx`），送达/放弃时在车顶喷卸货尘屑并浮字“卸货 N 箱”
  （`jobUnloadFx`）；自检 `cargo crate variants`。
- **货况**：急刹/撞击按速度差损伤货物（`jobApplyImpact`），送达报酬按
  `0.55 + 0.45×货况` 结算；HUD 追踪条实时显示货况百分比（<80% 变黄、
  <50% 变红），开得稳才能拿满钱。
- 开到目的地附近（14m）自动结算材料与燃料，HUD 顶部追踪条显示剩余距离、
  按当前车速估算的预计分钟数（`jobEtaMinutes`）与进度；合作模式由服务器
  判定到点，`game_state.job` 广播给所有客户端；自检 `job eta`。
- 导航辅助：目的地进入视野时头顶显示金色菱形标记与距离；背对/离开视野时
  屏幕中上方显示指向箭头 + 距离；世界地图上用金色圆环标出当前合同目标，
  跑长途不会跑错岔路。自检 `job bearing arrow`。
- **限时急单**：约 30% 的合同带截止时间（`deadlineAbs`，按跨天绝对分钟），
  报酬 ×1.4；HUD 追踪条显示 `[急 N分]`（剩余 ≤60 分转红），超时货物退回、
  没有报酬；若在剩余时间 ≥ 一半时交单，额外 +10%（`urgentEarlyBonus`，
  结算卡标注“急单提前 +10%”）。自检 `job urgent expiry` /
  `urgent early bonus`。
- **易碎货**：约 20% 的合同带 `[易碎]` 标记，报酬 ×1.25，但撞击掉货况翻倍
  （0.10 vs 0.05 每 m/s）；雨天行驶还会缓慢受潮（0.006/s），
  HUD 会提示尽快送达或避雨；自检 `fragile cargo damage` /
  `rain damages fragile cargo`。
- **活畜**：约 10% 的合同带 `[活畜]` 标记（报酬 ×1.30），撞击掉货况最高
  （0.12/m/s）、急转弯也按易碎货阈值扣货况；适合平稳驾驶；
  自检 `livestock cargo damage`。
- **冷藏药品**：新增稀有货物（白色医疗箱造型，26kg）；可与其他货物一样接单，
  冰箱通电时可当冷柜延缓变质；自检 `job cargo variety`。
- **危险品**：约 6% 的合同是 `[危险品]` 化工原料（报酬 ×1.55，50kg）；
  撞击/急转弯掉货况更快，速度骤降 >4m/s 时还会泄漏并伤到驾驶员
  （`hazmatLeakDamage`，最多 -12 生命）；自检 `hazmat cargo`。
- **急转弯甩货**：用横向加速度（横向 G）判断，超过 0.55g（易碎货 0.40g）
  开始按秒扣货况，猛打方向会甩坏货物并提示“稳住方向”；自检 `corner cargo loss`。
- **轮胎尖叫**：横向 G >0.55 且车速 >4 m/s 时播放程序合成的轮胎尖叫
  （`squeal.wav`，0.7s 冷却，与甩货阈值一致）；自检 `tire squeal`。
- **雪地雪雾**：雪天行驶时车轮卷起白色雪雾（`snowSprayKind`），
  覆盖原本的尘土颜色，冬季路况更有代入感；自检 `snow spray`。
- **积水飞溅**：雨天高速压过积水时，车轮溅起水花（`puddleSplashActive`），
  与雨后积水系统联动；车速 >6m/s 压过积水还会出现水滑，局部抓地再降
  （`puddleGripScale`，最多 -0.14）；自检 `puddle splash` / `puddle hydroplane`。
- **易腐货**：约 15% 的合同带 `[易腐]` 标记，报酬 ×1.15；行驶时货况随时间
  缓慢下降（0.002/s），低于 80% 会提示“开始变质”，适合规划短途或优先送达；
  若有通电冰箱，可当冷柜使用、变质速度减半（`perishableDecayRate`）；
  自检 `perishable cargo` / `perishable cold storage`。
- **双站路线**：约 25% 的合同有两个卸货点（`[2站]`），HUD 显示 `[1/2]`；
  第一站到点只推进目的地并提示，第二站才结算（报酬额外 +2 金属/+1 木材/+4L 燃料）；
  世界地图上同时标出 1/2 两站（当前站高亮），截图 `start_mode=routemap`；
  自检 `two-stop delivery`。
- **今日首单**：每天完成的第一单结算 +25%（`lastJobDay` 随存档保存），
  结算卡标注“今日首单 +25%”，货运板上也会显示“待领取/已用”；
  睡一觉再跑单更有意义，自检 `daily first job bonus` / `daily bonus status`。
- **货运信誉**：完成单数每 5 单提高 2% 基础报酬（上限 +30%），
  并随单数升级称号：新手 → 熟手（5 单）→ 可靠（15 单）→ 老练（30 单）→
  金牌（50 单）；货运板右上角显示 `信誉 x1.12 · 可靠（30 单）`；
  长期跑单越跑越赚，自检 `job reputation` / `job reputation rank`。
- **连续送达**：从连续第 3 单起每单再 +2%（上限 +10%），
  超时或主动放弃合同会清零；货运板显示 `连送 5 单 ×1.06`，
  结算卡标注“连送 N 单”；随存档保存，自检 `job streak bonus`。
- **夜间送达 +10%**：在夜晚（20:00–06:00）完成货运，报酬额外 ×1.10，
  结算卡标注“夜间 +10%”；夜跑视线差、风险高，但收益更好，
  自检 `night delivery bonus`。
- **夜间驾驶疲劳**：连续开夜车超过 120 游戏分钟后体力消耗加快
  （`nightFatigueExtra`，最高 +0.02/游戏分钟），HUD 提示停车睡觉；
  同时屏幕四周出现疲劳暗角并按呼吸节奏脉动（`fatigueAlpha`），
  还会叠加轻微的方向游移（`nightSteerWander`，幅度 ≤0.03），越久越明显；
  睡觉清零并进入 **睡饱** 状态 240 游戏分钟（期间疲劳积累减半，状态面板显示
  `精神不错 xx 分钟`）；喝热咖啡减 60 分钟夜驾时间，并获得 120 游戏分钟
  **咖啡清醒**（疲劳额外 -60%，状态条显示 `咖啡清醒 xx 分钟`
  `coffeeBoostMin`），形成“夜跑收益 vs 疲劳”的取舍；
  自检 `night fatigue` / `rested bonus` / `coffee alertness` /
  `fatigue vignette` / `fatigue steer wander`，截图 `start_mode=tired`。
- **雨天送达 +8%**：雨天完成货运额外 ×1.08（湿滑路面的危险补贴），
  与夜间/首单加成叠乘；结算卡标注“雨天 +8%”，
  自检 `rain delivery bonus`。
- **雪天送达 +12%**：雪天完成货运额外 ×1.12（结冰路面风险更高），
  结算卡标注“雪天 +12%”，自检 `snow delivery bonus`。
- **雾天送达 +6%**：雾天能见度差，完成货运额外 ×1.06，结算卡标注“雾天 +6%”；
  自检 `fog delivery bonus`。
- **追踪条加成提示**：驾驶/步行时货运追踪条会实时显示当前可得的送达加成
  （`夜间+10%` / `雨天+8%` / `雪天+12%` / `雾天+6%`），方便决定是否现在交付；
  自检 `delivery bonus tags`。
- **省油驾驶 +5%**：接单后记录起始里程/耗油，本单平均油耗 ≤1.4L/100m 时
  结算额外 ×1.05，结算卡标注“省油 +5%”；平稳驾驶既省油又多赚；
  自检 `eco driving bonus`。
- **完好送达 +5%**：交付时货况 ≥95% 额外 ×1.05（`cargoPristineBonus`），
  结算卡标注“完好 +5%”；与急转弯甩货/撞击掉货况形成取舍；
  自检 `cargo pristine bonus`。
- **每日目标**：每天随机一条（完成 2 单货运 / 钓 3 条鱼 / 探索 1 个新地点 /
  行驶 500m / 做 2 份热饭或鱼汤 / 维修或升级 1 次 / 采集 4 份野果或补给 /
  省油完成 1 单货运），进度随对应行为累加，完成给燃料/材料并弹提示；
  小地图上方实时显示 `今日目标 … 1/3`（完成后显示 ✓），地图底部也有，
  跨天自动刷新，随存档保存；自检 `daily goal` / `daily goal pool` /
  `forage daily goal` / `daily goal hud text` / `eco driving bonus`。
- 放弃合同会卸货并恢复重量，不扣材料（轻惩罚：白跑一趟）。
- **刷新合同**：货运板上按 `R` 花 1 金属重新抽三张合同，遇到不顺路的单子
  可以换一批；金属不足会提示；自检 `job reroll`。
- **以物易物**：货运板第 4–9 项可以把多余物资换成需要的资源：
  布料 x3 → 金属 x2、电子件 x2 → 燃油罐 x1、金属 x4 → 燃料 +12L、
  金属 x4 → 防滑链 x1、金属 x3 → 修理包 x1、野浆果 x4 → 鱼饵 x2；
  第 7 项按 `T` 可用金属 x4 → 备胎 x1（爆胎时按 R 直接换），
  第 8 项按 `Y` 可用生鱼 x3 → 金属 x2，
  第 9 项按 `U` 可用烟熏鱼 x2 → 金属 x3；
  材料不足时整行变暗、按了也会提示；货运板高度按合同/交易数量动态计算
  （`jobPanelLayout`），9 条交易 + 3 张合同在 720p 下也不会溢出；
  自检 `camp barter` / `repair kit trade` / `berry bait trade` /
  `spare tire trade` / `fish trade` / `smoked fish trade` /
  `job panel layout`。
- **路牌笔记**：8 个固定地点各散落一张可阅读的纸片，走近按 `E` 阅读并写入
  旅行日志（世界氛围短文）；集齐全部 8 张一次性奖励金属+8、电子件+2、
  燃料+15L，已读状态随存档保存；已探索地点的未读笔记会在地图上标出白点
  `笔记`；联机时客机按 `E` 由服务端读取，已读位串通过 `game_state.notes`
  同步；截图 `start_mode=notemap`，自检 `lore notes` / `lore note map` /
  `notes mask`。
- **长期里程碑**：探索地点达到 3/5/8/12、完成货运达到 5/10/20 单、
  行驶里程达到 2/10/30km 时，一次性发放金属/电子件/布料/燃料奖励
  （`checkMilestones`），已领取的里程碑随存档保存；
  地图底部还会提示“下一里程碑”（含里程进度）；
  自检 `exploration milestone` / `distance milestone`。
- **全车升级奖励**：引擎/轮胎/货架/鱼竿/水箱/油箱全部升到 Lv3 后，
  一次性奖励金属+10、电子件+5、燃料+20L（`checkUpgradeMilestone`，
  随存档保存）；自检 `all upgrades reward`。
- **结算卡**：送达/超时后在屏幕中上方弹出 3.6s 结果面板，列出货物、货况条、
  报酬/燃料与累计完成单数；自检 `job result card`。
- **最近货运**：地图左下角列出最近 3 单（货物 → 目的地、货况%），
  最多保留 5 条；自检 `job history`。
- **进度持久化**：`saves/layout.json` 现在也保存行程里程/油耗、已探索地点、
  累计货运单数与当前天气/剩余时长，以及车内灯/远光灯开关、电池电量、生食材
  腐败进度、引擎水温/四轮胎压/爆胎状态，读档后地图迷雾、行程电脑、天气、
  灯光、电力/保鲜和车辆保养状态不会清零；
  自检 `save progress stats` / `save vehicle condition`。
- **自动存档**：完成/超时货运、睡醒、修好无线电塔、呼叫拖车后静默写档
  （`autoSave`，不覆盖当前提示），右上角短暂闪一下 `已自动保存`
  （`autoSaveFlashT`），减少意外退出丢进度；截图 `start_mode=saveflash`，
  自检 `auto save` / `auto save flash`。
- 首次抵达每个地点会发一次性补给（金属片/布料/燃料，危险地点更多），
  地图右下角显示 `已探索 X / N · 笔记 Y/8`（`loreProgressText`），
  把“跑图”变成有回报的循环；自检 `lore progress text`。
  跑遍全部 8 个固定地点（加油站/废宅/商场/小镇/仓库/农场/湖边/诊所）后
  再发一次性奖励：金属+12、电子件+4、布料+4、燃料+20L，
  状态随存档保存；自检 `explore all reward`。
- **地点特色掉落**：不同 POI 的物资箱有专属物品——诊所常出修理包/罐头、
  农场出种子/生食材、加油站出燃油罐/瓶装水、湖边营地出鱼饵/生鱼、
  仓库出修理包/燃油罐、商场/小镇出水与食物；自检 `poi loot variety`。
- **路边补给箱**：主路旁有 2 个可搜刮补给箱（金属/布料，概率出修理包/燃油罐），
  搜刮后约 180 游戏分钟再生；长途驾驶时值得停车搜一下；小地图/世界地图会标出
  未搜刮的补给箱；截图 `start_mode=cachemap`，自检 `road caches`。
- **路边抛锚车**：白天非雪天驾驶时偶尔在路旁出现一辆冒火花的抛锚车，
  停车走近按 `E` 可搜刮金属，并可能获得燃油罐/燃料/修理包；开远后自动清理；
  自检 `stranded car`。
- **路边搭车客**：白天非雪天偶尔有人站在路旁招手，停车走近按 `E` 给他 5L 燃料，
  换回金属 3–5 与一件随机补给（电子件/罐头/修理包），并写入旅行日志；
  还会指路到最近的未探索地点（方向 + 距离，`hitchhikerHintText`）；
  燃料不足会提示；开远后自动清理；自检 `hitchhiker` / `hitchhiker hint`。
- **地图探索迷雾**：营地周边地标默认已知；程序化生成的地点只有亲自抵达过
  才显示名字，未去过的只显示灰色 `?`（货运合同仍会给出目的地名字），
  自检 `map discovery fog`。

## 夜间前大灯

夜晚开车时车头自动点亮两盏聚光灯（`rv_headlight`），随车身偏航/俯仰/侧倾旋转，
照亮前方约 38m 的路面；雾天/雨天行驶也会自动开灯（`needHeadlights`），
白天或停车时整个灯实体移除，不占场景灯光槽；自检 `headlights in weather`。

- 引擎侧修正：`draw_system` 现在把 spot light 的 `spotDir` 按实体旋转到世界空间，
  prefab 灯光终于能"装在车上"跟随车辆转向（此前只支持固定世界方向）。
- 夜空/雾色也随昼夜曲线变化：新增 `SetEnvironmentField` 脚本绑定，直接改
  `SceneEnvironment` 的 `skyTop` / `skyHorizon` / `fogColor` / `ambientColor` /
  `ambientStrength`（每 10 游戏分钟量化一次，避免 IBL 每帧重建）。22:00 的
  天空、远雾和环境光会一起压暗，车灯才真正读得出来。
- 验证：`nightbeam` / `nightoff` 两个同机位夜景截图对比，车头前方区域平均
  RGB 差 **23.9**（峰值 248），确认光斑真实存在；`rv night headlights` 自检
  覆盖夜间生成 2 盏 / 白天 0 盏，`rv night sky environment` 覆盖环境绑定。
- **远光灯（H）**：夜间驾驶按 H 切换高亮 prefab（强度 9 / 半径 55 / 锥角 24°），
  重建灯实体即时生效；追逐视角下远处路面亮度 **+4.1**，自检 `rv high beam`
  （近/远/切回均为 2 盏）。远光会招来零散感染者——夜间开远光约每 75 秒有 45%
  概率刷一波（`highBeamAttracts`），顶部状态条提示 `远光（招感染者）`，
  自检 `high beam risk`；呼应废宅纸条“别在夜里开远光”。
  同时夜间远光会惊走约一半鹿群，降低夜间撞鹿概率
  （`deerAvoidsHighBeam`，用感染者风险换视野），自检 `deer avoid high beam`。

## 运行 / 验证

```powershell
# 直接跑 loose scene（最快）
.\build\neon_game.exe --scene projects\rv\assets\scenes\garage.json --scripts projects\rv

# 截图
.\build\neon_game.exe --scene projects\rv\assets\scenes\garage.json --scripts projects\rv `
  --smoke-test 120 --screenshot out.png 90
```

资源校验（prefab / glTF / 贴图引用）：

```powershell
python tools\validate_rv_assets.py
# scanned 199 JSON files, 156 asset references
# OK: all referenced RV assets exist
```

验证钩子（放在 `projects/rv/` 下）：

- `selftest_on.txt`：启动时跑完整系统自检，结果写到 `selftest_result.txt`。
- `autopilot_on.txt`：自动上路、靠站、搜箱、收工。
- `coop_clamp.txt`：合作测试时把玩家限制在房车前方（便于截图/稳定复现）。
- `coop_drive.txt`：合作测试时玩家 1 在 2 秒后自动坐上驾驶席。
- `coop_actions.txt`：合作测试时 6 秒后自动搜一个物资箱并切换灶台状态。
- `coop_cook.txt`：合作测试时 2 秒后给一份生食材并调用灶台 `cookRecipe`，
  日志 `[coop-cook] stove meal 0->1 ok=true`，用于验证新灶台模型的交互钩子。
- `coop_build.txt`：合作测试时槽位 1 自动放置太阳能板/储物箱并拆除储物箱。
- `coop_buildmode.txt`：客户端启动后直接进入建造模式（UI/截图验证）。
- `coop_board.txt`：槽位 1 在 5s 上车、9s 下车，用于验证进出状态同步。
- `coop_job.txt`：服务端 3s 自动接第一张顺路货运合同并广播，8s 传送到目的地，
  日志 `[coop-job] accept=...` / `[coop-job] delivered ...`，验证服务端权威结算+
  客户端 `game_state.job` 同步。
- `coop_lights.txt`：服务端 5s/9s 切换车内灯，日志
  `[coop-lights] server toggle on=... lamps=N` 与客户端 `client apply ... lamps=N`，
  验证 `SetVisible` 改 `Despawn` 后灯真正熄灭（lamps 0↔2）。
- `coop_horn.txt`：服务端 3s 在房车旁生成 1 只感染者并按喇叭，日志
  `[coop-horn] scared=1 horde=0`，验证联机喇叭由服务端权威吓退。
- `coop_highbeam.txt`：客户端 3s 发送远光灯切换，服务端日志
  `[coop-high] server toggle high=true lamps=N`，客户端日志
  `[coop-high] client sent`，验证远光状态通过 `game_state.high` 同步。
- `coop_refuel.txt`：服务端 3s 把油量降到 20L 并停在营地，日志
  `[coop-refuel] node=camp fuel=60.0 water=120.0 metal=97 cost=0`，
  验证联机也走单机同一套到站补给（营地免费、加油站扣金属）。
- `coop_service.txt`：服务端 3s 把机油/胎压/冷却液降到低值并停在加油站，日志
  `[coop-service] demo oil=true/4 air=true/1 coolant=true/1 oilLife=100 pressure=2.4`，
  验证联机加油站也换机油/充气/补冷却液。
- `coop_repair.txt`：服务端 3s 把引擎打到 40%、给 1 个修理包并现场维修，日志
  `[coop-repair] demo ok=true engine=75 kits=0`，验证联机 R 键维修由服务端权威结算。
- `coop_fuel.txt`：服务端 3s 把油量降到 20L、给 1 个燃油罐并按 Q 加注，日志
  `[coop-fuel] demo ok=true fuel=30.0 cans=0`，验证联机用燃油罐补给。
- `coop_workbench.txt`：服务端 3s 把引擎打到 40%、给材料并按 K 维修最差部件，日志
  `[coop-shop] demo ok=true engine=65`，验证联机工作台维修。
- `coop_cookmeal.txt`：服务端 3s 打开灶台、给生食材并按 C 做热饭，日志
  `[coop-cook] demo ok=true stove=true meal=2`，验证联机共享做饭。
- `coop_mast.txt`：服务端 3s 把房车移到无线电塔旁、给材料并按 N 修塔，日志
  `[coop-mast] demo ok=true fixed=true`，验证联机也能修复信标/解锁地图。
- `coop_relay.txt`：服务端 3s 设置修塔状态并停到废弃小镇，日志
  `[coop-relay] demo ok=true jobs=7 km=3.2`，客户端收到
  `[coop-main-event] 信号中继已恢复`，验证联机收尾。
- `coop_ping.txt`：服务端 3s 广播一次位置标记，日志
  `[coop-ping] demo ok=true marker=(18,10) t=12`，客户端收到
  `[coop-main-event] P1 标记了位置`；标记会在世界与小地图上显示 12 秒，
  验证联机沟通。
- `coop_fire.txt`：服务端 3s 把房车移到篝火旁添柴，日志
  `[coop-fire] demo ok=true wood=38 fuel=1182 on=true`，验证联机添柴。
- `coop_berry.txt`：服务端 3s 站到浆果丛旁采集，日志
  `[coop-berry] demo ok=true berries=2`，验证联机采浆果。
- `coop_pond.txt`：服务端 3s 站到湖边放鱼笼，日志
  `[coop-pond] demo ok=true trap=true`，验证联机放置鱼笼。
- `coop_cache.txt`：服务端 3s 站到路边补给箱旁搜刮，日志
  `[coop-cache] demo ok=true metal=164 cloth=28`，验证联机补给箱。
- `coop_water.txt`：服务端 3s 站到风车旁接水，日志
  `[coop-water] demo ok=true water=107.7 cd=60`，验证联机风车水泵。
- `coop_note.txt`：服务端 3s 站到路牌笔记旁阅读，日志
  `[coop-note] demo ok=true mask=100000`，验证联机笔记读取与同步。
- `coop_vending.txt`：服务端 3s 站到加油站售货机旁购买，日志
  `[coop-vending] demo ok=true metal=212`，验证联机售货机。
- `coop_chains.txt`：服务端 3s 切换防滑链，日志
  `[coop-chains] demo on=false`，验证联机防滑链由服务端权威切换。
- `coop_wood.txt`：服务端 3s 站到营地柴堆旁取木材，日志
  `[coop-wood] demo ok=true wood=40 cd=60`，验证联机柴堆补给。
- `coop_veh.txt`：服务端 3s 写入车况并广播（含爆胎轮位/清洁/装甲），日志
  `[coop-veh] demo token=72:60:55:80:95:0:...:1:2:0:0`，验证联机车况同步。
- `coop_maint.txt`：客户端 3s 按 O 打开保养面板，日志
  `[coop-maint] client open=true rows=8`，验证联机客机也能看车况。
- `coop_campfire.txt`：服务端 3s 点燃篝火并烤鱼，日志
  `[coop-campfire] demo ok=true fire=true fuel=645`，验证联机篝火烹饪。
- `coop_nap.txt`：服务端 3s 小睡 2 小时，日志
  `[coop-nap] demo ok=true clock=726->846`，验证联机小睡（客机按 4）。
- `coop_clinic.txt`：服务端 3s 把生命打到 40% 并停到诊所，日志
  `[coop-clinic] demo ok=true health=70 cloth=26 water=76`，验证联机诊所包扎。
- `coop_tower.txt`：服务端 3s 给材料并修好小镇水塔，日志
  `[coop-tower] demo ok=true fixed=true water=98`，验证联机水塔修复。
- `coop_pump.txt`：服务端 3s 把房车开到加油站、给材料并修好油泵，日志
  `[coop-pump] demo ok=true fixed=true`，验证联机油泵修复。
- `coop_highrisk.txt`：服务端 3s 切到夜间 + 开远光并强制计时，日志
  `[coop-highrisk] horde spawned`，验证联机夜间远光招感染者。
- `coop_smoke.txt`：服务端 3s 把房车停到篝火旁、点篝火并强制计时，日志
  `[coop-smoke] horde spawned`，验证联机夜间篝火烟味招感染者。
- `coop_offer.txt`：服务端 3s 打开货运板并广播三张合同，日志
  `[coop-offer] demo offers=3 token=...`，客机 HUD 弹出 `1/2/3` 选择面板。
- `coop_walk.txt`：客户端按住前进，便于网络 smoke 看到受控角色位移。
- `coop_sitdemo.txt`：在房车旁生成一个播放 `Sit` 骨骼片段的预览角色。
- `coop_animdemo.txt`：内容 `sit` / `board` / `stand` / `dooropen` / `doorclose` /
  `step` / `carry`，生成一个循环播放对应片段的预览角色（近距离固定镜头），
  用于检查手工关键帧姿态。
- `coop_sitview.txt`：从房车驾驶室看向乘客席的固定镜头，用于双人验证坐姿。
- `coop_carryview.txt`：槽位 2 的固定镜头跟随槽位 1，用于验证搜刮时的 `Carry` 片段。
- `coop_glassview.txt`：槽位 2 的固定镜头贴近当前 POI 正门，用于验证可破碎橱窗。
- `coop_propview.txt`：槽位 2 的固定镜头对准当前 POI 的货物/药柜（仓库托盘、
  谷仓货架木箱、诊所药柜），用于验证包装图集。
- `coop_doortest.txt`：内容 `depot` 或 `farm`；把两名玩家放到对应门口，先顶着关闭的
  门走（碰撞应挡住），5s 后服务器开门并继续走（应能穿过），日志
  `[door-test] closed/crossed/open`。
- `coop_doorview.txt`：槽位 2 使用车外固定镜头，便于检查真实门洞、车门开合和门口坐姿乘客。
- `coop_ruin.txt`：合作测试传送到废宅商店门口，两名玩家 3–5s 进门、5–8s 在店内、
  8–10s 出门，用于验证可进入建筑与共享物资箱。
- `coop_gas.txt`：同上，但传送到废弃加油站商店门口（含雨棚/油泵）。
- `coop_depot.txt`：同上，但传送到物流仓库装卸门门口（货架/托盘/月台）。
- `coop_farm.txt`：同上，但传送到旧农场谷仓门口（畜栏/干草/饲料槽）。
- `coop_mall.txt`：同上，但传送到购物中心店门口（玻璃店面/货架/服装架）。
- `coop_lake.txt`：同上，但传送到湖边木屋门廊（壁炉/床/桌椅/门廊）。
- `coop_clinic.txt`：同上，但传送到路边诊所门口（红十字/玻璃门/药柜/诊床）。
- `coop_poiview.txt`：店内固定镜头（框住两名玩家、货架、柜台和物资箱）。
- `coop_poiext.txt`：店外全景固定镜头（商店 + 雨棚/油泵/装卸月台/谷仓等）。
- `start_mode.txt`：`inside` / `inside_night` / `night` / `place` / `place_night` /
  `drive` / `map` / `look_back` / `look_left` / `look_right` / `look_down` / `look_up` /
  `furnview`（车内家具墙）/ `furnall`（电视/卫浴/药柜/武器架/暖器）/
  `utilall`（水箱/电池/发电机/炮塔/种植箱/咖啡机）/ `utilclose`（电池/发电机/炮塔特写）/
  `utilroof`（车顶太阳能板/通风扇，驾驶追逐视角）/
  `rvfront`（房车正面）/ `side`（房车侧面）/
  `poi`（废宅商店门口）/ `gas`（加油站门口）/ `warehouse`（仓库月台）/
  `farm`（旧农场谷仓）/ `mall`（购物中心店门口）/ `lake`（湖边木屋）/
  `clinic`（路边诊所）/ `jobview`（营地货运板菜单）/ `jobdrive`（载货上路，
  车顶货物+顶部货运追踪条）/ `roadside`（主路反光轮廓桩）/
  `nighthead`（夜间驾驶，追逐视角）/ `nightbeam`（车头前看大灯）/
  `nightoff`（同机位关灯对照）/ `nightbeam_high`（远光灯对照）/ `jobmarker`（货运世界目标标记）/
  `jobmap`（地图上的货运目标圈）/ `campview`（营地遮阳棚/木桌/营地灯）/
  `brakeview`（车尾刹车灯点亮，对照 `rvrear`）/ `raindrive`（雨天驾驶雨幕）/
  `raincab`（雨天驾驶席视角 + 挡风玻璃水珠）/ `fogdrive`（雾天驾驶地面薄雾）/
  `lightning`（雨天闪电全屏闪光）/
  `inside_dark`（夜间车内关灯，对照 `inside_night`）/
  `tripview`（行程电脑 HUD）/
  `urgentjob`（限时急单 HUD 与目标）/ `flashlight`（夜间手电，对照 `flashlight_off`）/
  `campnight`（夜间营地：营火暖光/遮阳棚灯）/ `jobresult`（交付结算卡）/
  `jobaway`（背对目标时的屏幕边缘箭头）/ `poinight`（夜间 POI 门头招牌）/
  `routemap`（双站路线地图标记）/ `windmillview`（农场风车）/
  `farmfield`（农场作物田）/
  `townview`（小镇水塔）/ `journal`（旅行日志面板）/
  `fishbook`（鱼类图鉴）/ `help`（操作说明）/
  `rainbow`（雨停彩虹）/ `sunset`（日落暖色）/ `snow`（雪天）/
  `relay`（信号中继总结卡）/ `tired`（夜间疲劳暗角）/
  `newgame`（首次进入提示）/ `saveflash`（自动存档提示）/
  `trapmap`（地图上的鱼笼标记）/
  `cachemap`（地图上的补给箱标记）/ `notemap`（地图上的笔记标记）/
  `smoketest`（车体 25%、引擎 15% 冒烟）。

自检覆盖 433 项：生存、做饭/鱼汤、咖啡、钓鱼、修车/升级引擎、自由摆放、昼夜灯光、天气、
高度场剖面/草丘/扩展高度场/地形分块 LOD/道路压平/地面跟随/坡面倾斜/车内倾斜/四轮接地/分轮行程/车轮实体/前轮转向/物理悬挂绑定/姿态回读/轮胎抓地绑定/轮胎抓地模型/偏航姿态回读/路面材质表/路面摩擦/阿克曼转向/转向助力/自动回正/滑移牵引/滑移率/滑移曲线/联合滑移/Pacejka/胎压/载荷敏感/胎温/四轮独立胎温/4 条胎面带/横向传导/逐顶点风摆/Voronoi 碎窗/玻璃种子广播/车轮刚体绑定/车轮刚体/圆柱滚动车轮/客户端车轮预测/姿态外推回正/车轮滚动、废宅商店/加油站/物流仓库/旧农场/购物中心/湖边木屋/路边诊所店内物资箱（6/6）、
POI 墙体碰撞/门洞通行、营地货运板/接单载重/到点结算/放弃卸货/货损打折、
货运目标指定/世界标记/地图目标圈、公路反光轮廓桩、营地陈设（遮阳棚/木桌/营地灯）、
夜间前大灯（聚光灯随车身旋转）、夜空/雾色环境绑定、刹车/倒车尾灯、
首次抵达探索奖励、燃油-车速/载重曲线、车内灯 L 开关、行程电脑、
地图探索迷雾、公路电线（跨杆双线）、自动挡位/转速、夜间手电、营火暖光、
货运结算卡、主路土肩、行程/探索进度持久化、合作模式手电、地面薄雾、
屏幕外货运箭头、受损冒烟、引擎音量随车速、撞击抖动/尘屑、雨天闪电、
路边废弃车/石块、远光灯、天气持续/预报、钓鱼鱼种/纪录、易碎货运、湿滑路面、
每日首单加成、POI 夜间招牌、挡风玻璃水珠、载重刹车、太阳能夜间出力、
手刹、农场干草捆、胎压维护、鱼饵、货架升级、驾驶罗盘、货运历史、营火火苗、
电池充放电、白天鸟群、电力舒适、鱼竿升级、生食材腐败、每日目标、
双站货运、野兔、睡醒晨报、路面障碍（落石/废弃车）、燃油罐加注、
野生动物横穿、引擎水温等。

## 网络合作（主世界 2–4 人）

服务器权威的合作模式已并入 `garage.json` 主世界：同一辆房车、同一组需求/家具/搜刮物资，
支持 4 个玩家槽位。`coop_test.json` 仍保留为更轻量的 2 人协议调试场景。

```powershell
# 终端 1：权威服务器（主世界）
.\build-msvc\Release\neon_server.exe `
  --scene projects\rv\assets\scenes\garage.json --scripts projects\rv --port 26050

# 终端 2：玩家 1（先加入 → 槽位 1）
.\build\neon_game.exe --connect 127.0.0.1:26050 `
  --scene projects\rv\assets\scenes\garage.json --scripts projects\rv --name alice

# 终端 3：玩家 2（后加入 → 槽位 2）
.\build\neon_game.exe --connect 127.0.0.1:26050 `
  --scene projects\rv\assets\scenes\garage.json --scripts projects\rv --name bob

# 终端 4/5：玩家 3/4（槽位 3/4，可选）
```

- 操作：`WASD` 移动、鼠标视角、`F` 上/下驾驶席、`L` 车内灯、`G` 灶台开关、
  `B` 合作建造、`E` 搜附近物资箱/上下车、`1` 吃饭、`2` 喝水、`3` 睡觉；
  驾驶时 `H` 远光灯、`X` 喇叭（吓跑 26m 内感染者、附近鹿以及鸟/野兔，0.8s 冷却）、
  `R` 现场维修、`Q` 燃油罐加注、`K` 维修最差部件、`C` 灶台做热饭、`N` 修无线电塔、
  `P` 标记位置；步行在房车旁也可按 `X` 鸣笛，按 `C` 取下/装上防滑链。
- **车内灯真正熄灭**：`rv_lamp` 自带点光，仅 `SetVisible` 会留下光源；联机
  服务端/客户端统一调用 `setInteriorLights()`（Despawn/重生），
  `coop_lights.txt` 日志 `[coop-lights] server toggle on=false lamps=0` →
  `on=true lamps=2`，两端一致。
- **进出房车**：走到车门旁按 `E` 上车（乘客席）；车内按 `E` 下车；按 `F` 直接坐上
  驾驶席。服务器记录每名玩家的 `inside/seat` 并广播；客户端在车内切第一人称、隐藏
  自己的角色，车外恢复第三人称。车体右侧已切出真实门洞（车身壳体 + 右侧内墙板
  同步开口），独立 `rv_door.gltf` 网格按后缘铰链开合。角色播放**手工关键帧**
  上车链：`DoorOpen`（够门把手→拉开，0.9s）→ `Step`（抬脚踩上车踏板，0.7s）→
  `Board`（站姿→抬步→落座，0.9s）→ `Sit` 循环；下车链：`Stand`（坐姿→起身→迈步，
  0.9s）→ `DoorClose`（再够把手→推合，0.9s）→ `Idle`。搜刮物资箱时服务器广播
  `carry` 槽位，远端角色播放 `Carry`（抱箱循环，1.2s）后回到 `Idle`。
  门板本身由 `in1..in4/door` 状态驱动同步摆动。
- **上行指令**：客户端 `Rpc("game_cmd", {...})`；服务器 `game_cmd` 处理器按
  `clientId` 路由到槽位，Lua 用 `NetCommand()` 消费并做距离/字段校验。
- **下行状态**：`game_state` 10Hz 广播位姿/需求/背包/家具开关；`game_world` 在家具
  变化时按 4 条/块分块发送完整布局，避免超过 RPC 字符串上限；`game_crates` 发送物资箱
  位置。三者都进入客户端脚本队列。`game_state` 里的玩家坐标/朝向取 3 位小数、
  需求/时钟/油水取 1 位小数，留出余量给 `glass=<id>:<seed>` 列表
  （否则 JSON 会顶到引擎 1KB 的 RPC 字符串上限，破碎后的状态会被截断）。
- **合作建造/拆除**：客户端 `B` 进入网格建造，`1-9` 选家具、`Tab` 地板/车顶、
  `J/L/I/K` 移动光标、`R` 旋转、`E` 放置、`X` 拆除。客户端只发
  `game_cmd {type="place"/"remove", ...}`；服务器用 `fits`、`canAfford`、`place`、
  `removeAt` 校验边界、重叠、材料和层，成功后才更新 `instances` 并广播 `game_world`。
- **位姿复制**：服务器生成 4 个 `CTransformBind` 玩家代理；客户端按相同顺序生成同名
  代理，引擎快照复制位姿，客户端 glTF 士兵可视实体跟随代理。
- **每客户端所有权**：服务器把每个代理的 `EntityKey` 随状态下发；客户端用
  `netControlKey` 认领自己的实体，四名玩家都能本地预测 + 服务器纠正。
- **同场景优化**：合作脚本设置 `netReplicateStatic=0`，不再把主世界数百个静态实体
  逐个走可靠通道 Spawn；客户端本来就加载了同一场景，只复制 4 个玩家代理。
- **加入时序**：`on_player_join` 在 `MsgWelcome` 之后触发；服务器在 Login 阶段就完成
  Welcome + 槽位分配，客户端的 Join 包延迟/重试也不会把客户端卡在“已登录但未入局”。
- **持久化**：服务器每 3 秒 + 正常关闭时把权威状态写入 `saves/layout.json`，包括标准
  房车/需求/背包/家具字段，以及 `coop` 扩展（物资箱位置、车内灯、槽位名字/最后位置）。
  服务器重启时自动读取并恢复房车姿态、燃油、需求、家具布局/开关、物资箱。
- **断线重连**：`on_player_leave` 只把槽位标记为离线并保留名字/位置；同名客户端
  用相同 `--name` 重连时回收原槽位和 `EntityKey`，服务器重新下发
  `game_state`/`game_world`/`game_crates`。槽位名字目前是局域网内的轻量身份，没有账号鉴权。
- **客户端握手修复**：Welcome 之前不再发送输入包；`SendJoin` 失败会重试而不是永久
  锁定；服务器在 LoginOk 后提前发送 Welcome，避免主世界首帧负载导致的 Join 竞态。
- **共享搜刮**：服务器 `searchCrate()` + `bankStopBag()` 后广播 `crates`/`materials`；
  两端 HUD/日志显示相同的剩余物资箱与材料。`coop_actions.txt` 可自动验证这条链路。
- **电力同步**：`game_state.battery` 把服务器的电池电量广播给客户端，
  客户端 HUD/`powerOk()` 不再各算各的；合作 smoke 通过。
- **货运详情同步**：`game_state.job` 为 `dest:crates:cond:flags`
  （flags：1 急单 / 2 易碎 / 4 双站 / 8 易腐 / 16 活畜 / 32 危险品），
  客户端 HUD 显示目的地、货况百分比与标记，并实时显示当前送达加成
  （夜间/雨天/雪天/雾天，`jobDeliveryBonusTags`）；服务器日志可直接看到
  `job=poi_3:3:100:3`。
- **联机货运板选择**：客机走到货运板按 `E` 不再直接接第一张，而是由服务器
  广播三张合同（`game_state.offers`，`destId:crates:pay:flags:cargoId`），
  客机 HUD 弹出选择面板，按 `1/2/3` 接单、`E` 关闭（`job_accept` /
  `job_close`）；面板同时列出 9 条以物易物（`4-9/T/Y/U`，材料不足变暗）、
  `R` 花 1 金属刷新合同（`job_reroll` / `trade` 服务端命令）；
  `coop_offer.txt` 可复现，日志 `[coop-offer] demo offers=3`，
  自检 `coop offer token` / `coop trade keys`。
- **联机位置标记**：客机按 `P` 报告位置后，服务器把
  `x:z:剩余秒:槽位` 写进 `game_state.ping`；标记会在世界视角（金色光柱 +
  `P1 标记 35m`）和小地图（金色圆点）上保留 12 秒，方便队友找到彼此；
  `coop_ping.txt` 可复现，日志 `[coop-ping] demo ok=true marker=(18,10) t=12`，
  自检 `coop ping token`。
- **状态分包**：库存/家具/车况/玻璃/笔记等大块数据改走独立的
  `game_detail` RPC（0.5s 一次），`game_state` 只保留核心字段并压缩玩家数组，
  避免超过可靠帧上限被丢弃（修复联机 HUD/合同/车况不同步）；合作 smoke
  服务器日志中 `game_state deferred` 计数为 0。
- **每日目标同步**：`game_state.goal` 为 `id:progress:target:done`，
  客户端合作 HUD 显示 `今日目标 jobs 1/2`；服务器日志可直接看到
  `goal=jobs:0:2:0`，合作 smoke 通过。
- **车况同步**：`game_state.veh` 为
  `dur:engine:tires:battery:temp:brake:p1..p4:t1..t4:w1..w4:blowout:wheel:dirt:armor`，
  客机 HUD 显示 `车况 体x 引x 胎x 电x 水x°C 洁x 甲Lvx`，爆胎时追加
  `爆胎:左前` 等轮位；刹车热、四轮胎压/胎温/磨损、清洁度与装甲等级也会同步
  （保养面板数据一致）；
  服务器日志 `[coop-veh] demo token=72:60:55:80:95:0:...:1:2:0:0`，
  客机按 `O` 也能打开保养面板（用同步来的车况数据），
  自检 `vehicle condition sync`。
- **联机随身物资 HUD**：`game_state.inv` 已同步全部物品；客机合作 HUD 的摘要行
  现在显示 `箱/家具/店内` 与 `热饭/净水/烤鱼/修理包/燃油罐/烟熏鱼` 数量
  （`coopInvSummary`），方便决定按 1 吃还是按 2 喝；自检 `coop inv summary`。
- **联机天气/夜幕对齐**：合作客户端现在也会绘制雨幕、闪电、夜幕与星空
  （之前只有单机 `on_render` 画），联机夜雨不再少一层氛围；合作 smoke 通过。
- **联机罗盘/小地图**：合作客户端 HUD 也绘制顶部罗盘与右下角小地图，
  与单机驾驶 HUD 对齐；截图 `rv_coop_hud.png`，合作 smoke 通过。
- **合作建造验证**：`coop_build.txt` 让槽位 1 自动放置车顶太阳能板、储物箱，再拆除
  储物箱；服务器日志 `furn=9→11→10`、`metal=12→10`，两端都出现
  `furniture rebuilt (10)` / `(11)` / `(10)`，截图 HUD 显示“家具 10 件”。
- **进出房车验证**：`coop_board.txt` 让槽位 1 在 5s 上车、9s 下车；服务器日志
  `alice 上车（乘客席）`、`in1=1 door=1`，随后 `alice 下车`、`in1=0 door=0`；
  两端同一 `seq` 都显示一致的 `in1/door`。截图：`rv_final_interior3.png`
  （车内第一人称透过门洞看到外部）、`rv_final_seat_visible5.png`
  （车外透过门洞看到坐在门口的乘客）。
- **车门/坐姿资产验证**：`rv_door_real_side.png` 显示独立车门网格绕铰链打开；
  `rv_sit_authored4.png` 显示手工关键帧 `Sit` 坐姿（髋部下沉、屈膝、双手前伸），
  `rv_board_pose.png` / `rv_board_pose2.png` 显示 `Board` 的伸手/落座关键帧，
  `rv_stand_pose.png` 显示 `Stand` 的起身关键帧，
  `rv_dooropen_pose.png` / `rv_doorclose_pose.png` 显示 `DoorOpen` / `DoorClose`
  够门把手的关键帧，`rv_step_pose.png` 显示 `Step` 抬脚上车踏板，
  `rv_carry_pose.png` / `rv_carry_flow.png` 显示 `Carry` 抱箱姿态。
  上下车过渡日志：
  上车 `player 1 reaches for the door handle (DoorOpen ok=true)` →
  `player 1 steps up into the RV (Step ok=true)` →
  `player 1 boards (Board -> Sit)` → `player 1 sits down (Sit loop)`；
  下车 `player 1 exits (Stand -> DoorClose -> Idle)` →
  `player 1 pushes the door shut (DoorClose ok=true)` →
  `player 1 stands up (Idle loop)`。搜刮日志：`player 1 carries a crate (Carry loop)` →
  `player 1 finishes carrying (Idle loop)`。各过渡由 `AnimationFinished` 触发切换，
  门板同步摆动；`rv_authboard_sitview.png` 为双人合作时从驾驶室看向乘客席的坐姿截图。
- **RV 车体与门洞验证**：`tools/gen_rv_body.py` 重新生成 `rv_body.gltf`，车身右侧
  仍保留完全一致的乘客门开口（`z=-3.54..-2.76, y=0.24..1.86`），车门仍是独立的
  `rv_door.gltf`（铰链在 `(1.205,-3.54)`）；`coop_board.txt` 双客户端验证
  `in1=1 door=1` → `in1=0 door=0`，并完整播放
  `DoorOpen → Step → Board → Sit → Stand → DoorClose → Idle`。
  截图：`rv_hi_rear34b.png`（后视：后窗/尾灯/爬梯/保险杠/车顶设备）、
  `rv_hi_side3.png`（侧视：内凹车窗/轮拱/防擦条/遮阳篷盒/行李架）、
  `rv_hi_front2.png`（前视：挡风玻璃/格栅/大灯/前保险杠）、
  `rv_hi_interior2.png`（车内：吊柜/柜门把手/驾驶室顶架/仪表台/方向盘/驾驶席）、
  `rv_hi_board.png`（车门打开、乘客坐在门口）。
- **家具替换验证**：`tools/gen_rv_furniture.py` 生成 20 个多部件模型
  （`rv_furn_bed_single/bed_double/stove/fridge/sink/workbench/storage/tv/bathroom/
  med_cabinet/gun_rack/heater/water_tank/battery/generator/turret/solar/roof_vent/
  coffee/plant`），`rv_bed_*`/`rv_tv`/`rv_water_tank`/`rv_solar`/`rv_coffee` 等预制体
  改为引用它们（尺寸/层/`use` 不变）。
  单机 `start_mode=furnview` 截图 `rv_furn_view.png` 可见床（木框/蓝被/枕头）、
  水槽（台面/水盆/龙头）、灶台（烤箱门/玻璃/旋钮/灶头）；`start_mode=furnall`
  截图 `rv_furn_all2.png` 可见电视柜、卫浴间、玻璃门药柜、双步枪武器架、暖器；
  `start_mode=utilall` 截图 `rv_util_all5.png` 可见蓝阶梯水箱、电池组、红色油箱
  发电机、炮塔、种植箱与咖啡机；`start_mode=utilclose` 截图 `rv_util_close2.png`
  为电池/发电机/炮塔特写；`start_mode=utilroof`（驾驶追逐视角）截图
  `rv_util_roof.png` 可见车顶太阳能板与通风扇。
  `coop_cook.txt` 双客户端跑 `[coop-cook] stove meal 0->1 ok=true`；
  自检的 `cook at stove` / `drink at sink` / `repair at workbench` 仍通过。
- **表面贴图验证**：`tools/gen_rv_surfaces.py` 生成 **38 张** `rv_tex_*.png`
  （12 种表面 × 底色/法线/ORM + 2 张自发光），`rv_body.gltf` 与 20 个
  `rv_furn_*.gltf` 的每个 primitive 都带 `TEXCOORD_0`，材质同时引用
  `baseColorTexture` / `normalTexture` / `metallicRoughnessTexture` /
  `occlusionTexture`（启动日志可见 38 条 `loaded texture 'assets/models/rv/rv_tex_*'`）。
  对比截图：上一版 `rv_tex_furn2.png` / `rv_tex_util.png` 只有底色明暗；
  本版 `rv_tex_normal_furn.png`（工作台/吊柜木纹出现凹陷与高光，红色工具箱有塑料高光）、
  `rv_tex_normal_util.png`（工作台挂板木纹浮雕、蓝色水箱面板缝）、
  `rv_tex_normal_body.png`（车身横向瓦楞的凹凸阴影）、`rv_tex_side3.png`
  （车身瓦楞 + 纵向板缝）、`rv_tex_front2.png`（驾驶室侧面）。
  自发光：`rv_tex_emit_front.png`（大灯发亮）、`rv_tex_emit_tail.png`（夜间尾灯红色发光）。
  `rv_tex_board.png` 双人上车截图中车门与车身同样带瓦楞纹理。
- **倒角几何验证**：`tools/rv_geom.py` 的 `bevel_box()` 为每个盒体生成
  6 面 + 12 棱边 + 8 角三角；`gen_rv_body.py` 顶点数从 8600 增至 26888，
  家具从约 360–480 增至 600–1600。近景对比：
  `rv_tex_normal_postcommit.png`（上一版）中工作台立柱、台钳座、红色工具箱都是硬直角；
  本版 `rv_bevel_furn.png` / `rv_bevel_util.png` 可见工作台立柱的竖向倒角高光、
  台钳座的八边形轮廓、工具箱盖沿的 45° 棱边、蓝色水箱/床垫的圆角；
  `rv_bevel_side.png` 显示车窗框与轮拱的倒角（轮拱改 20 段圆弧 + 双层轮唇）；
  `rv_bevel_front.png` 显示保险杠/格栅/车顶盖的倒角。
  门洞（`z=-3.54..-2.76, y=0.24..1.86`）、座椅坐标与物理碰撞盒未变。
- **草甸画风验证**：`Ground` 材质带 `albedoTex=assets/models/rv/rv_ground_meadow.png`
  （512×512，`uvRepeat=160`），启动日志可见该纹理加载；`MEADOW` 用
  60 个 6×6m 草甸拼块 + 约 130 株近景草花 + 34 丛灌木（共约 570 个实体），
  土坡顶部另有 90 株，单株 grass/flower 关闭投影。
  截图：`rv_final_drive2.png`（车顶追逐视角：公路两侧密集草丛、灌木、彩色野花，
  HUD 约 **91 FPS**）、`rv_patch_back.png`（回望公路，右侧土坡与草地）、
  `rv_hilltop.png`（从西南草丘回望营地：起伏草甸 + 水塘 + 房车）、
  `rv_patch_right.png`（草甸与池塘）。
  对照参考图，地面由原来的沙土色变为饱和草绿，并出现高矮草丛、灌木团、
  蓝/黄/白/红野花与沿路土坡，形成低多边形草甸风格。
- **营地高度场 / 四轮接地验证**：`assets/data/rv_terrain.json`（**73×73，4m 网格，
  288×288m**，约 30KB）由 `tools/gen_rv_terrain.py` 同源生成；可见网格按
  4×4 分块输出（`rv_terrain_{ix}{iz}.gltf` 与 `_lod2` / `_lod3`，共 48 个），
  `lc_terrain.terrainHeight()` 仍对 JSON 做双线性采样。自检新增
  `terrain height profile`（flat=0.00 mid=2.86 top=3.62）、
  `terrain ground follow`（follow=3.62 top=3.62）、
  `terrain heightfield`（73×73 step=4）、`terrain knoll`（knoll=2.09）、
  `terrain extended grid`（west=2.75 east=2.69 north=2.47 south=2.01
  ne=1.87 out=0.00）、
  `terrain flat corridor`（camp/gas/ruin/clinic/road/edge/mall/town 均 ≤0.01）、
  `rv terrain lod`（chunks=16 verts=23744 far=5568 worst=0.27 levels=4/8/4 loaded=16）、
  `rv terrain lod sse`（d51=L1 d114=L2 d152=L3 band=1/2 up=L2）、
  `rv terrain lod stream`（load=190 unload=210）、
  `rv slope tilt`（pitch=-0.05 roll=0.31）、
  `rv tilted interior`（nose=-0.60 right=0.60）、
  `rv four wheel contact`（gy=0.77 h0=0.77 clearance=0.00
  pitch=-0.17 roll=0.22 spread=2.76）、
  `rv wheel articulation`（travel=-0.22..0.00）、
  `rv wheel entities`（wheels=4）、
  `rv wheel steer`（steer=0.11 spin=0.0）、
  `rv physics suspension binding`（`PhysicsApplyImpulse` +
  `PhysicsGetPointVelocity`）、
  `rv tire grip binding`（`PhysicsGetAngularVelocity` +
  `PhysicsAddAngularImpulse`）、
  `rv tire grip model`（grip=-45.0 capped=-45.0 empty=-0.0）、
  `rv surface grip`（road=0.98 gravel=0.80 dirt=0.72 grass=0.60 mud=0.42）、
  `rv surface table`（distinctMu=6）、
  `rv ackermann steering`（L/R=0.55/0.45 mirror=-0.45/-0.55）、
  `rv steering assist`（park=0.55 road=0.30）、
  `rv steering self-center`（fast=0.34 slow=0.39 held=0.52）、
  `rv slip traction`（fwd=1800 brake=-1080 empty=0）、
  `rv wheel slip ratio`（roll=0.00 spin=1.00 lock=-1.00）、
  `rv tire force curve`（peak=2700 slide=2160 zero=0.0 back=-2700）、
  `rv tire temperature`（cold=0.89 warm=1.00 hot=0.84 worn=0.82）、
  `rv tire per wheel`（front=39C rear=83C fWear=100.0 rWear=99.3）、
  `rv tire combined slip`（fx=2832 fx2=2594 fy2=2424 res=3550 cap=3550 mu=1.06/0.93）、
  `rv tire pacejka`（zero=0 peak=3600 high=2832 lowP=3247）、
  `rv tire pressure`（muNom=1.00 muLow=0.90 pCold=2.31 pHot=3.02）、
  `rv tire rib tread`（corner in/out=51/62 brake in/out=61/50）、
  `rv tire rib conduction`（ribs=66/44/28/24）、
  `rv tire rib mu`（muLong=0.76 muLat=0.84）、
  `rv terrain lod`（chunks=16 verts=23744 far=5568 worst=0.27 levels=4/8/4 loaded=16）、
  `rv terrain lod sse`（d51=L1 d114=L2 d152=L3 band=1/2 up=L2）、
  `rv terrain lod stream`（load=190 unload=210）、
  `glass voronoi cells`（cells=19 area=1.000 near=0.0420 far=0.0575 n=6/13）、
  `glass seed token`（ruin:981231:19 legacy=gasstop:42:0）、
  `rv sculpted geometry`（wall=393/393 t=0.08 jambs=64(chamfer 0.03) panes=14 gaskets=28 fascia=30/22 rear=48/30 reveals=32 bodyV=15384 lathe=28 sinkV=2048）、
  `rv wheel body binding`（`PhysicsAddWheelJoint` + `PhysicsAddCylinder` +
  `PhysicsActivate`）、
  `rv wheel bodies`（bodies=4）、
  `rv wheel cylinder rolling`（rolling=true）、
  `rv wheel prediction`（local suspension step ok）、
  `rv pose prediction`（x=1.00 z=0.50 yaw=0.62 wrap=0.12）、
  `rv vegetation wind`（per-vertex windSway on 7 prefabs）、
  `rv wheel rolling`（wx=2.00）、
  `rv attitude roundtrip`（pitch=0.15 roll=-0.22）与
  `rv yaw attitude roundtrip`（yaw=0.80 pitch=0.15 roll=-0.22），
  单机自检 **433/433 PASS**。
  **逐顶点风摆验证**（`start_mode=hills`，相隔 1 秒两帧截图）：
  植被区域（880×370 = 325,600 px 裁剪）变化 **2.28%**（7412 px，
  阈值 |ΣRGB|>12），差异图 `rv_wind_diff.png` 正好落在草叶/花茎上；
  整帧变化 18,505 px（mean 2.08）。旧的整体 yaw 版本在同样对比下几乎为 0。
  截图 `rv_farhills.png`：从北草甸（28,96）向南望，288m 高度场里的新丘陵、
  营地与 POI 都在同一地形上；`rv_far_rv.png`：房车停在西高地（-95,15），
  车轮与车身随坡度接地；`rv_asphalt_tire2.png`：沥青路 32 km/h；
  `rv_grass_tire5.png`：草甸（水塘边）行驶，明显打滑、加速更慢；
  `rv_steer_demo.png`：转向扫掠演示；`rv_pred_final2.png`：双客户端预测；
  `rv_friction_slope.png`：土坡驻车；`rv_steer_coop.png`：双客户端旁观。
  **合作预测日志**（`coop_pred_log.txt`，`coop_drive` 双客户端）：
  248 次姿态更新，`age` 均值 **0.033s / p90 0.07s**，
  预测误差均值 **0.08m / p90 0.21m / max 0.26m**；
  行进中（v>5m/s）均值 0.12m、p90 0.23m。
  旧的一阶跟随（12/s）在 7m/s 时稳态滞后约 0.58m，因此这是可量化的延迟改善。
  **转向助力日志**（`steer_demo.txt`，油门保持）：
  `cmd=0.06 max=0.55`（静止满舵）→ `cmd=0.55 v=1.2`（打左）
  → `cmd=0.35→0.16→0.07→0.03`（松开自动回正，车速 5.7→9.0）
  → `cmd=-0.33 max=0.33`（9 m/s 时转向角被收窄到 0.33rad）
  → `cmd=-0.02→-0.00`（再次回正）。
  **沥青 vs 草地对数日志**（同样 5 秒、同样的油门，Pacejka + 联合滑移 + 胎压/四条胎面带）：
  沥青 `mu=0.83 vf=8.0 omega=20.4 slip=0.02 T=(27/27/29/29) P=(2.47/2.47/2.48/2.48) ribsRL=(29/29/29/29) W=(100/100/100/100)`；
  草地 `mu=0.44 vf=4.6 omega=46.7 slip=3.03 T=(25/26/98/113) P=(2.44/2.45/3.08/3.22) ribsRL=(116/104/91/80) W=(100/100/99.7/99.3)`。
  说明路面材质表、Pacejka 峰值/回落、摩擦椭圆、胎压随温度上升、
  载荷敏感、四轮各自的胎温/磨损以及**4 条胎面带的温度梯度/横向传导**都参与物理：
  沥青直线几乎没有滑移，四条带温度接近（29/29/29/29）；
  草地后轮打滑把内侧带推到 **116°C、外侧带 80°C**（内侧→外侧递减，传导已把
  梯度从 ~40°C 平滑到 36°C），热压升到 3.22 bar、开始磨胎（99.7/99.3%），
  前轮仍接近环境温度。
  截图 `rv_rib_asphalt.png` / `rv_rib_grass.png` 的左下角仪表显示
  `胎温 27/27/29/29°C` 与 `胎温 25/26/98/113°C`。
  **地形分块 LOD / 流式加载验证**（SSE + 滞回 + 卸载/重载）：
  出生点 `[terrain-lod] ... levels=4/8/4 loaded=16 unloaded=0`，
  单块 `rv_terrain_00 -> L3 d=153 px=1.8`、`rv_terrain_10 -> L2 d=114 px=1.4`、
  `rv_terrain_11 -> L1 d=51 px=1.2`；
  在北草甸（`farhills`）开始即 `unload rv_terrain_00 d=245` /
  `d=214` / `d=219`，变为 `loaded=13 unloaded=3`；
  用 `start_mode=northdrive` 从北草甸开回营地时，
  跨过 190m 加载半径触发
  `load rv_terrain_10 -> L3 d=189 px=1.5`、`load rv_terrain_20 -> L3 d=189`，
  回到 `loaded=14 unloaded=2`，最后近景块升到 L1（d=64）。
  可见顶点数从全细节 23,744 降到约 12.1k（4 块 4m + 8 块 8m + 4 块 12m），
  最远档只有 5,568 顶点（23%）。截图 `rv_stream_near.png`（营地草甸）、
  `rv_stream_far.png`（北草甸回望营地）与 `rv_stream_drive.png`（驶到加油站）
  地形连续、无可见接缝或空洞。
  摩擦驱动日志：`vf 4.0→8.7, omega 11.3→21.9, slip 0.12→0.01`
  （后轮转速由驱动力矩和轮胎反力矩自然收敛到滚动状态），
  悬挂法向力 `N 3.8k→7.7kN`；合作服务器日志
  `rv=(0.00, 46.13, p=0.02 r=0.01 gy=0.03)`。
  **合作服务器物理 + 客户端预测验证**：`coop_drive` 演示强制油门，
  服务器四轮刚体把房车开出营地并沿主路加速，
  双客户端同步、`smoke assertions passed`，截图 `rv_pred_final2.png` /
  `rv_steer_coop.png` 显示 Bob 旁观时房车正沿公路行驶。
  客户端同时运行姿态外推 + 服务器对账与本地车轮预测。
  合作模式 `game_state` 带每位玩家 `gy` 与房车 `rv.gy/pitch/roll`，
  客户端复制服务器姿态。
- **可破碎橱窗验证（冲击应力 Voronoi）**：`rv_window_glass.gltf` 使用 BLEND 材质，
  商店/加油站/仓库/商场/湖边木屋/诊所橱窗初始为半透明蓝色面板
  （`rv_glass_before.png` 中两块橱窗呈蓝色调）。破碎时按服务器 seed：
  在冲击点附近撒 7–9 个高应力种子点、整块玻璃再撒 8–11 个均匀点，
  对每个点用“到其它点的垂直平分线”裁剪窗面得到 **Voronoi 单元**；
  冲击附近单元更小（`near=0.042 vs far=0.058`，单元面积和恰为 1.000），
  每个单元按最长边定向、按 bbox 缩放成独立碎片，速度/自旋按
  `stress = 1/(1+3.2·dist)` 衰减。碎片受重力、落地反弹后作为永久碎屑保留。
  服务器日志
  `[glass] broke windows at ruin (enter, 34 voronoi shards, 546 edges, seed=897307)`，
  `game_state` 广播 `glass=ruin:897307:34`（id:seed:count），
  两个客户端都打印 `[glass] rebuild ok ruin seed=897307 shards=34`
  （count 不符会报 `rebuild MISMATCH`）。
  截图 `rv_glass_air.png` 可见不规则多边形碎片在空中翻飞，
  `rv_glass_after.png` 窗面已空、`rv_glass_coop.png` 为双客户端旁观时
  满地 Voronoi 碎屑。像素对比：两块橱窗区域在破碎后分别有
  **64.7% / 63.6%** 像素变化（飞行中 **77.9% / 78.3%**，阈值 |ΣRGB|>18）。
  单机左键攻击同样可击碎；`start_mode=glassview` / `glassbreak` 可复现前后对比。
- **卷帘门验证**：`rv_rollup_door.gltf` 是 11 条板 + 导轨/底梁/卷轴的 2.6m 卷帘，
  `lc_scenery.updatePoiDoors()` 以 `scaleY = 1 - 0.94*cur` 绕顶边卷起。单机站在月台
  自动开门（`[depot-door] depot target=true` → `now open`，截图 `rv_rollup_open_fp.png`），
  离开自动关门。合作模式下服务器按玩家到月台的距离计算 `rollup` 并写入 `game_state`
  （`[depot-door] open/close (server)`），两个客户端都打印
  `target=true → now open (cur=1.00)` / `target=false → now closed (cur=0.00)`；
  `rv_rollup_coop_closed.png` 显示关闭的板条卷帘，`rv_rollup_coop_open.png` 显示卷起后
  可看到店内叉车/托盘与玩家。
- **谷仓滑动门验证**：`rv_sliding_door.gltf` 是 5 块红木板 + 白横梁/斜撑 + 顶滑轮 +
  把手/门牌（1.86×2.42m），`lc_scenery.updatePoiSlidingDoors()` 让它沿 X 滑动 2.05m
  停到右前墙上方。单机出生在门口自动开门（`[barn-door] farm target=true` →
  `now open`，截图 `rv_barn_door_open_fp.png`）；合作模式由服务器按玩家到谷仓门口
  的距离计算 `barndoor` 并写入 `game_state`（`[barn-door] open/close (server)`），
  两个客户端都打印 `target=true → now open (cur=1.00)` / `target=false → now closed`
  （状态日志 `barndoor=1.0` / `barndoor=0.0`）；`rv_barn_door_coop_closed.png` 显示
  关闭的红门，`rv_barn_door_coop_open.png` 显示门滑到右侧、门洞内可见玩家与干草/工作台。
- **关闭门碰撞验证**：`poiDoorBlocking()`（`lc_scenery`）在门未完全打开
  （`cur < 0.9`）时返回真，`collidePoiWalls()` 据此把整个前墙面当作实体；服务器在
  `serverUpdate` 里也调用 `setPoiDoorOpen/setPoiSlidingDoorOpen`，所以权威移动和客户端
  预测使用同一状态。`coop_doortest.txt=depot|farm` 驱动两名玩家先顶着关门走、5s 后
  开门继续走，服务器日志：

  ```text
  [door-test] closed: p1 z=-48.81 front=-48.95 blocked=true (door cur=0.00)
  [door-test] crossed: p1 z=-48.97 front=-48.95 (door cur=0.99)
  [door-test] open: p1 z=-53.91 inside=true (door cur=1.00)
  [door-test] closed: p1 z=53.19 front=53.05 blocked=true (door cur=0.00)
  [door-test] open: p1 z=48.09 inside=true (door cur=1.00)
  ```

  截图 `rv_door_closed_final.png` / `rv_barn_door_closed_block.png` 显示玩家被关着的门
  挡在门外，`rv_door_open_pass.png` / `rv_barn_door_open_pass.png` 显示门打开后玩家已
  进入室内（HUD 坐标 z 已越过前墙）。
- **包装图集验证**：`rv_products.png` 已被商店/加油站/商场/仓库/农场/诊所/湖边木屋引用；
  双客户端分别进入仓库、谷仓、诊所、湖边木屋（`shop=2`、两端 `smoke assertions passed`）。
  `coop_propview.txt` 特写显示：仓库托盘为紫/琥珀/红色包装箱（`rv_wh_atlas_final.png`）、
  谷仓三层货架为绿/品红/琥珀/蓝色包装箱（`rv_farm_atlas_final2.png`）、
  诊所药柜药盒带包装色块与白色标签（`rv_clinic_atlas_final.png`）、
  湖边木屋货架与叠放补给箱为红/紫/绿/蓝色包装箱（`rv_cabin_atlas_final.png`）。
  glTF 结构确认四处各有 1 个带 `TEXCOORD_0` 的 `*_product` primitive
  （仓库 312、农场 216、诊所 432、木屋 240 个 UV）。
- **验证**：客户端日志按服务器 `seq` 每 2 秒打印；同一 `seq` 的房车坐标、4 名玩家坐标、
  燃油/水/材料/物资箱/家具开关/饥饿完全一致。持久化/重连已用
  “保存 → 重启服务器 → 同名客户端加入” 和 “断开 → 同名重连” 两条链路验证。

## 已知差距（后续）

- 合作状态已写入 `saves/layout.json` 并支持同名重连；但还没有存档版本迁移/冲突合并，
  槽位身份基于 `--name`（局域网轻量身份，无账号鉴权）。
- 合作建造已支持网格放置/拆除（服务器校验边界/重叠/材料）；还不是单机的无网格自由摆放，
  也没有每名玩家的独立家具所有权/权限。家具仍没有物理碰撞。
- 玩家进出房车已支持第一/第三人称切换、角色显隐、真实门洞、独立车门网格铰链开合，
  以及手工关键帧 `DoorOpen`/`Step`/`Board`/`Stand`/`DoorClose`/`Carry` 过渡 +
  `Sit`/`Idle` 循环；门洞是矩形切面，
  切口边缘还没有门框/密封条细节，远端车内角色仍可能被门板/座椅家具部分遮挡。
- 所有 POI 类型（商店/加油站/仓库/农场/商场/湖边营地/诊所）都已映射到可进入的
  glTF 建筑；仅在名称完全无法匹配时才会回退到简易棚屋。
- 所有固定 POI（商店/加油站/仓库/农场/商场/湖边营地/诊所）的内饰都已升级
  （商品墙/货架标识/叉车/收银台/冷柜/药柜/医疗设备/马具/工具/服装架）；
  商店/加油站/仓库/商场/湖边木屋/诊所的前窗已支持透明玻璃，破碎时按服务器 seed
  生成冲击点加权的 Voronoi 单元（每扇约 15–20 块），按应力决定大小/速度，
  落地后保留为碎屑，破碎状态用 `id:seed:count` 由服务器权威广播；
  但 Voronoi 单元仍是规则平面多边形，没有玻璃厚度断裂面、连片飞溅或二次裂纹扩展；
  物流仓库卷帘门与谷仓滑动门均可开合，且关闭时会阻挡玩家通行（服务器权威 + 客户端预测一致）；
  商店/加油站/商场/仓库/农场/诊所/湖边木屋的主要商品与补给箱已使用包装图集。
- 房车车体已由 `tools/gen_rv_body.py` 升级为倒角车身、内凹车窗、保险杠/
  防擦条、车顶设备与多段式内饰；**侧墙是一整块带厚度的 loft 曲面，并按多边形开洞**：
  以所有车窗/车门边缘和每段轮拱圆周的 8 个采样点作为 z/y 切割线，
  逐格按“格心是否落在洞口/轮拱圆内”剔除，生成 **393 个外侧 + 393 个内侧墙面四边形、
  12 个真实洞口**（每侧 1 门 + 3 窗 + 2 轮拱）；
  内外两层间距 **0.08m**，每个矩形洞口有 **8 条倒角侧壁**：
  外皮先以 45° 倒角（0.03m）收到洞口，再直下到内皮（共 64 条），
  两个轮拱各有 8 段弧形 reveal（共 32 段），洞口因此有真实厚度与倒角；
  车窗是**双层玻璃**（x=1.145 外片 + x=1.117 内片，共 14 片），
  两片之间用深色边条密封，洞口外再围一圈橡胶密封条（28 条）；
  墙面带 0.05m 的上下收分（`x = ±(1.18 − 0.05·((y−Y0)/(Y1−Y0) − 0.55)²)`），
  玻璃落在墙体厚度内、窗框（x=1.195）在洞口外侧，仍保持对齐。
  **前围/驾驶室改为 loft 曲面网格**：4 行 × 6 列的曲面下围板
  （`z = 5.54 − 0.10·(x/1.18)² − 0.04·((y−0.70)/0.45)²`，共 24 片），
  挡风玻璃改成 6 列折面曲面（`zb(x)=5.54−0.10·(x/1.06)²`、
  `zt(x)=4.92−0.05·(x/1.06)²`），两侧与顶部共 22 条倒角/包角接缝；
  合计 **30 片曲面**（`curvedPanels=30`、`fasciaChamfers=22`、`fasciaCurve=0.10`）。
  **后围改为 loft 曲面尾舱**：8 行 × 8 列的曲面后围板
  （`z = −4.06 + 0.06·(x/1.18)² + 0.03·((y−1.20)/0.90)²`，中央最靠后），
  按矩形后窗开洞并做 4 条浅窗洞 reveal，两侧/顶部/底部共 30 条倒角接缝
  （`rearPanels=48`、`rearChamfers=30`、`rearReveals=4`、`rearCurve=0.06`）。
  **轮拱改为沿圆周扫掠的连续圆角唇边**（每侧每轮 16 段、共 4 条），
  内侧有半圆轮腔挡板；车顶与侧墙之间改为
  **3 段 loft 圆角肩线**（1.18/2.02 → 1.16/2.07 → 1.11/2.115 → 1.08/2.14），
  不再是单条 45° 倒角。`tools/gen_rv_body.py` 写出
  `assets/data/rv_body_stats.json`（wall=393/393、thickness=0.08、jambs=64、
  jambChamfer=0.03、glassThickness=0.03、windowPanes=14、gaskets=28、
  curvedPanels=30、fasciaChamfers=22、fasciaCurve=0.10、
  rearPanels=48、rearChamfers=30、rearReveals=4、rearCurve=0.06、
  reveals=32、holes=12、curve=0.05、arch=16/4、roof=3、15,384 顶点）。
  20 类可摆放家具仍由 `tools/gen_rv_furniture.py` 生成多部件 glTF；
  **水槽盆体改为旋成曲面**：`tools/rv_geom.lathe()` 将 12 点 U 形剖面绕 Y 轴
  旋成 28 段的椭圆不锈钢盆（含内壁/盆底/外壁/盆沿），台面改用四块围板留出开口，
  排水口与弯管龙头保留；统计写入 `assets/data/rv_furniture_stats.json`
  （lathe=28、2,048 顶点）。每个盒体仍经
  `tools/rv_geom.bevel_box()` 倒角（6 面 + 12 棱边 + 8 角三角），
  两者都已接入 `tools/gen_rv_surfaces.py` 生成 12 种表面 ×（底色 + 法线 + ORM）+
  2 张自发光贴图，共 38 张，每个 primitive 带平面投影 UV 并接入
  法线/粗糙度/金属度/AO/自发光；截图 `rv_sculpt_side.png`（轮拱/肩线）与
  `rv_sculpt_sink.png`（旋成盆体）可见曲面轮廓，`rv_wall_side2.png` 为带厚度
  开洞的侧墙/车窗近景，`rv_glass_close.png` 为车窗双层玻璃+密封条近景，
  `rv_fascia_front.png` 为曲面车头/挡风玻璃，`rv_fascia_side.png` 为侧面复查，
  `rv_rear_cap.png` 为曲面后围/后窗。
  但车窗仍是平面玻璃片（双层+边条，但没有曲率/折射），
  保险杠/尾灯座与车顶附件仍是盒体，家具只有水槽用了旋成曲面；
  前/后围曲面仍是低多边形折面（4×6 / 8×8 网格，没有 NURBS/细分）；
  没有曲面细分/视差贴图；
- 地形已有 288×288m（73×73、4m 网格，JSON 约 30KB）的营地级高度场与土坡，
  但超出该范围仍是平地，网格分辨率也较粗（4m 面片），且没有 LOD/流式加载；
  悬挂、轮胎抓地与转向都已是物理的：单机、合作服务器与客户端四个车轮都是
  独立的**圆柱轮胎刚体**（半径 0.40、宽 0.24），用 6DOF 车轮关节连接到车体
  （沿上方向软限位弹簧 8Hz/1.0，绕车轴自由旋转，其余锁定），
  地形弹簧冲量作用在车轮刚体上、经约束支撑车体；轮胎力（含 μ、滑移率、
  阿克曼）也作用于车轮刚体，高度/俯仰/侧倾/侧滑/偏航由求解器产生，
  车轮滚动由驱动力矩与接地点轮胎反力矩积分得到（起步打滑、刹车抱死）；
  地形可见网格是 4×4 分块、每块 3 档静态 LOD（无 GPU 细分/几何着色器），
  SSE 用的几何误差是每档常数、屏幕高度取实际视口但 FOV 固定 60°，
  流式加载只按到块中心的距离（190/210m）隐藏整块，网格仍常驻显存、
  没有异步 IO 或遮挡剔除；
  轮胎仍是刚性圆柱（没有花纹/变形模型），滑移曲线是简化的峰值-平台曲线
  （没有 Pacejka/魔术公式、没有轮胎压力/胎面配方），
  路面材质 6 种但仍是离散分区（没有逐顶点材质贴图），
  胎温/磨损按四轮、每轮 4 条胎面带积分，但仍是离散带集总（不分胎侧/胎面花纹），
  也没有胎面沟槽/爆胎失效；
  转向有速度敏感限幅与自动回正，但没有方向盘力反馈（FFB）/可变传动比；
  合作客户端已用 20Hz `game_pose` 外推车体并对账，但只外推位置/朝向
  （不做完整物理回滚/预测，速度突变时需等下一帧对账），
  网络抖动大时仍会出现 >2m 的一次吸附；
  无物理后端时仍回退到脚本偏航/平面拟合；
  植被风摆已是逐顶点，但只是两段正弦近似（没有阵风/风向湍流/叶片碰撞），
  billboard 远景 impostor 仍是静态卡片。
- 车辆零件是整体状态，不是可拆装的独立部件。
- 音效是程序合成的占位音，缺少更丰富的环境声/音乐。
