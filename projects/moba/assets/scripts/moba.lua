-- NeonMOBA —— League of Legends 风格 1v1 单路 MOBA（全部玩法在 Lua 中，数据驱动）。
-- 地图: 真实召唤师峡谷（蓝方 -Z，红方 +Z，中路沿 Z 轴）。
-- 玩家: 左键移动/锁敌，QWER 技能，自动普攻；滚轮缩放，空格回中；P 商店，B 回城，Tab 记分板。
-- 敌方: AI 英雄 + 定时兵线 + 野区；推掉敌方水晶获胜。
-- ==========================================================================
-- 常量 / 地图
-- ==========================================================================
local BLUE, RED = 1, 2
local TEAM_NAME = { [BLUE] = "蓝方", [RED] = "红方" }
local TEAM_COLOR = { [BLUE] = { 0.30, 0.55, 1.0 }, [RED] = { 1.0, 0.38, 0.30 } }

-- 坐标按 sr_map.glb 旋转 -45° 后的真实地形特征标定（见 tools/bake_moba_ground.py）：
--   * 中路防御塔石质基座（地图贴图圆环）：蓝外塔(-5.1,-13.4)、蓝内塔(-0.5,-23.0)、
--     红外塔(2.9,11.6)、红内塔(-1.5,24.7)；基地入口塔座约 (0.3,-37.5)/(−0.5,36.9)。
--   * 基地石台 nexus 区域约 z=-58 / +58，出生泉水在其后方台阶高台（z≈-66 / +66）；兵营位于高地塔与 nexus 之间。
local MAP = {
    base = { [BLUE] = { x = -1, z = -58 }, [RED] = { x = 1, z = 58 } },
    spawn = { [BLUE] = { x = -1, z = -66 }, [RED] = { x = 1, z = 66 } },
    towers = {
        [BLUE] = {
            { key = "outer", x = -5.1, z = -13.4 },
            { key = "inner", x = -0.5, z = -23.0 },
            { key = "base", x = 0.3, z = -37.5 },
        },
        [RED] = {
            { key = "outer", x = 2.9, z = 11.6 },
            { key = "inner", x = -1.5, z = 24.7 },
            { key = "base", x = -0.5, z = 36.9 },
        },
    },
    inhibitors = {
        [BLUE] = { { x = -1, z = -44 } },
        [RED] = { { x = 1, z = 44 } },
    },
}

-- 草丛（视野遮挡）。位置为世界坐标近似值。
local BRUSHES = {
    { x = -7, z = -38, r = 3.6 }, { x = 7, z = -22, r = 3.6 },
    { x = -7, z = -4, r = 3.6 }, { x = 7, z = 12, r = 3.6 },
    { x = -6, z = 26, r = 3.6 }, { x = 7, z = 40, r = 3.6 },
}

-- 地面高度采样：地图(sr_map.glb)的可行走表面在 y≈-1.3~-1.7，而单位原先
-- 硬编码 y=0，导致人物/防御塔/小兵全部悬空。高度网格由 moba_ground.lua
-- 提供（烘焙数据，先于本脚本加载），无数据时回退 0（平地）。
local function groundY(x, z)
    local g = MOBA_GROUND
    if g == nil then return 0 end
    local gx = (x - g.minx) / g.cell
    local gz = (z - g.minz) / g.cell
    local maxc = g.n - 1.001
    if gx < 0 then gx = 0 elseif gx > maxc then gx = maxc end
    if gz < 0 then gz = 0 elseif gz > maxc then gz = maxc end
    local x0 = math.floor(gx)
    local z0 = math.floor(gz)
    local fx = gx - x0
    local fz = gz - z0
    local h = g.h
    local i = z0 * g.n + x0 + 1
    local h00 = h[i]
    local h10 = h[i + 1]
    local h01 = h[i + g.n]
    local h11 = h[i + g.n + 1]
    return (h00 * (1 - fx) + h10 * fx) * (1 - fz) + (h01 * (1 - fx) + h11 * fx) * fz
end


-- 相机视角（俯角 pitch，Riot Rift 约 55°；位置由脚本每帧驱动 Main Camera 实体，保持鼠标可见）
-- yaw=45° 时地图方块与屏幕轴对齐、蓝方基地在左下/红方基地在右上，与小地图一致。
local CAM = { yaw = math.pi * 0.25, pitch = 0.98, dist = 17, minDist = 11, maxDist = 28 }
local VW, VH = 1280, 720
local FACE_OFF = 0

-- 平衡
local TOWER_HP, NEXUS_HP = 1500, 3200
local MINION_WAVE_PERIOD = 26
local FIRST_WAVE = 8
local MINION_COUNT = 3

-- 出场英雄（AI 对手从 AI_CHAMP 开始）
local AI_CHAMP = "Ashe"

-- ==========================================================================
-- 工具
-- ==========================================================================
local function clamp(v, a, b) if v < a then return a elseif v > b then return b else return v end end
local function dist2(ax, az, bx, bz) local dx, dz = ax - bx, az - bz; return dx * dx + dz * dz end
local function dist(ax, az, bx, bz) return math.sqrt(dist2(ax, az, bx, bz)) end
local function norm(dx, dz) local l = math.sqrt(dx * dx + dz * dz); if l < 1e-6 then return 0, 0 end return dx / l, dz / l end

local ids = 0
local function nid() ids = ids + 1; return ids end
local function fmtKey(e) if e == nil then return "" end return string.format("%d_%d", e.id, e.gen) end

-- 召唤师技能（LoL 式 D=闪现 / F=治疗）
local SUMMONERS = {
    { id = "flash", name = "闪现", key = "D", cd = 120,
      icon = "assets/lol/icons/summoner/SummonerFlash.png",
      desc = "向光标方向瞬移一段距离，可穿越地形边缘（冷却 120 秒）。" },
    { id = "heal", name = "治疗", key = "F", cd = 120,
      icon = "assets/lol/icons/summoner/SummonerHeal.png",
      desc = "恢复生命值并短暂提升移动速度（冷却 120 秒）。" },
}


-- ==========================================================================
-- 状态
-- ==========================================================================
local units = {}       -- 所有存活单位
local heroes = {}      -- 英雄
local structures = {}  -- 塔 / 水晶
local projectiles = {}
local groundAoes = {}
local neutralRespawns = {}                 -- 野怪刷新计时 { cfg, t }
local inhibDown = { [BLUE] = false, [RED] = false } -- 兵营被破 -> 对方出超级兵
local pings = {}                           -- G 信号标记 { x, z, team, t }
local runPassive                            -- 被动脚本钩子（下方定义，前向声明）
local screenFlash                           -- 全屏闪光（下方定义，前向声明）
local waveTimer = FIRST_WAVE
local waveN = 0
local gameOver, winner = false, nil
local playerHero, enemyHero = nil, nil
local myTeam = BLUE          -- 联机客户端：本地视角阵营（由 match.start 的 side 决定）
local matchEndSent = false
local phase = "select"
local SELECT = {}
local selectIndex = 1
local selectTime = 0
local loadingTime = 0
local kills = { [BLUE] = 0, [RED] = 0 }
local killFeed = {} -- 击杀播报 {killer, victim, color, t}
local announcement = nil -- 中央大播报 {title, sub, kind, t, life}
local firstBlood = false
local shopFilter = "rec"
-- 目标（小龙/大龙）击杀统计与商店悬停物品（全局以避免耗尽主块 local 上限）
objectiveKills = { dragon = { [BLUE] = 0, [RED] = 0 }, baron = { [BLUE] = 0, [RED] = 0 } }
towerKills = { [BLUE] = 0, [RED] = 0 }
shopHoverId = nil
local elapsed = 0
local netStateTimer = 0
local netHudTimer = 0
local chooseChampion -- forward (defined below; used by lobby/match-start)
-- 联机大厅（client 角色）：等待对手 / 房号 / 房间列表
local LOBBY = { phase = "lobby", room = "", players = 0, max = 2, host = 0, rooms = {},
                side = nil, code = "", msg = "", refreshT = 0, keysPrev = {},
                click = false, clickX = 0, clickY = 0 }
local ROSTER = {}
local CHAMP_DATA = {}
local ITEMS = {}
local SHOP = {}
local shopOpen = false
local plateTeam = {}
local plateMana = {}  -- 头顶蓝条（champion）
local plateLevel = {} -- 头顶等级（champion）
local plateUnit = {}  -- 实体 -> 单位（血条绘制取护盾/受伤拖尾）
local MINIMAP_IMG = "assets/lol/ui/minimap.png"
-- 大厅 UI 素材（ComfyUI/Qwen-Image 生成，见 assets/ui/）
local UI_BG = "assets/ui/lobby_bg.jpg"
local UI_PANEL = "assets/ui/panel.jpg"
local UI_BTN = "assets/ui/button.jpg"
local UI_BTN_ACCENT = "assets/ui/button_accent.jpg"
-- 中央播报（第一滴血 / 击杀 / 推塔）
function announce(title, sub, kind, life)
    announcement = { title = title, sub = sub or "", kind = kind or "info",
                     t = life or 3.2, life = life or 3.2 }
end

-- 小地图 / HUD 布局（输入判定与绘制共用，设计坐标 1280x720）
function minimapRect(vw, vh)
    local size = 168
    return vw - size - 12, vh - size - 12, size, size
end

function minimapToWorld(mx, my, vw, vh)
    local x, y, w, h = minimapRect(vw, vh)
    local rc, rs = math.cos(math.pi * 0.25), math.sin(math.pi * 0.25)
    local nx = ((mx - x - w * 0.5) / (w * 0.42)) * 140
    local ny = (-(my - y - h * 0.5) / (h * 0.42)) * 140
    local wx = rc * nx - rs * ny
    local wz = rs * nx + rc * ny
    return clamp(wx, -74, 74), clamp(wz, -74, 74)
end

hudLayoutCache = nil
function hudLayout(vw, vh)
    if hudLayoutCache ~= nil and hudLayoutCache.vw == vw and hudLayoutCache.vh == vh then
        return hudLayoutCache
    end
    local cx = vw * 0.5
    local L = { vw = vw, vh = vh, cx = cx }
    L.console = { x = cx - 380, y = vh - 112, w = 760, h = 102 }
    L.portrait = { cx = cx - 326, cy = vh - 56, r = 33 }
    L.hp = { x = cx - 276, y = vh - 106, w = 318, h = 14 }
    L.mana = { x = cx - 276, y = vh - 90, w = 318, h = 9 }
    L.abilities = {}
    local slot, gap = 42, 7
    for i = 1, 4 do
        local x = cx - 276 + (i - 1) * (slot + gap)
        local y = vh - 68
        L.abilities[i] = { x = x, y = y, w = slot, h = slot,
                           plus = { x = x + slot * 0.5 - 10, y = y - 14, w = 20, h = 12 } }
    end
    L.passive = { x = cx - 80, y = vh - 64, w = 32, h = 32 }
    L.summoners = {}
    for i = 1, 2 do
        L.summoners[i] = { x = cx - 38 + (i - 1) * 32, y = vh - 63, w = 28, h = 28 }
    end
    L.items = {}
    for i = 1, 6 do
        local c = (i - 1) % 3
        local r = math.floor((i - 1) / 3)
        L.items[i] = { x = cx + 64 + c * 38, y = vh - 92 + r * 38, w = 34, h = 34 }
    end
    local mx, my, mw, mh = minimapRect(vw, vh)
    L.minimap = { x = mx, y = my, w = mw, h = mh }
    L.score = { x = cx - 190, y = 6, w = 380, h = 34 }
    L.target = { x = 12, y = 12, w = 304, h = 78 }
    return L
end

function pointInRect(mx, my, r)
    return mx >= r.x and mx <= r.x + r.w and my >= r.y and my <= r.y + r.h
end

function pointInHudUi(mx, my, vw, vh)
    local L = hudLayout(vw, vh)
    if pointInRect(mx, my, L.console) then return true end
    if pointInRect(mx, my, L.minimap) then return true end
    if pointInRect(mx, my, L.score) then return true end
    if playerHero ~= nil and playerHero.target ~= nil and not playerHero.target.dead then
        if pointInRect(mx, my, L.target) then return true end
    end
    return false
end

-- 英雄选择界面布局（updateSelect / drawSelect 共用）
function selectLayout(vw, vh)
    local n = #SELECT
    local cols, cell, gap = 5, 104, 14
    local rows = math.max(1, math.ceil(n / cols))
    local totalW = cols * cell + (cols - 1) * gap
    local totalH = rows * cell + (rows - 1) * gap
    local gridX = 44
    local gridY = math.floor((vh - totalH) * 0.5) + 24
    local previewX = gridX + totalW + 36
    local previewW = vw - previewX - 44
    local preview = { x = previewX, y = gridY, w = previewW,
                      h = math.min(vh - gridY - 24, totalH + 90) }
    local confirm = { x = preview.x + preview.w * 0.5 - 110,
                      y = preview.y + preview.h - 58, w = 220, h = 42 }
    local enemy = { x = gridX, y = gridY + totalH + 46, w = totalW, h = 88 }
    local rand = { x = enemy.x + enemy.w - 132, y = enemy.y + 27, w = 120, h = 34 }
    return { n = n, cols = cols, cell = cell, gap = gap, ox = gridX, oy = gridY,
             totalW = totalW, totalH = totalH, preview = preview, confirm = confirm,
             enemy = enemy, rand = rand }
end

-- 装备商店布局（updateShop / drawShop 共用）
function shopLayout(vw, vh)
    local pw, ph = 900, 570
    local px = math.floor((vw - pw) * 0.5)
    local py = math.floor((vh - ph) * 0.5)
    local tabs = {}
    local tabDefs = { { id = "rec", name = "推荐" }, { id = "all", name = "全部" },
                      { id = "ad", name = "攻击" }, { id = "ap", name = "法术" },
                      { id = "tank", name = "防御" }, { id = "ms", name = "移动" } }
    for i, t in ipairs(tabDefs) do
        tabs[i] = { id = t.id, name = t.name, x = px + 24 + (i - 1) * 82,
                    y = py + 62, w = 76, h = 28 }
    end
    local cols, cell, gap = 6, 72, 8
    local gridX = px + 24
    local gridY = py + 104
    local detail = { x = px + 610, y = py + 104, w = 266, h = ph - 128 }
    local owned = {}
    for i = 1, 6 do
        local c = (i - 1) % 3
        local r = math.floor((i - 1) / 3)
        owned[i] = { x = detail.x + 14 + c * 44, y = detail.y + detail.h - 96 + r * 44,
                     w = 40, h = 40 }
    end
    local buyBtn = { x = detail.x + detail.w - 86, y = detail.y + 52, w = 74, h = 30 }
    local close = { x = px + pw - 42, y = py + 12, w = 26, h = 26 }
    return { x = px, y = py, w = pw, h = ph, tabs = tabs, gridX = gridX, gridY = gridY,
             cols = cols, cell = cell, gap = gap, detail = detail, owned = owned,
             buyBtn = buyBtn, close = close }
end

-- 按英雄定位给出推荐出装（商店“推荐”页签与快速购买按钮使用）。
function recommendedItems(role)
    local builds = {
        ["射手"] = { "1055", "1001", "1043", "1037", "3153" },
        ["法师"] = { "1056", "1001", "1027", "1052", "1058", "3135" },
        ["战士"] = { "1055", "1054", "1001", "1036", "1037", "3153" },
        ["刺客"] = { "1055", "1001", "1036", "1043", "1037", "3153" },
        ["坦克"] = { "1054", "1001", "1028", "1029", "1031", "3110" },
    }
    local out = {}
    for _, id in ipairs(builds[role or ""] or builds["战士"]) do
        if ITEMS[id] ~= nil then out[#out + 1] = id end
    end
    return out
end

function shopItemsForFilter()
    local out = {}
    if shopFilter == "rec" then
        local role = nil
        if playerHero ~= nil then
            local st = ROSTER[playerHero.key]
            role = st and st.role or nil
        end
        local seen = {}
        for _, id in ipairs(recommendedItems(role)) do
            if ITEMS[id] ~= nil and not seen[id] then
                seen[id] = true
                out[#out + 1] = id
            end
        end
        if #out > 0 then return out end
    end
    for _, id in ipairs(SHOP) do
        local it = ITEMS[id]
        if it ~= nil then
            local keep = (shopFilter == "all" or shopFilter == "rec")
            if not keep then
                if shopFilter == "ad" then keep = (it.ad or 0) > 0 or (it.as or 0) > 0
                elseif shopFilter == "ap" then keep = (it.ap or 0) > 0 or (it.mana or 0) > 0
                elseif shopFilter == "tank" then keep = (it.hp or 0) > 0 or (it.armor or 0) > 0 or (it.mr or 0) > 0
                elseif shopFilter == "ms" then keep = (it.ms or 0) > 0 end
            end
            if keep then out[#out + 1] = id end
        end
    end
    return out
end

-- 音效（按事件触发 + 限流）
local sfxLast = {}
local function sfx(name, cd)
    cd = cd or 0.06
    if (sfxLast[name] or -1) > elapsed - cd then return end
    sfxLast[name] = elapsed
    PlaySfx(name)
end

local function loadRoster()
    local txt = ReadText("assets/data/moba_roster.json")
    if txt == nil or txt == "" then return end
    local t = Json.Parse(txt)
    if t ~= nil then ROSTER = t end
end

local function loadItems()
    local txt = ReadText("assets/data/items.json")
    if txt == nil or txt == "" then return end
    local t = Json.Parse(txt)
    if t == nil then return end
    ITEMS = t
    SHOP = {}
    for id, _ in pairs(t) do SHOP[#SHOP + 1] = id end
    table.sort(SHOP, function(a, b) return (t[a].price or 0) < (t[b].price or 0) end)
end

-- 用 Data Dragon 的真实英雄/技能数据（名称/图标/说明/冷却/消耗）覆盖演示数值。
local function loadAbilityData()
    local txt = ReadText("assets/data/abilities.json")
    if txt == nil or txt == "" then return end
    local t = Json.Parse(txt)
    if t == nil then return end
    CHAMP_DATA = t
    for name, s in pairs(ROSTER) do
        local d = CHAMP_DATA[name]
        if d ~= nil then
            s.title = d.title
            s.portrait = d.portrait
            s.passive = d.passive
            for i, ab in ipairs(s.abilities or {}) do
                local da = d.abilities[i]
                if da ~= nil then
                    ab.name = da.name
                    ab.icon = da.icon
                    ab.desc = da.desc
                    if da.cd and da.cd > 0 then ab.cd = da.cd end
                    if da.cost and da.cost > 0 then ab.cost = da.cost end
                end
            end
        end
    end
end

-- ==========================================================================
-- 相机
-- ==========================================================================
local camFocusX, camFocusZ = 0, 0
local camFollow = true
local camShake = 0 -- 受击/命中震屏强度
local camEnt = nil

local function camPos()
    local sp, cp = math.sin(CAM.pitch), math.cos(CAM.pitch)
    local cy, sy = math.cos(CAM.yaw), math.sin(CAM.yaw)
    -- Ground-plane offset (0, -cp*dist) rotated by yaw about the focus, so the
    -- whole map reads at the same angle as the minimap.
    local rx = -sy * cp * CAM.dist
    local rz = -cy * cp * CAM.dist
    -- 轻微震屏（命中/受击）：沿屏幕方向抖动焦点
    local shx, shz = 0, 0
    if camShake > 0 then
        local amp = camShake * 0.35
        shx = math.sin(elapsed * 47.0) * amp
        shz = math.cos(elapsed * 53.0) * amp
    end
    return camFocusX + rx + shx, sp * CAM.dist, camFocusZ + rz + shz
end

local function applyCamera()
    if camEnt == nil then return end
    local x, y, z = camPos()
    SetPosition(camEnt, { x = x, y = y, z = z })
    -- 只改位置不会转向：显式把相机朝向焦点（含俯角），yaw 才会真正旋转视角。
    local sp, cp = math.sin(CAM.pitch), math.cos(CAM.pitch)
    local cy, sy = math.cos(CAM.yaw), math.sin(CAM.yaw)
    SetLook(camEnt, sy * cp, -sp, cy * cp)
end

-- 屏幕像素 -> 地面 y=0 的世界点。改用引擎 PickGround（相机正确：任意视角/
-- 俯角/FOV 都用同一套反投影射线，不再由脚本假定相机固定）。返回 {x,y,z}/nil，
-- 调用方只用 .x/.z。
local function groundPick(sx, sy)
    if type(PickGround) ~= "function" then return nil end
    local p = PickGround(sx, sy)
    if p == nil then return nil end
    -- Iterate the pick plane against the baked terrain height so click/skill
    -- aim lands on the visible ground surface instead of the y=0 plane.
    local gy = groundY(p.x, p.z)
    for _ = 1, 3 do
        local q = PickGround(sx, sy, gy)
        if q == nil then break end
        p = q
        gy = groundY(p.x, p.z)
    end
    p.y = gy
    return p
end

-- ==========================================================================
-- 生成
-- ==========================================================================
local function baseStats(name)
    local s = ROSTER[name]
    if s == nil then s = { hp = 600, mana = 0, ad = 60, range = 2.0, ms = 340, abilities = {} } end
    return s
end

local function spawnHero(name, team)
    local s = baseStats(name)
    local p = MAP.spawn[team]
    local off = (team == BLUE) and -1.6 or 1.6
    local ent = SpawnPrefab("hero_" .. name, { x = p.x + off, y = groundY(p.x + off, p.z), z = p.z })
    if ent == nil then return nil end
    local u = {
        id = nid(), ent = ent, kind = "champion", team = team,
        name = s.chinese or name, key = name,
        portrait = s.portrait, title = s.title, passive = s.passive,
        x = p.x + off, z = p.z, h = 1.8, radius = 0.55,
        hp = s.hp, maxHp = s.hp, mana = s.mana or 0, maxMana = s.mana or 0,
        ad = s.ad or 60, range = s.range or 2.0, speed = (s.ms or 340) * 0.015,
        atkPeriod = (s.range or 2.0) > 3.0 and 1.0 or 1.15, atkTimer = 0,
        baseAtkPeriod = (s.range or 2.0) > 3.0 and 1.0 or 1.15,
        ranged = (s.range or 2.0) > 3.0,
        armor = 30, mr = 30,
        abilities = s.abilities or {}, cds = { 0, 0, 0, 0 },
        ranks = { 0, 0, 0, 0 }, skillPoints = 1,
        summoners = { { cd = 0, maxCd = 120 }, { cd = 0, maxCd = 120 } },
        hpLag = s.hp, damageDealt = 0, damageTaken = 0,
        buffs = {}, target = nil, moveTarget = nil, state = "idle",
        anim = nil, actionT = 0, yaw = (team == BLUE) and 0 or math.pi,
        channel = 0, dying = 0, dead = false, isHero = true,
        base = { hp = s.hp, hpGrow = s.hpGrow or 78, mana = s.mana or 0,
                 manaGrow = s.manaGrow or 30, ad = s.ad or 60, adGrow = s.adGrow or 4,
                 ms = s.ms or 340, armor = 30, mr = 30 },
        level = 1, xp = 0, gold = 500, cs = 0, kills = 0, deaths = 0, ap = 0,
        bonus = { ad = 0, ap = 0, hp = 0, mana = 0, armor = 0, mr = 0, ms = 0, as = 0 },
        items = {},
    }
    units[#units + 1] = u
    heroes[#heroes + 1] = u
    SetRotationY(ent, u.yaw)
    SetHealth(ent, u.hp)
    return u
end

local MINION_DEFS = {
    super = { hp = 1300, dmg = 65, range = 2.2, speed = 2.6, radius = 0.7, h = 1.5, period = 1.4 },
    melee = { hp = 450, dmg = 22, range = 1.8, speed = 3.2, radius = 0.5, h = 1.1, period = 1.1 },
    caster = { hp = 300, dmg = 26, range = 6.5, speed = 3.0, radius = 0.45, h = 1.1, period = 1.2, ranged = true },
    siege = { hp = 800, dmg = 45, range = 7.5, speed = 2.7, radius = 0.7, h = 1.4, period = 1.6, ranged = true },
}

local function spawnMinion(kind, team, x, z)
    -- 僵持局小兵会无限累积，separateUnits 是 O(n²)：设上限避免帧率崩塌。
    if #units >= 140 then return nil end
    local d = MINION_DEFS[kind]
    -- 超级兵复用攻城兵模型（没有单独的 super 资产）。
    local model = (kind == "super") and "siege" or kind
    local prefab = "minion_" .. model .. (team == BLUE and "_blue" or "_red")
    local ent = SpawnPrefab(prefab, { x = x, y = groundY(x, z), z = z })
    if ent == nil then return nil end
    local u = {
        id = nid(), ent = ent, kind = "minion", mkind = kind, team = team,
        name = "小兵", x = x, z = z, h = d.h, radius = d.radius,
        hp = d.hp, maxHp = d.hp, ad = d.dmg, range = d.range, speed = d.speed,
        atkPeriod = d.period, atkTimer = 0, ranged = d.ranged or false,
        buffs = {}, target = nil, moveTarget = { x = MAP.base[3 - team].x, z = MAP.base[3 - team].z },
        state = "push", anim = nil, actionT = 0, yaw = (team == BLUE) and 0 or math.pi,
        dying = 0, dead = false,
    }
    units[#units + 1] = u
    SetRotationY(ent, u.yaw)
    SetHealth(ent, u.hp)
    return u
end

local function spawnStructure(kind, team, x, z, tier)
    local suffix = (team == BLUE) and "blue" or "red"
    local prefab
    if kind == "nexus" then prefab = "struct_nexus_" .. suffix
    elseif kind == "inhibitor" then prefab = "struct_inhibitor_" .. suffix
    else prefab = "struct_tower_" .. suffix end
    local ent = SpawnPrefab(prefab, { x = x, y = groundY(x, z), z = z })
    if ent == nil then return nil end
    local u
    if kind == "nexus" then
        u = {
            id = nid(), ent = ent, kind = "nexus", team = team, name = "水晶",
            x = x, z = z, h = 5.2, radius = 2.2, hp = NEXUS_HP, maxHp = NEXUS_HP,
            ad = 0, range = 0, speed = 0, atkPeriod = 1, atkTimer = 0,
            armor = 20, mr = 20,
            buffs = {}, target = nil, anim = nil, actionT = 0, dead = false,
        }
        SetPosition(ent, { x = x, y = groundY(x, z), z = z })
    elseif kind == "inhibitor" then
        u = {
            id = nid(), ent = ent, kind = "inhibitor", team = team, name = "兵营",
            x = x, z = z, h = 3.2, radius = 1.5, hp = 1500, maxHp = 1500,
            ad = 0, range = 0, speed = 0, atkPeriod = 1, atkTimer = 0,
            armor = 20, mr = 20,
            buffs = {}, target = nil, anim = nil, actionT = 0, dead = false,
        }
        SetPosition(ent, { x = x, y = groundY(x, z), z = z })
    else
        local tierName = ({ outer = "外塔", inner = "内塔", base = "高地塔" })[tier or ""] or "防御塔"
        u = {
            id = nid(), ent = ent, kind = "tower", team = team, name = tierName, tier = tier,
            x = x, z = z, h = 7.4, radius = 1.3, hp = TOWER_HP, maxHp = TOWER_HP,
            ad = 95, range = 9.0, speed = 0, atkPeriod = 1.25, atkTimer = 0,
            armor = 40, mr = 40,
            buffs = {}, target = nil, anim = nil, actionT = 0, dead = false, ranged = true,
        }
        SetPosition(ent, { x = x, y = groundY(x, z), z = z })
    end
    units[#units + 1] = u
    structures[#structures + 1] = u
    SetHealth(ent, u.hp)
    return u
end

-- 野区营地（中立单位，team=0）。
local JUNGLE = {
    { key = "red", name = "红BUFF", prefab = "unit_sru_red", x = -14, z = -22, hp = 2300, ad = 80, range = 2.0, radius = 0.8, h = 1.6, gold = 100, xp = 110, buff = "red", respawn = 120 },
    { key = "bluecamp", name = "蓝BUFF", prefab = "unit_sru_gromp", x = -21, z = -35, hp = 1800, ad = 60, range = 2.2, radius = 0.9, h = 1.8, gold = 80, xp = 90, buff = "blue", respawn = 120 },
    { key = "wolf", name = "魔沼蛙", prefab = "unit_sru_murkwolf", x = -11, z = -30, hp = 1300, ad = 45, range = 2.0, radius = 0.6, h = 1.2, gold = 60, xp = 70, buff = "", respawn = 120 },
    { key = "crab", name = "迅捷蟹", prefab = "unit_sru_crab", x = -9, z = 0, hp = 1200, ad = 40, range = 2.0, radius = 0.6, h = 1.0, gold = 55, xp = 60, buff = "", respawn = 120 },
    { key = "dragon", name = "巨龙", prefab = "unit_sru_dragon", x = 13, z = -2, hp = 3800, ad = 110, range = 6.0, radius = 1.6, h = 3.0, gold = 150, xp = 200, buff = "dragon", respawn = 300 },
    { key = "baron", name = "纳什男爵", prefab = "unit_sru_baron", x = -13, z = 3, hp = 5200, ad = 140, range = 6.0, radius = 1.8, h = 3.4, gold = 200, xp = 280, buff = "baron", respawn = 360 },
}

local function spawnNeutral(cfg)
    local ent = SpawnPrefab(cfg.prefab, { x = cfg.x, y = groundY(cfg.x, cfg.z), z = cfg.z })
    if ent == nil then return nil end
    local u = {
        id = nid(), ent = ent, kind = "neutral", team = 0, name = cfg.name or cfg.key,
        x = cfg.x, z = cfg.z, h = cfg.h, radius = cfg.radius,
        hp = cfg.hp, maxHp = cfg.hp, ad = cfg.ad, range = cfg.range, speed = 0,
        atkPeriod = 1.6, atkTimer = 0, armor = 15, mr = 15, buffs = {}, target = nil,
        home = { x = cfg.x, z = cfg.z }, gold = cfg.gold, xpReward = cfg.xp, campBuff = cfg.buff,
        campKey = cfg.key, cfg = cfg, respawn = cfg.respawn or 120,
        anim = nil, actionT = 0, dying = 0, dead = false,
    }
    units[#units + 1] = u
    SetRotationY(ent, math.pi)
    SetHealth(ent, u.hp)
    return u
end

local function spawnJungle()
    for _, cfg in ipairs(JUNGLE) do spawnNeutral(cfg) end
end

-- ==========================================================================
-- 伤害 / 奖励 / 死亡
-- ==========================================================================
local function inOwnBase(u)
    local b = MAP.base[u.team]
    return dist(u.x, u.z, b.x, b.z) < 12
end

local function floatAt(u, text, crit, cr, cg, cb)
    SpawnFloatText({ x = u.x, y = groundY(u.x, u.z) + u.h + 0.4, z = u.z }, text, crit or false, 0.85,
        cr or 1.0, cg or 1.0, cb or 1.0)
end

-- 统一的金币入账：玩家金币增加时头顶飘 "+N 金币"（击杀/补刀/被动收入都用它）。
local function gainGold(u, amount)
    if u == nil or amount == nil or amount <= 0 then return end
    u.gold = (u.gold or 0) + amount
    if u == playerHero then
        floatAt(u, "+" .. tostring(math.floor(amount + 0.5)) .. " 金币", false, 1.0, 0.86, 0.30)
    end
end

-- 中文按字宽近似换行（用于技能/装备 tooltip）。
local function wrapText(text, maxChars)
    local lines, cur, curW = {}, "", 0
    for ch in text:gmatch("[^\n]") do
        local w = (ch:byte() >= 128) and 2 or 1
        if curW + w > maxChars then
            lines[#lines + 1] = cur
            cur, curW = ch, w
        else
            cur = cur .. ch
            curW = curW + w
        end
    end
    if cur ~= "" then lines[#lines + 1] = cur end
    return lines
end

-- 地面环形/圆形贴花（引擎 SceneDecal，透视正确、GPU 绘制）：返回实体句柄。
local function spawnGroundDecal(tex, x, z, radius, r, g, b, alpha)
    return SpawnDecal(tex, x, groundY(x, z) + 0.05, z, radius * 2, alpha, r, g, b, true)
end

-- 可旋转/拉伸的地面贴花（1x1 平面 + 变换缩放/绕 Y 旋转）：技能朝向矩形/扇形。
local function spawnGroundQuad(tex, x, z, w, h, yaw, r, g, b, alpha)
    local ent = SpawnDecal(tex, x, groundY(x, z) + 0.05, z, 1.0, alpha, r, g, b, true)
    if ent ~= nil then
        SetScale(ent, w, 1, h)
        SetRotationY(ent, yaw or 0)
    end
    return ent
end

-- 全屏命中/技能闪光（HUD 覆盖层，0 成本）。screenFlash 定义在下方（前向声明）。
local flash = { r = 0, g = 0, b = 0, a = 0, t = 0, life = 0.4 }
screenFlash = function(r, g, b, a)
    flash.r, flash.g, flash.b, flash.a = r, g, b, a
    flash.t = flash.life
end

-- G 信号：世界特效 + 地面贴花 + 小地图标记（联机时由服务器广播给双方）。
local function addPing(x, z, team)
    if x == nil or z == nil then return end
    local col = TEAM_COLOR[team or BLUE] or { 1.0, 0.8, 0.3 }
    local ent = spawnGroundDecal("assets/sprites/decal_ring.png", x, z, 1.2,
        col[1], col[2], col[3], 0.9)
    pings[#pings + 1] = { x = x, z = z, team = team or BLUE, t = elapsed, ent = ent }
    if #pings > 16 then
        local old = table.remove(pings, 1)
        if old ~= nil and old.ent ~= nil then Despawn(old.ent) end
    end
    local gy = groundY(x, z)
    EmitParticles({ pos = { x = x, y = gy + 0.1, z = z }, count = 36,
        vel = { x = 0, y = 1, z = 0 }, speedMin = 4, speedMax = 8,
        lifeMin = 0.4, lifeMax = 0.7, sizeStart = 0.8, sizeEnd = 0.05,
        color = { r = 1, g = 0.85, b = 0.25, a = 1 },
        colorEnd = { r = 1, g = 0.3, b = 0, a = 0 }, gravity = 1.2, additive = true })
    SpawnFloatText({ x = x, y = gy + 2.0, z = z }, "!", true, 1.2)
end

-- 处理服务器广播的他人信号（发送方本地已预测，按 from 去重）。
local function handlePingMessage(argsJson)
    local a = nil
    if type(argsJson) == "string" and argsJson ~= "" then a = Json.Parse(argsJson) end
    if type(a) ~= "table" then return end
    if a.from ~= nil and a.from == GetVar("myClientId") then return end
    addPing(a.x, a.z, a.team)
end

local function recomputeDerived(u)
    local b = u.base
    if b == nil then return end
    u.maxHp = b.hp + b.hpGrow * (u.level - 1) + u.bonus.hp
    u.maxMana = b.mana + b.manaGrow * (u.level - 1) + u.bonus.mana
    u.ad = b.ad + b.adGrow * (u.level - 1) + u.bonus.ad
    u.ap = u.bonus.ap
    u.armor = (b.armor or 0) + (u.bonus.armor or 0)
    u.mr = (b.mr or 0) + (u.bonus.mr or 0)
    u.speed = (b.ms + u.bonus.ms) * 0.015
    -- 攻速：基础攻击间隔 / (1 + 攻速加成)。
    u.atkPeriod = (u.baseAtkPeriod or 1.15) / (1.0 + (u.bonus.as or 0))
end

-- 技能加点：R 上限 3，其余 5。玩家手动加（Ctrl+QWER），AI 自动加。
local RANK_MAX = { 5, 5, 5, 3 }

local function spendPoint(h, idx)
    if h == nil or h.ranks == nil then return false end
    if (h.skillPoints or 0) <= 0 then return false end
    if h.ranks[idx] >= RANK_MAX[idx] then return false end
    h.ranks[idx] = h.ranks[idx] + 1
    h.skillPoints = h.skillPoints - 1
    return true
end

local function autoLevel(h)
    if h == nil or h.ranks == nil then return end
    while (h.skillPoints or 0) > 0 do
        local spent = false
        for i = 1, 4 do
            if h.ranks[i] < RANK_MAX[i] and spendPoint(h, i) then spent = true end
        end
        if not spent then break end
    end
end

local function xpForLevel(l) return 100 + (l - 1) * 80 end

local function grantXp(u, amount)
    if u == nil or not u.isHero then return end
    u.xp = u.xp + amount
    while u.xp >= xpForLevel(u.level) and u.level < 18 do
        u.xp = u.xp - xpForLevel(u.level)
        u.level = u.level + 1
        u.skillPoints = (u.skillPoints or 0) + 1
        if u ~= playerHero then autoLevel(u) end
        local oldHp, oldMana = u.maxHp, u.maxMana
        recomputeDerived(u)
        u.hp = u.hp + (u.maxHp - oldHp)
        u.mana = u.mana + (u.maxMana - oldMana)
        SetHealth(u.ent, math.min(u.hp, u.maxHp))
        floatAt(u, "升级!", true)
        sfx("levelup", 0.3)
        local gy = groundY(u.x, u.z)
        EmitParticles({ pos = { x = u.x, y = gy + 1, z = u.z }, count = 20, vel = { x = 0, y = 1, z = 0 },
            speedMin = 0.5, speedMax = 2, lifeMin = 0.4, lifeMax = 0.8, sizeStart = 0.6, sizeEnd = 0.05,
            color = { r = 1, g = 0.85, b = 0.3, a = 0.9 },
            colorEnd = { r = 1, g = 1, b = 0, a = 0 }, additive = true })
    end
end

local GOLD_MINION = { melee = 21, caster = 14, siege = 60 }
local XP_MINION = { melee = 32, caster = 28, siege = 55 }

local function updateEconomy(dt)
    for i = 1, #heroes do
        local h = heroes[i]
        if not h.dead then
            -- 被动金币攒够 10 再入账一次，玩家能看到 "+10 金币" 漂字而不是每帧刷屏。
            h.goldAccum = (h.goldAccum or 0) + 2.0 * dt
            if h.goldAccum >= 10 then
                local g = math.floor(h.goldAccum)
                h.goldAccum = h.goldAccum - g
                gainGold(h, g)
            end
        end
    end
end

local function buyItem(h, iid)
    local it = ITEMS[iid]
    if it == nil or h == nil then return end
    if #h.items >= 6 then floatAt(h, "装备栏已满", false); return end
    if h.gold < (it.price or 0) then floatAt(h, "金币不足", false); return end
    h.gold = h.gold - (it.price or 0)
    h.items[#h.items + 1] = iid
    h.bonus.ad = h.bonus.ad + (it.ad or 0)
    h.bonus.ap = h.bonus.ap + (it.ap or 0)
    h.bonus.hp = h.bonus.hp + (it.hp or 0)
    h.bonus.mana = h.bonus.mana + (it.mana or 0)
    h.bonus.armor = h.bonus.armor + (it.armor or 0)
    h.bonus.mr = h.bonus.mr + (it.mr or 0)
    h.bonus.as = h.bonus.as + (it.as or 0)
    h.bonus.ms = h.bonus.ms + (it.ms or 0)
    local oldHp, oldMana = h.maxHp, h.maxMana
    recomputeDerived(h)
    h.hp = h.hp + (h.maxHp - oldHp)
    h.mana = h.mana + (h.maxMana - oldMana)
    SetHealth(h.ent, math.min(h.hp, h.maxHp))
    floatAt(h, it.name, false)
    sfx("buy", 0.1)
end

-- 出售装备（返还 60% 金币）并回滚属性。
local function sellItem(h, index)
    if h == nil or index == nil then return false end
    local iid = h.items[index]
    if iid == nil then return false end
    local it = ITEMS[iid]
    if it == nil then return false end
    table.remove(h.items, index)
    local refund = math.floor((it.price or 0) * 0.6)
    h.gold = h.gold + refund
    h.bonus.ad = h.bonus.ad - (it.ad or 0)
    h.bonus.ap = h.bonus.ap - (it.ap or 0)
    h.bonus.hp = h.bonus.hp - (it.hp or 0)
    h.bonus.mana = h.bonus.mana - (it.mana or 0)
    h.bonus.armor = h.bonus.armor - (it.armor or 0)
    h.bonus.mr = h.bonus.mr - (it.mr or 0)
    h.bonus.as = h.bonus.as - (it.as or 0)
    h.bonus.ms = h.bonus.ms - (it.ms or 0)
    recomputeDerived(h)
    h.hp = math.min(h.hp, h.maxHp)
    h.mana = math.min(h.mana, h.maxMana)
    SetHealth(h.ent, math.max(0, h.hp))
    floatAt(h, "+" .. refund .. " 金币", false, 0.95, 0.82, 0.3)
    sfx("buy", 0.1)
    return true
end

local function updateShop(dt)
    if ActionPressed("shop") then
        shopOpen = not shopOpen
        if PlaySfx then sfx("click", 0.05) end
    end
    if not shopOpen then return end
    local h = playerHero
    if h == nil then return end
    local m = InputMousePos()
    if m == nil then return end
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    if InputKey("Escape") == 1 then shopOpen = false; return end
    local L = shopLayout(vw, vh)
    local left = InputMousePressed("left")
    local right = InputMousePressed("right")
    local ids = shopItemsForFilter()
    -- 悬停跟踪（详情面板与“购买”按钮共用）
    local hoveredId, hoveredCell = nil, nil
    for i, iid in ipairs(ids) do
        local c = (i - 1) % L.cols
        local r = math.floor((i - 1) / L.cols)
        local x = L.gridX + c * (L.cell + L.gap)
        local y = L.gridY + r * (L.cell + L.gap)
        if pointInRect(m.x, m.y, { x = x, y = y, w = L.cell, h = L.cell }) then
            hoveredId, hoveredCell = iid, i
            break
        end
    end
    shopHoverId = hoveredId
    if not left and not right then return end
    if left and pointInRect(m.x, m.y, L.close) then
        shopOpen = false
        sfx("click", 0.05)
        return
    end
    if left then
        for _, tab in ipairs(L.tabs) do
            if pointInRect(m.x, m.y, tab) then
                shopFilter = tab.id
                sfx("click", 0.05)
                return
            end
        end
    end
    if left and pointInRect(m.x, m.y, L.buyBtn) then
        local targetId = hoveredId or ((#ids > 0) and ids[1] or nil)
        if targetId ~= nil then buyItem(h, targetId) end
        return
    end
    if left and hoveredCell ~= nil then
        buyItem(h, hoveredId)
        return
    end
    if right then
        for i = 1, 6 do
            if pointInRect(m.x, m.y, L.owned[i]) then
                sellItem(h, i)
                return
            end
        end
    end
end

local function killUnit(u, source)
    if u.dead then return end
    u.dead = true
    u.hp = 0
    SetHealth(u.ent, 0)
    -- 塔/兵营被拆掉后放行该处的导航障碍，后续兵线可直推。
    if u.kind == "tower" then NavBlock(u.x, u.z, 2.0, true) end
    if u.kind == "inhibitor" then
        if NavBlock ~= nil then NavBlock(u.x, u.z, 1.6, true) end
        -- 兵营被破：对方基地开始出超级兵。
        inhibDown[u.team] = true
        sfx("tower", 0.3)
        local kn = (source ~= nil and source.name) or "?"
        local bad = (playerHero ~= nil and u.team == playerHero.team)
        announce("召唤水晶已被摧毁", TEAM_NAME[u.team] .. " · " .. kn, bad and "bad" or "good", 3.4)
        killFeed[#killFeed + 1] = { killer = kn,
            victim = u.name, col = TEAM_COLOR[3 - u.team], t = elapsed, notice = true }
        if #killFeed > 6 then table.remove(killFeed, 1) end
    elseif u.kind == "tower" then
        local kn = (source ~= nil and source.name) or "?"
        local bad = (playerHero ~= nil and u.team == playerHero.team)
        local killerTeam = (source ~= nil and source.team ~= 0) and source.team or (3 - u.team)
        if towerKills ~= nil then
            towerKills[killerTeam] = (towerKills[killerTeam] or 0) + 1
        end
        announce((u.name or "防御塔") .. "已被摧毁", TEAM_NAME[u.team] .. " · " .. kn,
                 bad and "bad" or "good", 2.8)
        killFeed[#killFeed + 1] = { killer = kn, victim = u.name,
            col = TEAM_COLOR[3 - u.team], t = elapsed, notice = true }
        if #killFeed > 6 then table.remove(killFeed, 1) end
    end
    if u.isHero then
        sfx("kill", 0.4)
    elseif u.kind == "minion" and playerHero ~= nil and dist(u.x, u.z, playerHero.x, playerHero.z) < 22 then
        sfx("minion_die", 0.12)
    end
    if u.isHero then
        u.dying = 5.0 + (u.deaths or 0) * 1.5
        u.deaths = (u.deaths or 0) + 1
    elseif u.kind == "nexus" then
        u.dying = 0
    else
        u.dying = (u.kind == "minion") and 0.7 or 1.4
    end
    if u.ent ~= nil and u.kind ~= "tower" and u.kind ~= "nexus" then
        PlayAnimation(u.ent, "death", false, 0.1)
    end

    if u.kind == "minion" then
        if source ~= nil then
            kills[source.team] = (kills[source.team] or 0) + 1
            if source.isHero then
                local g = GOLD_MINION[u.mkind] or 20
                source.cs = source.cs + 1
                gainGold(source, g)
            end
        end
        for i = 1, #heroes do
            local h = heroes[i]
            if not h.dead and h.team ~= u.team and dist(h.x, h.z, u.x, u.z) < 13 then
                grantXp(h, XP_MINION[u.mkind] or 30)
            end
        end
    elseif u.isHero then
        if source ~= nil and source.isHero and source.team ~= u.team then
            source.kills = (source.kills or 0) + 1
            source.streak = (source.streak or 0) + 1
            local bounty = 300 + math.min(source.streak - 1, 5) * 50
            grantXp(source, 150)
            gainGold(source, bounty)
            if source == playerHero then screenFlash(1.0, 0.85, 0.4, 0.28) end
        end
        if u == playerHero then screenFlash(0.75, 0.10, 0.12, 0.32) end
        local kname = (source ~= nil and source.name) or "?"
        if source ~= nil and source.isHero and source.team ~= u.team then
            if not firstBlood then
                firstBlood = true
                announce("第一滴血！", kname .. " 击杀了 " .. u.name, "firstblood", 4.0)
            elseif source == playerHero then
                announce("你击杀了一名敌方英雄", kname .. " 击败了 " .. u.name,
                         "kill", 3.0)
            elseif u == playerHero then
                announce("你已被击杀", kname .. " 击败了你", "death", 3.2)
            else
                announce("英雄击杀", kname .. " 击杀了 " .. u.name, "kill", 2.4)
            end
        elseif u == playerHero then
            announce("你已阵亡", "等待复活后继续战斗", "death", 2.6)
        end
        u.streak = 0
        -- source.team may be 0 (neutral) -> TEAM_COLOR[0] is nil; fall back to the
        -- victim's opposing colour / a neutral grey so the feed never indexes nil.
        local kcol = (source ~= nil and TEAM_COLOR[source.team]) or TEAM_COLOR[3 - u.team]
            or { 0.8, 0.8, 0.8 }
        killFeed[#killFeed + 1] = { killer = kname, victim = u.name, col = kcol, t = elapsed }
        if #killFeed > 6 then table.remove(killFeed, 1) end
    elseif u.kind == "neutral" then
        sfx("monster_die", 0.15)
        if u.cfg ~= nil then neutralRespawns[#neutralRespawns + 1] = { cfg = u.cfg, t = u.respawn or 120 } end
        if source ~= nil and source.isHero then
            local g = u.gold or 60
            grantXp(source, u.xpReward or 60)
            gainGold(source, g)
            source.buffTimers = source.buffTimers or {}
            local dur = 120
            if u.campBuff == "red" then
                applyStatusLua(source, "adbuff", 120, 1.15, source)
            elseif u.campBuff == "blue" then
                applyStatusLua(source, "msbuff", 120, 1.1, source)
            elseif u.campBuff == "dragon" then
                dur = 120
                applyStatusLua(source, "adbuff", dur, 1.08, source)
            elseif u.campBuff == "baron" then
                dur = 180
                applyStatusLua(source, "adbuff", dur, 1.2, source)
                applyStatusLua(source, "msbuff", dur, 1.2, source)
            else
                dur = 0
            end
            if dur > 0 then source.buffTimers[u.campBuff] = dur end
        end
        -- 大龙/小龙击杀播报 + 队伍目标统计
        if u.campKey == "dragon" or u.campKey == "baron" then
            local kn = (source ~= nil and source.name) or "?"
            local killerTeam = (source ~= nil and source.team ~= 0) and source.team or nil
            if killerTeam ~= nil and objectiveKills[u.campKey] ~= nil then
                objectiveKills[u.campKey][killerTeam] =
                    (objectiveKills[u.campKey][killerTeam] or 0) + 1
            end
            local good = (playerHero ~= nil and killerTeam == playerHero.team)
            local badge = (u.campKey == "dragon") and "巨龙已被击杀" or "纳什男爵已被击杀"
            local teamLabel = killerTeam ~= nil and TEAM_NAME[killerTeam] or "中立"
            announce(badge, teamLabel .. " · " .. kn,
                     (u.campKey == "baron" and good) and "firstblood" or (good and "good" or "bad"),
                     3.4)
            killFeed[#killFeed + 1] = { killer = kn, verb = "击杀了",
                victim = u.name, col = { 1.0, 0.85, 0.35 }, t = elapsed, notice = true }
            if #killFeed > 6 then table.remove(killFeed, 1) end
        end
    end

    if source ~= nil and source.isHero and source ~= u then
        runPassive(source, "on_kill", u)
    end

    if u.kind == "nexus" and not gameOver then
        gameOver = true
        winner = source and source.team or (3 - u.team)
        sfx(winner == BLUE and "victory" or "defeat", 999)
    end
end

local function damage(target, amount, source, kind)
    if target == nil or target.dead or amount <= 0 then return end
    kind = kind or "physical"
    -- 脱战计时（被动回血等用）
    if target.isHero then target.lastCombat = elapsed end
    if source ~= nil and source.isHero then source.lastCombat = elapsed end
    -- 抗性减伤（真实伤害除外）：护甲吃物理，魔抗吃魔法。def 100 => 减半。
    if kind ~= "true" then
        local def = (kind == "magic") and (target.mr or 0) or (target.armor or 0)
        amount = amount * (100.0 / (100.0 + math.max(0, def)))
    end
    local buf = target.buffs
    if buf and buf.shield and buf.shield.t > 0 and buf.shield.pool > 0 then
        local absorbed = math.min(buf.shield.pool, amount)
        buf.shield.pool = buf.shield.pool - absorbed
        amount = amount - absorbed
    end
    if amount > 0 then
        target.hp = target.hp - amount
        SetHealth(target.ent, math.max(0, target.hp))
        if source ~= nil and source.isHero then
            source.damageDealt = (source.damageDealt or 0) + amount
        end
        if target.isHero then
            target.damageTaken = (target.damageTaken or 0) + amount
        end
        -- 伤害数字按类型上色：物理橙、魔法紫、真实白（大额加粗）。
        local cr, cg, cb
        if kind == "magic" then cr, cg, cb = 0.72, 0.55, 1.0
        elseif kind == "true" then cr, cg, cb = 1.0, 1.0, 1.0
        else cr, cg, cb = 1.0, 0.9, 0.35 end
        if amount >= 90 then cr, cg, cb = 1.0, 0.5, 0.15 end
        floatAt(target, tostring(math.floor(amount + 0.5)), amount >= 90, cr, cg, cb)
        if amount >= 40 then sfx("hit", 0.1) end
        if amount >= 25 then
            EmitParticles({ pos = { x = target.x, y = groundY(target.x, target.z) + target.h * 0.6, z = target.z }, count = 5,
                vel = { x = 0, y = 1, z = 0 }, speedMin = 1, speedMax = 3, lifeMin = 0.15, lifeMax = 0.3,
                sizeStart = 0.3, sizeEnd = 0.02, color = { r = 1, g = 0.9, b = 0.5, a = 0.8 },
                colorEnd = { r = 1, g = 0.3, b = 0.1, a = 0 }, additive = true })
        end
        -- 回城被打断：读条中受到任意伤害立即取消
        if target.isHero and (target.channel or 0) > 0 then
            target.channel = 0
            floatAt(target, "回城被打断", false)
        end
        -- 轻重震屏：附近的大额伤害
        if amount >= 50 and playerHero ~= nil and
            dist(target.x, target.z, playerHero.x, playerHero.z) < 30 then
            camShake = math.min(1.2, camShake + amount * 0.004)
        end
        -- 防御塔仇恨：英雄攻击敌方英雄后，进入该方塔范围会被转火
        if source ~= nil and source.isHero and target.isHero and source.team ~= target.team then
            for i = 1, #units do
                local tw = units[i]
                if tw.kind == "tower" and tw.team == target.team and not tw.dead and
                    dist(tw.x, tw.z, source.x, source.z) <= tw.range then
                    tw.towerTarget = source
                    tw.towerAggroT = 3.0
                end
            end
        end
    end
    if target.hp <= 0 then killUnit(target, source) end
end

-- ==========================================================================
-- 目标选择
-- ==========================================================================
-- 小兵仇恨优先级：近战 > 远程 > 炮车/超级兵；英雄/建筑最后。
local function aggroRank(o)
    if o.kind == "minion" then
        if o.mkind == "melee" then return 0 end
        if o.mkind == "caster" then return 1 end
        return 2 -- siege / super
    end
    if o.isHero then return 3 end
    return 4 -- 建筑
end

local function nearestEnemy(u, range, preferMinion)
    local best, bestScore = nil, nil
    local r2 = range * range
    for i = 1, #units do
        local o = units[i]
        if not o.dead and o.team ~= u.team then
            local d = dist2(u.x, u.z, o.x, o.z)
            if d <= r2 then
                -- preferMinion（防御塔）：先按兵种优先级，再比距离。
                local score = preferMinion and (aggroRank(o) * 1e9 + d) or d
                if bestScore == nil or score < bestScore then bestScore = score; best = o end
            end
        end
    end
    return best
end

-- ==========================================================================
-- 移动 / 动画
-- ==========================================================================
local function faceTo(u, tx, tz)
    local dx, dz = tx - u.x, tz - u.z
    if dx * dx + dz * dz < 1e-6 then return end
    -- 实测约定: SetRotationY(θ) 使模型 +Z 前向映射到 (sinθ, cosθ)
    u.yaw = math.atan(dx, dz) + FACE_OFF
    SetRotationY(u.ent, u.yaw)
end

local function moveToward(u, tx, tz, dt)
    local dx, dz = tx - u.x, tz - u.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d < 0.05 then return true end
    local mult = 1.0
    if u.buffs and u.buffs.slow and u.buffs.slow.t > 0 then mult = mult * (1.0 - u.buffs.slow.mag) end
    if u.buffs and u.buffs.msbuff and u.buffs.msbuff.t > 0 then mult = mult * u.buffs.msbuff.mul end
    if u.buffs and u.buffs.stun and u.buffs.stun.t > 0 then mult = 0 end
    local step = u.speed * dt * mult
    if step > d then step = d end
    u.x = u.x + dx / d * step
    u.z = u.z + dz / d * step
    SetPosition(u.ent, { x = u.x, y = groundY(u.x, u.z), z = u.z })
    faceTo(u, tx, tz)
    return d <= 0.2
end

-- 把不可走的点吸附到最近的可行走格：A* 在端点不可走时会直接返回空路径，
-- 而小兵的目标是敌方基地中心（被 NavBlock 标成障碍），不吸附就会退化成
-- 直线移动、正好撞进沿途防御塔卡住。
local function nearestWalkable(x, z)
    if type(NavWalkable) ~= "function" then return x, z end
    if NavWalkable(x, z) then return x, z end
    for r = 1, 14 do
        local n = 8 * r
        for k = 0, n - 1 do
            local a = k / n * math.pi * 2
            local nx, nz = x + math.cos(a) * r, z + math.sin(a) * r
            if NavWalkable(nx, nz) then return nx, nz end
        end
    end
    return x, z
end

-- 导航寻路：沿场景导航网格（level.navgrid）的 A* 路点移动，绕开地图障碍。
-- 无网格 / 无路时优雅回退直线（beeline），行为与旧版一致。
local function repath(u, tx, tz)
    local sx, sz = nearestWalkable(u.x, u.z)
    local gx, gz = nearestWalkable(tx, tz)
    local p = NavFindPath({ x = sx, y = 0, z = sz }, { x = gx, y = 0, z = gz })
    if p ~= nil and #p > 0 then
        u.navPath = p
        u.navIdx = 1
        u.navGoal = { x = tx, z = tz }
    else
        u.navPath = nil
        u.navGoal = nil
    end
end

-- 返回是否已抵达最终目标（<1.0）。移动目标用节流重算，固定目标只算一次。
local function stepMove(u, tx, tz, dt)
    if u.dead then return true end
    u.navCd = (u.navCd or 0) - dt
    local exhausted = (u.navPath == nil) or (u.navIdx > #u.navPath)
    local goalMoved = (u.navGoal == nil) or dist(u.navGoal.x, u.navGoal.z, tx, tz) > 2.5
    if (exhausted or goalMoved) and u.navCd <= 0 then
        u.navCd = 0.35
        repath(u, tx, tz)
    end
    local wx, wz = tx, tz
    if u.navPath ~= nil then
        local wp = u.navPath[u.navIdx]
        while wp ~= nil and dist(u.x, u.z, wp.x, wp.z) < 0.7 do
            u.navIdx = u.navIdx + 1
            wp = u.navPath[u.navIdx]
        end
        if wp ~= nil then
            wx, wz = wp.x, wp.z
        else
            u.navPath = nil
        end
    end
    moveToward(u, wx, wz, dt)
    return dist(u.x, u.z, tx, tz) < 1.0
end

local function setLoop(u, clip, fade)
    if (u.actionT or 0) > 0 then return end
    if u.anim == clip then return end
    u.anim = clip
    if u.ent ~= nil then PlayAnimation(u.ent, clip, true, fade or 0.15) end
end

local function playAction(u, clip, dur)
    u.anim = clip
    u.actionT = dur or 0.4
    if u.ent ~= nil then PlayAnimation(u.ent, clip, false, 0.08) end
end

-- 技能特效小工具：让不同技能有不同形状，而不是清一色的同一团粒子。
local function fxBurst(cx, cy, cz, count, sMin, sMax, lMin, lMax, sz0, sz1, col, colEnd, vy, grav)
    EmitParticles({ pos = { x = cx, y = groundY(cx, cz) + (cy or 0), z = cz }, count = count,
        vel = { x = 0, y = vy or 1, z = 0 }, speedMin = sMin, speedMax = sMax,
        lifeMin = lMin, lifeMax = lMax, sizeStart = sz0, sizeEnd = sz1,
        color = col, colorEnd = colEnd, gravity = grav, additive = true })
end

-- 沿世界圆喷一圈（地面预警/光环），dir=false 时粒子只向上飘。
local function fxRing(cx, cz, r, count, col, colEnd, y, sMin, sMax, lMin, lMax, sz0, sz1, vy)
    local baseY = groundY(cx, cz) + (y or 0.1)
    for k = 0, count - 1 do
        local a = k / count * math.pi * 2
        EmitParticles({ pos = { x = cx + math.cos(a) * r, y = baseY, z = cz + math.sin(a) * r },
            count = 1, vel = { x = 0, y = vy or 1, z = 0 }, speedMin = sMin, speedMax = sMax,
            lifeMin = lMin, lifeMax = lMax, sizeStart = sz0, sizeEnd = sz1,
            color = col, colorEnd = colEnd, additive = true })
    end
end

-- 沿朝向的扇形挥砍（近战弧线），沿弧线布点形成月牙。
local function fxSlash(h, range, arc, col)
    local fy = h.yaw or 0
    local baseY = groundY(h.x, h.z) + 0.95
    for k = 0, 16 do
        local a = -arc * 0.5 + arc * k / 16
        local ax, az = math.sin(fy + a), math.cos(fy + a)
        EmitParticles({ pos = { x = h.x + ax * range * 0.65, y = baseY, z = h.z + az * range * 0.65 },
            count = 2, vel = { x = ax, y = 0.35, z = az }, speedMin = 3.5, speedMax = 8,
            lifeMin = 0.12, lifeMax = 0.26, sizeStart = 0.5, sizeEnd = 0.02,
            color = { r = 1, g = 1, b = 1, a = 0.85 },
            colorEnd = { r = col[1], g = col[2], b = col[3], a = 0 }, additive = true })
    end
end

-- 施法动作：不同英雄的技能剪辑命名不一（Yasuo 是 spell1a/1b/1c），逐级回退
local function playSpell(u, idx)
    u.actionT = 0.5
    if u.ent == nil then return end
    for _, clip in ipairs({ "spell" .. idx, "spell" .. idx .. "a", "spell" .. idx .. "_cast", "attack1" }) do
        if PlayAnimation(u.ent, clip, false, 0.08) then
            u.anim = clip
            return
        end
    end
    u.anim = "spell" .. idx
end

-- ==========================================================================
-- 状态（Lua 侧）
-- ==========================================================================
function applyStatusLua(u, kind, dur, mag, src)
    u.buffs = u.buffs or {}
    if kind == "slow" then
        u.buffs.slow = { t = dur, maxT = dur, mag = mag }
    elseif kind == "burning" or kind == "poison" then
        u.buffs.burn = { t = dur, maxT = dur, dps = mag, acc = 0, src = src }
    elseif kind == "stun" then
        u.buffs.stun = { t = dur, maxT = dur }
    elseif kind == "shield" then
        u.buffs.shield = { t = dur, maxT = dur, pool = mag }
    elseif kind == "msbuff" then
        u.buffs.msbuff = { t = dur, maxT = dur, mul = mag }
    elseif kind == "adbuff" then
        u.buffs.adbuff = { t = dur, maxT = dur, mul = mag }
    end
end

local function tickBuffs(u, dt)
    local b = u.buffs
    if b == nil then return end
    if b.burn and b.burn.t > 0 then
        b.burn.t = b.burn.t - dt
        b.burn.acc = b.burn.acc + dt
        if b.burn.acc >= 0.5 then
            b.burn.acc = b.burn.acc - 0.5
            if u.hp > 0 then
                u.hp = u.hp - b.burn.dps * 0.5
                SetHealth(u.ent, math.max(0, u.hp))
                if u.hp <= 0 then killUnit(u, b.burn.src) end
            end
        end
        if b.burn.t <= 0 then b.burn = nil end
    end
    for _, k in ipairs({ "slow", "stun", "shield", "msbuff", "adbuff" }) do
        if b[k] and b[k].t > 0 then
            b[k].t = b[k].t - dt
            if b[k].t <= 0 then b[k] = nil end
        end
    end
    -- 野怪增益计时（HUD 显示剩余时间）
    if u.buffTimers ~= nil then
        for k, v in pairs(u.buffTimers) do
            v = v - dt
            if v <= 0 then u.buffTimers[k] = nil else u.buffTimers[k] = v end
        end
    end
end

local function adMul(u)
    if u.buffs and u.buffs.adbuff and u.buffs.adbuff.t > 0 then return u.buffs.adbuff.mul end
    return 1.0
end

-- 召唤师技能：1=闪现（D），2=治疗（F）。单机/服务器/客户端指令共用。
local function castSummoner(h, idx, aimX, aimZ)
    if h == nil or h.dead then return false end
    local sm = h.summoners and h.summoners[idx]
    local def = SUMMONERS[idx]
    if sm == nil or def == nil or (sm.cd or 0) > 0 then return false end
    local me = (h == playerHero)
    if idx == 1 then
        local dx, dz = math.sin(h.yaw or 0), math.cos(h.yaw or 0)
        if aimX ~= nil and aimZ ~= nil and (math.abs(aimX - h.x) + math.abs(aimZ - h.z)) > 0.05 then
            dx, dz = norm(aimX - h.x, aimZ - h.z)
        end
        if dx == 0 and dz == 0 then dx, dz = math.sin(h.yaw or 0), math.cos(h.yaw or 0) end
        local sx, sz = h.x, h.z
        local distMax, steps = 4.5, 10
        for _ = 1, steps do
            local nx = h.x + dx * distMax / steps
            local nz = h.z + dz * distMax / steps
            if type(NavWalkable) ~= "function" or NavWalkable(nx, nz) then
                h.x, h.z = nx, nz
            else
                break
            end
        end
        if h.ent ~= nil then
            SetPosition(h.ent, { x = h.x, y = groundY(h.x, h.z), z = h.z })
            faceTo(h, h.x + dx * 3, h.z + dz * 3)
        end
        h.moveTarget = nil; h.navPath = nil; h.attackMove = nil
        local col = TEAM_COLOR[h.team]
        fxRing(sx, sz, 0.8, 16, { r = col[1], g = col[2], b = col[3], a = 0.9 },
            { r = 1, g = 1, b = 1, a = 0 }, 0.18, 0.5, 3, 0.22, 0.4, 0.5, 0.05, 0.4)
        fxBurst(h.x, 0.8, h.z, 20, 1, 4, 0.2, 0.4, 0.5, 0.05,
            { r = 1, g = 0.95, b = 0.7, a = 0.9 }, { r = col[1], g = col[2], b = col[3], a = 0 }, 1.2)
        if me then screenFlash(0.72, 0.82, 1.0, 0.10) end
        if me then floatAt(h, "闪现", false, 0.86, 0.93, 1.0) end
        sfx("cast", 0.1)
    elseif idx == 2 then
        local heal = 90 + (h.level or 1) * 15
        local before = h.hp
        h.hp = math.min(h.maxHp, h.hp + heal)
        SetHealth(h.ent, h.hp)
        applyStatusLua(h, "msbuff", 1.6, 1.28, h)
        fxBurst(h.x, 0.4, h.z, 22, 0.4, 1.4, 0.5, 0.9, 0.5, 0.05,
            { r = 0.45, g = 1.0, b = 0.55, a = 0.9 }, { r = 0.8, g = 1, b = 1, a = 0 }, 2.0, -0.5)
        fxRing(h.x, h.z, 1.2, 20, { r = 0.45, g = 1.0, b = 0.55, a = 0.85 },
            { r = 0.7, g = 1.0, b = 0.8, a = 0 }, 0.2, 0.2, 0.5, 0.3, 0.5, 0.4, 0.05, 0.8)
        if me then screenFlash(0.30, 0.88, 0.45, 0.10) end
        floatAt(h, "+" .. tostring(math.floor(h.hp - before)), false, 0.45, 1.0, 0.55)
        sfx("levelup", 0.15)
    end
    sm.cd = sm.maxCd or def.cd or 120
    return true
end

-- ==========================================================================
-- 投射物 / AoE
-- ==========================================================================
local function spawnProjectile(owner, x, z, dirx, dirz, opts)
    local col = opts.color or TEAM_COLOR[owner.team]
    -- 技能弹道用引擎 ribbon 拖尾（普攻 trail=false 不带）。
    local trailId = 0
    if opts.trail ~= false and type(SpawnTrail) == "function" then
        trailId = SpawnTrail(opts.width or 0.45,
            col[1], col[2], col[3], 0.95, col[1], col[2], col[3], 0.0)
    end
    projectiles[#projectiles + 1] = {
        team = owner.team, owner = owner, x = x, z = z,
        dx = dirx, dz = dirz, speed = opts.speed or 16,
        dmg = opts.dmg or 60, life = opts.life or 2.0,
        radius = opts.radius or 0.8, range = opts.range or 12,
        traveled = 0, pierce = opts.pierce or false,
        status = opts.status, statusDur = opts.statusDur or 2, statusMag = opts.statusMag or 0.3,
        color = col, trail = 0, trailId = trailId,
        showTrail = opts.trail ~= false,
        target = opts.target, dmgKind = opts.dmgKind or "magic",
    }
    -- 枪口/施法闪光（队伍色），让每次出手都有起手反馈
    local shotY = groundY(x, z) + 1.1
    EmitParticles({ pos = { x = x + dirx * 0.5, y = shotY, z = z + dirz * 0.5 }, count = 6,
        vel = { x = dirx, y = 0.2, z = dirz }, speedMin = 2, speedMax = 5,
        lifeMin = 0.07, lifeMax = 0.14, sizeStart = 0.5, sizeEnd = 0.05,
        color = { r = col[1], g = col[2], b = col[3], a = 0.9 },
        colorEnd = { r = 1, g = 1, b = 1, a = 0 }, additive = true })
    -- 引擎侧火球（自发光球体 + 拖尾 + 命中爆裂），damage=0 仅作视觉；伤害由上面的 Lua 投射物结算
    if owner.ent ~= nil then
        SpawnProjectile({ x = x, y = shotY, z = z }, { x = dirx, y = 0, z = dirz },
            opts.speed or 16, 0, opts.life or 2.0, owner.ent, opts.range or 12, 0.8,
            nil, { r = col[1], g = col[2], b = col[3], a = 1 })
    end
end

local function aoeDamage(source, cx, cz, radius, dmg, status, dur, mag, stun, kind)
    for i = 1, #units do
        local o = units[i]
        if not o.dead and o.team ~= source.team and dist(o.x, o.z, cx, cz) <= radius + o.radius then
            damage(o, dmg, source, kind)
            if status then applyStatusLua(o, status, dur, mag, source) end
            if stun and stun > 0 then applyStatusLua(o, "stun", stun, 0, source) end
        end
    end
    local aoeY = groundY(cx, cz)
    EmitParticles({ pos = { x = cx, y = aoeY + 0.5, z = cz }, count = 40, vel = { x = 0, y = 1, z = 0 },
        speedMin = 2, speedMax = 6, lifeMin = 0.3, lifeMax = 0.7,
        sizeStart = 1.0, sizeEnd = 0.05,
        color = { r = TEAM_COLOR[source.team][1], g = TEAM_COLOR[source.team][2], b = TEAM_COLOR[source.team][3], a = 0.9 },
        colorEnd = { r = 1, g = 1, b = 1, a = 0 }, gravity = 2.0, additive = true })
    -- 冲击波：贴地扩散的亮环
    EmitParticles({ pos = { x = cx, y = aoeY + 0.15, z = cz }, count = 30, vel = { x = 0, y = 0.2, z = 0 },
        speedMin = radius * 2.2, speedMax = radius * 3.0, lifeMin = 0.25, lifeMax = 0.4,
        sizeStart = 0.55, sizeEnd = 0.02,
        color = { r = 1, g = 0.9, b = 0.55, a = 1.0 },
        colorEnd = { r = 1, g = 0.45, b = 0.15, a = 0 }, additive = true })
    sfx("spell_hit", 0.1)
end

-- ==========================================================================
-- 技能
-- ==========================================================================
local function castAbility(h, idx, aimX, aimZ)
    local ab = h.abilities[idx]
    if ab == nil or h.dead then return end
    local rank = (h.ranks and h.ranks[idx]) or 0
    -- 失败反馈只对玩家显示：AI 每帧都会尝试施法，否则漂字会堆满敌方头顶。
    local me = (h == playerHero)
    if rank <= 0 then if me then floatAt(h, "未学习技能", false) end; return end
    if (h.cds[idx] or 0) > 0 then if me then floatAt(h, "冷却中", false) end; return end
    local cost = ab.cost or 0
    if h.mana < cost then if me then floatAt(h, "法力不足", false) end; return end
    h.mana = h.mana - cost
    h.cds[idx] = (ab.cd or 6) * (1 - 0.05 * (rank - 1))
    playSpell(h, idx)
    if h.isHero then sfx("cast", 0.08) end
    runPassive(h, "on_cast", idx)

    local dx, dz = aimX - h.x, aimZ - h.z
    dx, dz = norm(dx, dz)
    if dx == 0 and dz == 0 then
        local fy = h.yaw or 0
        dx, dz = math.sin(fy), math.cos(fy)
    end
    local t = ab.type
    local col = TEAM_COLOR[h.team]
    -- 伤害类型：近战/处决为物理，投射物/AoE 为魔法（吃对应抗性）。
    local kind = (t == "melee" or t == "execute") and "physical" or "magic"
    -- 法强加成：魔法技能默认 0.4 系数，让 AP 装备真正生效。
    local apRatio = ab.apRatio or ((kind == "magic") and 0.4 or 0.0)
    local dmg = (ab.dmg or 0) * (0.6 + 0.4 * rank) + (h.ap or 0) * apRatio

    if t == "projectile" then
        local count = ab.count or 1
        local spread = math.rad(ab.spread or 0)
        for i = 1, count do
            local a = 0
            if count > 1 then a = -spread * 0.5 + spread * (i - 1) / (count - 1) end
            local ca, sa = math.cos(a), math.sin(a)
            local rx, rz = dx * ca - dz * sa, dx * sa + dz * ca
            spawnProjectile(h, h.x + rx * 0.6, h.z + rz * 0.6, rx, rz, {
                speed = ab.speed or 18, dmg = dmg,
                life = (ab.range or 10) / (ab.speed or 18),
                radius = ab.radius or 0.8, pierce = ab.pierce,
                status = ab.status, statusDur = ab.statusDur, statusMag = ab.statusMag,
                dmgKind = kind,
            })
        end
        -- 枪口能量环（区别于普攻）
        fxRing(h.x + dx * 0.7, h.z + dz * 0.7, 0.35, 10,
            { r = col[1], g = col[2], b = col[3], a = 0.9 }, { r = 1, g = 1, b = 1, a = 0 },
            1.0, 2, 5, 0.1, 0.2, 0.4, 0.05, 0.2)
    elseif t == "aoe_self" then
        local ticks = ab.ticks or 1
        for _ = 1, ticks do
            aoeDamage(h, h.x + dx * 0.8, h.z + dz * 0.8, ab.radius or 3, dmg / ticks,
                ab.status, ab.statusDur, ab.statusMag, ab.stun, kind)
        end
        fxRing(h.x, h.z, ab.radius or 3, 24, { r = col[1], g = col[2], b = col[3], a = 0.9 },
            { r = 1, g = 1, b = 1, a = 0 }, 0.1, 1.5, 4, 0.3, 0.6, 0.6, 0.05, 0.6)
    elseif t == "aoe_target" then
        local tl = math.sqrt((aimX - h.x) ^ 2 + (aimZ - h.z) ^ 2)
        local r = ab.range or 10
        if tl > r then aimX = h.x + dx * r; aimZ = h.z + dz * r end
        -- 落点地面贴花：填充圆 + 高亮环（引擎 SceneDecal，脉冲见 drawGroundAoes）
        local cr = ab.radius or 3
        local fill = spawnGroundDecal("assets/sprites/decal_disc.png", aimX, aimZ, cr,
            col[1], col[2], col[3], 0.18)
        local ring = spawnGroundDecal("assets/sprites/decal_ring.png", aimX, aimZ, cr,
            0.7, 0.85, 1.0, 0.9)
        groundAoes[#groundAoes + 1] = {
            team = h.team, owner = h, x = aimX, z = aimZ,
            delay = ab.delay or 0.4, radius = ab.radius or 3, dmg = dmg,
            status = ab.status, statusDur = ab.statusDur, statusMag = ab.statusMag,
            stun = ab.stun, kind = kind, decalFill = fill, decalRing = ring,
        }
        -- cast 时一次粒子脉冲增强反馈
        fxRing(aimX, aimZ, cr, 20, { r = col[1], g = col[2], b = col[3], a = 0.95 },
            { r = 1, g = 0.4, b = 0.2, a = 0 }, 0.1, 0.1, 0.4,
            (ab.delay or 0.4) * 0.8, (ab.delay or 0.4) * 1.1, 0.5, 0.15, 1.2)
    elseif t == "dash" then
        local d = ab.dist or 4
        local steps = 8
        for _ = 1, steps do
            local nx = h.x + dx * d / steps
            local nz = h.z + dz * d / steps
            if type(NavWalkable) ~= "function" or NavWalkable(nx, nz) then
                h.x, h.z = nx, nz
            end
            -- 残影
            fxBurst(h.x, 1.0, h.z, 4, 0.2, 0.8, 0.2, 0.4, 0.5, 0.05,
                { r = col[1], g = col[2], b = col[3], a = 0.7 }, { r = 1, g = 1, b = 1, a = 0 }, 0.5)
            if ab.radius and ab.radius > 0 then
                for j = 1, #units do
                    local o = units[j]
                    if not o.dead and o.team ~= h.team and dist(o.x, o.z, h.x, h.z) <= ab.radius + o.radius then
                        damage(o, dmg / steps, h, kind)
                    end
                end
            end
        end
        SetPosition(h.ent, { x = h.x, y = groundY(h.x, h.z), z = h.z })
    elseif t == "melee" then
        local r = ab.range or 2.5
        local arc = math.rad(ab.arc or 120)
        -- 朝施法点转身（原来只用 h.yaw，鼠标指向侧面/背后会打空）。
        if aimX ~= nil and aimZ ~= nil and (math.abs(aimX - h.x) + math.abs(aimZ - h.z)) > 0.05 then
            faceTo(h, aimX, aimZ)
        end
        local fy = h.yaw or 0
        local fx, fz = math.sin(fy), math.cos(fy)
        for j = 1, #units do
            local o = units[j]
            if not o.dead and o.team ~= h.team then
                local ox, oz = o.x - h.x, o.z - h.z
                local d = math.sqrt(ox * ox + oz * oz)
                if d <= r + o.radius then
                    local ndx, ndz = norm(ox, oz)
                    if ndx * fx + ndz * fz > math.cos(arc * 0.5) or d < 0.6 then
                        damage(o, dmg, h, kind)
                        if ab.status then applyStatusLua(o, ab.status, ab.statusDur or 2, ab.statusMag or 0.3, h) end
                        if ab.stun then applyStatusLua(o, "stun", ab.stun, 0, h) end
                    end
                end
            end
        end
        fxSlash(h, r, arc, col)
    elseif t == "buff" then
        if ab.shield and ab.shield > 0 then applyStatusLua(h, "shield", ab.duration or 3, ab.shield, h) end
        if ab.msMul then applyStatusLua(h, "msbuff", ab.duration or 4, ab.msMul, h) end
        if ab.adMul then applyStatusLua(h, "adbuff", ab.duration or 5, ab.adMul, h) end
        -- 双环上浮光环（区别于伤害类）
        fxRing(h.x, h.z, 0.7, 20, { r = col[1], g = col[2], b = col[3], a = 0.9 },
            { r = 1, g = 1, b = 1, a = 0 }, 0.1, 0.1, 0.4, 0.5, 0.9, 0.5, 0.05, 1.6)
        fxRing(h.x, h.z, 1.3, 24, { r = 1, g = 1, b = 1, a = 0.7 },
            { r = col[1], g = col[2], b = col[3], a = 0 }, 0.1, 0.1, 0.4, 0.5, 0.9, 0.4, 0.05, 1.4)
        fxBurst(h.x, 0.6, h.z, 18, 0.4, 1.6, 0.4, 0.8, 0.55, 0.05,
            { r = col[1], g = col[2], b = col[3], a = 0.9 }, { r = 1, g = 1, b = 1, a = 0 }, 1.6)
    elseif t == "heal" then
        h.hp = math.min(h.maxHp, h.hp + (ab.amount or 100))
        SetHealth(h.ent, h.hp)
        floatAt(h, "+" .. tostring(ab.amount or 100), false, 0.4, 1.0, 0.5)
        fxBurst(h.x, 0.3, h.z, 20, 0.3, 1.2, 0.4, 0.8, 0.45, 0.05,
            { r = 0.4, g = 1.0, b = 0.5, a = 0.9 }, { r = 0.8, g = 1, b = 1, a = 0 }, 2.2, -0.6)
    elseif t == "execute" then
        -- 处决优先锁英雄（原来会砸到最近的小兵）。
        local rng = ab.range or 3
        local tgt, best = nil, nil
        for j = 1, #units do
            local o = units[j]
            if not o.dead and o.team ~= h.team and dist(o.x, o.z, h.x, h.z) <= rng + o.radius then
                local score = dist(o.x, o.z, h.x, h.z) - (o.isHero and 1000 or 0)
                if best == nil or score < best then best = score; tgt = o end
            end
        end
        if tgt == nil then floatAt(h, "无目标", false); return end
        local missing = 1.0 - tgt.hp / tgt.maxHp
        local total = dmg + (tgt.maxHp * (ab.missingPct or 0.3) * missing)
        damage(tgt, total, h, kind)
        camShake = math.min(1.5, camShake + 0.7)
        if h == playerHero then screenFlash(1.0, 0.62, 0.28, 0.20) end
        fxBurst(tgt.x, 1.0, tgt.z, 30, 3, 9, 0.25, 0.5, 0.8, 0.05,
            { r = 1, g = 0.85, b = 0.3, a = 1 }, { r = 1, g = 0.2, b = 0.1, a = 0 }, 0.5)
        fxRing(tgt.x, tgt.z, 1.0, 24, { r = 1, g = 0.9, b = 0.5, a = 0.9 },
            { r = 1, g = 0.3, b = 0, a = 0 }, 0.15, 4, 9, 0.25, 0.5, 0.7, 0.05, 0.5)
        SpawnFloatText({ x = tgt.x, y = groundY(tgt.x, tgt.z) + tgt.h + 0.6, z = tgt.z }, "处决!", true, 1.0, 1, 0.6, 0.2)
    end
end

-- ==========================================================================
-- 英雄被动脚本：每个英雄按名加载 assets/scripts/passives/<champ>.lua，
-- 模块返回 { on_acquire/on_tick/on_hit/on_cast/on_kill }，钩子收到 ctx 与参数。
-- ==========================================================================
local PASSIVE_SCRIPTS = {
    Garen = "assets/scripts/passives/garen.lua",
    Ashe = "assets/scripts/passives/ashe.lua",
    MasterYi = "assets/scripts/passives/masteryi.lua",
    Vayne = "assets/scripts/passives/vayne.lua",
    Teemo = "assets/scripts/passives/teemo.lua",
    Lux = "assets/scripts/passives/lux.lua",
}
local passiveCache = {}
local function loadPassive(key)
    local cached = passiveCache[key]
    if cached ~= nil then return cached end
    passiveCache[key] = false -- 加载失败也缓存，避免每帧重试
    local path = PASSIVE_SCRIPTS[key]
    if path == nil then return false end
    local text = ReadText(path)
    if text == nil or text == "" then return false end
    local chunk, err = load(text, "@" .. path)
    if chunk == nil then print("passive compile error: " .. tostring(err)); return false end
    local ok, mod = pcall(chunk)
    if not ok or type(mod) ~= "table" then
        print("passive run error [" .. key .. "]: " .. tostring(mod))
        return false
    end
    passiveCache[key] = mod
    return mod
end

-- 传给被动脚本的受限 API（只暴露玩法原语，不暴露 moba 内部表）。
local function passiveCtx(u)
    return {
        owner = u,
        now = function() return elapsed end,
        outOfCombat = function(sec) return (elapsed - (u.lastCombat or -1e9)) >= (sec or 0) end,
        damage = function(target, amount, kind) damage(target, amount, u, kind) end,
        heal = function(amount)
            u.hp = math.min(u.maxHp, u.hp + amount)
            if u.ent ~= nil then SetHealth(u.ent, u.hp) end
        end,
        applyStatus = function(target, kind, dur, mag) applyStatusLua(target, kind, dur, mag, u) end,
        float = function(text, crit, r, g, b) floatAt(u, text, crit, r, g, b) end,
        emit = EmitParticles,
        enemiesNear = function(radius)
            local out = {}
            for i = 1, #units do
                local o = units[i]
                if not o.dead and o.team ~= u.team and dist(o.x, o.z, u.x, u.z) <= radius then
                    out[#out + 1] = o
                end
            end
            return out
        end,
    }
end

local function passiveOf(u)
    if u._pmod == nil then
        u._pmod = loadPassive(u.key) or false
        if u._pmod then
            u._pc = passiveCtx(u)
            if u._pmod.on_acquire then u._pmod.on_acquire(u._pc) end
        end
    end
    return u._pmod or nil, u._pc
end

runPassive = function(u, hook, ...)
    if u == nil or u.key == nil then return end
    local mod, ctx = passiveOf(u)
    if mod ~= nil and mod[hook] ~= nil then mod[hook](ctx, ...) end
end

-- ==========================================================================
-- 更新
-- ==========================================================================
local function autoAttack(u, dt)
    u.atkTimer = u.atkTimer - dt
    if u.range <= 0 then return end
    local tgt = u.target
    if u == playerHero then
        -- 玩家英雄不自动索敌/自动攻击：只打玩家点选（commandTarget）的目标。
        if tgt == nil or tgt.dead then return end
        if dist(u.x, u.z, tgt.x, tgt.z) > u.range + tgt.radius then return end
    else
        if tgt == nil or tgt.dead or dist(u.x, u.z, tgt.x, tgt.z) > u.range + tgt.radius then
            tgt = nearestEnemy(u, u.range + 0.5, u.kind == "tower")
            u.target = tgt
        end
        if tgt == nil then return end
        if dist(u.x, u.z, tgt.x, tgt.z) > u.range + tgt.radius then return end
    end
    if u.atkTimer > 0 then return end
    u.atkTimer = u.atkPeriod
    playAction(u, "attack1", math.min(0.45, u.atkPeriod))
    if u.kind == "minion" then u.lungeT = 0.18 end -- 静态模型：攻击前冲作为出手反馈
    if u.isHero then sfx("attack", 0.08) elseif u.kind == "tower" then sfx("tower", 0.1) end
    faceTo(u, tgt.x, tgt.z)
    if u.isHero then
        -- 普攻前摇：起手后 ~0.15/0.22s 才结算，手感更有重量
        u.swing = u.ranged and 0.22 or 0.15
        u.swingTarget = tgt
    elseif u.ranged or u.kind == "tower" then
        local dx, dz = norm(tgt.x - u.x, tgt.z - u.z)
        spawnProjectile(u, u.x, u.z, dx, dz, { speed = 30, dmg = u.ad * adMul(u), life = 2.5,
            radius = 0.8, trail = false, target = tgt, dmgKind = "physical", basic = true })
    else
        local amount = u.ad * adMul(u)
        damage(tgt, amount, u)
        runPassive(u, "on_hit", tgt, amount)
    end
end

-- 普攻前摇结算（英雄）：到点后在射程内出手
local function updateSwing(u, dt)
    if u.swing == nil then return end
    u.swing = u.swing - dt
    if u.swing > 0 then return end
    local tgt = u.swingTarget
    u.swing = nil
    u.swingTarget = nil
    if u.dead or tgt == nil or tgt.dead then return end
    if dist(u.x, u.z, tgt.x, tgt.z) > u.range + tgt.radius + 1.0 then return end
    faceTo(u, tgt.x, tgt.z)
    if u.ranged then
        local dx, dz = norm(tgt.x - u.x, tgt.z - u.z)
        spawnProjectile(u, u.x, u.z, dx, dz, { speed = 30, dmg = u.ad * adMul(u), life = 2.5,
            radius = 0.8, trail = false, target = tgt, dmgKind = "physical", basic = true })
    else
        local amount = u.ad * adMul(u)
        damage(tgt, amount, u)
        runPassive(u, "on_hit", tgt, amount)
    end
end

local function updateNeutral(u, dt)
    if u.dead then return end
    autoAttack(u, dt)
    setLoop(u, "idle1", 0.4)
    if u.hp < u.maxHp then
        u.hp = math.min(u.maxHp, u.hp + u.maxHp * 0.02 * dt)
        SetHealth(u.ent, u.hp)
    end
end

-- 防御塔：小兵优先；有英雄攻击了我方英雄则短暂转火该英雄。
local function updateTower(u, dt)
    if u.dead then return end
    if (u.towerAggroT or 0) > 0 then
        u.towerAggroT = u.towerAggroT - dt
        local t = u.towerTarget
        if t == nil or t.dead or dist(u.x, u.z, t.x, t.z) > u.range then
            u.towerTarget = nil
            u.towerAggroT = 0
        end
    end
    if u.towerTarget ~= nil then
        u.target = u.towerTarget
    else
        u.target = nearestEnemy(u, u.range, true)
    end
    autoAttack(u, dt)
end

-- ==========================================================================
-- 更新
-- ==========================================================================
local function updateHeroControl(h, dt)
    if h.dead then return end
    if (h.channel or 0) > 0 then
        h.channel = h.channel - dt
        setLoop(h, "recall", 0.2)
        -- 回城引导粒子：螺旋上升的蓝色光点（LoL 式回城光柱的脚本版）
        h.recallFxT = (h.recallFxT or 0) - dt
        if h.recallFxT <= 0 then
            h.recallFxT = 0.09
            local a = elapsed * 5.0
            EmitParticles({ pos = { x = h.x + math.cos(a) * 1.2, y = groundY(h.x, h.z) + 0.15, z = h.z + math.sin(a) * 1.2 },
                count = 2, vel = { x = 0, y = 1, z = 0 }, speedMin = 0.4, speedMax = 1.2,
                lifeMin = 0.5, lifeMax = 0.85, sizeStart = 0.22, sizeEnd = 0.02,
                color = { r = 0.50, g = 0.76, b = 1.0, a = 0.85 },
                colorEnd = { r = 0.80, g = 0.92, b = 1.0, a = 0 }, gravity = -0.6, additive = true })
        end
        if h.channel <= 0 then
            local b = MAP.spawn[h.team]
            h.x, h.z = b.x, b.z
            SetPosition(h.ent, { x = h.x, y = groundY(h.x, h.z), z = h.z })
            h.hp = h.maxHp
            h.mana = h.maxMana
            SetHealth(h.ent, h.hp)
            h.moveTarget = nil
            h.navPath = nil
            h.attackMove = nil
            h.channel = 0
            h.recallFxT = 0
            screenFlash(0.35, 0.58, 1.0, 0.18)
            fxRing(h.x, h.z, 1.6, 18, { r = 0.55, g = 0.78, b = 1.0, a = 0.9 },
                { r = 0.85, g = 0.95, b = 1.0, a = 0 }, 0.15, 0.6, 2.0, 0.35, 0.7, 0.5, 0.05, 1.6)
            floatAt(h, "回城完成", false, 0.7, 0.88, 1.0)
        end
        return
    end
    -- A 键攻击移动：沿路点前进，遇到射程内敌人停下攻击，敌人没了继续走。
    if h.attackMove then
        local t = nearestEnemy(h, h.range, false)
        h.target = t
        if t == nil and h.moveTarget ~= nil then
            if stepMove(h, h.moveTarget.x, h.moveTarget.z, dt) then
                h.moveTarget = nil
                h.attackMove = nil
                h.navPath = nil
            end
        end
        autoAttack(h, dt)
        setLoop(h, t == nil and "run" or "idle1", 0.2)
        return
    end
    autoAttack(h, dt)
    -- 只有"点击敌人"下达的攻击目标才追击/停手；autoAttack 自动锁定的目标不影响移动。
    if h.commandTarget and (h.target == nil or h.target.dead) then h.commandTarget = nil end
    if h.commandTarget and h.target ~= nil and not h.target.dead then
        local t = h.target
        if dist(h.x, h.z, t.x, t.z) > h.range + t.radius then
            h.moveTarget = { x = t.x, z = t.z }
        else
            h.moveTarget = nil
            h.navPath = nil
        end
    end
    if h.moveTarget ~= nil then
        local arrived = stepMove(h, h.moveTarget.x, h.moveTarget.z, dt)
        if arrived then h.moveTarget = nil; h.navPath = nil end
        setLoop(h, "run", 0.15)
    else
        setLoop(h, "idle1", 0.2)
    end
end

-- 施法/攻击的地面 telegraph 现在统一走 on_render 的透视正确多边形（见
-- drawSkillOverlay + groundRing/groundLine），不再用屏幕空间 DrawCircle 或
-- 粒子圈：屏幕圆会随透视“越走越大”，粒子圈则不够清晰。

-- ==========================================================================
-- 联机（A）：服务器权威消费指令，客户端发指令
-- ==========================================================================
local function netRole()
    local r = GetVar("netRole")
    if type(r) == "string" then return r end
    return nil
end

local function netIndexUnit(id)
    for i = 1, #units do
        if units[i].id == id then return units[i] end
    end
    return nil
end

-- 联机：客户端分配（服务器在每个客户端加入时调用 on_player_join）
local netJoins = {}
local function assignNetClients()
    if playerHero ~= nil and playerHero.netClient == nil and netJoins[1] ~= nil then
        playerHero.netClient = netJoins[1]
    end
    if enemyHero ~= nil and enemyHero.netClient == nil and netJoins[2] ~= nil then
        enemyHero.netClient = netJoins[2]
    end
end

function on_player_join(clientId)
    netJoins[#netJoins + 1] = clientId
    assignNetClients()
end

-- 服务器：把客户端发来的指令应用到玩家英雄。客户端输入不可信，字段必须校验
-- （畸形 JSON 曾能让 moveTarget 变成 {x=nil,z=nil} 从而崩掉权威服务器）。
local function isNum(v) return type(v) == "number" and v == v and v > -1e9 and v < 1e9 end
local function validPoint(x, z)
    return isNum(x) and isNum(z) and math.abs(x) <= 120 and math.abs(z) <= 120
end
local function validAbility(i)
    return isNum(i) and i >= 1 and i <= 4
end

local function applyNetCommand(cmd)
    -- 指令按 clientId 路由到对应英雄（由 on_player_join 分配；无人操控则回退）
    local h = nil
    for i = 1, #heroes do
        if heroes[i].netClient == cmd.client then h = heroes[i]; break end
    end
    if h == nil then h = playerHero end
    if h == nil or h.dead then return end
    if cmd.name ~= "moba_cmd" then return end
    local a = nil
    if type(cmd.args) == "string" and cmd.args ~= "" then a = Json.Parse(cmd.args) end
    if type(a) ~= "table" then return end
    local t = a.type
    if t == "move" or t == "attackMove" then
        if not validPoint(a.x, a.z) then return end
        h.target = nil; h.commandTarget = false
        h.moveTarget = { x = a.x, z = a.z }
        h.attackMove = (t == "attackMove") and true or nil
        h.navPath = nil
    elseif t == "attackTarget" then
        if not isNum(a.id) then return end
        local u = netIndexUnit(a.id)
        if u ~= nil and not u.dead and u.team ~= h.team then
            h.target = u; h.commandTarget = true; h.attackMove = nil
        end
    elseif t == "cast" then
        if not validAbility(a.ability) then return end
        local x, z = h.x, h.z
        if validPoint(a.x, a.z) then x, z = a.x, a.z end
        castAbility(h, math.floor(a.ability), x, z)
    elseif t == "summoner" then
        local idx = math.floor(a.index or 0)
        if idx == 1 or idx == 2 then
            local x, z = h.x, h.z
            if validPoint(a.x, a.z) then x, z = a.x, a.z end
            castSummoner(h, idx, x, z)
        end
    elseif t == "recall" then
        h.channel = 1.4
    elseif t == "ping" then
        -- 广播给房间其他人（发送方本地已预测，用 from 去重）。
        if validPoint(a.x, a.z) then
            Rpc("moba_ping", { x = a.x, z = a.z, team = h.team, from = cmd.client })
        end
    elseif t == "levelup" then
        if not validAbility(a.ability) then return end
        spendPoint(h, math.floor(a.ability))
    end
end

-- 客户端：把服务器广播的 moba_state 应用到本地英雄（供 HUD 显示）
local function applyNetState(argsJson)
    local s = nil
    if type(argsJson) == "string" and argsJson ~= "" then s = Json.Parse(argsJson) end
    if s == nil or s.heroes == nil then return end
    for i = 1, #s.heroes do
        local e = s.heroes[i]
        local h = (e.team == myTeam) and playerHero or enemyHero
        if h ~= nil and not h.dead then
            -- 位置：服务器权威坐标，客户端插值到本地（moba_state ~10Hz）。
            if e.x ~= nil then h.nx = e.x; h.nz = e.z; h.nyaw = e.yaw or 0 end
        end
    end
end

-- 客户端：HUD 数值（低频小消息，仅本地英雄需要）
local function applyNetHud(a)
    if a == nil then return end
    local myId = GetVar("myClientId")
    if myId == nil or a.client ~= myId then return end
    local h = (a.team == myTeam) and playerHero or enemyHero
    if h == nil or h.dead then return end
    h.hp = a.hp or h.hp
    h.maxHp = a.maxHp or h.maxHp
    h.mana = a.mana or h.mana
    h.level = a.level or h.level
    h.gold = a.gold or h.gold
    h.cs = a.cs or h.cs
    h.kills = a.kills or h.kills
    h.deaths = a.deaths or h.deaths
    if a.cd1 ~= nil then h.cds = { a.cd1, a.cd2, a.cd3, a.cd4 } end
    if a.r1 ~= nil then h.ranks = { a.r1, a.r2, a.r3, a.r4 } end
    if h.summoners ~= nil then
        if a.s1 ~= nil then h.summoners[1].cd = a.s1 end
        if a.s2 ~= nil then h.summoners[2].cd = a.s2 end
    end
end

-- 客户端大厅事件
local function lobbyHandle(name, argsJson)
    local a = nil
    if type(argsJson) == "string" and argsJson ~= "" then a = Json.Parse(argsJson) end
    if name == "room.joined" then
        if a ~= nil then
            if a.ok == false then
                LOBBY.msg = a.error or "加入失败"
            else
                LOBBY.room = a.room or LOBBY.room
                LOBBY.players = a.players or 1
                LOBBY.max = a.max or 2
                LOBBY.host = a.host or LOBBY.host
                LOBBY.msg = ""
            end
        end
    elseif name == "lobby" then
        if a ~= nil and LOBBY.room ~= "" and a.room == LOBBY.room then
            LOBBY.players = a.players or LOBBY.players
            LOBBY.max = a.max or LOBBY.max
            LOBBY.host = a.host or LOBBY.host
        end
    elseif name == "room.list" then
        LOBBY.rooms = (a and a.rooms) or {}
    elseif name == "match.start" then
        LOBBY.side = (a and a.side) or "blue"
        LOBBY.phase = "match"
        myTeam = (LOBBY.side == "red") and RED or BLUE
        if playerHero == nil and #SELECT > 0 then chooseChampion(SELECT[1]) end
        -- 红方客户端：把本地 playerHero 指向红方英雄（本地两英雄只是渲染/HUD 视角）。
        if myTeam == RED and playerHero ~= nil and enemyHero ~= nil then
            playerHero, enemyHero = enemyHero, playerHero
            camFocusX, camFocusZ = playerHero.x, playerHero.z
        end
        matchEndSent = false
        gameOver = false
        winner = nil
        phase = "play"
    elseif name == "match.end" then
        -- 服务器判定胜负：客户端进入结算，按 Enter 离开房间回大厅。
        gameOver = true
        winner = (a and a.winner) or nil
        phase = "play"
    elseif name == "room.left" then
        -- 被踢 / 房主离开 / 自己离开：回大厅。
        LOBBY.phase = "lobby"
        LOBBY.room = ""
        LOBBY.players = 0
        LOBBY.host = 0
        LOBBY.rooms = {}
        LOBBY.msg = "已离开房间"
        gameOver = false
        winner = nil
        phase = "select"
    elseif name == "net.reset" then
        -- Reconnected to the server: our old room membership is gone.
        LOBBY.phase = "lobby"
        LOBBY.room = ""
        LOBBY.players = 0
        LOBBY.host = 0
        LOBBY.rooms = {}
        LOBBY.msg = "已重新连接服务器"
        phase = "play"
    end
end

-- 客户端大厅键盘：房号输入（0-9A-Z / Backspace / Enter 加入）
local function lobbyKeyInput()
    local letters = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    for i = 1, #letters do
        local k = letters:sub(i, i)
        local down = InputKey(k) == 1
        if down and not LOBBY.keysPrev[k] and #LOBBY.code < 6 then
            LOBBY.code = LOBBY.code .. k
        end
        LOBBY.keysPrev[k] = down
    end
    local bs = InputKey("Backspace") == 1
    if bs and not LOBBY.keysPrev["Backspace"] then
        LOBBY.code = LOBBY.code:sub(1, math.max(0, #LOBBY.code - 1))
    end
    LOBBY.keysPrev["Backspace"] = bs
    local en = (InputKey("Return") == 1) or (InputKey("Enter") == 1)
    if en and not LOBBY.keysPrev["Return"] and #LOBBY.code > 0 then
        Rpc("room.join", { room = LOBBY.code })
        LOBBY.code = ""
    end
    LOBBY.keysPrev["Return"] = en
end

-- 客户端：读本地输入 -> 发 moba_cmd，不改本地状态（位置由服务器快照驱动）
local function clientSendCommands(h)
    -- 先排空服务器状态广播
    local cmd = NetCommand()
    while cmd ~= nil do
        if cmd.name == "moba_state" then applyNetState(cmd.args)
        elseif cmd.name == "moba_hud" then applyNetHud(Json.Parse(cmd.args))
        elseif cmd.name == "moba_ping" then handlePingMessage(cmd.args) end
        cmd = NetCommand()
    end
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local m = InputMousePos()
    local inView = m ~= nil and m.x >= 0 and m.y >= 0 and m.x <= vw and m.y <= vh
    if ActionPressed("attack") then h.attackArmed = true; h.pingArmed = nil end
    if ActionPressed("ping") then h.pingArmed = true; h.attackArmed = nil end
    local L = hudLayout(vw, vh)
    local hudClick = false
    if inView and not shopOpen then
        if InputMousePressed("left") and pointInRect(m.x, m.y, L.minimap) then
            local wx, wz = minimapToWorld(m.x, m.y, vw, vh)
            if h.pingArmed then
                addPing(wx, wz, h.team)
                Rpc("moba_cmd", { type = "ping", x = wx, z = wz })
                sfx("cast", 0.2)
                h.pingArmed = nil
            else
                camFollow = false; camFocusX, camFocusZ = wx, wz
            end
            hudClick = true
        elseif InputMousePressed("right") and pointInRect(m.x, m.y, L.minimap) then
            local wx, wz = minimapToWorld(m.x, m.y, vw, vh)
            addPing(wx, wz, h.team)
            Rpc("moba_cmd", { type = "ping", x = wx, z = wz })
            sfx("cast", 0.2)
            h.attackArmed = nil
            hudClick = true
        elseif InputMousePressed("left") then
            for i = 1, 4 do
                if pointInRect(m.x, m.y, L.abilities[i].plus) then
                    Rpc("moba_cmd", { type = "levelup", ability = i })
                    hudClick = true
                    break
                end
            end
        end
    end
    local left = InputMousePressed("left") and not shopOpen and not hudClick and
        not (inView and pointInHudUi(m.x, m.y, vw, vh))
    local right = InputMousePressed("right") and not shopOpen and not hudClick and
        not (inView and pointInHudUi(m.x, m.y, vw, vh))
    if inView and (left or right) then
        local best, bd = nil, 44
        for i = 1, #units do
            local o = units[i]
            if not o.dead and o.team ~= h.team then
                local s = WorldToScreen(o.x, groundY(o.x, o.z) + o.h * 0.5, o.z)
                if s ~= nil then
                    local d = dist(s.x, s.y, m.x, m.y)
                    if d < bd then bd = d; best = o end
                end
            end
        end
        local g = groundPick(m.x, m.y)
        if left and h.pingArmed then
            -- G + 左键：本地先显示，同时发给服务器广播给对手。
            if g ~= nil then
                addPing(g.x, g.z, h.team)
                Rpc("moba_cmd", { type = "ping", x = g.x, z = g.z })
            end
            h.pingArmed = nil
        elseif best ~= nil then
            Rpc("moba_cmd", { type = "attackTarget", id = best.id })
        elseif g ~= nil then
            Rpc("moba_cmd", { type = (left and h.attackArmed) and "attackMove" or "move",
                              x = g.x, z = g.z })
        end
        if left then h.attackArmed = nil end
    end
    local g = inView and groundPick(m.x, m.y) or nil
    local fy = h.yaw or 0
    local aimX = g and g.x or (h.x + math.sin(fy) * 6)
    local aimZ = g and g.z or (h.z + math.cos(fy) * 6)
    local ctrl = InputKey("ctrl") == 1
    h.spellArmed = h.spellArmed or {}
    for i = 1, 4 do
        if ActionPressed("spell" .. i) then
            if ctrl then
                h.spellArmed[i] = false
                Rpc("moba_cmd", { type = "levelup", ability = i })
            else
                h.spellArmed[i] = true
            end
        elseif ActionReleased("spell" .. i) then
            if h.spellArmed[i] then
                Rpc("moba_cmd", { type = "cast", ability = i, x = aimX, z = aimZ })
            end
            h.spellArmed[i] = nil
        end
    end
    if ActionPressed("summoner1") then Rpc("moba_cmd", { type = "summoner", index = 1, x = aimX, z = aimZ }) end
    if ActionPressed("summoner2") then Rpc("moba_cmd", { type = "summoner", index = 2, x = aimX, z = aimZ }) end
    if ActionPressed("recall") then Rpc("moba_cmd", { type = "recall" }) end
    -- 调试驱动：定期发一条移动指令，验证 客户端->服务器->快照 链路。
    if GetVar("mobaAutostart") == 1 then
        if (LOBBY.autoMoveT or 0) <= elapsed then
            LOBBY.autoMoveT = elapsed + 1.5
            Rpc("moba_cmd", { type = "move", x = h.x + 25, z = h.z + 25 })
        end
    end
end

local function updatePlayer(dt)
    local h = playerHero
    if h == nil or h.dead then return end
    local role = netRole()
    if role == "server" then
        local cmd = NetCommand()
        while cmd ~= nil do
            applyNetCommand(cmd)
            cmd = NetCommand()
        end
        updateHeroControl(h, dt)
        return
    elseif role == "client" then
        -- 服务器权威坐标 -> 本地插值（moba_state ~10Hz），驱动模型/相机/小地图。
        local function lerpNet(u)
            if u == nil or u.dead or u.nx == nil then return end
            local k = math.min(1, dt * 14)
            u.x = u.x + (u.nx - u.x) * k
            u.z = u.z + (u.nz - u.z) * k
            u.yaw = u.nyaw or u.yaw
            if u.ent ~= nil then SetPosition(u.ent, { x = u.x, y = groundY(u.x, u.z), z = u.z }) end
        end
        lerpNet(playerHero)
        lerpNet(enemyHero)
        clientSendCommands(h)
        return
    end
    -- 游戏渲染区域（设计坐标）。点击落在视野外（编辑器面板/黑边）一律忽略。
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local m = InputMousePos()
    local inView = m ~= nil and m.x >= 0 and m.y >= 0 and m.x <= vw and m.y <= vh

    -- A：攻击移动准备；G：信号标记准备。二者都用下一次左键确认。
    if ActionPressed("attack") then h.attackArmed = true; h.pingArmed = nil end
    if ActionPressed("ping") then h.pingArmed = true; h.attackArmed = nil end

    -- 商店打开时左键用于买装备，不再触发移动/攻击（避免点击穿透）。
    -- HUD：左键小地图平移镜头；右键小地图发出信号；G+左键小地图同样发信号；
    -- 技能点可用时点击技能上方 + 升级；其余 HUD 点击不穿透。
    local L = hudLayout(vw, vh)
    local hudClick = false
    if inView and not shopOpen then
        if InputMousePressed("left") and pointInRect(m.x, m.y, L.minimap) then
            local wx, wz = minimapToWorld(m.x, m.y, vw, vh)
            if h.pingArmed then
                addPing(wx, wz, h.team); sfx("cast", 0.2); h.pingArmed = nil
            else
                camFollow = false; camFocusX, camFocusZ = wx, wz
            end
            hudClick = true
        elseif InputMousePressed("right") and pointInRect(m.x, m.y, L.minimap) then
            local wx, wz = minimapToWorld(m.x, m.y, vw, vh)
            addPing(wx, wz, h.team); sfx("cast", 0.2); h.attackArmed = nil
            hudClick = true
        elseif InputMousePressed("left") then
            for i = 1, 4 do
                if pointInRect(m.x, m.y, L.abilities[i].plus) then
                    if (h.skillPoints or 0) > 0 and spendPoint(h, i) then
                        floatAt(h, "技能升级", false)
                        sfx("levelup", 0.2)
                    end
                    hudClick = true
                    break
                end
            end
        end
    end
    local left = InputMousePressed("left") and not shopOpen and not hudClick and
        not (inView and pointInHudUi(m.x, m.y, vw, vh))
    local right = InputMousePressed("right") and not shopOpen and not hudClick and
        not (inView and pointInHudUi(m.x, m.y, vw, vh))
    if inView and (left or right) then
        -- 拾取点击处附近的敌人
        local best, bd = nil, 44
        for i = 1, #units do
            local o = units[i]
            if not o.dead and o.team ~= h.team then
                local s = WorldToScreen(o.x, groundY(o.x, o.z) + o.h * 0.5, o.z)
                if s ~= nil then
                    local d = dist(s.x, s.y, m.x, m.y)
                    if d < bd then bd = d; best = o end
                end
            end
        end
        local g = groundPick(m.x, m.y)

        if left and h.pingArmed then
            -- G + 左键：地面信号标记（世界特效 + 小地图）
            if g ~= nil then addPing(g.x, g.z, h.team) end
            sfx("cast", 0.2)
            h.pingArmed = nil
        elseif right or (left and h.attackArmed) then
            -- 右键：移动/攻击；A + 左键：攻击移动
            if best ~= nil then
                h.target = best
                h.commandTarget = true
                h.attackMove = nil
            elseif g ~= nil then
                h.target = nil
                h.commandTarget = false
                h.moveTarget = { x = g.x, z = g.z }
                h.attackMove = left and true or nil
            end
            h.attackArmed = nil
        end
        -- 左键未配合 A/G：不做任何移动（左键默认不移动）
        if left then h.pingArmed = nil end
    end

    local g = inView and groundPick(m.x, m.y) or nil
    local fy = h.yaw or 0
    local aimX = g and g.x or (h.x + math.sin(fy) * 6)
    local aimZ = g and g.z or (h.z + math.cos(fy) * 6)
    -- 召唤师技能：D=闪现 / F=治疗
    if ActionPressed("summoner1") then castSummoner(h, 1, aimX, aimZ) end
    if ActionPressed("summoner2") then castSummoner(h, 2, aimX, aimZ) end
    -- Ctrl+QWER 加点；否则按住显示施法指示器、松开在该处释放。
    -- 用 spellArmed 记录“这次按下是施法还是加点”，避免 Ctrl+Q 松开时误放技能。
    local ctrl = InputKey("ctrl") == 1
    h.spellArmed = h.spellArmed or {}
    for i = 1, 4 do
        if ActionPressed("spell" .. i) then
            if ctrl then
                h.spellArmed[i] = false
                if spendPoint(h, i) then
                    floatAt(h, "技能升级", false)
                    sfx("levelup", 0.2)
                end
            else
                h.spellArmed[i] = true
            end
        elseif ActionReleased("spell" .. i) then
            if h.spellArmed[i] then castAbility(h, i, aimX, aimZ) end
            h.spellArmed[i] = nil
        end
    end
    -- 按住 A：显示攻击范围圈（on_render 的世界空间地面圈，见 drawSkillOverlay）。
    if ActionPressed("recall") then h.channel = 1.4 end
    updateHeroControl(h, dt)
end

local function updateAI(h, dt)
    if h.dead then return end
    local hpFrac = h.hp / h.maxHp
    if hpFrac < 0.5 and h.summoners ~= nil and (h.summoners[2].cd or 0) <= 0 then
        castSummoner(h, 2, h.x, h.z)
    end
    if hpFrac < 0.28 and not inOwnBase(h) then
        local b = MAP.base[h.team]
        h.target = nil
        h.moveTarget = { x = b.x, z = b.z }
        setLoop(h, "run", 0.15)
        stepMove(h, b.x, b.z, dt)
        return
    end
    local tgt, bestScore = nil, nil
    for i = 1, #units do
        local o = units[i]
        if not o.dead and o.team ~= h.team then
            local d = dist(h.x, h.z, o.x, o.z)
            local score = d
            if o.isHero then score = score - 20 end
            if o.kind == "nexus" then score = score + 15 end
            if bestScore == nil or score < bestScore then bestScore = score; tgt = o end
        end
    end
    if tgt == nil then return end
    h.target = tgt
    local d = dist(h.x, h.z, tgt.x, tgt.z)
    for i = 1, 4 do
        local ab = h.abilities[i]
        -- 只施放已加点的技能（ranks[i] > 0），否则会走 castAbility 的失败分支。
        if ab and (h.ranks[i] or 0) > 0 and (h.cds[i] or 0) <= 0 and h.mana >= (ab.cost or 0) then
            local useRange = ab.range or ((ab.type == "aoe_self" or ab.type == "buff") and 3.5) or 6
            if d <= math.max(useRange, 5) and math.random() < 0.7 then
                castAbility(h, i, tgt.x, tgt.z)
            end
        end
    end
    autoAttack(h, dt)
    if d > h.range + tgt.radius then
        stepMove(h, tgt.x, tgt.z, dt)
        setLoop(h, "run", 0.15)
    else
        setLoop(h, "idle1", 0.2)
    end
end

local function updateMinion(u, dt)
    if u.dead then return end
    local tgt = nearestEnemy(u, 8.0, false)
    if tgt ~= nil and dist(u.x, u.z, tgt.x, tgt.z) <= u.range + tgt.radius then
        u.target = tgt
        autoAttack(u, dt)
        setLoop(u, "idle1", 0.3)
        return
    end
    if u.moveTarget ~= nil then
        stepMove(u, u.moveTarget.x, u.moveTarget.z, dt)
        setLoop(u, "run", 0.25)
    end
    autoAttack(u, dt)
end

local function updateProjectiles(dt)
    local i = 1
    while i <= #projectiles do
        local p = projectiles[i]
        -- 追踪弹（普攻）：锁定目标后每步转向，移动目标不会“擦肩而过”。
        if p.target ~= nil then
            if p.target.dead then
                p.target = nil
            else
                p.dx, p.dz = norm(p.target.x - p.x, p.target.z - p.z)
            end
        end
        local step = p.speed * dt
        p.x = p.x + p.dx * step
        p.z = p.z + p.dz * step
        p.traveled = p.traveled + step
        p.life = p.life - dt
        p.trail = p.trail + dt
        local projY = groundY(p.x, p.z) + 1.0
        if p.trailId and p.trailId > 0 then TrailPoint(p.trailId, { x = p.x, y = projY, z = p.z }) end
        if p.showTrail and p.trail >= 0.055 then
            p.trail = 0
            EmitParticles({ pos = { x = p.x, y = projY, z = p.z }, count = 1, vel = { x = 0, y = 0.25, z = 0 },
                speedMin = 0.05, speedMax = 0.2, lifeMin = 0.05, lifeMax = 0.09,
                sizeStart = 0.32, sizeEnd = 0.05,
                color = { r = p.color[1], g = p.color[2], b = p.color[3], a = 0.9 },
                colorEnd = { r = 1, g = 1, b = 1, a = 0 }, additive = true })
        end
        local hit = false
        for j = 1, #units do
            local o = units[j]
            if not o.dead and o.team ~= p.team and dist(o.x, o.z, p.x, p.z) <= p.radius + o.radius then
                damage(o, p.dmg, p.owner, p.dmgKind)
                if p.status then applyStatusLua(o, p.status, p.statusDur, p.statusMag, p.owner) end
                if p.basic then runPassive(p.owner, "on_hit", o, p.dmg) end
                hit = true
                if not p.pierce then break end
            end
        end
        if hit and not p.pierce then
            -- 命中爆点（技能/普攻都可见）
            EmitParticles({ pos = { x = p.x, y = groundY(p.x, p.z) + 1.0, z = p.z }, count = 12, vel = { x = 0, y = 1, z = 0 },
                speedMin = 2, speedMax = 5.5, lifeMin = 0.12, lifeMax = 0.28,
                sizeStart = 0.55, sizeEnd = 0.04,
                color = { r = p.color[1], g = p.color[2], b = p.color[3], a = 1 },
                colorEnd = { r = 1, g = 0.9, b = 0.5, a = 0 }, additive = true })
            if p.trailId and p.trailId > 0 then TrailEnd(p.trailId) end
            table.remove(projectiles, i)
        elseif p.life <= 0 or p.traveled >= p.range then
            if p.trailId and p.trailId > 0 then TrailEnd(p.trailId) end
            table.remove(projectiles, i)
        else
            i = i + 1
        end
    end
end

local function updateGroundAoes(dt)
    local i = 1
    while i <= #groundAoes do
        local a = groundAoes[i]
        a.delay = a.delay - dt
        if a.delay <= 0 then
            aoeDamage(a.owner, a.x, a.z, a.radius, a.dmg, a.status, a.statusDur, a.statusMag, a.stun, a.kind)
            if a.decalFill ~= nil then Despawn(a.decalFill) end
            if a.decalRing ~= nil then Despawn(a.decalRing) end
            table.remove(groundAoes, i)
        else
            i = i + 1
        end
    end
end

local function respawnHero(u)
    u.dead = false
    u.hp = u.maxHp
    u.mana = u.maxMana
    u.buffs = {}
    u.target = nil
    u.moveTarget = nil
    u.anim = nil
    u.actionT = 0
    u.atkTimer = 0
    -- 复活时清掉可能残留的命令/前摇状态，否则 attackMove 等会让新一命失去控制。
    u.attackMove = nil
    u.commandTarget = false
    u.attackArmed = nil
    u.pingArmed = nil
    u.swing = nil
    u.swingTarget = nil
    u.channel = 0
    u.spellArmed = nil
    u.dying = 0
    u.navCd = 0
    local b = MAP.spawn[u.team]
    u.x, u.z = b.x, b.z
    SetPosition(u.ent, { x = u.x, y = groundY(u.x, u.z), z = u.z })
    SetHealth(u.ent, u.hp)
    SetRotationY(u.ent, (u.team == BLUE) and 0 or math.pi)
    u.navPath = nil
    u.navGoal = nil
end

-- 小兵模型是静态网格（无骨骼动画）：用程序化起伏/摆动/攻击前冲让它“动起来”。
local function minionWalk(u, dt)
    u.bobT = (u.bobT or 0) + dt
    local attacking = (u.actionT or 0) > 0
    local bob, sway
    if attacking then
        bob = 0.04 + math.sin(u.bobT * 3.0) * 0.03
        sway = math.sin(u.bobT * 3.0) * 0.05
    else
        bob = math.abs(math.sin(u.bobT * 9.0)) * 0.16 + 0.02
        sway = math.sin(u.bobT * 9.0) * 0.11
    end
    local px, pz = u.x, u.z
    if (u.lungeT or 0) > 0 then
        u.lungeT = u.lungeT - dt
        local f = math.sin((1 - math.max(0, u.lungeT) / 0.18) * math.pi) * 0.3
        px = px + math.sin(u.yaw or 0) * f
        pz = pz + math.cos(u.yaw or 0) * f
    end
    return px, bob, pz, (u.yaw or 0) + sway
end

-- 单位分离：避免英雄/小兵/野怪互相重叠（结构体不动，只推开单位）。
local function separateUnits(dt)
    local n = #units
    for i = 1, n do
        local a = units[i]
        if not a.dead then
            for j = i + 1, n do
                local b = units[j]
                if not b.dead then
                    local aStatic = (a.kind == "tower" or a.kind == "nexus" or a.kind == "inhibitor")
                    local bStatic = (b.kind == "tower" or b.kind == "nexus" or b.kind == "inhibitor")
                    if not (aStatic and bStatic) then
                        local dx, dz = b.x - a.x, b.z - a.z
                        local d2 = dx * dx + dz * dz
                        local rr = a.radius + b.radius
                        if d2 < rr * rr and d2 > 1e-6 then
                            local d = math.sqrt(d2)
                            local push = (rr - d) * 0.5
                            local nx, nz = dx / d, dz / d
                            if not aStatic then a.x = a.x - nx * push; a.z = a.z - nz * push end
                            if not bStatic then b.x = b.x + nx * push; b.z = b.z + nz * push end
                        end
                    end
                end
            end
        end
    end
    for i = 1, n do
        local u = units[i]
        if not u.dead and u.ent ~= nil then
            local px, pz = u.x, u.z
            local bob = 0
            local yaw = u.yaw or 0
            if u.kind == "minion" then
                local mbob
                px, mbob, pz, yaw = minionWalk(u, dt)
                bob = mbob or 0
            end
            -- 按烘焙地面高度贴地（此前这里把 y 硬编码为 0，导致所有单位/防御塔悬空）
            SetPosition(u.ent, { x = px, y = groundY(px, pz) + bob, z = pz })
            SetRotationY(u.ent, yaw)
        end
    end
end

local function cleanupUnits(dt)
    local i = 1
    while i <= #units do
        local u = units[i]
        if u.dead then
            u.dying = u.dying - dt
            -- 小兵无死亡动画：压扁下沉作为死亡表现。
            if u.kind == "minion" and u.ent ~= nil and u.dying > 0 then
                local f = clamp(u.dying / 0.7, 0, 1)
                SetScale(u.ent, 0.01, 0.01 * f * f, 0.01)
            end
            if u.dying <= 0 then
                if u.isHero then
                    respawnHero(u)
                    i = i + 1
                else
                    if u.ent ~= nil then Despawn(u.ent) end
                    units[i] = units[#units]
                    units[#units] = nil
                end
            else
                i = i + 1
            end
        else
            i = i + 1
        end
    end
end

local function updateWaves(dt)
    if gameOver then return end
    waveTimer = waveTimer - dt
    if waveTimer > 0 then return end
    waveTimer = MINION_WAVE_PERIOD
    waveN = waveN + 1
    for _, team in ipairs({ BLUE, RED }) do
        local p = MAP.spawn[team]
        for k = 1, MINION_COUNT do
            local off = (k - (MINION_COUNT + 1) / 2) * 1.6
            spawnMinion("melee", team, p.x + off, p.z)
        end
        for k = 1, MINION_COUNT do
            local off = (k - (MINION_COUNT + 1) / 2) * 1.6
            spawnMinion("caster", team, p.x + off, p.z - (team == BLUE and 2 or -2))
        end
    end
    if waveN % 3 == 0 then
        for _, team in ipairs({ BLUE, RED }) do
            local p = MAP.spawn[team]
            spawnMinion("siege", team, p.x, p.z)
        end
    end
    -- 对方兵营被破 -> 我方每波额外出一只超级兵。
    for _, team in ipairs({ BLUE, RED }) do
        if inhibDown[3 - team] then
            local p = MAP.spawn[team]
            spawnMinion("super", team, p.x, p.z)
        end
    end
end

-- 野怪刷新：击杀后按 respawn 时间重新出现（红/蓝/河蟹 120s，小龙 300s，大龙 360s）。
local function updateJungle(dt)
    local i = 1
    while i <= #neutralRespawns do
        local r = neutralRespawns[i]
        r.t = r.t - dt
        if r.t <= 0 then
            spawnNeutral(r.cfg)
            table.remove(neutralRespawns, i)
        else
            i = i + 1
        end
    end
end

-- 目标（巨龙/男爵）状态：存活或刷新倒计时。供顶部计时条、小地图与记分板共用。
function objectiveStatus()
    local out = {}
    for _, cfg in ipairs(JUNGLE) do
        if cfg.key == "dragon" or cfg.key == "baron" then
            local alive, hpFrac = false, 0
            for i = 1, #units do
                local u = units[i]
                if u.kind == "neutral" and not u.dead and u.campKey == cfg.key then
                    alive = true
                    hpFrac = (u.hp or 0) / math.max(1, u.maxHp or 1)
                    break
                end
            end
            local t, maxT = 0, cfg.respawn or 120
            if not alive then
                for i = 1, #neutralRespawns do
                    local r = neutralRespawns[i]
                    if r.cfg ~= nil and r.cfg.key == cfg.key then
                        t = math.max(0, r.t or 0)
                        maxT = r.cfg.respawn or cfg.respawn or 120
                        break
                    end
                end
            end
            out[#out + 1] = { key = cfg.key, name = cfg.name, alive = alive,
                hpFrac = hpFrac, t = t, maxT = maxT, x = cfg.x, z = cfg.z }
        end
    end
    return out
end

function objectiveTimeText(t)
    t = math.max(0, math.floor((t or 0) + 0.5))
    return string.format("%d:%02d", math.floor(t / 60), t % 60)
end

function towerThreatOnPlayer()
    local h = playerHero
    if h == nil or h.dead then return nil end
    for i = 1, #units do
        local u = units[i]
        if u.kind == "tower" and not u.dead and u.team ~= h.team and u.towerTarget == h then
            if (u.towerAggroT or 0) > 0 then return u end
        end
    end
    return nil
end

local function updateCameraFollow(dt)
    local h = playerHero
    -- Y：锁定/解锁视角。锁定＝英雄居中；解锁＝可边缘平移。
    if ActionPressed("camera") then camFollow = not camFollow end
    if camFollow and h ~= nil and not h.dead then
        camFocusX = camFocusX + (h.x - camFocusX) * math.min(1, dt * 10)
        camFocusZ = camFocusZ + (h.z - camFocusZ) * math.min(1, dt * 10)
    end
    if ActionPressed("center") then
        camFollow = true
        if h ~= nil then camFocusX, camFocusZ = h.x, h.z end
    end
    if not camFollow then
        -- 屏幕边缘平移（沿相机 yaw 的屏幕方向，手感与画面一致）。
        local m = InputMousePos()
        local vp = GetViewportSize()
        local vw = (vp and vp.w) or VW
        local vh = (vp and vp.h) or VH
        if m ~= nil then
            local edge = 0.04 * math.min(vw, vh) + 6
            local pan = 26 * dt
            local cy, sy = math.cos(CAM.yaw), math.sin(CAM.yaw)
            local rx, rz = -cy, sy   -- 屏幕右方向（地面）
            local ux, uz = sy, cy    -- 屏幕上前方向（地面）
            if m.x < edge then camFocusX = camFocusX - rx * pan; camFocusZ = camFocusZ - rz * pan end
            if m.x > vw - edge then camFocusX = camFocusX + rx * pan; camFocusZ = camFocusZ + rz * pan end
            if m.y < edge then camFocusX = camFocusX + ux * pan; camFocusZ = camFocusZ + uz * pan end
            if m.y > vh - edge then camFocusX = camFocusX - ux * pan; camFocusZ = camFocusZ - uz * pan end
            camFocusX = clamp(camFocusX, -70, 70)
            camFocusZ = clamp(camFocusZ, -70, 70)
        end
    end
    CAM.dist = clamp(CAM.dist - MouseWheel() * 3.0, CAM.minDist, CAM.maxDist)
    if camShake > 0 then camShake = math.max(0, camShake - dt * 2.5) end
    applyCamera()
    -- 独立播放器(neon_game)：用脚本相机模式复刻 MOBA 视角（编辑器走场景相机实体）。
    SetVar("cameraMode", "script")
    SetVar("cameraYaw", CAM.yaw)
    SetVar("cameraPitch", CAM.pitch)
    SetVar("cameraDist", CAM.dist)
    SetVar("cameraFocus", { x = camFocusX, y = 0, z = camFocusZ })
end

-- 战争迷雾：可见性网格 / 视线遮挡 / 柔化遮罩全部下沉到引擎（scene::FogOfWar）：
--   FogSetup(格宽, minX, minZ, 列, 行, 已探索透明度, 未探索透明度, r,g,b)
--   FogBegin()     每帧清空"当前可见"（保留已探索记忆）
--   FogAddSource(x,z,r)  按导航网格逐格做视线遮挡，标记可见 + 已探索
--   FogVisibleAt(x,z)    查询某点当前是否可见（用于隐藏敌方单位）
--   FogDraw()            在 on_render 输出按顶点 alpha 渐变的柔化遮罩（不再是硬边黑方块）
-- 游戏规则（谁能给视野、草丛隐藏）仍留在这里。
-- 战争迷雾总开关：false = 关闭（不渲染遮罩、不做视野隐藏）。
-- 关掉后“塔附近阴影被一条斜线切一半”的现象应消失；改回 true 恢复迷雾。
local FOG_OF_WAR = false
local FOG_CELL, FOG_MIN, FOG_COLS = 8, -96, 25
local VISION_R = { champion = 16, minion = 11, tower = 22, nexus = 22 }

local function setupFog()
    if not FOG_OF_WAR then return end
    if type(FogSetup) == "function" then
        FogSetup(FOG_CELL, FOG_MIN, FOG_MIN, FOG_COLS, FOG_COLS, 0.5, 0.96, 0.02, 0.02, 0.05)
    end
end

local function inBrush(x, z)
    for _, b in ipairs(BRUSHES) do
        if dist2(x, z, b.x, b.z) <= b.r * b.r then return true end
    end
    return false
end

local function updateVision()
    if type(FogBegin) == "function" then FogBegin() end
    -- 蓝方（观察者）单位提供视野
    for i = 1, #units do
        local u = units[i]
        if not u.dead and u.team == BLUE then
            if type(FogAddSource) == "function" then
                FogAddSource(u.x, u.z, VISION_R[u.kind] or 10)
            end
        end
    end
    for i = 1, #units do
        local u = units[i]
        if not u.dead and u.team == RED then
            local hidden = (type(FogVisibleAt) == "function") and (not FogVisibleAt(u.x, u.z)) or false
            -- 草丛内的敌人：除非蓝方贴脸（4.5），否则隐藏
            if not hidden and inBrush(u.x, u.z) then
                local near = false
                for j = 1, #units do
                    local o = units[j]
                    if not o.dead and o.team == BLUE and dist(o.x, o.z, u.x, u.z) < 4.5 then
                        near = true; break
                    end
                end
                if not near then hidden = true end
            end
            u.hidden = hidden
            if u.ent ~= nil then SetVisible(u.ent, not hidden) end
        elseif u.ent ~= nil and not u.dead then
            SetVisible(u.ent, true)
        end
    end
end

local function updatePlates()
    for i = 1, #units do
        local u = units[i]
        if u.ent ~= nil then
            if u.hidden then
                SetEntityPlate(u.ent, u.name, -1)
            else
                SetEntityPlate(u.ent, u.name, u.dead and -1 or (u.hp / u.maxHp))
            end
            local pk = fmtKey(u.ent)
            plateTeam[pk] = u.team
            plateUnit[pk] = u
            if u.isHero then
                plateMana[pk] = (u.maxMana > 0) and (u.mana / u.maxMana) or 0
                plateLevel[pk] = u.level or 1
            end
        end
    end
end

-- ==========================================================================
-- 生命周期
-- ==========================================================================
function on_start(e)
    loadRoster()
    loadAbilityData()
    loadItems()
    setupFog()
    announcement = nil
    firstBlood = false
    shopFilter = "rec"
    shopOpen = false
    shopHoverId = nil
    objectiveKills = { dragon = { [BLUE] = 0, [RED] = 0 }, baron = { [BLUE] = 0, [RED] = 0 } }
    towerKills = { [BLUE] = 0, [RED] = 0 }
    camEnt = FindNamedEntity("Main Camera")
    SELECT = {}
    for name, _ in pairs(ROSTER) do SELECT[#SELECT + 1] = name end
    table.sort(SELECT)
    selectIndex = 1
    selectTime = 0
    phase = "select"
    camFocusX, camFocusZ = 0, 8
    applyCamera()
    for _, team in ipairs({ BLUE, RED }) do
        spawnStructure("nexus", team, MAP.base[team].x, MAP.base[team].z)
        for _, t in ipairs(MAP.towers[team]) do
            spawnStructure("tower", team, t.x, t.z, t.key)
        end
        for _, b in ipairs(MAP.inhibitors[team]) do
            spawnStructure("inhibitor", team, b.x, b.z)
        end
    end
    -- 塔/水晶/兵营是脚本生成的结构体（不在 sr_map.glb 里），单独写进导航网格当障碍。
    for _, team in ipairs({ BLUE, RED }) do
        NavBlock(MAP.base[team].x, MAP.base[team].z, 3.0, false)
        for _, t in ipairs(MAP.towers[team]) do
            NavBlock(t.x, t.z, 2.0, false)
        end
        for _, b in ipairs(MAP.inhibitors[team]) do
            NavBlock(b.x, b.z, 1.6, false)
        end
    end
    waveTimer = FIRST_WAVE
end

function chooseChampion(name)
    announcement = nil
    firstBlood = false
    shopFilter = "rec"
    shopHoverId = nil
    objectiveKills = { dragon = { [BLUE] = 0, [RED] = 0 }, baron = { [BLUE] = 0, [RED] = 0 } }
    towerKills = { [BLUE] = 0, [RED] = 0 }
    playerHero = spawnHero(name, BLUE)
    local pick = AI_CHAMP
    if pick == name then pick = (name == "Ashe") and "Garen" or "Ashe" end
    enemyHero = spawnHero(pick, RED)
    if enemyHero ~= nil then autoLevel(enemyHero) end
    assignNetClients()
    spawnJungle()
    phase = "loading"
    loadingTime = 0
end

-- 服务器：大厅开始一局（blue 客户端；red 客户端，0=AI）
function on_match_start(blueClientId, redClientId)
    netJoins = {}
    if blueClientId ~= nil and blueClientId > 0 then netJoins[1] = blueClientId end
    if redClientId ~= nil and redClientId > 0 then netJoins[2] = redClientId end
    if playerHero == nil then chooseChampion(SELECT[1] or AI_CHAMP) end
    if playerHero ~= nil and netJoins[1] ~= nil then playerHero.netClient = netJoins[1] end
    if enemyHero ~= nil then
        enemyHero.netClient = netJoins[2] or nil
    end
    -- 让服务器把客户端与实体绑定：AOI/输入路由按被控制的英雄走（否则会锚到第一个结构体）。
    if type(BindPlayerToClient) == "function" then
        if playerHero ~= nil and playerHero.ent ~= nil and netJoins[1] ~= nil then
            BindPlayerToClient(playerHero.ent, netJoins[1])
        end
        if enemyHero ~= nil and enemyHero.ent ~= nil and netJoins[2] ~= nil then
            BindPlayerToClient(enemyHero.ent, netJoins[2])
        end
    end
    matchEndSent = false
    phase = "play"
end

local function updateLoading(dt)
    loadingTime = loadingTime + dt
    if loadingTime > 1.8 then
        phase = "play"
        if playerHero ~= nil then camFocusX, camFocusZ = playerHero.x, playerHero.z end
        PlayMusic("ambience", 0.30)
    end
end

local function updateSelect(dt)
    if netRole() == "server" then return end -- 服务器等大厅开局，不自动选人
    local n = #SELECT
    if n == 0 then phase = "play"; return end
    selectTime = selectTime + (dt or 0.016)
    if selectTime > 8.0 then chooseChampion(SELECT[selectIndex]); return end
    if InputKey("Left") == 1 or InputKey("A") == 1 then selectIndex = ((selectIndex - 2) % n) + 1 end
    if InputKey("Right") == 1 or InputKey("D") == 1 then selectIndex = (selectIndex % n) + 1 end
    if InputKey("Up") == 1 or InputKey("W") == 1 then selectIndex = ((selectIndex - 1 - 5) % n) + 1 end
    if InputKey("Down") == 1 or InputKey("S") == 1 then selectIndex = ((selectIndex - 1 + 5) % n) + 1 end
    for i = 1, math.min(9, n) do
        if InputKey(tostring(i)) == 1 then selectIndex = i end
    end
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local L = selectLayout(vw, vh)
    local m = InputMousePos()
    if m ~= nil then
        for i = 1, n do
            local r = math.floor((i - 1) / L.cols)
            local c = (i - 1) % L.cols
            local x = L.ox + c * (L.cell + L.gap)
            local y = L.oy + r * (L.cell + L.gap)
            if m.x >= x and m.x <= x + L.cell and m.y >= y and m.y <= y + L.cell then
                selectIndex = i
            end
        end
    end
    if InputKey("R") == 1 and n > 1 then
        local pick
        for _ = 1, 8 do
            pick = math.random(1, n)
            if pick ~= selectIndex then break end
        end
        selectIndex = pick or selectIndex
    end
    local confirm = false
    if m ~= nil and InputMousePressed("left") and pointInRect(m.x, m.y, L.rand) then
        if n > 1 then
            local pick = selectIndex
            for _ = 1, 8 do
                pick = math.random(1, n)
                if pick ~= selectIndex then break end
            end
            selectIndex = pick
        end
        sfx("click", 0.05)
    elseif InputKey("Return") == 1 or InputKey("Enter") == 1 or ActionPressed("spell1") then
        confirm = true
    elseif m ~= nil and InputMousePressed("left") and pointInRect(m.x, m.y, L.confirm) then
        confirm = true
    end
    if confirm then chooseChampion(SELECT[selectIndex]) end
end

function on_update(e, dt)
    -- 联机客户端：先处理大厅（等待对手），未开局不进入玩法
    if netRole() == "client" then
        local cmd = NetCommand()
        while cmd ~= nil do
        if cmd.name == "moba_state" then applyNetState(cmd.args)
        elseif cmd.name == "moba_hud" then applyNetHud(Json.Parse(cmd.args))
        elseif cmd.name == "moba_ping" then handlePingMessage(cmd.args)
            else lobbyHandle(cmd.name, cmd.args) end
            cmd = NetCommand()
        end
        if LOBBY.phase ~= "match" then
            -- 大厅自带整屏 UI：隐藏引擎的调试/状态叠加层，避免文字重叠。
            SetVar("debugOverlay", 0)
            -- 未连上服务器时不要发请求（Rpc 会被丢弃），显示“连接中”。
            if GetVar("netConnected") ~= 1 then
                updateCameraFollow(dt)
                return
            end
            LOBBY.refreshT = LOBBY.refreshT - dt
            if LOBBY.refreshT <= 0 then LOBBY.refreshT = 1.0; Rpc("room.list") end
            lobbyKeyInput()
            -- Mouse clicks are edge-triggered and the edge is cleared by
            -- IInput::EndTick at the END of every tick, so it is already dead
            -- inside on_render (where the lobby is drawn). Latch it here and let
            -- drawLobby consume it this frame instead of polling in the renderer.
            if InputMousePressed("left") then
                local mp = InputMousePos()
                if mp ~= nil then
                    LOBBY.click = true
                    LOBBY.clickX = mp.x
                    LOBBY.clickY = mp.y
                end
            end
            -- 调试驱动（--moba-autostart）：自动建房 -> 开局，便于无鼠标下测试。
            if GetVar("mobaAutostart") == 1 then
                LOBBY.autoT = (LOBBY.autoT or 0) + dt
                if LOBBY.autoT > 1.0 and not LOBBY.autoCreated then
                    LOBBY.autoCreated = true
                    Rpc("room.create")
                elseif LOBBY.autoT > 2.5 and not LOBBY.autoStarted then
                    LOBBY.autoStarted = true
                    Rpc("room.start")
                end
            end
            updateCameraFollow(dt)
            return
        end
    end
    SetVar("debugOverlay", 1)
    if phase == "select" then
        updateSelect(dt)
        updateCameraFollow(dt)
        return
    end
    if phase == "loading" then
        updateLoading(dt)
        updateCameraFollow(dt)
        return
    end
    if gameOver then
        if ActionPressed("center") or InputKey("Return") == 1 or InputKey("Enter") == 1 then
            if netRole() == "client" then
                -- 联机：离开房间回大厅（服务器清空房间后会回收该局，可重新开）。
                Rpc("room.leave")
                LOBBY.phase = "lobby"
                LOBBY.room = ""
                LOBBY.players = 0
                LOBBY.host = 0
                LOBBY.rooms = {}
                LOBBY.msg = "已离开房间"
                gameOver = false
                winner = nil
                phase = "select"
            else
                ChangeScene("assets/scenes/moba.json")
            end
        end
        return
    end
    elapsed = elapsed + dt
    -- 服务器：周期广播英雄位置（10Hz，消息保持较小以稳妥送达）
    if netRole() == "server" then
        -- 胜负一旦产生，广播一次 match.end（客户端据此进入结算并离开房间）。
        if gameOver and not matchEndSent then
            matchEndSent = true
            Rpc("match.end", { winner = winner })
        end
        netStateTimer = netStateTimer - dt
        if netStateTimer <= 0 then
            netStateTimer = 0.1
            local arr = {}
            for i = 1, #heroes do
                local x = heroes[i]
                arr[i] = { client = x.netClient or 0, team = x.team, x = x.x, z = x.z, yaw = x.yaw or 0 }
            end
            Rpc("moba_state", { heroes = arr })
        end
        -- HUD 数值改动慢：分开、低频、每英雄一条小消息。
        netHudTimer = netHudTimer - dt
        if netHudTimer <= 0 then
            netHudTimer = 0.3
            for i = 1, #heroes do
                local x = heroes[i]
                Rpc("moba_hud", { client = x.netClient or 0, team = x.team,
                    hp = math.floor(x.hp), maxHp = math.floor(x.maxHp),
                    mana = math.floor(x.mana), level = x.level,
                    kills = x.kills, deaths = x.deaths, cs = x.cs, gold = math.floor(x.gold),
                    cd1 = x.cds[1], cd2 = x.cds[2], cd3 = x.cds[3], cd4 = x.cds[4],
                    r1 = x.ranks[1], r2 = x.ranks[2], r3 = x.ranks[3], r4 = x.ranks[4],
                    s1 = x.summoners and x.summoners[1].cd or 0,
                    s2 = x.summoners and x.summoners[2].cd or 0 })
            end
        end
    end
    for i = 1, #heroes do
        local h = heroes[i]
        for k = 1, 4 do
            if (h.cds[k] or 0) > 0 then h.cds[k] = math.max(0, h.cds[k] - dt) end
        end
        if h.summoners ~= nil then
            for k = 1, 2 do
                local sm = h.summoners[k]
                if sm ~= nil and (sm.cd or 0) > 0 then sm.cd = math.max(0, sm.cd - dt) end
            end
        end
        -- 血条受伤残影（LoL 式白色/黄色掉血拖尾）：跟上治疗，缓慢追上伤害。
        local lag = h.hpLag or h.hp
        if h.hp >= lag then h.hpLag = h.hp
        else h.hpLag = math.max(h.hp, lag - (h.maxHp or 600) * 0.45 * dt) end
        if not h.dead then
            -- 泉水回复：站在己方出生台附近快速恢复生命/法力（LoL 泉水机制）
            if netRole() ~= "client" then
                local sp = MAP.spawn[h.team]
                if dist(h.x, h.z, sp.x, sp.z) < 5.0 and (h.hp < h.maxHp or h.mana < h.maxMana) then
                    h.hp = math.min(h.maxHp, h.hp + h.maxHp * 0.16 * dt)
                    if (h.maxMana or 0) > 0 then
                        h.mana = math.min(h.maxMana, h.mana + h.maxMana * 0.16 * dt)
                    end
                    if h.ent ~= nil then SetHealth(h.ent, h.hp) end
                end
            end
            runPassive(h, "on_tick", dt)
        end
    end
    updatePlayer(dt)
    updateEconomy(dt)
    updateShop(dt)
    if enemyHero ~= nil and enemyHero.netClient == nil then updateAI(enemyHero, dt) end
    for i = 1, #units do
        local u = units[i]
        if not u.dead then
            if (u.actionT or 0) > 0 then u.actionT = math.max(0, u.actionT - dt) end
            tickBuffs(u, dt)
            if u.isHero then updateSwing(u, dt) end
            if u.kind == "minion" then updateMinion(u, dt)
            elseif u.kind == "neutral" then updateNeutral(u, dt)
            elseif u.kind == "tower" then updateTower(u, dt) end
        end
    end
    updateProjectiles(dt)
    updateGroundAoes(dt)
    updateWaves(dt)
    updateJungle(dt)
    updateCameraFollow(dt)
    updateVision()
    updatePlates()
    separateUnits(dt)
    cleanupUnits(dt)
    -- 信号标记 8 秒后消失（贴花淡出）
    for i = #pings, 1, -1 do
        local p = pings[i]
        local age = elapsed - p.t
        if age > 8 then
            if p.ent ~= nil then Despawn(p.ent) end
            table.remove(pings, i)
        elseif p.ent ~= nil then
            SetDecal(p.ent, 2.4, 0.9 * (1 - age / 8))
        end
    end
    if flash.t > 0 then flash.t = math.max(0, flash.t - dt) end
    if announcement ~= nil then
        announcement.t = announcement.t - dt
        if announcement.t <= 0 then announcement = nil end
    end
end

-- ==========================================================================
-- HUD (on_render, 1280x720 设计坐标)
-- ==========================================================================
-- ==========================================================================
-- HUD (on_render, 1280x720 设计坐标) —— LoL 风格界面
-- ==========================================================================
C_GOLD = { 0.80, 0.68, 0.43 }
C_GOLD_HI = { 0.96, 0.88, 0.68 }
C_BLUE = { 0.25, 0.55, 1.0 }
C_RED = { 0.96, 0.34, 0.28 }
C_GREEN = { 0.22, 0.82, 0.34 }
C_MANA = { 0.22, 0.52, 0.98 }
C_DARK = { 0.035, 0.045, 0.065, 0.94 }

function textC(s, cx, cy, size, r, g, b, a, shadow)
    if shadow ~= false then
        DrawText(s, cx + 1.2, cy + 1.2, size, 0, 0, 0, (a or 1) * 0.65, true, true)
    end
    DrawText(s, cx, cy, size, r or 1, g or 1, b or 1, a or 1, true, true)
end

function textL(s, x, cy, size, r, g, b, a, shadow)
    if shadow ~= false then
        DrawText(s, x + 1.2, cy + 1.2, size, 0, 0, 0, (a or 1) * 0.65, false, true)
    end
    DrawText(s, x, cy, size, r or 1, g or 1, b or 1, a or 1, false, true)
end

function hasFn(name)
    return type(_G[name]) == "function"
end

-- Convenience wrappers over the engine 2D canvas with graceful fallback when an
-- older host lacks the newer primitives (DrawRectGradient / DrawRoundedRect / ...).
function gradRect(x, y, w, h, c1, c2, horizontal)
    if w <= 0 or h <= 0 then return end
    local a1, a2 = c1[4] or 1, c2[4] or 1
    if hasFn("DrawRectGradient") then
        DrawRectGradient(x, y, w, h, c1[1], c1[2], c1[3], a1,
            c2[1], c2[2], c2[3], a2, horizontal == true)
    elseif hasFn("DrawTriGradient") then
        local x2, y2 = x + w, y + h
        if horizontal then
            DrawTriGradient(x, y, x2, y, x2, y2, c1[1], c1[2], c1[3], a1,
                c2[1], c2[2], c2[3], a2, c2[1], c2[2], c2[3], a2)
            DrawTriGradient(x, y, x2, y2, x, y2, c1[1], c1[2], c1[3], a1,
                c2[1], c2[2], c2[3], a2, c1[1], c1[2], c1[3], a1)
        else
            DrawTriGradient(x, y, x2, y, x2, y2, c1[1], c1[2], c1[3], a1,
                c1[1], c1[2], c1[3], a1, c2[1], c2[2], c2[3], a2)
            DrawTriGradient(x, y, x2, y2, x, y2, c1[1], c1[2], c1[3], a1,
                c2[1], c2[2], c2[3], a2, c2[1], c2[2], c2[3], a2)
        end
    else
        DrawRect(x, y, w, h, c2[1], c2[2], c2[3], a2)
    end
end

function rrect(x, y, w, h, rad, r, g, b, a)
    if w <= 0 or h <= 0 then return end
    if hasFn("DrawRoundedRect") then
        DrawRoundedRect(x, y, w, h, rad or 0, r, g, b, a or 1)
    else
        DrawRect(x, y, w, h, r, g, b, a or 1)
    end
end

function rrectLine(x, y, w, h, rad, thick, r, g, b, a)
    if w <= 0 or h <= 0 then return end
    if hasFn("DrawRoundedRectOutline") then
        DrawRoundedRectOutline(x, y, w, h, rad or 0, thick or 1, r, g, b, a or 1)
    else
        DrawRectOutline(x, y, w, h, thick or 1, r, g, b, a or 1)
    end
end

function uiPanel(x, y, w, h, opts)
    opts = opts or {}
    local rad = opts.radius or 10
    local acc = opts.accent or C_GOLD
    local body = opts.body or C_DARK
    local a = opts.alpha or 1
    rrect(x + 2, y + 4, w, h, rad, 0, 0, 0, 0.38 * a)
    rrect(x, y, w, h, rad, body[1], body[2], body[3], (body[4] or 1) * a)
    local gh = math.min(h * 0.48, 56)
    if w > rad * 2 + 4 and gh > 3 then
        gradRect(x + rad * 0.5, y + 1.5, w - rad, gh,
            { 0.55, 0.68, 0.90, 0.10 * a }, { 0.55, 0.68, 0.90, 0 }, false)
    end
    rrectLine(x, y, w, h, rad, 1.5, acc[1] * 0.86, acc[2] * 0.82, acc[3] * 0.72, 0.88 * a)
    if opts.corners ~= false and w > 46 and h > 30 then
        local bl = math.min(12, w * 0.16, h * 0.24)
        DrawLine(x + rad, y + 4, x + rad + bl, y + 4, 2, acc[1], acc[2], acc[3], 0.85 * a)
        DrawLine(x + 4, y + rad, x + 4, y + rad + bl, 2, acc[1], acc[2], acc[3], 0.85 * a)
        DrawLine(x + w - rad - bl, y + h - 4, x + w - rad, y + h - 4, 2, acc[1], acc[2], acc[3], 0.45 * a)
        DrawLine(x + w - 4, y + h - rad - bl, x + w - 4, y + h - rad, 2, acc[1], acc[2], acc[3], 0.45 * a)
    end
    if opts.glow and opts.glow > 0 then
        rrectLine(x - 2, y - 2, w + 4, h + 4, rad + 2, 1.5, acc[1], acc[2], acc[3], 0.50 * opts.glow * a)
    end
end

-- Wrapped/chipped sprite drawing (rounded / circular clipping when available).
function uiSprite(path, x, y, w, h, opts)
    if path == nil or path == "" then return end
    opts = opts or {}
    local a = opts.alpha or 1
    local r, g, b = 1, 1, 1
    if opts.tint then r, g, b = opts.tint[1], opts.tint[2], opts.tint[3] end
    if opts.circle and hasFn("DrawSpriteCircle") then
        DrawSpriteCircle(path, x, y, w, h, r, g, b, a)
    elseif opts.radius and hasFn("DrawSpriteRounded") then
        DrawSpriteRounded(path, x, y, w, h, opts.radius, r, g, b, a)
    else
        DrawSprite(path, x, y, w, h, r, g, b, a)
    end
    if opts.border then
        local bc = opts.borderColor or C_GOLD
        local th = opts.border
        if opts.circle then
            DrawCircle(x + w * 0.5, y + h * 0.5, w * 0.5 + 1, th, bc[1], bc[2], bc[3], 1, false)
        else
            rrectLine(x, y, w, h, opts.radius or 0, th, bc[1], bc[2], bc[3], 1)
        end
    end
end

-- Bar with rounded track, gradient fill, optional lag/shield chunk and text.
function uiBar(x, y, w, h, frac, col, opts)
    opts = opts or {}
    local a = opts.alpha or 1
    local f = clamp(frac or 0, 0, 1)
    local rad = math.min(h * 0.5, 5)
    rrect(x, y, w, h, rad, 0.025, 0.03, 0.045, 0.94 * a)
    rrectLine(x, y, w, h, rad, 1, 0.62, 0.56, 0.40, 0.55 * a)
    local lag = opts.lag and clamp(opts.lag, 0, 1) or f
    if lag > f + 0.002 then
        rrect(x + 1, y + 1, (w - 2) * lag, h - 2, math.max(1, rad - 1),
              0.95, 0.88, 0.55, 0.88 * a)
    end
    if f > 0.001 then
        local fw = math.max(1, (w - 2) * f)
        rrect(x + 1, y + 1, fw, h - 2, math.max(1, rad - 1),
              col[1] * 0.66, col[2] * 0.66, col[3] * 0.66, 0.98 * a)
        if fw > 3 then
            gradRect(x + 1 + rad * 0.5, y + 1.5, math.max(0, fw - rad), math.max(1, (h - 2) * 0.48),
                { math.min(1, col[1] + 0.22), math.min(1, col[2] + 0.22), math.min(1, col[3] + 0.22), 0.86 * a },
                { col[1], col[2], col[3], 0 }, false)
            DrawRect(x + fw - 0.5, y + 2, 1.5, h - 4, 1, 1, 1, 0.28 * a)
        end
    end
    if opts.shield and opts.shield > 0 then
        local sw = math.max(1, (w - 2) * clamp(opts.shield, 0, 1))
        rrect(x + 1, y + 1, sw, h - 2, math.max(1, rad - 1), 0.85, 0.90, 0.95, 0.48 * a)
    end
    local ticks = opts.ticks or 0
    for i = 1, ticks do
        local tx = x + w * (i / (ticks + 1))
        DrawLine(tx, y + 2, tx, y + h - 2, 1, 0.02, 0.025, 0.035, 0.55 * a)
    end
    if opts.text ~= nil then
        textC(opts.text, x + w * 0.5, y + h * 0.5 + 0.5, opts.textSize or 11,
              0.98, 0.98, 0.96, 0.98 * a)
    end
end

function uiWedge(cx, cy, r, a0, a1, cr, cg, cb, ca)
    if r <= 0 then return end
    local span = a1 - a0
    if math.abs(span) < 0.01 then return end
    local seg = math.max(2, math.min(48, math.floor(math.abs(span) / 8)))
    local rad = math.pi / 180
    local px, py = cx + math.cos(a0 * rad) * r, cy + math.sin(a0 * rad) * r
    for i = 1, seg do
        local a = (a0 + span * i / seg) * rad
        local nx, ny = cx + math.cos(a) * r, cy + math.sin(a) * r
        DrawTri(cx, cy, px, py, nx, ny, cr, cg, cb, ca)
        px, py = nx, ny
    end
end

-- Status icon atlas (assets/lol/ui/healthbaricons.png, 16 rows of 32px).
BUFF_META = {
    slow = { name = "减速", row = 2, col = { 0.42, 0.72, 1.0 } },
    stun = { name = "眩晕", row = 8, col = { 1.0, 0.78, 0.30 } },
    shield = { name = "护盾", row = 7, col = { 0.85, 0.90, 0.95 } },
    msbuff = { name = "加速", row = 4, col = { 0.76, 0.52, 1.0 } },
    adbuff = { name = "攻击增益", row = 3, col = { 1.0, 0.62, 0.32 } },
    burn = { name = "灼烧", row = 10, col = { 1.0, 0.48, 0.30 } },
}

function drawStatusIcon(kind, x, y, sz, a)
    local m = BUFF_META[kind]
    if m == nil then return end
    if hasFn("DrawSpriteUV") and m.row ~= nil then
        local v0 = m.row / 16
        DrawSpriteUV("assets/lol/ui/healthbaricons.png", x, y, sz, sz,
                     0, v0, 1, v0 + 1 / 16, 1, 1, 1, a or 1)
    else
        rrect(x, y, sz, sz, 4, m.col[1], m.col[2], m.col[3], 0.9 * (a or 1))
    end
    rrectLine(x, y, sz, sz, 4, 1, m.col[1], m.col[2], m.col[3], 0.85 * (a or 1))
end

function drawBuffRow(h, x, y)
    local entries = {}
    if h.buffs then
        for _, k in ipairs({ "adbuff", "msbuff", "shield", "slow", "stun", "burn" }) do
            local b = h.buffs[k]
            local meta = BUFF_META[k]
            if b ~= nil and meta ~= nil and (b.t or 0) > 0 then
                entries[#entries + 1] = { kind = k, t = b.t, maxT = b.maxT or b.t or 1, meta = meta }
            end
        end
    end
    if h.buffTimers then
        for _, e in ipairs({ { "red", "红", 1.0, 0.42, 0.34 }, { "blue", "蓝", 0.40, 0.62, 1.0 },
                             { "dragon", "龙", 1.0, 0.62, 0.22 }, { "baron", "男爵", 0.84, 0.48, 1.0 } }) do
            local t = h.buffTimers[e[1]]
            if t ~= nil and t > 0 then
                entries[#entries + 1] = { kind = e[1], t = t, maxT = 120,
                    meta = { name = e[2], col = { e[3], e[4], e[5] } } }
            end
        end
    end
    for i = 1, math.min(#entries, 10) do
        local e = entries[i]
        local ix = x + (i - 1) * 30
        if e.meta.row ~= nil then
            drawStatusIcon(e.kind, ix, y, 26, 1)
        else
            rrect(ix, y, 26, 26, 6, 0.05, 0.06, 0.09, 0.92)
            rrectLine(ix, y, 26, 26, 6, 1.5, e.meta.col[1], e.meta.col[2], e.meta.col[3], 0.9)
            textC(e.meta.name, ix + 13, y + 13, 10, e.meta.col[1], e.meta.col[2], e.meta.col[3], 1)
        end
        local frac = clamp(e.t / math.max(0.01, e.maxT), 0, 1)
        DrawRect(ix + 2, y + 24, 22 * frac, 2, e.meta.col[1], e.meta.col[2], e.meta.col[3], 0.95)
    end
    return #entries
end

-- 通用 tooltip 面板：标题 + 自动换行的正文行。
function drawTooltip(x, y, title, lines, accent, width)
    local w = width or 300
    local lineH = 18
    local total = 50 + #lines * lineH
    if x + w > VW - 8 then x = VW - w - 8 end
    if y + total > VH - 8 then y = VH - total - 8 end
    if x < 8 then x = 8 end
    if y < 8 then y = 8 end
    local acc = accent or C_GOLD
    uiPanel(x, y, w, total, { radius = 8, accent = acc, alpha = 0.98, corners = false })
    textL(title, x + 12, y + 18, 15, acc[1], acc[2], acc[3], 1)
    DrawLine(x + 10, y + 31, x + w - 10, y + 31, 1, acc[1], acc[2], acc[3], 0.35)
    for i = 1, #lines do
        textL(lines[i], x + 12, y + 42 + (i - 1) * lineH, 12, 0.88, 0.90, 0.94, 1)
    end
end

function itemStatsLines(it)
    local stats = {}
    if (it.ad or 0) > 0 then stats[#stats + 1] = "攻击力 +" .. it.ad end
    if (it.ap or 0) > 0 then stats[#stats + 1] = "法强 +" .. it.ap end
    if (it.hp or 0) > 0 then stats[#stats + 1] = "生命 +" .. it.hp end
    if (it.mana or 0) > 0 then stats[#stats + 1] = "法力 +" .. it.mana end
    if (it.armor or 0) > 0 then stats[#stats + 1] = "护甲 +" .. it.armor end
    if (it.mr or 0) > 0 then stats[#stats + 1] = "魔抗 +" .. it.mr end
    if (it.as or 0) > 0 then stats[#stats + 1] = "攻速 +" .. math.floor(it.as * 100) .. "%" end
    if (it.ms or 0) > 0 then stats[#stats + 1] = "移速 +" .. it.ms end
    return stats
end

-- 选中/锁定目标：用 SetEntityHighlight 让敌方 mesh 边缘发光（替代原来的头顶方框）。
lastTargetEnt = nil
function updateTargetHighlight()
    local h = playerHero
    local t = (h ~= nil and h.target ~= nil and not h.target.dead) and h.target or nil
    local ent = t and t.ent or nil
    if lastTargetEnt ~= nil and lastTargetEnt ~= ent then
        SetEntityHighlight(lastTargetEnt, 0, 0, 0, 0)
    end
    lastTargetEnt = ent
    if ent ~= nil and t ~= nil then
        if h ~= nil and t.team ~= h.team then
            SetEntityHighlight(ent, 1.0, 0.30, 0.18, 1.9) -- 敌方：红橙描边
        else
            SetEntityHighlight(ent, 0.30, 1.0, 0.45, 1.4) -- 友方：绿色描边
        end
    end
end

function drawWorldPlates()
    local anchors = ScreenAnchors()
    local plates = EntityPlates()
    for i = 1, #anchors do
        local a = anchors[i]
        if a.onscreen then
            local key = fmtKey(a.entity)
            local p = plates[key]
            if p ~= nil and p.hp >= 0 then
                local u = plateUnit[key]
                local team = plateTeam[key]
                local kind = (u and u.kind) or "minion"
                local isChamp = (u ~= nil and u.isHero)
                local isStruct = (kind == "tower" or kind == "inhibitor" or kind == "nexus")
                if isStruct then
                    local w = (kind == "nexus") and 122 or 104
                    local h = 8
                    local bx, by = a.x - w * 0.5, a.y - h
                    local col = TEAM_COLOR[team or 2] or C_RED
                    rrect(bx - 2, by - 2, w + 4, h + 4, 3, 0, 0, 0, 0.58)
                    rrect(bx, by, w, h, 2, 0.05, 0.06, 0.09, 0.92)
                    local hpFrac = clamp(p.hp, 0, 1)
                    if hpFrac > 0 then
                        rrect(bx + 1, by + 1, math.max(1, (w - 2) * hpFrac), h - 2, 1,
                              col[1] * 0.78, col[2] * 0.78, col[3] * 0.78, 0.98)
                        gradRect(bx + 2, by + 1.5, math.max(0, (w - 4) * hpFrac), h * 0.42,
                            { 1, 1, 1, 0.22 }, { 1, 1, 1, 0 }, false)
                    end
                    rrectLine(bx, by, w, h, 2, 1.2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.75)
                    if u ~= nil then
                        textC(tostring(math.ceil(u.hp or 0)), a.x, by + h * 0.5 + 0.5, 10,
                              0.98, 0.96, 0.88, 1)
                    end
                    if p.name ~= nil and p.name ~= "" then
                        textC(p.name, a.x, by - 11, 11, 0.95, 0.92, 0.84, 0.92)
                    end
                else
                    local w = isChamp and 92 or 38
                    local h = isChamp and 9 or 4
                    local bx, by = a.x - w * 0.5, a.y - h
                    local baseCol = C_RED
                    if u ~= nil then
                        if u == playerHero then baseCol = C_GREEN
                        elseif playerHero ~= nil and u.team == playerHero.team then baseCol = C_BLUE
                        elseif u.team == 0 then baseCol = { 0.90, 0.78, 0.24 }
                        else baseCol = C_RED end
                    elseif team == 0 or team == nil then
                        baseCol = { 0.90, 0.78, 0.24 }
                    else
                        baseCol = TEAM_COLOR[team] or C_RED
                    end
                    local hpFrac = clamp(p.hp, 0, 1)
                    local lagFrac = hpFrac
                    if u ~= nil and u.hpLag ~= nil and u.maxHp and u.maxHp > 0 then
                        lagFrac = clamp(u.hpLag / u.maxHp, 0, 1)
                    end
                    rrect(bx - 1, by - 1, w + 2, h + 2, 3, 0, 0, 0, 0.55)
                    rrect(bx, by, w, h, 2, 0.05, 0.06, 0.09, 0.90)
                    if lagFrac > hpFrac + 0.002 then
                        rrect(bx + 1, by + 1, (w - 2) * lagFrac, h - 2, 1, 0.96, 0.88, 0.55, 0.85)
                    end
                    if hpFrac > 0 then
                        rrect(bx + 1, by + 1, math.max(1, (w - 2) * hpFrac), h - 2, 1,
                              baseCol[1] * 0.75, baseCol[2] * 0.75, baseCol[3] * 0.75, 0.98)
                        if w > 20 then
                            gradRect(bx + 2, by + 1.5, math.max(0, (w - 4) * hpFrac), h * 0.42,
                                { 1, 1, 1, 0.22 }, { 1, 1, 1, 0 }, false)
                        end
                    end
                    if u ~= nil and u.buffs and u.buffs.shield and (u.buffs.shield.pool or 0) > 0 and (u.maxHp or 0) > 0 then
                        local sf = clamp(u.buffs.shield.pool / u.maxHp, 0, 1)
                        rrect(bx + 1, by + 1, math.max(1, (w - 2) * math.min(1, sf + hpFrac)), h - 2, 1,
                              0.86, 0.92, 0.98, 0.42)
                    end
                    if isChamp then
                        local mf = plateMana[key] or 0
                        rrect(bx - 1, by + h + 1, w + 2, 6, 2, 0.02, 0.03, 0.05, 0.78)
                        if mf > 0 then
                            rrect(bx, by + h + 2, math.max(1, w * mf), 3, 1, 0.20, 0.48, 0.95, 0.95)
                        end
                        local lv = tostring(plateLevel[key] or 1)
                        local lbx, lby = bx - 23, by - 3
                        rrect(lbx, lby, 20, 15, 4, 0.04, 0.05, 0.07, 0.95)
                        rrectLine(lbx, lby, 20, 15, 4, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.85)
                        textC(lv, lbx + 10, lby + 7.5, 11, 0.98, 0.94, 0.80, 1, false)
                        if p.name ~= nil and p.name ~= "" then
                            textC(p.name, a.x, by - 11, 12, 0.98, 0.96, 0.90, 0.95)
                        end
                        if u ~= nil and u.buffs ~= nil then
                            local sx = bx + w + 4
                            if u.buffs.stun and (u.buffs.stun.t or 0) > 0 then
                                drawStatusIcon("stun", sx, by - 2, 14, 1)
                            elseif u.buffs.slow and (u.buffs.slow.t or 0) > 0 then
                                drawStatusIcon("slow", sx, by - 2, 14, 1)
                            end
                        end
                    end
                end
                if u ~= nil and u.kind == "tower" and u.towerTarget == playerHero and (u.towerAggroT or 0) > 0 then
                    local pulse = 0.55 + 0.45 * math.sin(elapsed * 12)
                    DrawCircle(a.x, a.y + 10, 7 + pulse * 3, 1.5, 1.0, 0.25, 0.2, 0.55 + 0.4 * pulse, false)
                end
            end
        end
    end
end

function drawFloatTexts()
    local texts = FloatTexts()
    for i = 1, #texts do
        local f = texts[i]
        local age = f.age / math.max(0.01, f.life)
        local s = WorldToScreen(f.world.x, f.world.y + age * 0.8, f.world.z)
        if s ~= nil and age < 1 then
            local sz = f.crit and 20 or 15
            DrawText(f.text, s.x + 1, s.y + 1, sz, 0, 0, 0, (1 - age) * 0.65, true, true)
            DrawText(f.text, s.x, s.y, sz, f.r, f.g, f.b, 1 - age, true, true)
        end
    end
end

function drawTargetFrame(vw, vh, L)
    local h = playerHero
    if h == nil then return end
    local t = h.target
    if t == nil or t.dead then return end
    local r = L.target
    local tc = (t.team == h.team) and C_BLUE or C_RED
    uiPanel(r.x, r.y, r.w, r.h, { radius = 10, accent = tc, alpha = 0.93 })
    local px, py, ps = r.x + 9, r.y + 9, 60
    if t.isHero and t.portrait ~= nil and t.portrait ~= "" then
        uiSprite(t.portrait, px, py, ps, ps, { circle = true, border = 2.5, borderColor = tc })
    else
        DrawCircle(px + ps * 0.5, py + ps * 0.5, ps * 0.5, 2, tc[1], tc[2], tc[3], 1, true)
        textC(t.isHero and "英" or (t.kind == "minion" and "兵" or "塔"), px + ps * 0.5,
              py + ps * 0.5 + 0.5, 16, 0.98, 0.96, 0.9, 1, false)
    end
    local tx = px + ps + 12
    textL(t.name or "目标", tx, r.y + 17, 14, 0.98, 0.94, 0.84, 1)
    local lvText = t.isHero and ("Lv." .. tostring(t.level or 1)) or ""
    if lvText ~= "" then
        textL(lvText, tx + 142, r.y + 17, 11, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 1)
    end
    local bw = r.w - (ps + 34)
    uiBar(tx, r.y + 29, bw, 12, (t.hp or 0) / math.max(1, t.maxHp or 1), tc,
          { lag = (t.hpLag or t.hp or 0) / math.max(1, t.maxHp or 1),
            text = string.format("%d / %d", math.max(0, math.floor(t.hp or 0)), math.floor(t.maxHp or 0)),
            textSize = 10, ticks = 2 })
    if t.isHero and (t.maxMana or 0) > 0 then
        uiBar(tx, r.y + 44, bw, 8, (t.mana or 0) / math.max(1, t.maxMana), C_MANA,
              { text = string.format("%d / %d", math.floor(t.mana or 0), math.floor(t.maxMana)), textSize = 9 })
    end
    local info = string.format("距离 %.1fm   护甲 %d   魔抗 %d",
        dist(h.x, h.z, t.x, t.z), math.floor(t.armor or 0), math.floor(t.mr or 0))
    textL(info, tx, r.y + 64, 10, 0.72, 0.74, 0.72, 1, false)
end

-- 顶部目标计时条：巨龙/男爵存活状态、刷新倒计时与双方击杀数。
function drawObjectiveTracker(cx, topY)
    local stats = objectiveStatus()
    if #stats == 0 then return end
    local pw, ph = 412, 28
    local px, py = cx - pw * 0.5, topY
    uiPanel(px, py, pw, ph, { radius = 8, accent = C_GOLD, alpha = 0.88, corners = false })
    local half = pw * 0.5
    for i = 1, math.min(2, #stats) do
        local obj = stats[i]
        local ox = px + (i - 1) * half
        local accent = (obj.key == "dragon") and { 1.0, 0.58, 0.22 } or { 0.78, 0.48, 1.0 }
        DrawCircle(ox + 17, py + ph * 0.5, 5, 1.6, accent[1], accent[2], accent[3], 1, obj.alive)
        if obj.alive then
            DrawCircle(ox + 17, py + ph * 0.5, 7 + math.sin(elapsed * 4) * 1.5, 1,
                       accent[1], accent[2], accent[3], 0.45, false)
        end
        local short = (obj.key == "dragon") and "巨龙" or "男爵"
        textL(short, ox + 27, py + ph * 0.5 + 0.5, 12,
              accent[1] * 0.82 + 0.18, accent[2] * 0.82 + 0.18, accent[3] * 0.82 + 0.18, 1)
        local status, scol
        if obj.alive then
            status = "已刷新"
            scol = { 0.55, 0.95, 0.60 }
        else
            status = objectiveTimeText(obj.t)
            scol = { 0.98, 0.84, 0.46 }
        end
        textC(status, ox + half - 98, py + ph * 0.5 + 0.5, 12, scol[1], scol[2], scol[3], 1)
        local kills = objectiveKills[obj.key] or {}
        local bK, rK = kills[BLUE] or 0, kills[RED] or 0
        textC(string.format("蓝%d : %d红", bK, rK), ox + half - 36, py + ph * 0.5 + 0.5, 11,
              0.90, 0.88, 0.80, 1, false)
        if i == 1 then
            DrawLine(px + half, py + 4, px + half, py + ph - 4, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.25)
        end
    end
end

-- 防御塔仇恨警示：红色屏幕暗角 + 顶部警示条。
function drawTowerWarning(vw, vh)
    local h = playerHero
    if h == nil or h.dead then return end
    local tw = towerThreatOnPlayer()
    if tw == nil then return end
    local pulse = 0.5 + 0.5 * math.sin(elapsed * 11)
    -- 屏幕边缘警示暗角
    local ea = 0.22 + 0.14 * pulse
    gradRect(0, 0, 96, vh, { 0.95, 0.10, 0.08, ea }, { 0.95, 0.10, 0.08, 0 }, true)
    gradRect(vw - 96, 0, 96, vh, { 0.95, 0.10, 0.08, 0 }, { 0.95, 0.10, 0.08, ea }, true)
    gradRect(0, vh - 72, vw, 72, { 0.95, 0.10, 0.08, 0 }, { 0.95, 0.10, 0.08, ea * 0.85 }, false)
    gradRect(0, 0, vw, 46, { 0.95, 0.10, 0.08, ea * 0.75 }, { 0.95, 0.10, 0.08, 0 }, false)
    local cx = vw * 0.5
    local y = 84
    local w, hh = 292, 30
    rrect(cx - w * 0.5 + 2, y + 3, w, hh, 8, 0, 0, 0, 0.35)
    rrect(cx - w * 0.5, y, w, hh, 8, 0.30, 0.04, 0.04, 0.90)
    gradRect(cx - w * 0.5 + 4, y + 2, w - 8, hh * 0.5,
             { 1.0, 0.35, 0.25, 0.20 }, { 1.0, 0.35, 0.25, 0 }, false)
    rrectLine(cx - w * 0.5, y, w, hh, 8, 1.6, 1.0, 0.42 + 0.25 * pulse, 0.32, 0.95)
    textC(string.format("防御塔正在攻击你！ %.1fs", math.max(0, tw.towerAggroT or 0)),
          cx, y + hh * 0.5 + 0.5, 13, 1.0, 0.90, 0.84, 1)
end

function drawHud()
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local cx = vw * 0.5
    local L = hudLayout(vw, vh)
    local m = InputMousePos()
    local tip = nil

    drawTowerWarning(vw, vh)

    -- 顶部比分与时间
    local s = L.score
    uiPanel(s.x, s.y, s.w, s.h, { radius = 10, accent = C_GOLD, alpha = 0.92, corners = false })
    gradRect(s.x + 8, s.y + 3, s.w * 0.30, s.h - 6,
             { C_BLUE[1], C_BLUE[2], C_BLUE[3], 0.35 }, { C_BLUE[1], C_BLUE[2], C_BLUE[3], 0 }, true)
    gradRect(s.x + s.w * 0.62, s.y + 3, s.w * 0.30, s.h - 6,
             { C_RED[1], C_RED[2], C_RED[3], 0 }, { C_RED[1], C_RED[2], C_RED[3], 0.35 }, true)
    local scy = s.y + s.h * 0.5
    DrawCircle(s.x + 32, scy, 9, 1.5, C_BLUE[1], C_BLUE[2], C_BLUE[3], 0.95, true)
    textC(tostring(kills[BLUE] or 0), s.x + 52, scy + 0.5, 19, 0.86, 0.93, 1, 1)
    textC(string.format("%02d:%02d", math.floor(elapsed / 60), math.floor(elapsed) % 60),
          cx, scy + 0.5, 17, 0.98, 0.95, 0.85, 1)
    textC(tostring(kills[RED] or 0), s.x + s.w - 52, scy + 0.5, 19, 1, 0.86, 0.82, 1)
    DrawCircle(s.x + s.w - 32, scy, 9, 1.5, C_RED[1], C_RED[2], C_RED[3], 0.95, true)
    DrawLine(cx - 28, scy + 7, cx - 18, scy - 7, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.85)
    DrawLine(cx + 28, scy + 7, cx + 18, scy - 7, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.85)
    drawObjectiveTracker(cx, s.y + s.h + 6)

    local h = playerHero
    if h == nil then return end
    drawTargetFrame(vw, vh, L)

    -- 底部主面板
    local cons = L.console
    uiPanel(cons.x, cons.y, cons.w, cons.h, { radius = 14, accent = C_GOLD, alpha = 0.96,
        body = { 0.035, 0.05, 0.075, 0.94 } })
    DrawLine(cons.x + 18, cons.y + 3, cons.x + cons.w - 18, cons.y + 3, 1.5,
             C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 0.55)

    -- 头像 + 经验环 + 等级
    local P = L.portrait
    local xpFrac = clamp((h.xp or 0) / math.max(1, xpForLevel(h.level or 1)), 0, 1)
    DrawCircle(P.cx, P.cy, P.r + 7, 5, 0.04, 0.05, 0.07, 0.95, false)
    if hasFn("DrawRingArc") then
        DrawRingArc(P.cx, P.cy, P.r + 7, 3, -90, 270, 0.22, 0.28, 0.36, 0.85)
        if xpFrac > 0.003 then
            DrawRingArc(P.cx, P.cy, P.r + 7, 4, -90, -90 + 360 * xpFrac, 0.92, 0.76, 0.32, 1)
        end
    end
    if h.portrait and h.portrait ~= "" then
        uiSprite(h.portrait, P.cx - P.r, P.cy - P.r, P.r * 2, P.r * 2,
                 { circle = true, border = 3, borderColor = C_GOLD_HI })
    else
        DrawCircle(P.cx, P.cy, P.r, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 1, true)
        textC(h.name or "?", P.cx, P.cy, 16, 0.1, 0.1, 0.12, 1, false)
    end
    local lbx, lby, lbr = P.cx + 23, P.cy + 23, 12
    DrawCircle(lbx, lby, lbr, 1, 0.03, 0.04, 0.06, 1, true)
    DrawCircle(lbx, lby, lbr, 2, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 1, false)
    textC(tostring(h.level or 1), lbx, lby + 0.5, 12, 0.98, 0.92, 0.72, 1, false)
    if m ~= nil and pointInRect(m.x, m.y, { x = P.cx - P.r, y = P.cy - P.r, w = P.r * 2, h = P.r * 2 }) then
        local role = (ROSTER[h.key] and ROSTER[h.key].role) or ""
        local lines = {
            string.format("%s%s", h.title or "", role ~= "" and (" · " .. role) or ""),
            string.format("生命 %d / %d   法力 %d / %d", math.floor(h.hp), math.floor(h.maxHp), math.floor(h.mana), math.floor(h.maxMana)),
            string.format("攻击 %d   法强 %d   护甲 %d   魔抗 %d", math.floor(h.ad or 0), math.floor(h.ap or 0), math.floor(h.armor or 0), math.floor(h.mr or 0)),
            string.format("移速 %.0f   射程 %.1f   攻速 %.2f", (h.speed or 0) / 0.015, h.range or 0, 1 / math.max(0.1, h.atkPeriod or 1)),
            string.format("击杀 %d   死亡 %d   补刀 %d   金币 %d", h.kills or 0, h.deaths or 0, h.cs or 0, math.floor(h.gold or 0)),
        }
        if h.passive and h.passive.name then lines[#lines + 1] = "被动：" .. h.passive.name end
        tip = { x = P.cx - 40, y = math.max(8, P.cy - 150), title = h.name or "英雄",
                lines = lines, accent = C_GOLD, width = 330 }
    end

    -- 生命 / 法力
    local hy = L.hp
    local hpFrac = clamp((h.hp or 0) / math.max(1, h.maxHp or 1), 0, 1)
    local hpLag = clamp((h.hpLag or h.hp or 0) / math.max(1, h.maxHp or 1), 0, 1)
    local hpCol = C_GREEN
    if hpFrac < 0.3 then
        local pulse = 0.55 + 0.45 * math.sin(elapsed * 8)
        hpCol = { 0.82 + 0.16 * pulse, 0.25, 0.22 }
    end
    local shieldFrac = 0
    if h.buffs and h.buffs.shield and (h.buffs.shield.pool or 0) > 0 then
        shieldFrac = h.buffs.shield.pool / math.max(1, h.maxHp)
    end
    uiBar(hy.x, hy.y, hy.w, hy.h, hpFrac, hpCol, {
        lag = hpLag, text = string.format("%d / %d", math.max(0, math.floor(h.hp)), math.floor(h.maxHp)),
        textSize = 11, ticks = 2, shield = shieldFrac,
    })
    local my = L.mana
    if (h.maxMana or 0) > 0 then
        uiBar(my.x, my.y, my.w, my.h, (h.mana or 0) / math.max(1, h.maxMana), C_MANA,
              { text = string.format("%d / %d", math.max(0, math.floor(h.mana)), math.floor(h.maxMana)), textSize = 10 })
    else
        rrect(my.x, my.y, my.w, my.h, 5, 0.035, 0.04, 0.055, 0.92)
        rrectLine(my.x, my.y, my.w, my.h, 5, 1, 0.55, 0.52, 0.42, 0.45)
        textC("无消耗", my.x + my.w * 0.5, my.y + my.h * 0.5 + 0.5, 9, 0.65, 0.66, 0.64, 0.9)
    end

    -- 技能槽 QWER
    local keys = { "Q", "W", "E", "R" }
    for i = 1, 4 do
        local slotR = L.abilities[i]
        local x, y, sw, sh = slotR.x, slotR.y, slotR.w, slotR.h
        local ab = h.abilities[i]
        local rank = (h.ranks and h.ranks[i]) or 0
        local cd = (h.cds and h.cds[i]) or 0
        local cost = (ab and ab.cost) or 0
        local ready = rank > 0 and cd <= 0 and (h.mana or 0) >= cost and not h.dead
        local accent = ready and C_GOLD_HI or { 0.40, 0.40, 0.44 }
        if rank == 0 then accent = { 0.34, 0.34, 0.38 } end
        rrect(x - 1, y - 1, sw + 2, sh + 2, 9, 0, 0, 0, 0.55)
        rrect(x, y, sw, sh, 8, 0.055, 0.07, 0.10, 0.96)
        if ab ~= nil and ab.icon and ab.icon ~= "" then
            uiSprite(ab.icon, x + 2, y + 2, sw - 4, sh - 4,
                     { radius = 7, alpha = rank > 0 and 1 or 0.44 })
        elseif ab ~= nil then
            textC(keys[i], x + sw * 0.5, y + sh * 0.5, 18, 0.9, 0.9, 0.85, rank > 0 and 1 or 0.4)
        end
        if rank == 0 then
            rrect(x + 2, y + 2, sw - 4, sh - 4, 7, 0.02, 0.025, 0.035, 0.28)
        end
        if (h.skillPoints or 0) > 0 and rank < RANK_MAX[i] then
            local pulse = 0.55 + 0.45 * math.sin(elapsed * 6)
            rrectLine(x - 3, y - 3, sw + 6, sh + 6, 10, 2.2, 0.72, 0.95, 1.0, 0.35 + 0.55 * pulse)
        end
        rrectLine(x, y, sw, sh, 8, ready and 2.2 or 1.5, accent[1], accent[2], accent[3], ready and 1 or 0.75)
        -- key label
        rrect(x + 3, y + 3, 16, 13, 4, 0.02, 0.025, 0.035, 0.78)
        textC(keys[i], x + 11, y + 9.5, 10, 0.95, 0.93, 0.85, 1, false)
        -- rank pips
        local maxR = RANK_MAX[i]
        for k = 1, maxR do
            local px = x + 7 + (k - 1) * 6
            local py = y + sh - 7
            local on = k <= rank
            DrawCircle(px, py, 2.1, 1.2,
                on and C_GOLD_HI[1] or 0.12, on and C_GOLD_HI[2] or 0.14,
                on and C_GOLD_HI[3] or 0.18, 1, true)
            if on then DrawCircle(px, py, 2.1, 1, 0.25, 0.18, 0.08, 0.9, false) end
        end
        if ab ~= nil and cost > 0 then
            textC(tostring(cost), x + sw - 6, y + sh - 7, 9,
                   (h.mana or 0) >= cost and 0.62 or 1.0,
                   (h.mana or 0) >= cost and 0.82 or 0.36,
                   (h.mana or 0) >= cost and 1.0 or 0.32, 1)
        end
        -- cooldown overlay
        if ab ~= nil and cd > 0 then
            local full = (ab.cd or 6) * (1 - 0.05 * math.max(0, rank - 1))
            local frac = clamp(cd / math.max(0.001, full), 0, 1)
            rrect(x + 2, y + 2, sw - 4, sh - 4, 7, 0.01, 0.015, 0.025, 0.62)
            if rank > 0 then
                uiWedge(x + sw * 0.5, y + sh * 0.5, sw * 0.5 - 2, -90, -90 + 360 * frac,
                        0.01, 0.015, 0.025, 0.42)
            end
            textC(string.format("%.0f", math.ceil(cd)), x + sw * 0.5, y + sh * 0.5 + 0.5, 18,
                  1, 1, 1, 1)
        end
        -- plus button (level-up)
        if (h.skillPoints or 0) > 0 and rank < RANK_MAX[i] then
            local pr = slotR.plus
            local hoverPlus = m ~= nil and pointInRect(m.x, m.y, pr)
            local pulse = 0.6 + 0.4 * math.sin(elapsed * 7)
            rrect(pr.x, pr.y, pr.w, pr.h, 5, 0.36 + 0.16 * pulse, 0.28 + 0.10 * pulse, 0.10, 0.96)
            rrectLine(pr.x, pr.y, pr.w, pr.h, 5, 1.5, 1.0, 0.86, 0.50, 0.95)
            DrawLine(pr.x + pr.w * 0.5 - 4, pr.y + pr.h * 0.5, pr.x + pr.w * 0.5 + 4, pr.y + pr.h * 0.5,
                     2, 1, 0.96, 0.82, 1)
            DrawLine(pr.x + pr.w * 0.5, pr.y + pr.h * 0.5 - 3, pr.x + pr.w * 0.5, pr.y + pr.h * 0.5 + 3,
                     2, 1, 0.96, 0.82, 1)
            if hoverPlus and tip == nil then
                tip = { x = x - 30, y = math.max(8, y - 76),
                        title = "升级 " .. (ab and ab.name or keys[i]),
                        lines = { string.format("技能点 %d · 点击 + 或 Ctrl+%s 升级", h.skillPoints, keys[i]) },
                        accent = C_GOLD_HI, width = 250 }
            end
        end
        if m ~= nil and ab ~= nil and pointInRect(m.x, m.y, slotR) then
            local lines = {}
            lines[#lines + 1] = string.format("等级 %d/%d   冷却 %.0f 秒%s",
                rank, RANK_MAX[i], (ab.cd or 0) * (1 - 0.05 * math.max(0, rank - 1)),
                cost > 0 and ("   消耗 " .. cost .. " 法力") or "")
            local kindMagic = not (ab.type == "melee" or ab.type == "execute")
            local ratio = ab.apRatio or (kindMagic and 0.4 or 0)
            if (ab.dmg or 0) > 0 and rank > 0 then
                local dmg = ab.dmg * (0.6 + 0.4 * rank) + (h.ap or 0) * ratio
                lines[#lines + 1] = string.format("当前伤害 ≈ %.0f", dmg)
            end
            if rank <= 0 then
                lines[#lines + 1] = "尚未学习——按 Ctrl+" .. keys[i] .. " 或点击 + 升级"
            elseif cost > 0 and (h.mana or 0) < cost then
                lines[#lines + 1] = "法力不足"
            end
            if ab.desc and ab.desc ~= "" then
                for _, l in ipairs(wrapText(ab.desc, 28)) do lines[#lines + 1] = l end
            end
            tip = { x = x - 40, y = math.max(8, y - 56 - #lines * 18), title = ab.name or keys[i],
                    lines = lines, accent = C_GOLD_HI, width = 300 }
        end
    end

    -- 被动槽
    do
        local pr = L.passive
        rrect(pr.x - 1, pr.y - 1, pr.w + 2, pr.h + 2, 8, 0, 0, 0, 0.5)
        rrect(pr.x, pr.y, pr.w, pr.h, 7, 0.055, 0.07, 0.10, 0.96)
        local p = h.passive
        if p ~= nil and p.icon and p.icon ~= "" then
            uiSprite(p.icon, pr.x + 2, pr.y + 2, pr.w - 4, pr.h - 4, { radius = 6 })
        else
            textC("P", pr.x + pr.w * 0.5, pr.y + pr.h * 0.5, 13, 0.85, 0.85, 0.78, 1)
        end
        rrectLine(pr.x, pr.y, pr.w, pr.h, 7, 1.5, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.82)
        if m ~= nil and p ~= nil and pointInRect(m.x, m.y, pr) then
            local lines = {}
            if p.desc and p.desc ~= "" then
                for _, l in ipairs(wrapText(p.desc, 28)) do lines[#lines + 1] = l end
            end
            tip = { x = pr.x - 40, y = math.max(8, pr.y - 62 - #lines * 18),
                    title = "被动 · " .. (p.name or ""), lines = lines, accent = C_GOLD, width = 280 }
        end
    end

    -- 召唤师技能 D/F
    for i = 1, 2 do
        local def = SUMMONERS[i]
        local sm = h.summoners and h.summoners[i]
        local sr = L.summoners[i]
        local cd = sm and sm.cd or 0
        local ready = cd <= 0 and not h.dead
        rrect(sr.x - 1, sr.y - 1, sr.w + 2, sr.h + 2, 7, 0, 0, 0, 0.5)
        rrect(sr.x, sr.y, sr.w, sr.h, 6, 0.05, 0.06, 0.09, 0.96)
        if def and def.icon then
            uiSprite(def.icon, sr.x + 2, sr.y + 2, sr.w - 4, sr.h - 4,
                     { radius = 5, alpha = ready and 1 or 0.55 })
        end
        rrectLine(sr.x, sr.y, sr.w, sr.h, 6, 1.5,
                  ready and C_GOLD_HI[1] or 0.38, ready and C_GOLD_HI[2] or 0.38,
                  ready and C_GOLD_HI[3] or 0.42, ready and 1 or 0.75)
        rrect(sr.x + 2, sr.y + 2, 12, 11, 3, 0.02, 0.025, 0.035, 0.8)
        textC(def and def.key or "?", sr.x + 8, sr.y + 7.5, 9, 0.95, 0.93, 0.85, 1, false)
        if cd > 0 then
            rrect(sr.x + 2, sr.y + 2, sr.w - 4, sr.h - 4, 5, 0.01, 0.015, 0.025, 0.62)
            textC(string.format("%.0f", math.ceil(cd)), sr.x + sr.w * 0.5, sr.y + sr.h * 0.5 + 0.5,
                  12, 1, 1, 1, 1)
        end
        if m ~= nil and def and pointInRect(m.x, m.y, sr) then
            local lines = { cd > 0 and string.format("冷却 %.0f 秒", cd) or "已就绪", "按键 " .. def.key }
            for _, l in ipairs(wrapText(def.desc, 26)) do lines[#lines + 1] = l end
            tip = { x = sr.x - 110, y = math.max(8, sr.y - 86), title = def.name,
                    lines = lines, accent = C_GOLD_HI, width = 260 }
        end
    end

    -- 装备栏（2x3）
    for i = 1, 6 do
        local ir = L.items[i]
        local iid = h.items[i]
        local it = iid ~= nil and ITEMS[iid] or nil
        rrect(ir.x, ir.y, ir.w, ir.h, 7, it and 0.05 or 0.075, it and 0.06 or 0.09,
              it and 0.09 or 0.12, 0.95)
        if it ~= nil then
            if it.icon and it.icon ~= "" then
                uiSprite(it.icon, ir.x + 2, ir.y + 2, ir.w - 4, ir.h - 4, { radius = 5 })
            end
            rrectLine(ir.x, ir.y, ir.w, ir.h, 7, 1.5, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.85)
            if m ~= nil and pointInRect(m.x, m.y, ir) then
                local stats = itemStatsLines(it)
                local lines = { string.format("价值 %d 金币", it.price or 0) }
                if #stats > 0 then lines[#lines + 1] = table.concat(stats, "  ") end
                for _, l in ipairs(wrapText(it.plain or "", 28)) do lines[#lines + 1] = l end
                tip = { x = ir.x + 40, y = math.max(8, ir.y - 66 - #lines * 18),
                        title = it.name or "", lines = lines, accent = C_GOLD, width = 280 }
            end
        else
            rrectLine(ir.x, ir.y, ir.w, ir.h, 7, 1, 0.55, 0.52, 0.42, 0.58)
            DrawLine(ir.x + ir.w * 0.5 - 4, ir.y + ir.h * 0.5,
                     ir.x + ir.w * 0.5 + 4, ir.y + ir.h * 0.5, 1, 0.55, 0.52, 0.42, 0.45)
            DrawLine(ir.x + ir.w * 0.5, ir.y + ir.h * 0.5 - 4,
                     ir.x + ir.w * 0.5, ir.y + ir.h * 0.5 + 4, 1, 0.55, 0.52, 0.42, 0.45)
        end
    end

    -- 右侧信息：金币 / 补刀 / KDA / 属性
    local ix = cx + 198
    local gy = vh - 92
    DrawCircle(ix + 9, gy, 9, 1.5, 0.96, 0.78, 0.30, 1, true)
    DrawCircle(ix + 9, gy, 9, 1.2, 0.35, 0.24, 0.06, 0.9, false)
    textC("G", ix + 9, gy + 0.5, 10, 0.25, 0.16, 0.04, 1, false)
    textL(tostring(math.floor(h.gold or 0)), ix + 22, gy, 17, 1.0, 0.86, 0.42, 1)
    textL(string.format("补刀 %d   击杀/死亡 %d/%d", h.cs or 0, h.kills or 0, h.deaths or 0),
          ix, vh - 68, 11, 0.88, 0.88, 0.84, 1)
    if (h.streak or 0) > 1 then
        textL("连杀 x" .. tostring(h.streak), ix + 190, vh - 68, 11, 1.0, 0.72, 0.36, 1)
    end
    textL(string.format("攻击 %d  法强 %d", math.floor(h.ad or 0), math.floor(h.ap or 0)),
          ix, vh - 50, 10, 0.76, 0.78, 0.76, 1, false)
    textL(string.format("护甲 %d  魔抗 %d  移速 %.0f", math.floor(h.armor or 0), math.floor(h.mr or 0),
          (h.speed or 0) / 0.015), ix, vh - 34, 10, 0.76, 0.78, 0.76, 1, false)

    -- Buff 行 + 技能点提示
    drawBuffRow(h, cx - 276, vh - 144)
    if (h.skillPoints or 0) > 0 then
        local msg = string.format("技能点 %d 可用 · Ctrl+Q/W/E/R 或点击 + 升级", h.skillPoints)
        local pulse = 0.55 + 0.45 * math.sin(elapsed * 6)
        local bw = 340
        rrect(cx - bw * 0.5, vh - 144, bw, 24, 12, 0.18, 0.14, 0.05, 0.86)
        rrectLine(cx - bw * 0.5, vh - 144, bw, 24, 12, 1.5, 1.0, 0.84, 0.42, 0.5 + 0.45 * pulse)
        textC(msg, cx, vh - 132, 12, 1.0, 0.90, 0.56, 1)
    end

    -- 回城读条
    if (h.channel or 0) > 0 then
        local w, hh = 320, 42
        local rx, ry = cx - w * 0.5, vh - 196
        uiPanel(rx, ry, w, hh, { radius = 10, accent = C_BLUE, corners = false,
            glow = 0.35 + 0.35 * math.sin(elapsed * 6) })
        textC("回城中…", cx, ry + 14, 13, 0.88, 0.95, 1, 1)
        uiBar(rx + 16, ry + 25, w - 32, 8, clamp(1 - h.channel / 1.4, 0, 1),
              { 0.32, 0.62, 1.0 }, {})
    end

    if tip ~= nil then
        drawTooltip(tip.x, tip.y, tip.title, tip.lines, tip.accent, tip.width)
    end

    -- 死亡倒计时（LoL 式灰暗+大字）
    if h.dead then
        -- note: drawn below the world HUD so announcements stay readable
        gradRect(0, 0, vw, vh, { 0.02, 0.025, 0.035, 0.55 }, { 0.005, 0.008, 0.012, 0.72 }, false)
        DrawRect(0, 0, vw, 70, 0.02, 0.01, 0.01, 0.45)
        DrawRect(0, vh - 70, vw, 70, 0.02, 0.01, 0.01, 0.45)
        textC("你已阵亡", cx, vh * 0.5 - 52, 30, 0.96, 0.80, 0.62, 1)
        textC(string.format("%.0f", math.max(0, h.dying or 0)), cx, vh * 0.5 + 4, 52, 1.0, 0.92, 0.72, 1)
        textC("秒后复活", cx, vh * 0.5 + 46, 14, 0.84, 0.84, 0.82, 1, false)
    end
end

function drawMinimap(vw, vh)
    local mx, my, w, h = minimapRect(vw, vh)
    uiPanel(mx - 4, my - 4, w + 8, h + 8, { radius = 12, accent = C_GOLD, alpha = 0.95, corners = false })
    uiSprite(MINIMAP_IMG, mx, my, w, h, { radius = 8, alpha = 0.90 })
    rrectLine(mx, my, w, h, 8, 1.5, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.85)
    local rc, rs = math.cos(math.pi * 0.25), math.sin(math.pi * 0.25)
    local function mapX(wx, wz) return mx + w * 0.5 + ((rc * wx + rs * wz) / 140) * (w * 0.42) end
    local function mapY(wx, wz) return my + h * 0.5 - ((-rs * wx + rc * wz) / 140) * (h * 0.42) end
    -- 草丛提示
    for _, b in ipairs(BRUSHES) do
        local bx, by = mapX(b.x, b.z), mapY(b.x, b.z)
        DrawCircle(bx, by, b.r * (w * 0.42 / 140), 1, 0.20, 0.62, 0.30, 0.35, true)
    end
    -- 建筑 / 小兵 / 野怪
    for i = 1, #units do
        local u = units[i]
        local visible = not u.hidden or u.team == (playerHero and playerHero.team or BLUE)
        if visible and u.kind ~= "champion" then
            local col = (u.team == 0) and { 0.90, 0.78, 0.24 } or (TEAM_COLOR[u.team] or { 0.85, 0.75, 0.30 })
            local px, py = mapX(u.x, u.z), mapY(u.x, u.z)
            if u.kind == "nexus" then
                if not u.dead then
                    DrawCircle(px, py, 6, 2, col[1], col[2], col[3], 1, false)
                    DrawCircle(px, py, 2.5, 2, col[1], col[2], col[3], 1, true)
                else
                    DrawCircle(px, py, 5, 1.5, 0.4, 0.4, 0.42, 0.8, false)
                end
            elseif u.kind == "tower" or u.kind == "inhibitor" then
                local sz = (u.kind == "tower") and 4 or 5
                if u.dead then
                    DrawRect(px - sz * 0.5, py - sz * 0.5, sz, sz, 0.35, 0.35, 0.38, 0.65)
                else
                    DrawRect(px - sz * 0.5, py - sz * 0.5, sz, sz, col[1], col[2], col[3], 1)
                    DrawRectOutline(px - sz * 0.5 - 1, py - sz * 0.5 - 1, sz + 2, sz + 2, 1, 0, 0, 0, 0.5)
                end
            elseif not u.dead then
                if u.kind == "minion" then
                    DrawRect(px - 1.2, py - 1.2, 2.4, 2.4, col[1], col[2], col[3], 0.9)
                elseif u.kind == "neutral" then
                    if u.campKey == "dragon" or u.campKey == "baron" then
                        local c2 = (u.campKey == "dragon") and { 1.0, 0.55, 0.2 } or { 0.75, 0.45, 1.0 }
                        DrawCircle(px, py, 4.5, 1.5, c2[1], c2[2], c2[3], 1, false)
                        DrawCircle(px, py, 1.8, 1, c2[1], c2[2], c2[3], 1, true)
                    else
                        DrawCircle(px, py, 2.2, 1, 0.85, 0.78, 0.4, 0.85, false)
                    end
                end
            end
        end
    end
    -- 英雄头像（最上层）
    for i = 1, #units do
        local u = units[i]
        if u.kind == "champion" and not u.dead and not u.hidden then
            local px, py = mapX(u.x, u.z), mapY(u.x, u.z)
            local col = (u == playerHero) and C_GREEN or (TEAM_COLOR[u.team] or C_BLUE)
            local sz = (u == playerHero) and 22 or 18
            if hasFn("DrawSpriteCircle") and u.portrait and u.portrait ~= "" then
                DrawSpriteCircle(u.portrait, px - sz * 0.5, py - sz * 0.5, sz, sz, 1, 1, 1, 1)
            else
                DrawCircle(px, py, sz * 0.5, 1, col[1], col[2], col[3], 1, true)
            end
            DrawCircle(px, py, sz * 0.5 + 1.2, 1.8, col[1], col[2], col[3], 1, false)
            if u == playerHero then
                DrawCircle(px, py, sz * 0.5 + 3.5, 1.5, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 0.95, false)
            end
        end
    end
    -- 巨龙 / 男爵：存活时脉冲光圈，阵亡后显示刷新倒计时
    for _, obj in ipairs(objectiveStatus()) do
        local px, py = mapX(obj.x, obj.z), mapY(obj.x, obj.z)
        local accent = (obj.key == "dragon") and { 1.0, 0.58, 0.22 } or { 0.78, 0.48, 1.0 }
        if obj.alive then
            local pulse = 5.5 + 1.8 * math.sin(elapsed * 4)
            DrawCircle(px, py, pulse, 1.2, accent[1], accent[2], accent[3], 0.70, false)
        else
            local lbl = objectiveTimeText(obj.t)
            local cx, cy = clamp(px, mx + 24, mx + w - 24), clamp(py, my + 12, my + h - 12)
            rrect(cx - 22, cy - 9, 44, 16, 5, 0.035, 0.04, 0.06, 0.90)
            rrectLine(cx - 22, cy - 9, 44, 16, 5, 1, accent[1], accent[2], accent[3], 0.85)
            textC(lbl, cx, cy, 9, accent[1] * 0.6 + 0.4, accent[2] * 0.6 + 0.4,
                  accent[3] * 0.6 + 0.4, 1, false)
        end
    end
    -- 信号
    for i = 1, #pings do
        local p = pings[i]
        local age = elapsed - p.t
        if age < 8 then
            local col = TEAM_COLOR[p.team] or { 1.0, 0.8, 0.3 }
            local px, py = mapX(p.x, p.z), mapY(p.x, p.z)
            local pulse = 7 + math.sin(elapsed * 10) * 3.5
            DrawCircle(px, py, pulse, 2.0, col[1], col[2], col[3], math.min(1, 2 - age / 4))
            DrawCircle(px, py, pulse * 0.5, 1.5, 1.0, 0.85, 0.3, 0.95, false)
            if age < 3 then
                local cx, cy = clamp(px, mx + 10, mx + w - 10), clamp(py - 18, my + 10, my + h - 10)
                rrect(cx - 8, cy - 8, 16, 15, 4, 0.04, 0.05, 0.08, 0.90)
                rrectLine(cx - 8, cy - 8, 16, 15, 4, 1, col[1], col[2], col[3], 0.9)
                textC("!", cx, cy - 0.5, 11, 1.0, 0.9, 0.45, 1, false)
            end
        end
    end
    -- 相机视野框
    do
        local cyaw, syaw = math.cos(CAM.yaw), math.sin(CAM.yaw)
        local rxv, rzv = -cyaw, syaw
        local uxv, uzv = syaw, cyaw
        local hw, hh = CAM.dist * 1.55, CAM.dist * 0.95
        local corners = {
            { camFocusX + rxv * hw + uxv * hh, camFocusZ + rzv * hw + uzv * hh },
            { camFocusX - rxv * hw + uxv * hh, camFocusZ - rzv * hw + uzv * hh },
            { camFocusX - rxv * hw - uxv * hh, camFocusZ - rzv * hw - uzv * hh },
            { camFocusX + rxv * hw - uxv * hh, camFocusZ + rzv * hw - uzv * hh },
        }
        local pts = {}
        for k = 1, 4 do
            pts[k] = {
                clamp(mapX(corners[k][1], corners[k][2]), mx, mx + w),
                clamp(mapY(corners[k][1], corners[k][2]), my, my + h),
            }
        end
        for k = 1, 4 do
            local n = (k % 4) + 1
            DrawLine(pts[k][1], pts[k][2], pts[n][1], pts[n][2], 1.2, 0.95, 0.95, 0.90, 0.55)
        end
    end
end

-- 击杀播报（右上，LoL 风格带头像的横条）
function drawKillFeed(vw)
    local vp = GetViewportSize()
    vw = vw or ((vp and vp.w) or VW)
    local y = 12
    local w = 318
    local x = vw - w - 12
    local count = 0
    for i = #killFeed, 1, -1 do
        local f = killFeed[i]
        local age = elapsed - f.t
        if age < 6 and count < 5 then
            local a = math.min(1, (6 - age) / 0.5, age / 0.12 + 0.01)
            local col = f.col or { 0.8, 0.8, 0.8 }
            local slide = (1 - clamp(age * 8, 0, 1)) * 26
            local rx = x + slide
            rrect(rx + 1, y + 2, w, 26, 8, 0, 0, 0, 0.35 * a)
            rrect(rx, y, w, 26, 8, 0.04, 0.05, 0.075, 0.82 * a)
            rrectLine(rx, y, w, 26, 8, 1.2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.65 * a)
            rrect(rx, y + 4, 3, 18, 1.5, col[1], col[2], col[3], 0.95 * a)
            local kp, vp2 = nil, nil
            for key, st in pairs(ROSTER) do
                if st.chinese == f.killer then kp = st.portrait end
                if st.chinese == f.victim then vp2 = st.portrait end
            end
            local tx = rx + 10
            if kp ~= nil and hasFn("DrawSpriteCircle") then
                DrawSpriteCircle(kp, tx, y + 4, 18, 18, 1, 1, 1, a)
                tx = tx + 22
            end
            local verb = f.verb or (f.notice and "摧毁了" or "击杀了")
            local text = string.format("%s  %s  %s", f.killer or "?", verb, f.victim or "?")
            local r, g, b = col[1] * 0.55 + 0.45, col[2] * 0.55 + 0.45, col[3] * 0.55 + 0.45
            textC(text, rx + w * 0.5 + (kp and 8 or 0) - (vp2 and 8 or 0), y + 13.5, 11, r, g, b, a)
            if vp2 ~= nil and hasFn("DrawSpriteCircle") then
                DrawSpriteCircle(vp2, rx + w - 26, y + 4, 18, 18, 1, 1, 1, a)
            end
            y = y + 30
            count = count + 1
        end
    end
end

-- 中央大播报
function drawAnnouncement(vw, vh)
    if announcement == nil then return end
    local a = announcement
    local life = math.max(0.01, a.life or 3)
    local alpha = clamp(math.min(a.t / 0.4, (life - a.t) / 0.18 + 0.01), 0, 1)
    local cx, cy = vw * 0.5, 112
    local accent = C_GOLD_HI
    if a.kind == "bad" or a.kind == "death" then accent = C_RED
    elseif a.kind == "heal" or a.kind == "good" then accent = { 0.55, 0.92, 0.62 }
    elseif a.kind == "firstblood" then accent = { 1.0, 0.82, 0.42 }
    elseif a.kind == "kill" then accent = { 0.74, 0.88, 1.0 } end
    local titleSize = (a.kind == "firstblood") and 29 or 23
    local pw, ph = 520, 64
    local slide = (1 - clamp((life - a.t) / 0.28, 0, 1)) * 14
    local py = cy - ph * 0.5 - slide
    DrawLine(cx - pw * 0.5 - 76, cy, cx - pw * 0.5 + 8, cy, 2, accent[1], accent[2], accent[3], 0.55 * alpha)
    DrawLine(cx + pw * 0.5 - 8, cy, cx + pw * 0.5 + 76, cy, 2, accent[1], accent[2], accent[3], 0.55 * alpha)
    DrawCircle(cx - pw * 0.5 - 78, cy, 3, 1.5, accent[1], accent[2], accent[3], 0.75 * alpha, true)
    DrawCircle(cx + pw * 0.5 + 78, cy, 3, 1.5, accent[1], accent[2], accent[3], 0.75 * alpha, true)
    gradRect(cx - pw * 0.5, py, pw, ph,
             { 0.04, 0.05, 0.08, 0.82 * alpha }, { 0.04, 0.05, 0.08, 0.34 * alpha }, false)
    rrectLine(cx - pw * 0.5, py, pw, ph, 8, 1.5, accent[1], accent[2], accent[3], 0.86 * alpha)
    DrawLine(cx - pw * 0.5 + 18, py + 2, cx + pw * 0.5 - 18, py + 2, 1,
             accent[1], accent[2], accent[3], 0.5 * alpha)
    textC(a.title or "", cx, py + 23, titleSize, accent[1], accent[2], accent[3], alpha)
    if (a.sub or "") ~= "" then
        textC(a.sub, cx, py + 49, 13, 0.92, 0.92, 0.88, alpha)
    end
end

function drawScoreboard()
    if not ActionDown("scoreboard") then return end
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    DrawRect(0, 0, vw, vh, 0.015, 0.02, 0.035, 0.58)
    local pw, ph = 900, 360
    local px, py = math.floor((vw - pw) * 0.5), math.floor((vh - ph) * 0.5)
    uiPanel(px, py, pw, ph, { radius = 14, accent = C_GOLD, alpha = 0.97 })
    textC("对局信息", vw * 0.5, py + 24, 20, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 1)
    textC(string.format("%02d:%02d   ·   蓝方 %d  -  %d 红方", math.floor(elapsed / 60),
          math.floor(elapsed) % 60, kills[BLUE] or 0, kills[RED] or 0),
          vw * 0.5, py + 48, 12, 0.78, 0.80, 0.76, 1, false)
    local colX = { hero = px + 28, kda = px + 360, cs = px + 470, gold = px + 560,
                   dmg = px + 660, items = px + 762 }
    local headers = { { "英雄", colX.hero }, { "KDA", colX.kda }, { "补刀", colX.cs },
                      { "金币", colX.gold }, { "伤害", colX.dmg }, { "装备", colX.items } }
    for _, hd in ipairs(headers) do
        textL(hd[1], hd[2], py + 78, 12, 0.70, 0.68, 0.58, 1, false)
    end
    DrawLine(px + 20, py + 90, px + pw - 20, py + 90, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.35)
    local rows = { { hero = playerHero, team = BLUE, label = "蓝方" },
                   { hero = enemyHero, team = RED, label = "红方" } }
    for i, r in ipairs(rows) do
        local h = r.hero
        if h ~= nil then
            local y = py + 102 + (i - 1) * 108
            local tc = TEAM_COLOR[r.team]
            local mine = (h == playerHero)
            rrect(px + 18, y, pw - 36, 96, 9, mine and 0.10 or 0.055, mine and 0.11 or 0.06,
                  mine and 0.12 or 0.075, 0.92)
            rrectLine(px + 18, y, pw - 36, 96, 9, 1.5, tc[1], tc[2], tc[3], mine and 0.85 or 0.45)
            rrect(px + 18, y + 8, 4, 80, 2, tc[1], tc[2], tc[3], 0.95)
            local pxx, pyy, ps = px + 30, y + 12, 72
            if h.portrait and h.portrait ~= "" then
                uiSprite(h.portrait, pxx, pyy, ps, ps, { circle = true, border = 2.5, borderColor = tc })
            else
                DrawCircle(pxx + ps * 0.5, pyy + ps * 0.5, ps * 0.5, 2, tc[1], tc[2], tc[3], 1, true)
            end
            local nx = px + 116
            textL(string.format("%s  Lv.%d", h.name or "?", h.level or 1), nx, y + 23, 17, 0.98, 0.94, 0.84, 1)
            local status = h.dead and string.format("复活中 %.0fs", math.max(0, h.dying or 0)) or "存活"
            textL(string.format("%s · %s", r.label, status), nx, y + 44, 11,
                  h.dead and 1.0 or 0.72, h.dead and 0.45 or 0.78, h.dead and 0.38 or 0.72, 1, false)
            local role = (ROSTER[h.key] and ROSTER[h.key].role) or ""
            textL(string.format("%s%s", h.title or "", role ~= "" and (" · " .. role) or ""),
                  nx, y + 64, 11, 0.70, 0.72, 0.70, 1, false)
            textL(string.format("%d / %d / %d", h.kills or 0, h.deaths or 0, 0), colX.kda, y + 46, 17,
                  0.95, 0.88, 0.66, 1)
            textL(tostring(h.cs or 0), colX.cs, y + 46, 17, 0.90, 0.90, 0.86, 1)
            textL(tostring(math.floor(h.gold or 0)), colX.gold, y + 46, 16, 1.0, 0.86, 0.42, 1)
            textL(tostring(math.floor(h.damageDealt or 0)), colX.dmg, y + 46, 15, 1.0, 0.66, 0.42, 1)
            for k = 1, 6 do
                local ix2 = colX.items + (k - 1) * 21
                local iid = h.items[k]
                local it = iid and ITEMS[iid] or nil
                rrect(ix2, y + 26, 19, 19, 4, 0.035, 0.045, 0.065, 0.9)
                if it and it.icon and it.icon ~= "" then
                    uiSprite(it.icon, ix2 + 1, y + 27, 17, 17, { radius = 3 })
                end
                rrectLine(ix2, y + 26, 19, 19, 4, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.55)
            end
            textL(string.format("攻击 %d  法强 %d  护甲 %d  魔抗 %d  移速 %.0f",
                    math.floor(h.ad or 0), math.floor(h.ap or 0), math.floor(h.armor or 0),
                    math.floor(h.mr or 0), (h.speed or 0) / 0.015),
                  nx, y + 82, 10, 0.66, 0.68, 0.66, 1, false)
        end
    end
    do
        local parts = {}
        for _, obj in ipairs(objectiveStatus()) do
            local kills = objectiveKills[obj.key] or {}
            local st = obj.alive and "已刷新" or ("下次 " .. objectiveTimeText(obj.t))
            parts[#parts + 1] = string.format("%s  蓝%d : %d红  %s",
                (obj.key == "dragon") and "巨龙" or "男爵",
                kills[BLUE] or 0, kills[RED] or 0, st)
        end
        if towerKills ~= nil then
            table.insert(parts, 1, string.format("防御塔  蓝%d : %d红",
                towerKills[BLUE] or 0, towerKills[RED] or 0))
        end
        if #parts > 0 then
            DrawLine(px + 20, py + ph - 46, px + pw - 20, py + ph - 46, 1,
                     C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.25)
            textC(table.concat(parts, "        "), vw * 0.5, py + ph - 30, 11,
                  0.88, 0.84, 0.70, 1, false)
        end
    end
    textC("松开 Tab 关闭", vw * 0.5, py + ph - 13, 10, 0.66, 0.68, 0.64, 1, false)
end

function drawShop()
    if not shopOpen or playerHero == nil then return end
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local h = playerHero
    local L = shopLayout(vw, vh)
    local m = InputMousePos()
    gradRect(0, 0, vw, vh, { 0.01, 0.015, 0.03, 0.74 }, { 0.01, 0.02, 0.04, 0.60 }, false)
    uiPanel(L.x, L.y, L.w, L.h, { radius = 14, accent = C_GOLD, alpha = 0.98,
        body = { 0.035, 0.05, 0.075, 0.97 } })
    textL("装备商店", L.x + 24, L.y + 27, 20, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 1)
    textL("左键购买 / 详情按钮购买 · 右键出售已购装备 · P / Esc 关闭",
          L.x + 132, L.y + 29, 11, 0.68, 0.70, 0.68, 1, false)
    local gx = L.x + L.w - 150
    DrawCircle(gx, L.y + 26, 9, 1.5, 0.96, 0.78, 0.30, 1, true)
    textC("G", gx, L.y + 26.5, 10, 0.25, 0.16, 0.04, 1, false)
    textL(tostring(math.floor(h.gold or 0)), gx + 14, L.y + 26, 18, 1.0, 0.86, 0.42, 1)
    local hovX = m ~= nil and pointInRect(m.x, m.y, L.close)
    rrect(L.close.x, L.close.y, L.close.w, L.close.h, 6, hovX and 0.28 or 0.08,
          hovX and 0.10 or 0.09, 0.10, 0.95)
    rrectLine(L.close.x, L.close.y, L.close.w, L.close.h, 6, 1.2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.75)
    textC("X", L.close.x + L.close.w * 0.5, L.close.y + L.close.h * 0.5 + 0.5, 13, 0.95, 0.9, 0.8, 1, false)
    DrawLine(L.x + 20, L.y + 48, L.x + L.w - 20, L.y + 48, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.30)
    -- 分类页签
    for _, tab in ipairs(L.tabs) do
        local active = (shopFilter == tab.id)
        local hov = m ~= nil and pointInRect(m.x, m.y, tab)
        local tc = active and C_GOLD_HI or { 0.55, 0.60, 0.68 }
        rrect(tab.x, tab.y, tab.w, tab.h, 6,
              active and 0.20 or (hov and 0.12 or 0.07), active and 0.17 or (hov and 0.13 or 0.08),
              active and 0.09 or 0.11, 0.95)
        rrectLine(tab.x, tab.y, tab.w, tab.h, 6, active and 1.6 or 1, tc[1], tc[2], tc[3],
                  active and 0.95 or 0.55)
        textC(tab.name, tab.x + tab.w * 0.5, tab.y + tab.h * 0.5 + 0.5, 13, tc[1], tc[2], tc[3], 1)
    end
    -- 商品网格
    local ids = shopItemsForFilter()
    for i, iid in ipairs(ids) do
        local it = ITEMS[iid]
        if it ~= nil then
            local c = (i - 1) % L.cols
            local r = math.floor((i - 1) / L.cols)
            local x = L.gridX + c * (L.cell + L.gap)
            local y = L.gridY + r * (L.cell + L.gap)
            local hov = m ~= nil and pointInRect(m.x, m.y, { x = x, y = y, w = L.cell, h = L.cell })
            local afford = (h.gold or 0) >= (it.price or 0)
            local owned = false
            for _, oid in ipairs(h.items) do if oid == iid then owned = true; break end end
            rrect(x, y, L.cell, L.cell, 7, hov and 0.13 or 0.06, hov and 0.14 or 0.075,
                  hov and 0.13 or 0.10, 0.96)
            if it.icon and it.icon ~= "" then
                uiSprite(it.icon, x + 3, y + 3, L.cell - 6, L.cell - 6,
                         { radius = 5, alpha = owned and 0.55 or 1 })
            end
            rrectLine(x, y, L.cell, L.cell, 7, hov and 2 or 1.3,
                      (afford and not owned) and C_GOLD_HI[1] or 0.45,
                      (afford and not owned) and C_GOLD_HI[2] or 0.45,
                      (afford and not owned) and C_GOLD_HI[3] or 0.48, hov and 1 or 0.8)
            rrect(x + 3, y + L.cell - 19, L.cell - 6, 16, 4, 0.02, 0.025, 0.04, 0.78)
            textC(tostring(it.price or 0), x + L.cell * 0.5, y + L.cell - 11, 11,
                  afford and 1.0 or 1.0, afford and 0.86 or 0.38, afford and 0.42 or 0.32, 1)
            if owned then
                rrect(x + L.cell - 21, y + 4, 17, 14, 4, 0.15, 0.45, 0.25, 0.92)
                textC("已", x + L.cell - 12.5, y + 11, 9, 0.85, 1.0, 0.85, 1, false)
            end
            if shopFilter == "rec" and not owned then
                rrect(x + 4, y + 4, 30, 14, 4, 0.16, 0.36, 0.56, 0.92)
                textC("推荐", x + 19, y + 11, 8, 0.88, 0.96, 1.0, 1, false)
            end
        end
    end
    -- 右侧详情
    local d = L.detail
    uiPanel(d.x, d.y, d.w, d.h, { radius = 10, accent = C_GOLD, alpha = 0.88, corners = false })
    local showIt = (shopHoverId ~= nil and ITEMS[shopHoverId]) or
        ((#ids > 0) and ITEMS[ids[1]] or nil)
    if showIt ~= nil then
        local ix = d.x + 16
        if showIt.icon and showIt.icon ~= "" then
            uiSprite(showIt.icon, ix, d.y + 16, 64, 64, { radius = 8, border = 2, borderColor = C_GOLD })
        end
        textL(showIt.name or "", ix + 76, d.y + 30, 17, 1.0, 0.90, 0.62, 1)
        textC(tostring(showIt.price or 0) .. " 金币", ix + 96, d.y + 56, 13, 1.0, 0.84, 0.40, 1)
        -- 购买按钮（购买当前悬停/详情展示的物品）
        local bb = L.buyBtn
        local hovB = m ~= nil and pointInRect(m.x, m.y, bb)
        local affordB = (h.gold or 0) >= (showIt.price or 0) and #h.items < 6
        rrect(bb.x, bb.y, bb.w, bb.h, 7, hovB and 0.30 or 0.18, hovB and 0.24 or 0.14,
              hovB and 0.10 or 0.06, 0.96)
        rrectLine(bb.x, bb.y, bb.w, bb.h, 7, 1.4,
                  affordB and C_GOLD_HI[1] or 0.5, affordB and C_GOLD_HI[2] or 0.48,
                  affordB and C_GOLD_HI[3] or 0.42, 0.92)
        textC("购买", bb.x + bb.w * 0.5, bb.y + bb.h * 0.5 + 0.5, 12,
              affordB and 1.0 or 0.72, affordB and 0.92 or 0.68, affordB and 0.62 or 0.62, 1, false)
        DrawLine(d.x + 14, d.y + 90, d.x + d.w - 14, d.y + 90, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.28)
        local yy = d.y + 106
        local stats = itemStatsLines(showIt)
        for _, sl in ipairs(stats) do
            textL("· " .. sl, d.x + 16, yy, 12, 0.62, 0.88, 1.0, 1, false)
            yy = yy + 18
        end
        if #stats > 0 then yy = yy + 4 end
        for _, l in ipairs(wrapText(showIt.plain or "", 20)) do
            textL(l, d.x + 16, yy, 12, 0.82, 0.84, 0.82, 1, false)
            yy = yy + 18
        end
        textL("已购装备（右键出售）", d.x + 14, L.owned[1].y - 14, 12,
              C_GOLD[1], C_GOLD[2], C_GOLD[3], 1)
        for i = 1, 6 do
            local orr = L.owned[i]
            local iid = h.items[i]
            local it = iid and ITEMS[iid] or nil
            rrect(orr.x, orr.y, orr.w, orr.h, 6, 0.045, 0.055, 0.08, 0.95)
            if it and it.icon and it.icon ~= "" then
                uiSprite(it.icon, orr.x + 2, orr.y + 2, orr.w - 4, orr.h - 4, { radius = 5 })
            end
            rrectLine(orr.x, orr.y, orr.w, orr.h, 6, it and 1.5 or 1,
                      it and C_GOLD[1] or 0.38, it and C_GOLD[2] or 0.38, it and C_GOLD[3] or 0.42,
                      it and 0.85 or 0.45)
        end
        local canBuy = (h.gold or 0) >= (showIt.price or 0) and #h.items < 6
        local hint = (#h.items >= 6) and "装备栏已满" or (canBuy and "左键点击或按购买按钮" or "金币不足")
        textC(hint, d.x + d.w * 0.5, L.owned[1].y - 42, 11,
              canBuy and 0.68 or 1.0, canBuy and 0.92 or 0.42, canBuy and 0.70 or 0.34, 1)
    end
end

function drawSelect()
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local L = selectLayout(vw, vh)
    local m = InputMousePos()
    DrawSprite(UI_BG, 0, 0, vw, vh, 1, 1, 1, 1)
    gradRect(0, 0, vw, vh, { 0.015, 0.025, 0.05, 0.86 }, { 0.01, 0.015, 0.03, 0.94 }, false)
    gradRect(0, 0, vw, 110, { 0.02, 0.03, 0.06, 0.95 }, { 0.02, 0.03, 0.06, 0 }, false)
    DrawLine(0, 96, vw, 96, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.65)
    textL("CHAMPION SELECT", 44, 32, 12, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.9)
    textL("选择你的英雄", 44, 60, 28, 0.98, 0.94, 0.82, 1)
    local remain = math.max(0, math.ceil(8.0 - selectTime))
    textC(string.format("锁定倒计时  %d", remain), vw * 0.5, 40, 16,
          remain <= 3 and 1.0 or C_GOLD_HI[1], remain <= 3 and 0.42 or C_GOLD_HI[2],
          remain <= 3 and 0.34 or C_GOLD_HI[3], 1)
    textC("鼠标悬停选择 · 方向键切换 · Enter / Q 确认 · R 随机", vw * 0.5, 68, 12, 0.74, 0.78, 0.82, 1, false)
    for i = 1, L.n do
        local name = SELECT[i]
        local d = CHAMP_DATA[name]
        local r = math.floor((i - 1) / L.cols)
        local c = (i - 1) % L.cols
        local x = L.ox + c * (L.cell + L.gap)
        local y = L.oy + r * (L.cell + L.gap)
        local sel = (i == selectIndex)
        local hov = m ~= nil and m.x >= x and m.x <= x + L.cell and m.y >= y and m.y <= y + L.cell
        local cell = L.cell
        if sel then
            local pulse = 0.55 + 0.45 * math.sin(elapsed * 5)
            rrect(x - 4, y - 4, cell + 8, cell + 28, 12,
                  C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 0.16 + 0.18 * pulse)
        end
        rrect(x - 2, y - 2, cell + 4, cell + 4, 10, 0.03, 0.04, 0.06, 0.96)
        local portrait = d and d.portrait or (ROSTER[name] and ROSTER[name].portrait) or nil
        if portrait and portrait ~= "" then
            uiSprite(portrait, x, y, cell, cell,
                     { radius = 8, alpha = sel and 1 or (hov and 0.95 or 0.72) })
        else
            DrawRect(x, y, cell, cell, 0.12, 0.13, 0.18, 1)
        end
        rrectLine(x, y, cell, cell, 8, sel and 3 or 1.5,
                  sel and C_GOLD_HI[1] or 0.45, sel and C_GOLD_HI[2] or 0.45,
                  sel and C_GOLD_HI[3] or 0.48, sel and 1 or 0.75)
        local cn = (ROSTER[name] and ROSTER[name].chinese) or name
        textC(cn, x + cell * 0.5, y + cell + 11, 12, sel and 1 or 0.86,
              sel and 0.92 or 0.88, sel and 0.72 or 0.82, 1)
    end
    -- AI 对手预览卡（红方）与随机英雄按钮
    do
        local er = L.enemy
        local ename = AI_CHAMP
        local es = ROSTER[ename] or {}
        local ed = CHAMP_DATA[ename] or {}
        rrect(er.x, er.y, er.w, er.h, 10, 0.035, 0.05, 0.075, 0.94)
        rrectLine(er.x, er.y, er.w, er.h, 10, 1.5, C_RED[1], C_RED[2], C_RED[3], 0.72)
        rrect(er.x, er.y + 10, 4, er.h - 20, 2, C_RED[1], C_RED[2], C_RED[3], 0.95)
        local p = es.portrait or ed.portrait
        if p and p ~= "" then
            uiSprite(p, er.x + 16, er.y + 11, 66, 66,
                     { circle = true, border = 2.5, borderColor = C_RED })
        end
        textL("红方 AI 对手", er.x + 94, er.y + 20, 11,
              C_RED[1] * 0.82 + 0.18, C_RED[2] * 0.82 + 0.18, C_RED[3] * 0.82 + 0.18, 1)
        textL(string.format("%s  %s", es.chinese or ename, es.role or ""),
              er.x + 94, er.y + 42, 18, 0.98, 0.94, 0.86, 1)
        textL("对线提示：保持距离躲开关键技能，残血按 B 回城补给。",
              er.x + 94, er.y + 66, 10, 0.72, 0.74, 0.76, 1, false)
        local rb = L.rand
        local hovR = m ~= nil and pointInRect(m.x, m.y, rb)
        rrect(rb.x, rb.y, rb.w, rb.h, 7, hovR and 0.20 or 0.10, hovR and 0.16 or 0.08,
              hovR and 0.08 or 0.05, 0.96)
        rrectLine(rb.x, rb.y, rb.w, rb.h, 7, 1.2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.72)
        textC("随机英雄 (R)", rb.x + rb.w * 0.5, rb.y + rb.h * 0.5 + 0.5, 11, 0.96, 0.90, 0.74, 1)
    end
    local name = SELECT[selectIndex]
    local s = ROSTER[name] or {}
    local d = CHAMP_DATA[name] or {}
    local pv = L.preview
    uiPanel(pv.x, pv.y, pv.w, pv.h, { radius = 14, accent = C_GOLD, alpha = 0.94 })
    local artH = math.min(178, (pv.w - 20) * 0.62, pv.h * 0.38)
    local artPath = "assets/lol/icons/loading/" .. tostring(name) .. ".jpg"
    uiSprite(artPath, pv.x + 10, pv.y + 10, pv.w - 20, artH, { radius = 10 })
    gradRect(pv.x + 12, pv.y + 10 + artH - 76, pv.w - 24, 74,
             { 0.02, 0.03, 0.05, 0 }, { 0.02, 0.03, 0.05, 0.92 }, false)
    local cn = s.chinese or name
    textL(cn, pv.x + 24, pv.y + artH - 18, 26, 0.99, 0.92, 0.72, 1)
    textL((s.title or d.title or "") .. " · " .. (s.role or ""),
          pv.x + 24, pv.y + artH + 2, 13, 0.82, 0.84, 0.86, 1)
    local sx, sy = pv.x + 24, pv.y + artH + 26
    local stats = {
        { "生存", clamp((s.hp or 500) / 700, 0, 1), string.format("%d", s.hp or 0), { 0.30, 0.82, 0.42 } },
        { "伤害", clamp((s.ad or 50) / 72, 0, 1), string.format("%d", s.ad or 0), { 0.96, 0.52, 0.30 } },
        { "法力", clamp((s.mana or 0) / 440, 0, 1), string.format("%d", s.mana or 0), { 0.30, 0.58, 0.98 } },
        { "射程", clamp((s.range or 2) / 10, 0, 1), string.format("%.1f", s.range or 2), { 0.72, 0.60, 0.96 } },
        { "移速", clamp((s.ms or 340) / 360, 0, 1), string.format("%d", s.ms or 340), { 0.94, 0.82, 0.42 } },
    }
    local barW = (pv.w - 70) * 0.5
    for i, st in ipairs(stats) do
        local col = (i - 1) % 2
        local row = math.floor((i - 1) / 2)
        local bx = sx + col * (barW + 22)
        local by = sy + row * 26
        textL(st[1], bx, by + 2, 11, 0.78, 0.80, 0.82, 1, false)
        uiBar(bx + 34, by - 3, barW - 58, 9, st[2], st[4], {})
        textL(st[3], bx + barW - 18, by + 2, 10, 0.86, 0.88, 0.88, 1, false)
    end
    local ay = sy + 76
    local ab = s.abilities or {}
    local iconSz = 36
    local selTip = nil
    local keyNames = { "Q", "W", "E", "R" }
    for i = 1, 4 do
        local a = ab[i]
        local x = pv.x + 24 + (i - 1) * (iconSz + 8)
        rrect(x - 1, ay - 1, iconSz + 2, iconSz + 2, 8, 0.03, 0.04, 0.06, 0.95)
        if a and a.icon and a.icon ~= "" then
            uiSprite(a.icon, x, ay, iconSz, iconSz, { radius = 7 })
        end
        local hovA = m ~= nil and pointInRect(m.x, m.y, { x = x, y = ay, w = iconSz, h = iconSz })
        if hovA and a ~= nil then
            local lines = {}
            local costTxt = ((a.cost or 0) > 0) and ("消耗 " .. tostring(a.cost) .. " 法力") or "无消耗"
            lines[#lines + 1] = string.format("冷却 %.0f 秒   %s", tonumber(a.cd or 0) or 0, costTxt)
            if a.desc and a.desc ~= "" then
                for _, l in ipairs(wrapText(a.desc, 26)) do lines[#lines + 1] = l end
            end
            selTip = { x = m.x + 18, y = m.y + 16, title = keyNames[i] .. " · " .. (a.name or ""),
                       lines = lines, accent = C_GOLD_HI, width = 300 }
        end
        rrectLine(x, ay, iconSz, iconSz, 7, hovA and 2.2 or 1.5,
                  hovA and C_GOLD_HI[1] or C_GOLD[1], hovA and C_GOLD_HI[2] or C_GOLD[2],
                  hovA and C_GOLD_HI[3] or C_GOLD[3], hovA and 1 or 0.75)
    end
    local passiveHover = false
    if d.passive and d.passive.icon and d.passive.icon ~= "" then
        local x = pv.x + 24 + 4 * (iconSz + 8) + 4
        passiveHover = m ~= nil and pointInRect(m.x, m.y, { x = x, y = ay, w = iconSz, h = iconSz })
        rrect(x - 1, ay - 1, iconSz + 2, iconSz + 2, 8, 0.03, 0.04, 0.06, 0.95)
        uiSprite(d.passive.icon, x, ay, iconSz, iconSz, { radius = 7 })
        rrectLine(x, ay, iconSz, iconSz, 7, passiveHover and 2.2 or 1.5,
                  0.85, 0.72, 0.42, passiveHover and 1 or 0.85)
        if passiveHover then
            local lines = {}
            if d.passive.desc and d.passive.desc ~= "" then
                for _, l in ipairs(wrapText(d.passive.desc, 26)) do lines[#lines + 1] = l end
            end
            selTip = { x = m.x + 18, y = m.y + 16, title = "被动 · " .. (d.passive.name or ""),
                       lines = lines, accent = C_GOLD, width = 300 }
        end
    end
    local passiveName = (d.passive and d.passive.name) or ""
    local kit = {}
    for i = 1, math.min(4, #ab) do kit[#kit + 1] = ab[i].name or "" end
    if passiveName ~= "" then
        textL("被动 · " .. passiveName, pv.x + 24, ay + iconSz + 16, 12,
              C_GOLD[1], C_GOLD[2], C_GOLD[3], 1, false)
    end
    textL(table.concat(kit, " · "), pv.x + 24, ay + iconSz + 34, 11, 0.80, 0.82, 0.84, 1, false)
    local cb = L.confirm
    local hovC = m ~= nil and pointInRect(m.x, m.y, cb)
    local pulse = 0.65 + 0.35 * math.sin(elapsed * 5)
    rrect(cb.x - 2, cb.y - 2, cb.w + 4, cb.h + 4, 12,
          C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 0.12 + 0.10 * pulse)
    rrect(cb.x, cb.y, cb.w, cb.h, 10,
          hovC and 0.36 or 0.24, hovC and 0.29 or 0.19, hovC and 0.14 or 0.08, 0.98)
    gradRect(cb.x + 8, cb.y + 2, cb.w - 16, cb.h * 0.45,
             { 1, 0.92, 0.68, 0.22 }, { 1, 0.92, 0.68, 0 }, false)
    rrectLine(cb.x, cb.y, cb.w, cb.h, 10, 2, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 0.95)
    textC("锁定英雄  (Enter / Q)", cb.x + cb.w * 0.5, cb.y + cb.h * 0.5 + 0.5, 15, 1.0, 0.94, 0.74, 1)
    if selTip ~= nil then
        drawTooltip(selTip.x, selTip.y, selTip.title, selTip.lines, selTip.accent, selTip.width)
    end
end

function drawLoading()
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    gradRect(0, 0, vw, vh, { 0.015, 0.02, 0.04, 1 }, { 0.03, 0.05, 0.09, 1 }, false)
    DrawSprite(UI_BG, 0, 0, vw, vh, 1, 1, 1, 0.22)
    DrawRect(0, 0, vw, vh, 0.02, 0.03, 0.05, 0.45)
    textC("对 局 加 载 中", vw * 0.5, 52, 26, C_GOLD_HI[1], C_GOLD_HI[2], C_GOLD_HI[3], 1)
    textC("召唤师峡谷 · 中路单挑", vw * 0.5, 82, 13, 0.74, 0.78, 0.84, 1, false)
    local ph, eh = playerHero, enemyHero
    local ih = vh * 0.56
    local iw = ih * 0.56
    local gap = 88
    local leftX = vw * 0.5 - iw - gap * 0.5
    local rightX = vw * 0.5 + gap * 0.5
    local topY = 108
    local function card(x, hero, tc, side)
        local w, h = iw, ih
        uiPanel(x - 8, topY - 8, w + 16, h + 16, { radius = 12, accent = tc, alpha = 0.95, corners = false })
        if hero ~= nil then
            local art = "assets/lol/icons/loading/" .. hero.key .. ".jpg"
            uiSprite(art, x, topY, w, h, { radius = 8 })
            rrectLine(x, topY, w, h, 8, 2, tc[1], tc[2], tc[3], 0.95)
            gradRect(x + 2, topY + h - 78, w - 4, 76,
                     { 0.02, 0.03, 0.05, 0 }, { 0.02, 0.03, 0.05, 0.90 }, false)
            textC(hero.name or "", x + w * 0.5, topY + h - 36, 24, 0.99, 0.94, 0.80, 1)
            textC((hero.title or "") .. " · " .. (side == "blue" and "蓝方" or "红方"),
                  x + w * 0.5, topY + h - 12, 12, tc[1] * 0.8 + 0.2, tc[2] * 0.8 + 0.2,
                  tc[3] * 0.8 + 0.2, 1, false)
        end
    end
    card(leftX, ph, C_BLUE, "blue")
    card(rightX, eh, C_RED, "red")
    local vcx, vcy = vw * 0.5, topY + ih * 0.5
    DrawCircle(vcx, vcy, 34, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.9, true)
    DrawCircle(vcx, vcy, 34, 3, 0.04, 0.05, 0.07, 1, false)
    textC("VS", vcx, vcy + 1, 24, 0.05, 0.05, 0.07, 1, false)
    DrawLine(vcx - 120, vcy, vcx - 40, vcy, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.55)
    DrawLine(vcx + 40, vcy, vcx + 120, vcy, 2, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.55)
    local tips = {
        "提示：按 D 闪现躲避敌方技能，按 F 治疗回复生命。",
        "提示：回城需要 1.4 秒引导，受到伤害会被打断。",
        "提示：补刀小兵可以获得额外金币与经验。",
        "提示：Ctrl + Q/W/E/R 可以升级技能，也可以点击技能上方的 +。",
        "提示：点击小地图可以移动镜头，按空格回到英雄身边。",
    }
    local tip = tips[(math.floor(loadingTime * 1.5) % #tips) + 1]
    textC(tip, vw * 0.5, vh - 88, 13, 0.86, 0.88, 0.92, 1, false)
    local prog = clamp(loadingTime / 1.8, 0, 1)
    textC(string.format("加载中… %d%%", math.floor(prog * 100)), vw * 0.5, vh - 54, 13, 0.90, 0.86, 0.68, 1)
    uiBar(vw * 0.5 - 180, vh - 36, 360, 12, prog, { 0.92, 0.76, 0.32 }, {})
end

-- 终局结算（LoL 式 EOG 总结）
function drawGameOver(vw, vh)
    local win = (winner == BLUE)
    gradRect(0, 0, vw, vh, { 0.015, 0.02, 0.035, 0.86 }, { 0.01, 0.015, 0.03, 0.94 }, false)
    local accent = win and { 0.44, 0.78, 1.0 } or { 1.0, 0.36, 0.28 }
    if not win then
        DrawSprite("assets/lol/ui/eog_defeat.png", vw * 0.5 - 400, vh * 0.5 - 200, 800, 400, 1, 1, 1, 0.42)
    else
        DrawCircle(vw * 0.5, vh * 0.5, 280, 1, 0.18, 0.36, 0.62, 0.18, true)
    end
    local pulse = 0.7 + 0.3 * math.sin(elapsed * 3)
    textC(win and "胜  利" or "失  败", vw * 0.5, 92, 56, accent[1], accent[2], accent[3], 1)
    textC(win and "你摧毁了敌方水晶" or "你的水晶被摧毁", vw * 0.5, 136, 16, 0.88, 0.90, 0.92, 1, false)
    local pw, ph = 780, 368
    local px, py = vw * 0.5 - pw * 0.5, 164
    uiPanel(px, py, pw, ph, { radius = 14, accent = accent, alpha = 0.96, glow = 0.25 * pulse })
    local rows = { { hero = playerHero, team = BLUE }, { hero = enemyHero, team = RED } }
    for i, r in ipairs(rows) do
        local h = r.hero
        if h ~= nil then
            local y = py + 16 + (i - 1) * 168
            local tc = TEAM_COLOR[r.team]
            rrect(px + 18, y, pw - 36, 156, 10, 0.055, 0.065, 0.09, 0.90)
            rrectLine(px + 18, y, pw - 36, 156, 10, 1.5, tc[1], tc[2], tc[3], 0.65)
            if h.portrait and h.portrait ~= "" then
                uiSprite(h.portrait, px + 32, y + 18, 92, 92, { circle = true, border = 3, borderColor = tc })
            end
            textL(string.format("%s  Lv.%d", h.name or "?", h.level or 1), px + 140, y + 26, 20, 0.98, 0.94, 0.84, 1)
            textL(string.format("%s · %s", TEAM_NAME[r.team], (h == playerHero) and "你" or "对手"),
                  px + 140, y + 47, 12, 0.74, 0.78, 0.82, 1, false)
            local stats = {
                { "击杀", h.kills or 0 }, { "死亡", h.deaths or 0 }, { "补刀", h.cs or 0 },
                { "金币", math.floor(h.gold or 0) }, { "造成伤害", math.floor(h.damageDealt or 0) },
            }
            for k, st in ipairs(stats) do
                local x = px + 138 + (k - 1) * 102
                textC(st[1], x + 42, y + 76, 11, 0.68, 0.70, 0.72, 1, false)
                textC(tostring(st[2]), x + 42, y + 97, 19, 0.98, 0.92, 0.74, 1)
            end
            for k = 1, 6 do
                local iid = h.items[k]
                local it = iid and ITEMS[iid] or nil
                local ix = px + 140 + (k - 1) * 38
                rrect(ix, y + 118, 32, 32, 6, 0.03, 0.04, 0.06, 0.9)
                if it and it.icon and it.icon ~= "" then
                    uiSprite(it.icon, ix + 2, y + 120, 28, 28, { radius = 4 })
                end
                rrectLine(ix, y + 118, 32, 32, 6, 1, C_GOLD[1], C_GOLD[2], C_GOLD[3], 0.5)
            end
        end
    end
    textC(string.format("对局时长 %02d:%02d", math.floor(elapsed / 60), math.floor(elapsed) % 60),
          vw * 0.5, py + ph + 24, 13, 0.80, 0.82, 0.80, 1, false)
    textC("按 Enter / 空格 继续", vw * 0.5, vh - 46, 18,
          0.94 + 0.06 * pulse, 0.88 + 0.10 * pulse, 0.66, 1)
end

local function groundRing(cx, cz, r, cr, cg, cb, ca, filled, seg)
    if r == nil or r <= 0 then return end
    if type(DrawGroundRing) ~= "function" then return end
    seg = seg or 40
    local gy = groundY(cx, cz) + 0.05
    if filled and type(DrawGroundDisc) == "function" then
        DrawGroundDisc(cx, cz, r, cr, cg, cb, ca, seg, gy)
    end
    DrawGroundRing(cx, cz, r, 2.0, cr, cg, cb, ca, seg, gy)
end

local function groundLine(x0, z0, x1, z1, cr, cg, cb, ca, width)
    if type(DrawGroundLine) ~= "function" then return end
    local gy = (groundY(x0, z0) + groundY(x1, z1)) * 0.5 + 0.05
    DrawGroundLine(x0, z0, x1, z1, width or 2.0, cr, cg, cb, ca, 16, gy)
end

-- 待落地 AoE 的地面预警：脉冲圆环 + 内圈，比一次性粒子更易读。
local function drawGroundAoes()
    -- 贴花由引擎渲染（透视正确）；这里只做呼吸式脉冲更新 alpha。
    for i = 1, #groundAoes do
        local a = groundAoes[i]
        local pulse = 0.55 + 0.4 * math.sin(elapsed * 14)
        if a.decalRing ~= nil then SetDecal(a.decalRing, a.radius * 2, pulse) end
        if a.decalFill ~= nil then SetDecal(a.decalFill, a.radius * 2, 0.14 + 0.06 * math.sin(elapsed * 14)) end
    end
end

-- HUD 层技能叠加：世界空间攻击范围圈 + 施法地面指示器（圆/直线）。
local function drawSkillOverlay()
    local h = playerHero
    if h == nil or h.dead then return end
    local heroS = WorldToScreen(h.x, groundY(h.x, h.z), h.z)
    if heroS == nil then return end

    -- A：攻击范围（世界空间地面圈）；攻击移动时高亮目标点。
    if ActionDown("attack") then
        groundRing(h.x, h.z, h.range, 0.95, 0.9, 0.4, 0.85, false)
    end
    if h.attackMove and h.moveTarget ~= nil then
        groundRing(h.moveTarget.x, h.moveTarget.z, 1.0, 0.95, 0.55, 0.2, 0.30, true)
        groundRing(h.moveTarget.x, h.moveTarget.z, 1.0, 1.0, 0.85, 0.4, 0.95, false)
    end
    if (h.channel or 0) > 0 then
        local prog = clamp(1 - h.channel / 1.4, 0, 1)
        local pulse = 0.45 + 0.30 * math.sin(elapsed * 9)
        groundRing(h.x, h.z, 1.5, 0.36, 0.62, 1.0, 0.26, true)
        groundRing(h.x, h.z, 1.5, 0.55, 0.80, 1.0, 0.82, false)
        groundRing(h.x, h.z, 1.5 * math.max(0.05, prog), 0.78, 0.92, 1.0, pulse + 0.45, false)
    end

    local m = InputMousePos()
    if m == nil then return end
    for i = 1, 4 do
        local ab = h.abilities[i]
        if ab ~= nil and ((h.ranks and h.ranks[i]) or 0) > 0 and ActionDown("spell" .. i)
            and InputKey("ctrl") ~= 1 then
            local col = TEAM_COLOR[h.team]
            local g = groundPick(m.x, m.y)
            local tx = g and g.x or (h.x + math.sin(h.yaw or 0) * 6)
            local tz = g and g.z or (h.z + math.cos(h.yaw or 0) * 6)
            -- 屏幕瞄准线（指向光标，作为辅助读向）
            DrawLine(heroS.x, heroS.y, m.x, m.y, 1.5, col[1], col[2], col[3], 0.5)
            if ab.type == "aoe_target" then
                local r = ab.range or 10
                local d = dist(h.x, h.z, tx, tz)
                if d > r and d > 0.0001 then
                    tx = h.x + (tx - h.x) / d * r
                    tz = h.z + (tz - h.z) / d * r
                end
                groundRing(h.x, h.z, r, col[1], col[2], col[3], 0.30, false)  -- 施法距离
                groundRing(tx, tz, ab.radius or 3, 0.55, 0.85, 1.0, 0.26, true) -- 落点填充
                groundRing(tx, tz, ab.radius or 3, 0.75, 0.92, 1.0, 0.95, false)
            elseif ab.type == "aoe_self" then
                groundRing(h.x, h.z, ab.radius or 3, 0.55, 0.85, 1.0, 0.26, true)
                groundRing(h.x, h.z, ab.radius or 3, 0.75, 0.92, 1.0, 0.95, false)
            else
                local len = ab.range or (ab.dist or 6)
                local d = dist(h.x, h.z, tx, tz)
                if d <= 0.0001 then d = 1 end
                local ex = h.x + (tx - h.x) / d * math.min(d, len)
                local ez = h.z + (tz - h.z) / d * math.min(d, len)
                groundLine(h.x, h.z, ex, ez, col[1], col[2], col[3], 0.30, 9.0) -- 轨迹宽带
                groundLine(h.x, h.z, ex, ez, 0.75, 0.92, 1.0, 0.95, 2.0)        -- 中心亮线
                groundRing(ex, ez, 0.7, 0.75, 0.92, 1.0, 0.9, false)             -- 终点标记
            end
            break
        end
    end
end

-- 战争迷雾遮罩：由引擎按可见性网格输出柔化（顶点 alpha 渐变）遮罩，
-- 未探索=近黑，探索过但当前不可见=半透明。见 setupFog/updateVision。
local function drawFog()
    if FOG_OF_WAR and type(FogDraw) == "function" then FogDraw() end
end

-- 大厅界面（client）：创建/刷新/房号加入/等待/和 AI 开始/离开
local function drawLobby()
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    local m = InputMousePos()
    local cx, cy = LOBBY.clickX, LOBBY.clickY
    local click = LOBBY.click == true
    LOBBY.click = false

    local function hovered(x, y, w, h)
        return m ~= nil and m.x >= x and m.x <= x + w and m.y >= y and m.y <= y + h
    end
    local function hit(x, y, w, h)
        return click and cx >= x and cx <= x + w and cy >= y and cy <= y + h
    end
    -- 带描边的文字：浓烈背景上也能看清（先画深色描边再填色）。
    local OUT = { { -1, 0 }, { 1, 0 }, { 0, -1 }, { 0, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }
    local function T(s, x, y, size, r, g, b, cenx, ceny)
        for i = 1, #OUT do
            DrawText(s, x + OUT[i][1], y + OUT[i][2], size, 0, 0, 0, 0.9, cenx, ceny)
        end
        DrawText(s, x, y, size, r, g, b, 1, cenx, ceny)
    end

    -- AI 生成的奥术大厅背景 + 压暗遮罩
    DrawSprite(UI_BG, 0, 0, vw, vh, 1, 1, 1, 1)
    DrawRect(0, 0, vw, vh, 0.02, 0.03, 0.06, 0.50)
    DrawRect(0, 0, vw, 104, 0.02, 0.03, 0.06, 0.80)
    DrawLine(0, 104, vw, 104, 2, 0.90, 0.72, 0.32, 1)
    T("NeonMOBA", vw * 0.5, 44, 42, 1.0, 0.88, 0.48, true, true)
    T("对战大厅 · 创建或加入房间开始对局", vw * 0.5, 84, 15, 0.86, 0.90, 0.98, true, true)

    local connected = GetVar("netConnected") == 1
    local pname = GetVar("playerName")
    if pname == nil or pname == "" then pname = "玩家" end
    local pillW = math.max(190, 120 + #tostring(pname) * 10)
    local pillX = vw - pillW - 24
    DrawRect(pillX, 34, pillW, 38, 0.04, 0.06, 0.10, 0.92)
    DrawRectOutline(pillX, 34, pillW, 38, 1.5, 0.55, 0.45, 0.22, 1)
    DrawCircle(pillX + 20, 53, 6, 2,
        connected and 0.35 or 0.95, connected and 0.92 or 0.45, connected and 0.55 or 0.4, 1, true)
    T((connected and "已连接   " or "连接中   ") .. tostring(pname),
        pillX + 40, 53, 15, 0.95, 0.97, 1, false, true)

    if not connected then
        T("正在连接服务器…", vw * 0.5, vh * 0.5, 24, 0.95, 0.95, 0.95, true, true)
        return
    end

    -- 更宽松的两栏布局
    local cardW = math.min(460, (vw - 120) * 0.5)
    local cardH = math.min(vh - 210, 560)
    local gap = 28
    local leftX = vw * 0.5 - cardW - gap * 0.5
    local rightX = vw * 0.5 + gap * 0.5
    local cardY = 138
    local pad = math.floor(cardW * 0.14)
    local function card(x, y, w, h, title)
        T(title, x + w * 0.5, y - 20, 20, 1.0, 0.88, 0.48, true, true)
        DrawSprite(UI_PANEL, x, y, w, h, 1, 1, 1, 1)
        DrawRect(x + pad, y + h * 0.075, w - pad * 2, h * 0.85, 0.02, 0.04, 0.08, 0.70)
    end
    local function button(x, y, w, h, label, accent)
        local hov = hovered(x, y, w, h)
        DrawSprite(accent and UI_BTN_ACCENT or UI_BTN, x, y, w, h, 1, 1, 1, 1)
        if hov then DrawRect(x + w * 0.07, y + h * 0.16, w * 0.86, h * 0.68, 1, 1, 1, 0.18) end
        T(label, x + w / 2, y + h / 2 + 1, 16, 1, 1, 1, true, true)
        return hit(x, y, w, h)
    end

    ---------------- 左：房间列表 ----------------
    card(leftX, cardY, cardW, cardH, "房 间 列 表")
    local innerX = leftX + pad
    local innerW = cardW - pad * 2
    local listY = cardY + 66
    local rowH, rowGap = 46, 12
    local maxRows = math.max(1, math.floor((cardH - 150) / (rowH + rowGap)))
    if #LOBBY.rooms == 0 then
        T("暂无房间 — 来创建第一个吧", leftX + cardW * 0.5, listY + 34, 16, 0.70, 0.76, 0.86, true, true)
    end
    for i = 1, math.min(#LOBBY.rooms, maxRows) do
        local r = LOBBY.rooms[i]
        local yy = listY + (i - 1) * (rowH + rowGap)
        local hov = hovered(innerX, yy, innerW, rowH)
        DrawRect(innerX, yy, innerW, rowH,
            hov and 0.18 or 0.10, hov and 0.22 or 0.13, hov and 0.30 or 0.19, 0.96)
        DrawRectOutline(innerX, yy, innerW, rowH, hov and 2 or 1, 0.35, 0.42, 0.55, 1)
        local started = r.started and "  ·  已开始" or ""
        T("房间  " .. tostring(r.room), innerX + 16, yy + rowH * 0.5, 16, 0.95, 0.97, 1, false, true)
        T(string.format("%d/%d%s", r.players or 1, r.max or 2, started),
            innerX + innerW - 78, yy + rowH * 0.5, 15, 0.78, 0.88, 1, true, true)
        T("加入", innerX + innerW - 28, yy + rowH * 0.5, 14, 0.55, 0.98, 0.75, true, true)
        if hit(innerX, yy, innerW, rowH) and not r.started then
            Rpc("room.join", { room = r.room })
        end
    end
    if button(leftX + cardW * 0.5 - 80, cardY + cardH - 56, 160, 40, "刷新列表") then
        Rpc("room.list")
    end

    ---------------- 右：对战房间 ----------------
    card(rightX, cardY, cardW, cardH, "对 战 房 间")
    local myId = GetVar("myClientId")
    if LOBBY.room == "" then
        T("还没有加入房间", rightX + cardW * 0.5, cardY + 108, 17, 0.90, 0.93, 1, true, true)
        T("创建房间后把房号发给好友，", rightX + cardW * 0.5, cardY + 144, 14, 0.72, 0.78, 0.9, true, true)
        T("或点击左侧列表加入。", rightX + cardW * 0.5, cardY + 168, 14, 0.72, 0.78, 0.9, true, true)
        if button(rightX + cardW * 0.5 - 110, cardY + 208, 220, 52, "创建房间", true) then
            Rpc("room.create")
        end
        DrawLine(rightX + pad, cardY + 292, rightX + cardW - pad, cardY + 292, 1, 0.24, 0.28, 0.38, 1)
        T("输入房号加入", rightX + pad, cardY + 320, 15, 0.88, 0.92, 1, false, true)
        local boxW = innerW - 106
        local boxY = cardY + 350
        DrawRect(rightX + pad, boxY, boxW, 50, 0.03, 0.04, 0.08, 1)
        DrawRectOutline(rightX + pad, boxY, boxW, 50, 2, 0.35, 0.55, 0.72, 1)
        if #LOBBY.code == 0 then
            T("0-9 / A-Z", rightX + pad + 16, boxY + 25, 16, 0.5, 0.55, 0.65, false, true)
        else
            T(LOBBY.code, rightX + pad + 16, boxY + 25, 24, 1, 1, 1, false, true)
        end
        if button(rightX + pad + boxW + 14, boxY, 92, 50, "加入") then
            if #LOBBY.code > 0 then
                Rpc("room.join", { room = LOBBY.code })
                LOBBY.code = ""
            end
        end
    else
        local isHost = (myId ~= nil and LOBBY.host ~= 0 and LOBBY.host == myId)
        T("房号", rightX + pad, cardY + 84, 14, 0.72, 0.78, 0.9, false, true)
        T(tostring(LOBBY.room), rightX + pad, cardY + 116, 40, 1.0, 0.86, 0.42, false, true)
        T(string.format("%d / %d 名玩家", LOBBY.players, LOBBY.max),
            rightX + pad, cardY + 172, 16, 0.92, 0.94, 1, false, true)
        T(isHost and "你是房主" or "等待房主开始…",
            rightX + pad, cardY + 204, 15, 0.62, 0.92, 0.72, false, true)
        if isHost then
            if LOBBY.players >= 2 then
                if button(rightX + pad, cardY + 258, 210, 52, "开始对局", true) then Rpc("room.start") end
                if button(rightX + pad, cardY + 322, 210, 42, "踢出对手") then Rpc("room.kick") end
            else
                if button(rightX + pad, cardY + 258, 210, 52, "和 AI 开始", true) then Rpc("room.start") end
                if button(rightX + pad, cardY + 322, 210, 42, "刷新对手") then Rpc("room.list") end
            end
        end
        if button(rightX + cardW * 0.5 - 80, cardY + cardH - 56, 160, 40, "离开房间") then
            Rpc("room.leave")
            LOBBY.room = ""
            LOBBY.players = 0
            LOBBY.host = 0
        end
    end

    if LOBBY.msg ~= "" then
        T(LOBBY.msg, vw * 0.5, vh - 68, 16, 1.0, 0.65, 0.55, true, true)
    end
    T("鼠标点击操作 · 数字/字母输入房号 · Backspace 删除 · Enter 加入",
        vw * 0.5, vh - 36, 14, 0.68, 0.74, 0.85, true, true)
end

function on_render()
    if netRole() == "client" and LOBBY.phase ~= "match" then
        drawLobby()
        return
    end
    local vp = GetViewportSize()
    local vw = (vp and vp.w) or VW
    local vh = (vp and vp.h) or VH
    if phase == "select" then
        drawSelect()
        return
    end
    if phase == "loading" then
        drawLoading()
        return
    end
    -- 战争迷雾：引擎按可见性网格输出柔化遮罩（先画，单位/指示器/HUD 叠在其上）。
    drawFog()
    drawWorldPlates()
    updateTargetHighlight()
    drawGroundAoes()
    drawSkillOverlay()
    drawFloatTexts()
    drawMinimap(vw, vh)
    drawKillFeed(vw)
    drawHud()
    drawAnnouncement(vw, vh)
    drawScoreboard()
    drawShop()
    if gameOver then drawGameOver(vw, vh) end
    -- 命中/技能全屏闪光（最上层覆盖）
    if flash.t > 0 then
        local vh = (vp and vp.h) or VH
        DrawRect(0, 0, vw, vh, flash.r, flash.g, flash.b, flash.a * (flash.t / flash.life))
    end
end
