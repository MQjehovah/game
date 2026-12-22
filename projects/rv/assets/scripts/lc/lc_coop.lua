-- lc_coop.lua
-- Main-world 2-4 player co-op layer for the RV project.
--
-- The authoritative server owns the shared RV pose, survival needs, water,
-- inventory/materials, furniture state and loot crates. Clients send
-- "game_cmd" RPCs and render the "game_state"/"game_world"/"game_crates"
-- broadcasts on top of the real garage.json world (RV shell, POIs, furniture).
--
-- This runs only when GameVar netRole is "server" / "client" / "spectate";
-- a normal single-player launch never enters this file's update path.

coopRole = nil

local MAX_SLOTS = 4
local COOP_SPAWN = {
  { lx = -1.5, lz = -9.0 },
  { lx =  1.5, lz = -9.0 },
  { lx = -3.0, lz = -8.0 },
  { lx =  3.0, lz = -8.0 },
}
local PLAYER_SPEED = 3.2
local RV_SPEED = 7.0
local WORLD_LIMIT = 380.0

-- Co-op build palette (1-9 in build mode). Keep the list small so the whole
-- set fits on the HUD; the server validates against the full CATALOG.
local COOP_BUILD_ITEMS = {
  "storage", "heater", "tv", "med_cabinet", "gun_rack",
  "sink", "bed_single", "coffee", "solar",
}
local CAT_BY_ID = {}
for _, cat in ipairs(CATALOG) do CAT_BY_ID[cat.id] = cat end

local coop = {
  active = false, role = nil, isServer = false,
  slots = {}, proxies = {}, visuals = {},
  localPos = { x = 0, z = -8, yaw = 0 },
  mySlot = 1, myClientId = nil, haveSelf = false,
  lookYaw = 0, lookPitch = -0.05,
  state = nil, seq = 0, lastLogSeq = -1,
  sendT = 0, stateT = 0, poseT = 0, worldT = 0,
  rv = { x = 0, z = 0, yaw = 0, speed = 0, groundY = 0, pitch = 0, roll = 0 },
  fuel = 60, water = 80, day = 1, clock = 8 * 60,
  weather = "clear", lights = true,
  needs = { health = 100, hunger = 85, thirst = 90, energy = 90, hygiene = 80 },
  materials = { metal = 0, electronics = 0, cloth = 0, wood = 0 },
  inv = {},
  worldSeq = 0, crateList = {}, furnitureList = {},
  pingX = 0, pingZ = 0, pingT = 0, pingSlot = 0,
  crateSeqApplied = -1, worldSeqApplied = -1,
  autoT = 0, autoDrive = false, autoDriveDone = false,
  actionsDemo = false, actionsDone = false, clampDemo = false,
  saveT = 0, saveDirty = false, loadedSave = false,
  buildMode = false, buildIndex = 1, buildCx = 0, buildCz = 0,
  buildLayer = "floor", buildRot = 0, buildGhostValid = nil,
  buildDemo = false, buildDemoT = 0, buildDemoStage = 0,
  buildUi = false, buildUiDone = false,
  poiDemo = false, poiView = false, poiExt = false, poiNode = nil, poiIn = {}, poiT = 0,
  doorDemo = false, doorT = 0, doorNode = nil,
  doorClosedLogged = false, doorOpenLogged = false, doorCrossed = false,
  cookDemo = false, cookDone = false,
  sitDemo = false, doorView = false, sitView = false,
  animDemo = nil, animDemoEnt = nil,
  doorAngle = 0, doorTarget = 0, animT = 0,
  localGroundY = 0,
  animPhase = {},
  visualAnim = {},
  boardDemo = false, boardDemoT = 0, boardDemoStage = 0,
  carrySlot = 0, carryT = 0, carryView = false, glassView = false,
  propView = false,
  rollup = false, barnDoor = false,
  toast = "", toastT = 0, logT = 0,
}

local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

-- 合作服务器：房车停稳在营地/加油站附近时判定补给点
local STATION_RADIUS = 9.0
function coopStationAtRv()
  for _, id in ipairs({ "camp", "gasstop" }) do
    local nd = nodeById(id)
    if nd ~= nil then
      local dx, dz = rv.x - nd.x, rv.z - nd.z
      if dx * dx + dz * dz < STATION_RADIUS * STATION_RADIUS then return id end
    end
  end
  return nil
end

-- Co-op chassis prediction helpers (also used by the self-test): extrapolate
-- the last replicated pose with the measured velocity, and wrap angle deltas.
function coopPredictPose(net, vel, age)
  if net == nil then return nil end
  local a = math.max(0, math.min(0.5, age or 0))
  local vx = vel and vel.x or 0
  local vz = vel and vel.z or 0
  local yr = vel and (vel.yawRate or 0) or 0
  return { x = net.x + vx * a, z = net.z + vz * a, yaw = net.yaw + yr * a }
end

function coopAngleDelta(a, b)
  local d = (a or 0) - (b or 0)
  while d > math.pi do d = d - 2 * math.pi end
  while d < -math.pi do d = d + 2 * math.pi end
  return d
end

local function readFlag(name)
  local f = ReadText(name)
  return f ~= nil and f ~= ""
end

local function sortedInstances()
  local ids = {}
  for id, _ in pairs(instances) do ids[#ids + 1] = id end
  table.sort(ids)
  local out = {}
  for _, id in ipairs(ids) do out[#out + 1] = instances[id] end
  return out
end

local function findInstanceByCat(catId)
  if catId == "bed" then
    return findInstanceByCat("bed_single") or findInstanceByCat("bed_double")
  end
  for _, inst in pairs(instances) do
    if inst.cat and inst.cat.id == catId then return inst end
  end
  return nil
end

local function furnState(id)
  local inst = findInstanceByCat(id)
  return inst ~= nil and (inst.on ~= false)
end

local function seatLocal(seat)
  if seat == "driver" then return 0.0, 3.15 end
  return 0.60, -3.00 -- passenger sits inside the doorway bay, visible through the opening
end

local function seatWorld(seat)
  local lx, lz = seatLocal(seat)
  return rotOf(lx, lz)
end

local function doorWorld()
  return rotOf(1.23, -3.15)
end

local function setToast(text)
  coop.toast = text
  coop.toastT = 3.0
  coop.eventId = (coop.eventId or 0) + 1
  print("[coop-main-event] " .. text)
  -- Send events out-of-band so the 10 Hz game_state stays small (a too-large
  -- state used to defer/drop later RPCs, including the pose stream).
  if coop.role == "server" and Rpc ~= nil then
    Rpc("game_event", { id = coop.eventId, text = text })
  end
end

local function copyGlobals()
  coop.rv = { x = rv.x, z = rv.z, yaw = rv.yaw, speed = 0,
              groundY = 0, pitch = 0, roll = 0 }
  coop.fuel = fuel
  coop.water = water
  coop.day = day
  coop.clock = clock
  coop.weather = weather or "clear"
  coop.lights = true
  coop.needs = {}
  for k, v in pairs(needs) do coop.needs[k] = v end
  coop.materials = {}
  for k, v in pairs(materials) do coop.materials[k] = v end
  coop.inv = {}
  for k, v in pairs(inv) do coop.inv[k] = v end
end

local function applySharedGlobals()
  rv.x, rv.z, rv.yaw = coop.rv.x, coop.rv.z, coop.rv.yaw
  rv.speed = coop.rv.speed or 0
  rv.groundY = coop.rv.groundY or 0
  rv.pitch = coop.rv.pitch or 0
  rv.roll = coop.rv.roll or 0
  fuel, water, day, clock = coop.fuel, coop.water, coop.day, coop.clock
  needs = coop.needs
  materials = coop.materials
  inv = coop.inv
end

local function buildFurnitureList()
  local out = {}
  for i, inst in ipairs(sortedInstances()) do
    out[i] = {
      id = inst.cat.id,
      free = inst.free and 1 or 0,
      cx = inst.cx or 0, cz = inst.cz or 0, rot = inst.rot or 0,
      lx = inst.lx or 0, lz = inst.lz or 0, lrot = inst.lrot or 0,
      layer = inst.layer or "floor",
      on = (inst.on ~= false) and 1 or 0,
    }
  end
  return out
end

local function buildCrateList()
  local out = {}
  for i, c in ipairs(crates) do out[i] = { x = c.x, z = c.z } end
  return out
end

-- Called from garage.lua saveLayout() when the authoritative server saves.
-- The standard fields (RV/needs/inventory/modules) are already in the save;
-- this adds the co-op-only state: loot crates, lights and player slots.
function coopSaveExtra()
  if not (coop.active and coop.isServer) then return nil end
  local slotsOut = {}
  for i, s in ipairs(coop.slots) do
    if s.name ~= nil and s.name ~= "" then
      slotsOut[i] = { name = s.name, x = s.x, z = s.z, yaw = s.yaw }
    end
  end
  return {
    version = 1,
    lights = coop.lights and 1 or 0,
    crates = buildCrateList(),
    slots = slotsOut,
  }
end

local function rebuildFurniture(list)
  if type(list) ~= "table" then return end
  clearAll()
  local byId = {}
  for _, cat in ipairs(CATALOG) do byId[cat.id] = cat end
  for _, e in ipairs(list) do
    local cat = byId[e.id]
    if cat then
      curLayer = e.layer or cat.layer or "floor"
      if e.free == 1 or e.free == true then
        placeFree(cat, tonumber(e.lx) or 0, tonumber(e.lz) or 0,
                  tonumber(e.lrot) or 0, true)
      else
        place(cat, math.floor(tonumber(e.cx) or 0), math.floor(tonumber(e.cz) or 0),
              math.floor(tonumber(e.rot) or 0), true)
      end
      if lastPlacedInst then
        lastPlacedInst.on = (e.on == 1 or e.on == true)
        if type(e.plant) == "table" then lastPlacedInst.plant = e.plant end
      end
    end
  end
  curLayer = "floor"
  computeReachability()
  recomputeStats()
  applyRvTransform()
end

local function applyFurnitureList(list)
  if type(list) ~= "table" then return end
  local localInst = sortedInstances()
  local same = (#localInst == #list)
  if same then
    for i, inst in ipairs(localInst) do
      if inst.cat.id ~= list[i].id then same = false break end
    end
  end
  if same then
    for i, inst in ipairs(localInst) do
      local e = list[i]
      inst.lx = tonumber(e.lx) or inst.lx
      inst.lz = tonumber(e.lz) or inst.lz
      inst.lrot = tonumber(e.lrot) or 0
      inst.layer = e.layer or inst.layer
      inst.on = (e.on == 1 or e.on == true)
      if type(e.plant) == "table" then inst.plant = e.plant end
    end
    applyRvTransform()
    recomputeStats()
    print(string.format("[coop-main] furniture synced in place (%d)", #list))
  else
    rebuildFurniture(list)
    print(string.format("[coop-main] furniture rebuilt (%d)", #list))
  end
end

local function rebuildCrates(list)
  if type(list) ~= "table" then return end
  despawnCrates()
  for _, c in ipairs(list) do
    local ent = SpawnPrefab("rv_loot_crate",
                            { x = tonumber(c.x) or 0, y = 0.28, z = tonumber(c.z) or 0 })
    if ent ~= nil then
      SetScale(ent, 0.55, 0.55, 0.55)
      crates[#crates + 1] = { ent = ent, x = tonumber(c.x) or 0, z = tonumber(c.z) or 0 }
    end
  end
  print(string.format("[coop-main] crates synced (%d)", #list))
end

local function setLampVisible(on)
  if rvInterior == nil then return end
  for _, p in ipairs(rvInterior) do
    if p.pre == "rv_lamp" then SetVisible(p.ent, on) end
  end
end

local function applyLights()
  -- SetVisible 只隐藏灯罩网格，rv_lamp 的点光仍会亮；走单机的
  -- setInteriorLights（Despawn/重生）才能真正开关车内灯。
  if setInteriorLights ~= nil then
    setInteriorLights(coop.lights and true or false)
  else
    setLampVisible(coop.lights)
  end
  if coop.lightsDemo and interiorLampCount ~= nil then
    print(string.format("[coop-lights] client apply on=%s lamps=%d",
                        tostring(coop.lights), interiorLampCount()))
  end
end

local function furnMark(id)
  local inst = findInstanceByCat(id)
  if inst == nil then return "✗" end
  if inst.on == false then return "关" end
  return "✓"
end

local function coopBuildCat()
  local id = COOP_BUILD_ITEMS[coop.buildIndex]
  return id and CAT_BY_ID[id] or nil
end

local function setCoopBuildMode(on)
  coop.buildMode = on
  if on then
    ensureHelpers()
    coop.buildIndex = 1
    coop.buildCx = 0
    coop.buildCz = 0
    coop.buildLayer = "floor"
    coop.buildRot = 0
    coop.buildGhostValid = nil
    coop.toast = "建造模式：1-9 选家具，Tab 地板/车顶，J/L/I/K 移动，R 旋转，E 放置，X 拆除，B 退出"
    coop.toastT = 5.0
  else
    if ghostEnt ~= nil then SetVisible(ghostEnt, false) end
    coop.toast = "退出建造模式"
    coop.toastT = 1.5
  end
end

local function coopBuildUpdate()
  if ActionPressed("b") then
    setCoopBuildMode(false)
    return
  end
  if ActionPressed("tab") then
    coop.buildLayer = (coop.buildLayer == "roof") and "floor" or "roof"
  end
  if ActionPressed("r") then
    coop.buildRot = (coop.buildRot + 1) % 2
  end
  if ActionPressed("j") then coop.buildCx = math.max(0, coop.buildCx - 1) end
  if ActionPressed("l") then coop.buildCx = math.min(GW - 1, coop.buildCx + 1) end
  if ActionPressed("i") then coop.buildCz = math.max(0, coop.buildCz - 1) end
  if ActionPressed("k") then coop.buildCz = math.min(GH - 1, coop.buildCz + 1) end
  for i = 1, #COOP_BUILD_ITEMS do
    if ActionPressed(tostring(i)) then coop.buildIndex = i end
  end

  local cat = coopBuildCat()
  local cx, cz, rot = coop.buildCx, coop.buildCz, coop.buildRot
  local valid = false
  if cat ~= nil then
    if cat.layer ~= coop.buildLayer then
      valid = false
    else
      valid = fits(cat, cx, cz, rot) and canAfford(cat.cost or {})
    end
    if coop.buildGhostValid ~= valid then
      coop.buildGhostValid = valid
      setGhostColor(valid)
    end
    if ghostEnt ~= nil then
      local w, h = footprint(cat, rot)
      local baseY = (cat.layer == "roof") and ROOF_Y or FLOOR_Y
      local ox = ORIGIN_X + cx * CELL + w * CELL * 0.5
      local oz = ORIGIN_Z + cz * CELL + h * CELL * 0.5
      local wx, wz = rotOf(ox, oz)
      SetVisible(ghostEnt, true)
      SetPosition(ghostEnt, { x = wx, y = baseY + 0.05, z = wz })
      SetRotationY(ghostEnt, rv.yaw + ((rot % 2 == 1) and math.pi * 0.5 or 0))
      SetScale(ghostEnt, w * CELL - 0.04, 0.06, h * CELL - 0.04)
    end
  end

  if ActionPressed("e") then
    if cat == nil then
      coop.toast = "没有选中家具"
      coop.toastT = 2.0
    elseif not valid then
      coop.toast = "当前位置/层/材料不合法，先调整光标或按 Tab 切层"
      coop.toastT = 2.4
    elseif GetVar("netConnected") == 1 then
      Rpc("game_cmd", { type = "place", item = cat.id, cx = cx, cz = cz,
                        rot = rot, layer = coop.buildLayer })
      coop.toast = string.format("请求放置 %s (%d,%d)", cat.name, cx, cz)
      coop.toastT = 2.0
    end
  elseif ActionPressed("x") and GetVar("netConnected") == 1 then
    Rpc("game_cmd", { type = "remove", cx = cx, cz = cz, layer = coop.buildLayer })
    coop.toast = string.format("请求拆除 (%d,%d)", cx, cz)
    coop.toastT = 2.0
  end
end

local function findSlot(clientId)
  for i = 1, MAX_SLOTS do
    if coop.slots[i].client == clientId then return coop.slots[i], i end
  end
  return nil, 0
end

local function chooseFood()
  local order = { "feast", "fishsoup", "meal", "fish", "canned", "rawfood" }
  for _, id in ipairs(order) do
    if hasItem(id, 1) then return id end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Server
-- ---------------------------------------------------------------------------

local function pushWorld()
  local all = buildFurnitureList()
  local chunkSize = 4
  local total = math.max(1, math.ceil(#all / chunkSize))
  for part = 1, total do
    local chunk = {}
    local first = (part - 1) * chunkSize + 1
    local last = math.min(#all, part * chunkSize)
    for i = first, last do chunk[#chunk + 1] = all[i] end
    Rpc("game_world", {
      seq = coop.seq,
      worldSeq = coop.worldSeq,
      part = part,
      total = total,
      furniture = chunk,
    })
  end
  Rpc("game_crates", {
    seq = coop.seq,
    worldSeq = coop.worldSeq,
    crates = buildCrateList(),
  })
end

-- 货运合同广播串：dest:crates:cond:flags（flags: 1 急单 / 2 易碎 / 4 双站 / 8 易腐）
local function jobToken()
  if job == nil then return "-" end
  local flags = (job.urgent and 1 or 0) + (job.fragile and 2 or 0) +
                (job.stops and 4 or 0) + (job.perishable and 8 or 0) +
                (job.livestock and 16 or 0) + (job.hazmat and 32 or 0)
  return string.format("%s:%d:%d:%d", job.destId, job.crates or 1,
                       math.floor((job.condition or 1) * 100), flags)
end

-- 货运板三张合同串：destId:crates:payMetal:flags:cargoId;...
function offerToken()
  if jobOffers == nil or #jobOffers == 0 then return "-" end
  local out = {}
  for _, o in ipairs(jobOffers) do
    local flags = (o.urgent and 1 or 0) + (o.fragile and 2 or 0) +
                  (o.stops and 4 or 0) + (o.perishable and 8 or 0) +
                  (o.livestock and 16 or 0) + (o.hazmat and 32 or 0)
    out[#out + 1] = string.format("%s:%d:%d:%d:%s",
      tostring(o.destId or "?"), o.crates or 1,
      (o.pay and o.pay.metal) or 0, flags, tostring(o.cargoId or "?"))
  end
  return table.concat(out, ";")
end

function parseOfferToken(str)
  if type(str) ~= "string" or str == "-" or str == "" then return {} end
  local out = {}
  for entry in string.gmatch(str, "[^;]+") do
    local parts = {}
    for p in string.gmatch(entry, "[^:]+") do parts[#parts + 1] = p end
    if parts[1] ~= nil then
      out[#out + 1] = {
        destId = parts[1],
        crates = tonumber(parts[2]) or 1,
        payMetal = tonumber(parts[3]) or 0,
        flags = tonumber(parts[4]) or 0,
        cargoId = parts[5] or "?",
      }
    end
  end
  return out
end

-- 队友位置标记串：x:z:剩余秒:槽位（"-" 表示没有标记）
function pingToken(x, z, t, slot)
  if (t or 0) <= 0 then return "-" end
  return string.format("%.0f:%.0f:%.1f:%d", x or 0, z or 0, t or 0, slot or 0)
end

function parsePingToken(str)
  if type(str) ~= "string" or str == "-" or str == "" then return nil end
  local parts = {}
  for p in string.gmatch(str, "[^:]+") do parts[#parts + 1] = p end
  if #parts < 4 then return nil end
  return { x = tonumber(parts[1]) or 0, z = tonumber(parts[2]) or 0,
           t = tonumber(parts[3]) or 0, slot = tonumber(parts[4]) or 0 }
end

-- 每日目标广播串：id:progress:target:done
local function goalToken()
  if dailyGoal == nil then return "-" end
  return string.format("%s:%d:%d:%d", tostring(dailyGoal.id or "?"),
                       dailyGoal.progress or 0, dailyGoal.target or 0,
                       dailyGoal.done and 1 or 0)
end

-- 已读笔记位串（按 LORE_NOTES 顺序），用于同步给客机
function notesMask()
  local s = ""
  for _, d in ipairs(LORE_NOTES or {}) do
    s = s .. (notesFound[d.id] and "1" or "0")
  end
  return s
end

local function pushState()
  coop.seq = coop.seq + 1
  local players = {}
  local anyInside = false
  local function q3(v)
    v = tonumber(v) or 0
    return math.floor(v * 1000 + 0.5) / 1000
  end
  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    if s.joined and s.inside then anyInside = true end
  end
  -- 紧凑数组：客户端按 [client,x,z,yaw,gy,joined,inside,seat,key] 解析，
  -- 比对象字段名省一半空间，避免 game_state 超过可靠帧上限被丢弃。
  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    players[i] = {
      s.client or 0, q3(s.x), q3(s.z), q3(s.yaw), q3(s.gy or 0),
      s.joined and 1 or 0, s.inside and 1 or 0,
      (s.seat == "driver" and 2) or (s.seat == "passenger" and 1) or 0,
      s.key or "",
    }
  end
  -- Quantise the slow-moving needs/clock so the game_state JSON stays well
  -- below the engine's 1 KB RPC string cap (glass list would otherwise push it
  -- over and every state after a break would fail to parse on clients).
  local needsOut = {}
  for k, v in pairs(needs) do
    needsOut[k] = math.floor((tonumber(v) or 0) * 10 + 0.5) / 10
  end
  local rvOut = { x = q3(coop.rv.x), z = q3(coop.rv.z),
                  yaw = q3(coop.rv.yaw), speed = q3(coop.rv.speed),
                  gy = q3(coop.rv.groundY or 0),
                  p = q3(coop.rv.pitch or 0), r = q3(coop.rv.roll or 0) }
  local jobOut = jobToken()
  local goalOut = goalToken()
  Rpc("game_state", {
    seq = coop.seq, rv = rvOut, players = players, needs = needsOut,
    fuel = math.floor((fuel or 0) * 10 + 0.5) / 10,
    water = math.floor((water or 0) * 10 + 0.5) / 10,
    day = day,
    clock = math.floor((clock or 0) * 10 + 0.5) / 10,
    weather = coop.weather, lights = coop.lights and 1 or 0,
    high = highBeam and 1 or 0,
    battery = math.floor((batteryCharge or 0) * 100 + 0.5) / 100,
    materials = materials,
    crates = #crates, furnCount = #sortedInstances(), worldSeq = coop.worldSeq,
    door = anyInside and 1 or 0,
    carry = coop.carrySlot or 0,
    rollup = coop.rollup and 1 or 0,
    barndoor = coop.barnDoor and 1 or 0,
    job = jobOut,
    jobsDone = jobDelivered,
    offers = offerToken(),
    picker = coop.offerPicker and 1 or 0,
    ping = pingToken(coop.pingX, coop.pingZ, coop.pingT, coop.pingSlot),
    goal = goalOut,
    relay = relayDone and 2 or ((radioMastFixed and 1) or 0),
    tower = waterTowerFixed and 1 or 0,
    pump = fuelPumpFixed and 1 or 0,
    restored = wastelandRestored and 1 or 0,
    fire = campfireOn and 1 or 0,
    fireFuel = math.floor(campfireFuelMin or 0),
  })
end

-- 大块显示数据（库存/家具/车况/玻璃/笔记）单独低频发送，
-- 避免和 game_state 挤在同一个可靠帧里超过 1 KB 上限而被丢弃。
local function pushDetail()
  local invList = {}
  for id, n in pairs(inv) do
    if (n or 0) > 0 then invList[#invList + 1] = { id = id, n = n } end
  end
  local furnOn = {}
  for _, id in ipairs({ "stove", "fridge", "bed", "coffee", "plant", "workbench" }) do
    furnOn[#furnOn + 1] = { id = id, on = furnState(id) and 1 or 0 }
  end
  local glass = "-"
  if poiGlassBrokenList ~= nil then
    local gb = poiGlassBrokenList()
    if gb ~= nil and gb ~= "" then glass = gb end
  end
  Rpc("game_detail", {
    inv = invList, furn = furnOn, glass = glass,
    oil = math.floor(oilLife or 100),
    coolant = math.floor(coolant or 100),
    veh = vehicleConditionToken and vehicleConditionToken() or "-",
    warm = math.floor(warmthMin or 0),
    rest = math.floor(restedMin or 0),
    wet = math.floor(wetness or 0),
    chains = (chainsOn ~= false) and 1 or 0,
    notes = notesMask(),
  })
end

-- Compact, high-rate pose stream for client prediction. Kept far below the
-- 1 KB RPC cap so it is not dropped when the full game_state grows.
local function pushPose()
  local function q3(v)
    v = tonumber(v) or 0
    return math.floor(v * 1000 + 0.5) / 1000
  end
  Rpc("game_pose", { seq = coop.seq,
    rv = { x = q3(coop.rv.x), z = q3(coop.rv.z), yaw = q3(coop.rv.yaw),
           speed = q3(coop.rv.speed), gy = q3(coop.rv.groundY or 0),
           p = q3(coop.rv.pitch or 0), r = q3(coop.rv.roll or 0) } })
end

local function serverDebugLog()
  local door = 0
  for i = 1, MAX_SLOTS do
    if coop.slots[i].joined and coop.slots[i].inside then door = 1 end
  end
  local shop = 0
  local shopNd = nodeById(coop.poiNode or "ruin")
  if shopNd ~= nil then
    local scx, scz = poiCenter(shopNd)
    for i = 1, MAX_SLOTS do
      local s = coop.slots[i]
      if s.joined and math.abs(s.x - scx) < POI_HALF_X and
         math.abs(s.z - scz) < POI_HALF_Z then shop = shop + 1 end
    end
  end
  print(string.format(
    "[coop-main-server] seq=%d rv=(%.2f,%.2f,yaw=%.2f speed=%.2f p=%.2f r=%.2f gy=%.2f) p1=(%.2f,%.2f) p2=(%.2f,%.2f) p3=(%.2f,%.2f) p4=(%.2f,%.2f) joined=%d/%d fuel=%.1f water=%.1f metal=%d crates=%d meal=%d waterItem=%d stove=%d fridge=%d bed=%d furn=%d in1=%d in2=%d in3=%d in4=%d door=%d shop=%d rollup=%d barndoor=%d glass=%s job=%s goal=%s",
    coop.seq, rv.x, rv.z, rv.yaw, rv.speed,
    rv.pitch or 0, rv.roll or 0, rv.groundY or 0,
    coop.slots[1].x, coop.slots[1].z, coop.slots[2].x, coop.slots[2].z,
    coop.slots[3].x, coop.slots[3].z, coop.slots[4].x, coop.slots[4].z,
    (coop.slots[1].joined and 1 or 0) + (coop.slots[2].joined and 1 or 0) +
    (coop.slots[3].joined and 1 or 0) + (coop.slots[4].joined and 1 or 0),
    MAX_SLOTS, fuel, water, materials.metal or 0, #crates,
    inv.meal or 0, inv.water or 0,
    furnState("stove") and 1 or 0, furnState("fridge") and 1 or 0,
    furnState("bed") and 1 or 0, #sortedInstances(),
    coop.slots[1].inside and 1 or 0, coop.slots[2].inside and 1 or 0,
    coop.slots[3].inside and 1 or 0, coop.slots[4].inside and 1 or 0, door, shop,
    coop.rollup and 1 or 0, coop.barnDoor and 1 or 0,
    (poiGlassBrokenList and poiGlassBrokenList()) or "-", jobToken(), goalToken()))
end

local function serverHandleCommand(clientId, a)
  local s = findSlot(clientId)
  if s == nil or type(a) ~= "table" then return end
  local t = a.type
  if t == "input" then
    s.f = clamp(tonumber(a.f) or 0, -1, 1)
    s.s = clamp(tonumber(a.s) or 0, -1, 1)
    local yaw = tonumber(a.yaw)
    if yaw ~= nil and yaw == yaw and math.abs(yaw) < 1000 then s.yaw = yaw end
  elseif t == "board" then
    if s.inside then return end
    local dx, dz = doorWorld()
    local d = math.sqrt((s.x - dx) ^ 2 + (s.z - dz) ^ 2)
    if d > 5.5 and not coop.boardDemo then
      setToast("走到车门旁再上车")
      return
    end
    s.inside = true
    s.seat = "passenger"
    s.driving = false
    s.f, s.s = 0, 0
    local sx, sz = seatWorld("passenger")
    s.x, s.z = sx, sz
    setToast(string.format("%s 上车（乘客席）", s.name or ("P" .. tostring(s.slotIndex or 0))))
    pushState()
  elseif t == "exit" then
    if not s.inside then return end
    s.inside = false
    s.seat = nil
    s.driving = false
    s.f, s.s = 0, 0
    local ex, ez = rotOf(2.2, -2.6)
    s.x, s.z = ex, ez
    s.yaw = rv.yaw
    setToast(string.format("%s 下车", s.name or ("P" .. tostring(s.slotIndex or 0))))
    pushState()
  elseif t == "place" then
    local cat = CAT_BY_ID[tostring(a.item or "")]
    local cx = math.floor(tonumber(a.cx) or -1)
    local cz = math.floor(tonumber(a.cz) or -1)
    local rot = math.floor(tonumber(a.rot) or 0)
    local layer = tostring(a.layer or "")
    local who = s.name or ("P" .. tostring(s.slotIndex or 0))
    if cat == nil then
      setToast("放置失败：未知家具")
      return
    end
    if cat.layer ~= layer then
      setToast("放置失败：地板/车顶不匹配")
      return
    end
    if not fits(cat, cx, cz, rot) then
      setToast("放置失败：位置冲突或越界")
      return
    end
    if not canAfford(cat.cost or {}) then
      setToast("放置失败：材料不足 " .. costText(cat.cost or {}))
      return
    end
    local prevLayer = curLayer
    curLayer = cat.layer
    local ok = place(cat, cx, cz, rot, false)
    curLayer = prevLayer
    if ok then
      recomputeStats()
      coop.worldSeq = coop.worldSeq + 1
      coop.saveDirty = true
      setToast(string.format("%s 放置了 %s (%d,%d)", who, cat.name, cx, cz))
      pushWorld()
      pushState()
    else
      setToast("放置失败：服务器拒绝")
    end
  elseif t == "remove" then
    local cx = math.floor(tonumber(a.cx) or -1)
    local cz = math.floor(tonumber(a.cz) or -1)
    local who = s.name or ("P" .. tostring(s.slotIndex or 0))
    if removeAt(cx, cz) then
      recomputeStats()
      coop.worldSeq = coop.worldSeq + 1
      coop.saveDirty = true
      setToast(string.format("%s 拆除了 (%d,%d)", who, cx, cz))
      pushWorld()
      pushState()
    else
      setToast("拆除失败：这里没有家具")
    end
  elseif t == "drive" then
    s.driving = not s.driving
    if s.driving then
      for i = 1, MAX_SLOTS do
        if coop.slots[i] ~= s then coop.slots[i].driving = false end
      end
      s.inside = true
      s.seat = "driver"
      s.f, s.s = 0, 0
      local sx, sz = seatWorld("driver")
      s.x, s.z = sx, sz
      setToast(string.format("%s 坐上驾驶席", s.name or ("P" .. tostring(s.slotIndex or 0))))
    else
      if s.inside then
        s.seat = "passenger"
        local sx, sz = seatWorld("passenger")
        s.x, s.z = sx, sz
      end
      setToast(string.format("%s 离开驾驶席", s.name or ("P" .. tostring(s.slotIndex or 0))))
    end
    pushState()
  elseif t == "lights" then
    coop.lights = not coop.lights
    setToast(coop.lights and "车内灯已打开" or "车内灯已关闭")
  elseif t == "job" then
    -- 走到货运板按 E：让客机从三张合同里选一张（服务端权威）
    if job ~= nil then
      setToast("已载货：送到 " .. nodeName(job.destId))
    else
      jobRefreshOffers()
      if #jobOffers > 0 then
        coop.offerPicker = true
        setToast("货运板：按 1/2/3 选择合同，E 关闭")
        pushState()
      else
        setToast("这一带暂时没有可接的合同")
      end
    end
  elseif t == "job_accept" then
    if coop.offerPicker and job == nil and s.index ~= nil then
      local idx = tonumber(s.index) or 0
      if jobAccept(idx) then
        coop.offerPicker = false
        coop.saveDirty = true
        setToast("已接合同：送到 " .. nodeName(job.destId))
      else
        setToast("没有这张合同")
      end
      pushState()
    end
  elseif t == "job_close" then
    coop.offerPicker = false
    pushState()
  elseif t == "job_reroll" then
    local okReroll = false
    if jobReroll ~= nil then okReroll = jobReroll() end
    print(string.format("[coop-offer] reroll=%s offers=%d",
                        tostring(okReroll), #jobOffers))
    if okReroll then
      coop.saveDirty = true
      pushState()
    end
  elseif t == "trade" then
    local idx = tonumber(s.index) or 0
    local okTrade = false
    if doTrade ~= nil then okTrade = doTrade(idx) end
    print(string.format("[coop-offer] trade=%d ok=%s", idx,
                        tostring(okTrade)))
    if okTrade then
      coop.saveDirty = true
      pushState()
    end
  elseif t == "job_abandon" then
    if job ~= nil then
      jobAbandon()
      coop.saveDirty = true
      pushState()
    end
  elseif t == "horn" then
    honk()
    pushState()
  elseif t == "highbeam" then
    if toggleHighBeam ~= nil then toggleHighBeam() end
    print(string.format("[coop-high] server toggle high=%s lamps=%d",
                        tostring(highBeam), #rvHeadlights))
    pushState()
  elseif t == "firewood" then
    local okWood = false
    if campfireAddWoodAt ~= nil then
      okWood = campfireAddWoodAt(s.x or rv.x, s.z or rv.z)
    end
    if okWood then
      coop.worldSeq = coop.worldSeq + 1
      setToast("添了一根木柴（篝火燃料 +480）")
    end
    print(string.format("[coop-fire] ok=%s wood=%d fuel=%.0f on=%s",
                        tostring(okWood), materials.wood or 0,
                        campfireFuelMin or 0, tostring(campfireOn)))
    pushState()
  elseif t == "berry" then
    local idx = nil
    if nearestReadyBush ~= nil then
      idx = nearestReadyBush(s.x or rv.x, s.z or rv.z, 2.8)
    end
    local okBerry = false
    if idx ~= nil and gatherBerries ~= nil then
      okBerry = gatherBerries(idx)
      if okBerry then coop.worldSeq = coop.worldSeq + 1 end
    end
    print(string.format("[coop-berry] ok=%s bush=%s berries=%d",
                        tostring(okBerry), tostring(idx), inv.berry or 0))
    pushState()
  elseif t == "pond_trap" then
    local px, pz = s.x or rv.x, s.z or rv.z
    local pond = nil
    for _, p in ipairs(ponds or {}) do
      local dx, dz = p.x - px, p.z - pz
      if dx * dx + dz * dz < 4.8 * 4.8 then pond = p break end
    end
    local okTrap = false
    if pond ~= nil and togglePondTrapAt ~= nil then
      okTrap = togglePondTrapAt(pond.x, pond.z)
      if okTrap then coop.worldSeq = coop.worldSeq + 1 end
    end
    print(string.format("[coop-pond] ok=%s trap=%s rawfish=%d",
                        tostring(okTrap), tostring(pondTrap ~= nil),
                        inv.rawfish or 0))
    pushState()
  elseif t == "windmill_water" then
    local okWater = false
    if collectWindmillWater ~= nil then okWater = collectWindmillWater() end
    print(string.format("[coop-water] ok=%s water=%.1f cd=%.0f",
                        tostring(okWater), water or 0,
                        windmillWaterMin or 0))
    if okWater then setToast("风车水泵接了一些水") end
    pushState()
  elseif t == "toggle_chains" then
    chainsOn = not (chainsOn ~= false)
    print(string.format("[coop-chains] on=%s", tostring(chainsOn)))
    setToast(chainsOn and "已装上防滑链" or "已取下防滑链")
    pushState()
  elseif t == "vending" then
    local okBuy = false
    if buyVendingSnack ~= nil then okBuy = buyVendingSnack() end
    print(string.format("[coop-vending] ok=%s metal=%d", tostring(okBuy),
                        materials.metal or 0))
    if okBuy then pushState() end
  elseif t == "woodpile" then
    local okWood = false
    if gatherCampWoodpile ~= nil then okWood = gatherCampWoodpile() end
    print(string.format("[coop-wood] ok=%s wood=%d cd=%.0f",
                        tostring(okWood), materials.wood or 0,
                        campWoodMin or 0))
    if okWood then pushState() end
  elseif t == "read_note" then
    local idx = tonumber(a.index) or 0
    local n = loreNotes and loreNotes[idx] or nil
    local okNote = false
    if n ~= nil then
      local d = math.sqrt((n.x - (s.x or rv.x)) ^ 2 + (n.z - (s.z or rv.z)) ^ 2)
      if d <= 2.6 and not notesFound[n.id] then
        okNote = readLoreNote(idx)
      end
    end
    print(string.format("[coop-note] ok=%s idx=%d mask=%s", tostring(okNote),
                        idx, notesMask()))
    if okNote then pushState() end
  elseif t == "repair" then
    local before = (parts and parts.engine) or 100
    local okRep = false
    if fieldRepair ~= nil then okRep = fieldRepair() end
    print(string.format("[coop-repair] ok=%s engine=%.0f->%.0f kits=%d",
                        tostring(okRep), before,
                        (parts and parts.engine) or 0, inv.repairkit or 0))
    pushState()
  elseif t == "watertower" then
    local okTower = false
    if repairWaterTower ~= nil then okTower = repairWaterTower() end
    print(string.format("[coop-tower] ok=%s fixed=%s",
                        tostring(okTower), tostring(waterTowerFixed)))
    if okTower then
      coop.saveDirty = true
      pushState()
    end
  elseif t == "fuelpump" then
    local nd = nodeById ~= nil and nodeById("gasstop") or nil
    if nd ~= nil then
      local dx, dz = rv.x - nd.x, rv.z - nd.z
      if dx * dx + dz * dz < 12 * 12 then
        local okPump = false
        if repairFuelPumpAt ~= nil then okPump = repairFuelPumpAt(nd) end
        print(string.format("[coop-pump] ok=%s fixed=%s",
                            tostring(okPump), tostring(fuelPumpFixed)))
        if okPump then
          coop.saveDirty = true
          pushState()
        end
      else
        setToast("把房车开到加油站才能修油泵")
      end
    end
  elseif t == "refuel_can" then
    local before = fuel or 0
    local okFuel = false
    if useFuelCan ~= nil then okFuel = useFuelCan() end
    print(string.format("[coop-fuel] ok=%s fuel=%.1f->%.1f cans=%d",
                        tostring(okFuel), before, fuel or 0, inv.fuelcan or 0))
    pushState()
  elseif t == "workbench_repair" then
    local before = (parts and parts.engine) or 100
    local okFix = false
    if repairWorstPart ~= nil then okFix = repairWorstPart() end
    print(string.format("[coop-shop] ok=%s engine=%.0f->%.0f metal=%d",
                        tostring(okFix), before,
                        (parts and parts.engine) or 0,
                        (materials and materials.metal) or 0))
    pushState()
  elseif t == "mast_repair" then
    local mx = (radioMast and radioMast.x) or 1e9
    local mz = (radioMast and radioMast.z) or 1e9
    local dx, dz = (rv.x or 0) - mx, (rv.z or 0) - mz
    local near = dx * dx + dz * dz < 12 * 12
    local okMast = false
    if near and repairRadioMast ~= nil then okMast = repairRadioMast() end
    print(string.format("[coop-mast] ok=%s near=%s fixed=%s metal=%d",
                        tostring(okMast), tostring(near),
                        tostring(radioMastFixed),
                        (materials and materials.metal) or 0))
    pushState()
  elseif t == "ping" then
    local idx = 0
    for i = 1, MAX_SLOTS do
      if coop.slots[i].client == clientId then idx = i break end
    end
    local px, pz = s.x or rv.x, s.z or rv.z
    coop.pingX, coop.pingZ = px, pz
    coop.pingT, coop.pingSlot = 12, idx
    setToast(string.format("P%d 标记了位置 (%.0f, %.0f)", idx, px, pz))
    print(string.format("[coop-ping] slot=%d pos=(%.0f,%.0f) t=%.0f",
                        idx, px, pz, coop.pingT))
    pushState()
  elseif t == "eat" then
    local id = chooseFood()
    if id ~= nil and useItem(id) then
      setToast("吃了 " .. itemName(id) .. "（饥饿/口渴已恢复）")
    else
      setToast("背包里没有吃的")
    end
  elseif t == "drink" then
    if water >= 0.5 then
      water = water - 0.5
      needs.thirst = math.min(100, needs.thirst + 25)
      setToast("喝了一杯水（口渴 +25）")
    else
      setToast("水箱空了")
    end
  elseif t == "cook" then
    if not hasModule("stove") then
      setToast("没有灶台")
    elseif cookRecipe("meal") then
      setToast("灶台做好一份热饭")
    else
      setToast("做不了：缺少生食材/水/电力")
    end
  elseif t == "campfire_cook" then
    local okCamp = false
    if cookAtCampfire ~= nil then okCamp = cookAtCampfire() end
    print(string.format("[coop-campfire] ok=%s fire=%s fuel=%.0f",
                        tostring(okCamp), tostring(campfireOn),
                        campfireFuelMin or 0))
    if okCamp then pushState() end
  elseif t == "nap" then
    local okNap = false
    if napInBed ~= nil then okNap = napInBed() end
    print(string.format("[coop-nap] ok=%s clock=%.0f energy=%.0f",
                        tostring(okNap), (clock or 0) % 1440,
                        needs.energy or 0))
    if okNap then pushState() end
  elseif t == "sleep" then
    advanceGameMinutes(360)
    needs.energy = math.min(100, needs.energy + 55)
    setToast("在房车床上睡了 6 小时（体力 +55）")
  elseif t == "search" then
    local idx = tonumber(a.index) or 0
    local c = crates[idx]
    if c == nil then
      -- 附近有路边补给箱时，按 E 直接搜刮
      local ci = nil
      if nearestReadyCache ~= nil then
        ci = nearestReadyCache(s.x or rv.x, s.z or rv.z, 2.9)
      end
      if ci ~= nil and lootRoadCache ~= nil then
        local okCache = lootRoadCache(ci)
        if okCache then
          coop.worldSeq = coop.worldSeq + 1
          setToast("搜到一个路边补给箱")
        end
        print(string.format("[coop-cache] ok=%s idx=%d metal=%d",
                            tostring(okCache), ci, materials.metal or 0))
        pushState()
        return
      end
      setToast("物资箱已经不在了")
      return
    end
    local d = math.sqrt((c.x - s.x) ^ 2 + (c.z - s.z) ^ 2)
    if d > 5.5 and not coop.actionsDemo then
      setToast("离物资箱太远（先走近再搜）")
      return
    end
    searchCrate(idx)
    bankStopBag(1.0)
    coop.worldSeq = coop.worldSeq + 1
    coop.carrySlot = s.slotIndex or 0
    coop.carryT = 1.2
    setToast("搜到一个物资箱（材料/物品已进共享背包）")
  elseif t == "toggle_stove" then
    local inst = findInstanceByCat("stove")
    if inst ~= nil then
      inst.on = not (inst.on ~= false)
      coop.worldSeq = coop.worldSeq + 1
      recomputeStats()
      setToast(inst.on and "灶台已打开" or "灶台已关闭")
    end
  elseif t == "cook" then
    local stoveOn = furnState("stove")
    local okCook = false
    if stoveOn and cookRecipe ~= nil then okCook = cookRecipe("meal") end
    print(string.format("[coop-cook] ok=%s stove=%s meal=%d water=%.0f",
                        tostring(okCook), tostring(stoveOn),
                        inv.meal or 0, water or 0))
    pushState()
  end
end

local function drainCommands()
  for _ = 1, 64 do
    local cmd = NetCommand()
    if cmd == nil then break end
    if cmd.name == "game_cmd" then
      local a = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then a = Json.Parse(cmd.args) end
      if type(a) == "table" then serverHandleCommand(cmd.client, a) end
    end
  end
end

local function coopSave()
  if not (coop.active and coop.isServer) then return end
  local ok = saveLayout()
  if ok then
    print(string.format("[coop-main-server] saved state rv=(%.2f,%.2f) crates=%d slots=%d",
          rv.x, rv.z, #crates, #coop.slots))
  else
    print("[coop-main-server] save failed")
  end
end

local function smoothStep(t)
  t = clamp(t, 0.0, 1.0)
  return t * t * (3.0 - 2.0 * t)
end

-- Scripted verification walk for coop_ruin.txt: 3-5s enter through the front
-- door, 5-8s stand inside the store, 8-10s leave.
local function poiDemoPose(slotIndex, t)
  local nd = nodeById(coop.poiNode or "ruin")
  if nd == nil then return nil end
  -- The first cycle covers the initial join/world-sync window; loop the demo
  -- afterwards so a snapshot taken a little later still sees a full approach.
  if t >= 10.0 then t = (t - 10.0) % 10.0 end
  local cx, cz = poiCenter(nd)
  local lane = cx
  local outsideZ = cz + 5.6 + (slotIndex - 1) * 1.1
  local insideZ = cz + 0.7
  local side = (slotIndex == 1) and -1.15 or 1.15
  if t < 3.0 then
    return lane, outsideZ
  elseif t < 5.0 then
    local k = smoothStep((t - 3.0) / 2.0)
    return lane, outsideZ + (insideZ - outsideZ) * k
  elseif t < 8.0 then
    local k = smoothStep((t - 5.0) / 1.2)
    return lane + side * k, insideZ
  elseif t < 10.0 then
    local k = smoothStep((t - 8.0) / 2.0)
    local x = lane + side * (1.0 - math.min(1.0, k * 2.0))
    local z = insideZ + (outsideZ - insideZ) * math.max(0.0, (k - 0.5) * 2.0)
    return x, z
  end
  return lane, outsideZ
end

local function poiInsideCount()
  local n = 0
  local nd = nodeById(coop.poiNode or "ruin")
  if nd == nil then return 0 end
  local cx, cz = poiCenter(nd)
  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    if s ~= nil and s.joined and math.abs(s.x - cx) < POI_HALF_X and
       math.abs(s.z - cz) < POI_HALF_Z then
      n = n + 1
    end
  end
  return n
end

local function serverUpdate(dt)
  drainCommands()
  coop.autoT = coop.autoT + dt
  if (coop.pingT or 0) > 0 then
    coop.pingT = math.max(0, coop.pingT - dt)
  end
  -- 夜间篝火烟味也会招来感染者（与单机一致）
  local smokeDanger = false
  if campfire ~= nil and campfireOn ~= false and
     isNight ~= nil and isNight() and math.abs(rv.speed or 0) < 0.4 then
    local sdx, sdz = rv.x - campfire.x, rv.z - campfire.z
    smokeDanger = campfireSmokeRisk(true, true, math.sqrt(sdx * sdx + sdz * sdz))
  end
  if smokeDanger then
    coop.smokeT = (coop.smokeT or 0) + dt
    if coop.smokeT >= 180 then
      coop.smokeT = 0
      local chance = coop.smokeForce and 1.0 or 0.25
      coop.smokeForce = false
      if math.random() < chance and spawnDriveHorde ~= nil then
        spawnDriveHorde(1)
        setToast("篝火的烟味引来了感染者——先躲进车里，或远离篝火")
        print("[coop-smoke] horde spawned")
      end
    end
  else
    coop.smokeT = 0
  end

  -- 顺路货运：服务器权威地判定到点（不限驾驶席，任何人在车上开到了就算送达）
  if job ~= nil and job.stage == "carry" then
    local jd = jobRemaining()
    if jd <= JOBS.deliverRadius then
      local destName = nodeName(job.destId)
      local done = (jobArrive ~= nil) and jobArrive() or true
      if done then
        print(string.format("[coop-job] delivered dest=%s jobs=%d weight=%.0fkg",
              destName, jobDelivered, stats.weight))
      else
        print(string.format("[coop-job] stop advanced next=%s",
              tostring(job and job.destId)))
      end
      pushState()
      coop.saveDirty = true
    end
  end

  -- Test-only door collision demo: stand outside the depot doorway, walk into
  -- the closed shutter, then open it and keep walking.
  if coop.doorDemo then
    local nd = nodeById(coop.doorNode or "depot")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      local anyJoined = false
      for i = 1, MAX_SLOTS do
        if coop.slots[i].joined then anyJoined = true end
      end
      if anyJoined then coop.doorT = coop.doorT + dt end
      for i = 1, 2 do
        local s = coop.slots[i]
        if s.joined then
          if coop.doorT < 0.3 then
            s.x, s.z = cx + ((i == 1) and -0.45 or 0.45), cz + 3.4
            s.yaw = math.pi
            s.f, s.s = 0, 0
          else
            s.yaw = math.pi
            s.f, s.s = 1, 0
          end
        end
      end
    end
  end

  if coop.carryT > 0 then
    coop.carryT = coop.carryT - dt
    if coop.carryT <= 0 then
      coop.carryT = 0
      coop.carrySlot = 0
    end
  end

  -- Test-only co-op crafting check: use the authored stove model through the
  -- same cookRecipe hook the player interaction uses.
  if coop.cookDemo and not coop.cookDone and coop.autoT >= 2.0 then
    coop.cookDone = true
    addItem("rawfood", 1)
    local before = inv.meal or 0
    local ok = cookRecipe("meal")
    print(string.format("[coop-cook] stove meal %d->%d ok=%s",
          before, inv.meal or 0, tostring(ok)))
    if ok then
      setToast("合作演示：灶台做好一份热饭")
      pushState()
    end
  end

  -- Test-only interior light toggle: flip lights at 5s and 9s and log the real
  -- lamp count so the SetVisible-vs-Despawn fix is verifiable over the network.
  if coop.lightsDemo then
    coop.lightsDemoT = (coop.lightsDemoT or 0) + dt
    local function lampCount()
      return (interiorLampCount ~= nil) and interiorLampCount() or -1
    end
    if not coop.lightsDemoDone and coop.lightsDemoT >= 5.0 then
      coop.lightsDemoDone = true
      coop.lights = not coop.lights
      applyLights()
      print(string.format("[coop-lights] server toggle on=%s lamps=%d",
                          tostring(coop.lights), lampCount()))
      pushState()
    elseif coop.lightsDemoDone and not coop.lightsDemoDone2 and coop.lightsDemoT >= 9.0 then
      coop.lightsDemoDone2 = true
      coop.lights = not coop.lights
      applyLights()
      print(string.format("[coop-lights] server toggle on=%s lamps=%d",
                          tostring(coop.lights), lampCount()))
      pushState()
    end
  end

  -- Test-only co-op horn: spawn one infected near the RV, honk, and log how
  -- many were scared server-side (proves the server-authoritative effect).
  if coop.hornDemo and not coop.hornDemoDone and coop.autoT >= 3.0 then
    coop.hornDemoDone = true
    local ent = SpawnPrefab("rv_zombie", { x = rv.x + 5, y = 0.8, z = rv.z })
    if ent ~= nil then
      horde[#horde + 1] = { ent = ent, x = rv.x + 5, z = rv.z, speed = 1.5,
                            phase = 0, atkT = 0, life = 20 }
    end
    rv.honkCd = 0
    honk()
    print(string.format("[coop-horn] scared=%d horde=%d", rv.honkScared or 0,
                        #horde))
    pushState()
  end

  -- Test-only co-op refuel: drop fuel to 20L at the camp and let the server
  -- station check refill it (proves single-player/co-op parity).
  if coop.refuelDemo and not coop.refuelDemoDone and coop.autoT >= 3.0 then
    coop.refuelDemoDone = true
    fuel, rv.x, rv.z = 20, 0, 0
    print("[coop-refuel] set fuel=20 at camp")
  end

  -- Test-only co-op gas-station services: low oil/pressure, then service.
  if coop.serviceDemo and not coop.serviceDemoDone and coop.autoT >= 3.0 then
    coop.serviceDemoDone = true
    local nd = nodeById("gasstop")
    if nd ~= nil then rv.x, rv.z = nd.x, nd.z end
    oilLife = 10
    coolant = 40
    rv.tirePressureCold = { 1.8, 1.8, 1.8, 1.8 }
    materials.metal = (materials.metal or 0) + 10
    local oilOk, oilCost = false, 0
    if serviceOilAtGasstop ~= nil then
      oilOk, oilCost = serviceOilAtGasstop()
    end
    local airOk, airCost = false, 0
    if serviceTiresAtGasstop ~= nil then
      airOk, airCost = serviceTiresAtGasstop()
    end
    local coolOk, coolCost = false, 0
    if serviceCoolantAtGasstop ~= nil then
      coolOk, coolCost = serviceCoolantAtGasstop()
    end
    print(string.format(
      "[coop-service] demo oil=%s/%d air=%s/%d coolant=%s/%d oilLife=%.0f pressure=%.1f metal=%d",
      tostring(oilOk), oilCost or 0, tostring(airOk), airCost or 0,
      tostring(coolOk), coolCost or 0, oilLife or 0,
      (rv.tirePressureCold or {})[1] or 0, materials.metal or 0))
    pushState()
  end

  -- Test-only co-op repair: damage the engine, give a kit, repair server-side.
  if coop.repairDemo and not coop.repairDemoDone and coop.autoT >= 3.0 then
    coop.repairDemoDone = true
    if parts ~= nil then parts.engine = 40 end
    inv.repairkit = (inv.repairkit or 0) + 1
    local okRep = false
    if fieldRepair ~= nil then okRep = fieldRepair() end
    print(string.format("[coop-repair] demo ok=%s engine=%.0f kits=%d",
                        tostring(okRep), (parts and parts.engine) or 0,
                        inv.repairkit or 0))
    pushState()
  end

  -- Test-only co-op fuel can: lower fuel, give a can, refuel server-side.
  if coop.fuelDemo and not coop.fuelDemoDone and coop.autoT >= 3.0 then
    coop.fuelDemoDone = true
    fuel = 20
    inv.fuelcan = (inv.fuelcan or 0) + 1
    local okFuel = false
    if useFuelCan ~= nil then okFuel = useFuelCan() end
    print(string.format("[coop-fuel] demo ok=%s fuel=%.1f cans=%d",
                        tostring(okFuel), fuel or 0, inv.fuelcan or 0))
    pushState()
  end

  -- Test-only co-op workbench repair: damage the engine, give materials,
  -- repair the worst part server-side.
  if coop.workbenchDemo and not coop.workbenchDemoDone and coop.autoT >= 3.0 then
    coop.workbenchDemoDone = true
    if parts ~= nil then parts.engine = 40 end
    materials.metal = (materials.metal or 0) + 6
    materials.electronics = (materials.electronics or 0) + 4
    local okFix = false
    if repairWorstPart ~= nil then okFix = repairWorstPart() end
    print(string.format("[coop-shop] demo ok=%s engine=%.0f metal=%d",
                        tostring(okFix), (parts and parts.engine) or 0,
                        (materials and materials.metal) or 0))
    pushState()
  end

  -- Test-only co-op cooking: turn the stove on, give food/water, cook a meal.
  if coop.cookMealDemo and not coop.cookMealDemoDone and coop.autoT >= 3.0 then
    coop.cookMealDemoDone = true
    local inst = findInstanceByCat("stove")
    if inst ~= nil then inst.on = true end
    if recomputeStats ~= nil then recomputeStats() end
    addItem("rawfood", 1)
    water = math.max(water or 0, 20)
    local okCook = false
    if cookRecipe ~= nil then okCook = cookRecipe("meal") end
    print(string.format("[coop-cook] demo ok=%s stove=%s meal=%d water=%.0f",
                        tostring(okCook), tostring(furnState("stove")),
                        inv.meal or 0, water or 0))
    pushState()
  end

  -- Test-only co-op radio mast repair: drive to the mast, give materials,
  -- repair server-side, and log the beacon/map unlock state.
  if coop.mastDemo and not coop.mastDemoDone and coop.autoT >= 3.0 then
    coop.mastDemoDone = true
    radioMastFixed = false
    if radioMast ~= nil then rv.x, rv.z = radioMast.x, radioMast.z end
    materials.metal = (materials.metal or 0) + 10
    materials.electronics = (materials.electronics or 0) + 5
    local okMast = false
    if repairRadioMast ~= nil then okMast = repairRadioMast() end
    print(string.format("[coop-mast] demo ok=%s fixed=%s metal=%d",
                        tostring(okMast), tostring(radioMastFixed),
                        (materials and materials.metal) or 0))
    pushState()
  end

  -- Test-only co-op relay finale: repair state + park at town, complete relay.
  if coop.relayDemo and not coop.relayDemoDone and coop.autoT >= 3.0 then
    coop.relayDemoDone = true
    radioMastFixed, relayDone, relayCard = true, false, nil
    local nd = nodeById("town")
    if nd ~= nil then rv.x, rv.z = nd.x, nd.z end
    materials.metal = (materials.metal or 0) + 20
    local okRelay = false
    if completeSignalRelay ~= nil then okRelay = completeSignalRelay() end
    print(string.format("[coop-relay] demo ok=%s jobs=%d km=%.1f",
                        tostring(okRelay), jobDelivered or 0,
                        (tripDistance or 0) / 1000))
    if okRelay then setToast("信号中继已恢复——联系上了外界！") end
    pushState()
  end

  -- Test-only co-op ping: broadcast a location callout to clients.
  if coop.pingDemo and not coop.pingDemoDone and coop.autoT >= 3.0 then
    coop.pingDemoDone = true
    coop.pingX, coop.pingZ = rv.x + 18, rv.z + 10
    coop.pingT, coop.pingSlot = 12, 1
    setToast(string.format("P1 标记了位置 (%.0f, %.0f)",
                           coop.pingX, coop.pingZ))
    print(string.format("[coop-ping] demo ok=true marker=(%.0f,%.0f) t=%.0f",
                        coop.pingX, coop.pingZ, coop.pingT))
    pushState()
  end

  -- Test-only co-op campfire: move to the fire, give wood, add a log.
  if coop.fireDemo and not coop.fireDemoDone and coop.autoT >= 3.0 then
    coop.fireDemoDone = true
    rv.x, rv.z = campfire and campfire.x or 1.8,
                 campfire and campfire.z or 2.0
    materials.wood = (materials.wood or 0) + 1
    local okWood = false
    if campfireAddWoodAt ~= nil then
      okWood = campfireAddWoodAt(rv.x, rv.z)
    end
    print(string.format("[coop-fire] demo ok=%s wood=%d fuel=%.0f on=%s",
                        tostring(okWood), materials.wood or 0,
                        campfireFuelMin or 0, tostring(campfireOn)))
    if okWood then setToast("添了一根木柴（篝火燃料 +480）") end
    pushState()
  end

  -- Test-only co-op berry: stand next to the first ready bush and pick it.
  if coop.berryDemo and not coop.berryDemoDone and coop.autoT >= 3.0 then
    coop.berryDemoDone = true
    local b = berryBushes and berryBushes[1] or nil
    if b ~= nil then
      rv.x, rv.z = b.x, b.z
      b.ready = true
    end
    local okBerry = false
    if b ~= nil and gatherBerries ~= nil then okBerry = gatherBerries(1) end
    print(string.format("[coop-berry] demo ok=%s berries=%d",
                        tostring(okBerry), inv.berry or 0))
    pushState()
  end

  -- Test-only co-op pond trap: stand by the pond, give materials, place it.
  if coop.pondDemo and not coop.pondDemoDone and coop.autoT >= 3.0 then
    coop.pondDemoDone = true
    local p = ponds and ponds[1] or nil
    if p ~= nil then rv.x, rv.z = p.x, p.z end
    materials.metal = (materials.metal or 0) + 3
    materials.wood = (materials.wood or 0) + 2
    local okTrap = false
    if p ~= nil and togglePondTrapAt ~= nil then
      okTrap = togglePondTrapAt(p.x, p.z)
    end
    print(string.format("[coop-pond] demo ok=%s trap=%s rawfish=%d",
                        tostring(okTrap), tostring(pondTrap ~= nil),
                        inv.rawfish or 0))
    pushState()
  end

  -- Test-only co-op windmill water: stand by the windmill and fill water.
  if coop.waterDemo and not coop.waterDemoDone and coop.autoT >= 3.0 then
    coop.waterDemoDone = true
    if windmill ~= nil then rv.x, rv.z = windmill.x, windmill.z end
    windmillWaterMin = 0
    local okWater = false
    if collectWindmillWater ~= nil then okWater = collectWindmillWater() end
    print(string.format("[coop-water] demo ok=%s water=%.1f cd=%.0f",
                        tostring(okWater), water or 0, windmillWaterMin or 0))
    pushState()
  end

  -- Test-only co-op lore note: stand by the first note and read it.
  if coop.noteDemo and not coop.noteDemoDone and coop.autoT >= 3.0 then
    coop.noteDemoDone = true
    local n = loreNotes and loreNotes[1] or nil
    if n ~= nil then
      rv.x, rv.z = n.x, n.z
      notesFound = {}
      loreRewardDone = false
    end
    local okNote = false
    if n ~= nil and readLoreNote ~= nil then okNote = readLoreNote(1) end
    print(string.format("[coop-note] demo ok=%s mask=%s",
                        tostring(okNote), notesMask()))
    pushState()
  end

  -- Test-only co-op vending machine: stand by it and buy a snack.
  if coop.vendingDemo and not coop.vendingDemoDone and coop.autoT >= 3.0 then
    coop.vendingDemoDone = true
    if vendingMachine ~= nil then
      rv.x, rv.z = vendingMachine.x, vendingMachine.z
    end
    materials.metal = (materials.metal or 0) + 2
    local okBuy = false
    if buyVendingSnack ~= nil then okBuy = buyVendingSnack() end
    print(string.format("[coop-vending] demo ok=%s metal=%d", tostring(okBuy),
                        materials.metal or 0))
    pushState()
  end

  -- Test-only co-op chains toggle.
  if coop.chainsDemo and not coop.chainsDemoDone and coop.autoT >= 3.0 then
    coop.chainsDemoDone = true
    chainsOn = true
    chainsOn = not (chainsOn ~= false)
    print(string.format("[coop-chains] demo on=%s", tostring(chainsOn)))
    pushState()
  end

  -- Test-only co-op vehicle condition sync: force values and print the token.
  if coop.vehDemo and not coop.vehDemoDone and coop.autoT >= 3.0 then
    coop.vehDemoDone = true
    dur, parts.engine, parts.tires, parts.battery = 72, 60, 55, 80
    engineTemp = 95
    rv.blowout, rv.blowoutWheel = true, 2
    print(string.format("[coop-veh] demo token=%s",
                        vehicleConditionToken and vehicleConditionToken() or "-"))
    pushState()
  end

  -- Test-only co-op camp woodpile: stand by it and take a log.
  if coop.woodDemo and not coop.woodDemoDone and coop.autoT >= 3.0 then
    coop.woodDemoDone = true
    rv.x, rv.z = 0.9, 2.9
    campWoodMin = 0
    local okWood = false
    if gatherCampWoodpile ~= nil then okWood = gatherCampWoodpile() end
    print(string.format("[coop-wood] demo ok=%s wood=%d cd=%.0f",
                        tostring(okWood), materials.wood or 0,
                        campWoodMin or 0))
    pushState()
  end

  -- Test-only co-op campfire cooking: lit fire + a raw fish, then cook.
  if coop.campfireDemo and not coop.campfireDemoDone and coop.autoT >= 3.0 then
    coop.campfireDemoDone = true
    setCampfireLit(true)
    campfireFuelMin = math.max(campfireFuelMin or 0, 300)
    inv.rawfish = (inv.rawfish or 0) + 1
    local okCamp = false
    if cookAtCampfire ~= nil then okCamp = cookAtCampfire() end
    print(string.format("[coop-campfire] demo ok=%s fire=%s fuel=%.0f",
                        tostring(okCamp), tostring(campfireOn),
                        campfireFuelMin or 0))
    pushState()
  end

  -- Test-only co-op nap: advance 2 hours.
  if coop.napDemo and not coop.napDemoDone and coop.autoT >= 3.0 then
    coop.napDemoDone = true
    local before = (clock or 0) % 1440
    local okNap = false
    if napInBed ~= nil then okNap = napInBed() end
    print(string.format("[coop-nap] demo ok=%s clock=%.0f->%.0f",
                        tostring(okNap), before, (clock or 0) % 1440))
    pushState()
  end

  -- Test-only co-op water tower: give materials, repair, log water.
  if coop.towerDemo and not coop.towerDemoDone and coop.autoT >= 3.0 then
    coop.towerDemoDone = true
    materials.metal = (materials.metal or 0) + 10
    materials.wood = (materials.wood or 0) + 10
    local okTower = false
    if repairWaterTower ~= nil then okTower = repairWaterTower() end
    print(string.format("[coop-tower] demo ok=%s fixed=%s water=%.0f",
                        tostring(okTower), tostring(waterTowerFixed), water or 0))
    pushState()
  end

  -- Test-only co-op fuel pump: park at the gas station, give materials, repair.
  if coop.fuelPumpDemo and not coop.fuelPumpDemoDone and coop.autoT >= 3.0 then
    coop.fuelPumpDemoDone = true
    local nd = nodeById ~= nil and nodeById("gasstop") or nil
    if nd ~= nil then rv.x, rv.z = nd.x, nd.z end
    materials.metal = (materials.metal or 0) + 10
    materials.electronics = (materials.electronics or 0) + 5
    local okPump = false
    if repairFuelPumpAt ~= nil then okPump = repairFuelPumpAt(nd) end
    print(string.format("[coop-pump] demo ok=%s fixed=%s",
                        tostring(okPump), tostring(fuelPumpFixed)))
    pushState()
  end

  -- Test-only co-op endgame: mark all infrastructure restored and grant reward.
  if coop.restoreDemo and not coop.restoreDemoDone and coop.autoT >= 3.0 then
    coop.restoreDemoDone = true
    radioMastFixed, relayDone = true, true
    waterTowerFixed, fuelPumpFixed = true, true
    wastelandRestored = false
    local okRestore = false
    if checkInfrastructureMilestone ~= nil then
      okRestore = checkInfrastructureMilestone()
    end
    print(string.format("[coop-restore] demo ok=%s restored=%s",
                        tostring(okRestore), tostring(wastelandRestored)))
    pushState()
  end

  -- Test-only co-op high-beam risk: night + high beam + forced timer.
  if coop.highRiskDemo and not coop.highRiskDemoDone and coop.autoT >= 3.0 then
    coop.highRiskDemoDone = true
    clock = 22 * 60
    highBeam = true
    coop.highRiskT = 76
    print(string.format("[coop-highrisk] demo high=%s night=%s timer=%.0f",
                        tostring(highBeam), tostring(isNight ~= nil and isNight()),
                        coop.highRiskT))
  end

  -- Test-only co-op campfire smoke: night + lit fire + forced timer.
  if coop.smokeDemo and not coop.smokeDemoDone and coop.autoT >= 3.0 then
    coop.smokeDemoDone = true
    clock = 22 * 60
    campfireOn = true
    if campfire ~= nil then rv.x, rv.z = campfire.x, campfire.z end
    coop.smokeT = 181
    coop.smokeForce = true
    print(string.format("[coop-smoke] demo night=%s fire=%s timer=%.0f",
                        tostring(isNight ~= nil and isNight()),
                        tostring(campfireOn), coop.smokeT))
  end

  -- Test-only co-op job offer picker: open the board with three offers.
  if coop.offerDemo and not coop.offerDemoDone and coop.autoT >= 3.0 then
    coop.offerDemoDone = true
    jobRefreshOffers()
    coop.offerPicker = (#jobOffers > 0)
    print(string.format("[coop-offer] demo offers=%d token=%s",
                        #jobOffers, offerToken()))
    pushState()
  end

  -- Test-only co-op clinic: wound the player, give cloth/water, park at clinic.
  if coop.clinicDemo and not coop.clinicDemoDone and coop.autoT >= 3.0 then
    coop.clinicDemoDone = true
    local nd = nodeById ~= nil and nodeById("clinic") or nil
    if nd ~= nil then rv.x, rv.z = nd.x, nd.z end
    needs.health = 40
    materials.cloth = math.max(materials.cloth or 0, 2)
    water = math.max(water or 0, 20)
    local healed, cost, note = serviceClinicAtRv()
    print(string.format(
      "[coop-clinic] demo ok=%s health=%.0f cloth=%d water=%.0f",
      tostring(healed), needs.health or 0, materials.cloth or 0, water or 0))
    pushState()
  end

  -- Test-only co-op roadside cache: stand by the first cache and loot it.
  if coop.cacheDemo and not coop.cacheDemoDone and coop.autoT >= 3.0 then
    coop.cacheDemoDone = true
    local c = roadCaches and roadCaches[1] or nil
    if c ~= nil then
      rv.x, rv.z = c.x, c.z
      c.ready = true
    end
    local okCache = false
    if c ~= nil and lootRoadCache ~= nil then okCache = lootRoadCache(1) end
    print(string.format("[coop-cache] demo ok=%s metal=%d cloth=%d",
                        tostring(okCache), materials.metal or 0,
                        materials.cloth or 0))
    pushState()
  end

  -- Test-only co-op freight board: accept the first contract server-side and
  -- broadcast it, so clients can prove the job state crosses the network.
  if coop.jobDemo and not coop.jobDemoDone and coop.autoT >= 3.0 then
    coop.jobDemoDone = true
    jobRefreshOffers()
    local ok = (#jobOffers > 0) and jobAccept(1)
    print(string.format("[coop-job] accept=%s dest=%s cargo=%s x%d weight=%.0fkg total=%.0fkg",
          tostring(ok), tostring(job and job.destId), tostring(job and job.cargo),
          job and job.crates or 0, job and job.weight or 0, stats.weight))
    if ok then pushState() end
  end
  -- Then drive the authoritative RV to the drop-off so the arrival check and
  -- the material payout are exercised over the network.
  if coop.jobDemo and coop.jobDemoDone and not coop.jobDemoDelivered
     and coop.autoT >= 8.0 and job ~= nil then
    coop.jobDemoDelivered = true
    local nd = nodeById(job.destId)
    if nd ~= nil then
      rv.x, rv.z = nd.x, nd.z
      rv.speed = 0
      coop.rv.x, coop.rv.z, coop.rv.speed = nd.x, nd.z, 0
      coop.autoDrive = false
      coop.autoDriveDone = true
      applyRvTransform()
      print(string.format("[coop-job] demo teleport to %s (%.1f,%.1f)", nd.id, nd.x, nd.z))
    end
  end

  -- Server-authoritative glass: a joined player inside a POI shatters its
  -- display windows, and the broken-id list is broadcast in game_state.
  if breakPoiWindowsAt then
    for i = 1, MAX_SLOTS do
      local s = coop.slots[i]
      if s.joined and breakPoiWindowsAt(s.x, s.z, "enter") > 0 then
        print(string.format("[coop-glass] player %d broke the POI windows (server)", i))
        pushState()
      end
    end
  end

  -- Warehouse roll-up door: open while any player is near the loading bay.
  do
    local depot = nodeById("depot")
    if depot ~= nil then
      local dcx, dcz = poiCenter(depot)
      local near = false
      for i = 1, MAX_SLOTS do
        local s = coop.slots[i]
        if s.joined and math.abs(s.x - dcx) < 3.6 and
           (s.z - dcz) > 0.5 and (s.z - dcz) < 4.5 then
          near = true
        end
      end
      -- Door collision demo: hold the shutter closed for the first phase,
      -- then hold it open so the pass-through is unambiguous.
      if coop.doorDemo and coop.doorNode == "depot" then
        near = (coop.doorT >= 5.0)
      end
      if near ~= coop.rollup then
        coop.rollup = near
        print(string.format("[depot-door] %s (server)", near and "open" or "close"))
        -- Push immediately so clients animate the shutter without waiting for
        -- the next 10 Hz state tick.
        pushState()
      end
      -- Drive the authoritative door animation locally too: the server's
      -- collidePoiWalls must see the same open/closed state as the clients.
      if setPoiDoorOpen then setPoiDoorOpen("depot", near) end
    end
  end

  -- Barn sliding door: open while any player is near the barn entrance.
  do
    local farm = nodeById("farm")
    if farm ~= nil then
      local fcx, fcz = poiCenter(farm)
      local near = false
      for i = 1, MAX_SLOTS do
        local s = coop.slots[i]
        if s.joined and math.abs(s.x - fcx) < 3.6 and
           (s.z - fcz) > 0.5 and (s.z - fcz) < 4.5 then
          near = true
        end
      end
      -- Door collision demo: hold the sliding panel closed for the first phase,
      -- then hold it open for the pass-through.
      if coop.doorDemo and coop.doorNode == "farm" then
        near = (coop.doorT >= 5.0)
      end
      if near ~= coop.barnDoor then
        coop.barnDoor = near
        print(string.format("[barn-door] %s (server)", near and "open" or "close"))
        pushState()
      end
      if setPoiSlidingDoorOpen then setPoiSlidingDoorOpen("farm", near) end
    end
  end

  if coop.autoDrive and not coop.autoDriveDone and coop.autoT >= 2.0 and coop.slots[1].joined then
    coop.autoDriveDone = true
    local drv = coop.slots[1]
    drv.driving = true
    drv.inside = true
    drv.seat = "driver"
    drv.f, drv.s = 1, 0
    local sx, sz = seatWorld("driver")
    drv.x, drv.z = sx, sz
    setToast("P1 坐上了驾驶席")
  end
  if coop.actionsDemo and not coop.actionsDone and coop.autoT >= 6.0
     and (coop.slots[1].joined or coop.slots[2].joined) then
    coop.actionsDone = true
    if #crates > 0 then
      searchCrate(1)
      bankStopBag(1.0)
      coop.worldSeq = coop.worldSeq + 1
      coop.carrySlot = 1
      coop.carryT = 1.2
      setToast("自动搜刮：物资箱已进入共享背包")
    end
    local inst = findInstanceByCat("stove")
    if inst ~= nil then
      inst.on = not (inst.on ~= false)
      coop.worldSeq = coop.worldSeq + 1
      recomputeStats()
      setToast("自动切换灶台状态")
    end
  end

  local driver = nil
  for i = 1, MAX_SLOTS do
    if coop.slots[i].joined and coop.slots[i].driving then driver = coop.slots[i] end
  end

  if driver ~= nil then
    if coop.autoDrive then
      -- Hold the throttle only until the RV nears the gas stop; driving into
      -- the POI at full speed would flip it and is not the point of the test.
      driver.f = (rv.z < 40) and 1 or 0
    end
    local target = driver.f * RV_SPEED
    rv.speed = rv.speed + (target - rv.speed) * math.min(1, dt * 2.5)
    -- D (driver.s = +1) steers right, so the front-wheel angle is negative.
    -- The same assist/self-centering curve is used on the authoritative server.
    if updateSteeringCommand ~= nil then
      rv.steerCmd = updateSteeringCommand(-driver.s, dt)
    else
      rv.steerCmd = -driver.s * 0.50
    end
    local physical = false
    if rvBody ~= nil and updateRvPhysics ~= nil and
       rv.wheelBodies ~= nil and PhysicsApplyImpulse ~= nil then
      physical = updateRvPhysics(dt)
    end
    if not physical then
      -- Kinematic fallback for old binaries / missing wheel bodies.
      rv.steerCmd = nil
      rv.yaw = rv.yaw - driver.s * dt * 1.1
      rv.x = rv.x + math.sin(rv.yaw) * rv.speed * dt
      rv.z = rv.z + math.cos(rv.yaw) * rv.speed * dt
      if terrainHeight ~= nil then
        if updateRvSuspension ~= nil then
          updateRvSuspension(dt)
        else
          rv.groundY = terrainFollow(rv.groundY or 0, rv.x, rv.z, dt, 10)
          if updateRvTilt ~= nil then updateRvTilt(dt) end
        end
      end
      if rvBody ~= nil then
        PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + (rv.groundY or 0), z = rv.z })
        PhysicsSetVelocity(rvBody, { x = 0, y = 0, z = 0 })
      end
    end
    rv.x = clamp(rv.x, -WORLD_LIMIT, WORLD_LIMIT)
    rv.z = clamp(rv.z, -WORLD_LIMIT, WORLD_LIMIT)
    coop.rv.x, coop.rv.z, coop.rv.yaw, coop.rv.speed = rv.x, rv.z, rv.yaw, rv.speed
    coop.rv.groundY = rv.groundY or 0
    coop.rv.pitch = rv.pitch or 0
    coop.rv.roll = rv.roll or 0
    local loadRatio = (stats.weight or 0) /
                      ((weightMax and weightMax()) or WEIGHT_MAX)
    local meters = math.abs(rv.speed) * dt
    if fuelBurnRate ~= nil then
      fuel = math.max(0, fuel - fuelBurnRate(rv.speed or 0, loadRatio,
                                             driver and driver.f or 0) * dt)
    else
      fuel = math.max(0, fuel - meters * 0.03)
    end
    if meters > 0 then
      tripDistance = (tripDistance or 0) + meters
      if addDailyProgress ~= nil then addDailyProgress("distance", meters) end
      if checkMilestones ~= nil then checkMilestones("distance", tripDistance) end
    end
    applyRvTransform()
    -- Only players who actually boarded ride with the RV; outside players are
    -- left where they stood (they can walk after the RV stops).
    for i = 1, MAX_SLOTS do
      local s = coop.slots[i]
      if s.joined and s.inside then
        local lx, lz = seatLocal(s.seat or "passenger")
        local wx, wz = rotOf(lx, lz)
        s.x, s.z = wx, wz
        s.yaw = rv.yaw
      end
    end
  else
    rv.speed = 0
    rv.steerCmd = nil
    coop.rv.speed = 0
    coop.rv.pitch = rv.pitch or 0
    coop.rv.roll = rv.roll or 0
    for i = 1, MAX_SLOTS do
      local s = coop.slots[i]
      if s.joined and not s.inside then
        local fx, fz = math.sin(s.yaw), math.cos(s.yaw)
        -- Right vector = forward x up = (-cos yaw, 0, sin yaw).
        local rx, rz = -math.cos(s.yaw), math.sin(s.yaw)
        local nx = s.x + (fx * s.f + rx * s.s) * PLAYER_SPEED * (walkSpeedScale and walkSpeedScale(weather) or 1) * dt
        local nz = s.z + (fz * s.f + rz * s.s) * PLAYER_SPEED * (walkSpeedScale and walkSpeedScale(weather) or 1) * dt
        nx, nz = collidePoiWalls(s.x, s.z, nx, nz)
        s.x, s.z = nx, nz
        if coop.clampDemo then
          s.x = clamp(s.x, -4.0, 4.0)
          s.z = clamp(s.z, -13.0, -6.5)
        else
          s.x = clamp(s.x, -WORLD_LIMIT, WORLD_LIMIT)
          s.z = clamp(s.z, -WORLD_LIMIT, WORLD_LIMIT)
        end
        if terrainHeight ~= nil then
          s.gy = terrainHeight(s.x, s.z)
        end
      end
    end
  end

  -- 合作服务器：停稳在营地/加油站时自动补给（与单机一致：营地免费、
  -- 加油站按油量缺口扣金属；加油站还会换机油/充气）
  coop.refuelCd = (coop.refuelCd or 0) - dt
  if coop.refuelCd <= 0 and math.abs(rv.speed or 0) < 0.4 then
    local stationId = coopStationAtRv and coopStationAtRv() or nil
    if stationId ~= nil then
      coop.refuelCd = 3.0
      local did = false
      if (fuelMax() - (fuel or 0)) > 0.5 then
        local okRefuel, cost = false, 0
        if refuelAtNode ~= nil then okRefuel, cost = refuelAtNode(stationId) end
        if okRefuel then
          if water < waterMax() then water = waterMax() end
          print(string.format(
            "[coop-refuel] node=%s fuel=%.1f water=%.1f metal=%d cost=%d",
            stationId, fuel, water, materials.metal or 0, cost or 0))
          did = true
        end
      end
      if stationId == "gasstop" then
        if serviceOilAtGasstop ~= nil then
          local oilOk, oilCost = serviceOilAtGasstop()
          if oilOk and (oilCost or 0) > 0 then
            print(string.format("[coop-service] oil cost=%d oil=%.0f metal=%d",
                                oilCost, oilLife or 0, materials.metal or 0))
            did = true
          end
        end
        if serviceTiresAtGasstop ~= nil then
          local airOk, airCost = serviceTiresAtGasstop()
          if airOk and (airCost or 0) > 0 then
            print(string.format("[coop-service] air cost=%d metal=%d",
                                airCost, materials.metal or 0))
            did = true
          end
        end
        if serviceCoolantAtGasstop ~= nil then
          local coolOk, coolCost = serviceCoolantAtGasstop()
          if coolOk and (coolCost or 0) > 0 then
            print(string.format("[coop-service] coolant cost=%d coolant=%.0f metal=%d",
                                coolCost, coolant or 0, materials.metal or 0))
            did = true
          end
        end
        if serviceRepairAtGasstop ~= nil then
          local repOk, repCost = serviceRepairAtGasstop()
          if repOk and (repCost or 0) > 0 then
            print(string.format("[coop-service] repair cost=%d metal=%d",
                                repCost, materials.metal or 0))
            did = true
          end
        end
        if serviceWashAtGasstop ~= nil then
          local washOk, washCost = serviceWashAtGasstop()
          if washOk and (washCost or 0) > 0 then
            print(string.format("[coop-service] wash cost=%d dirt=%.2f metal=%d",
                                washCost, rv.dirt or 0, materials.metal or 0))
            did = true
          end
        end
      elseif stationId == "camp" and washAtCampWithWater ~= nil then
        local washOk = washAtCampWithWater()
        if washOk then
          print(string.format("[coop-service] camp wash water=%.0f dirt=%.2f",
                              water or 0, rv.dirt or 0))
          did = true
        end
      end
      if did then
        coop.saveDirty = true
        pushState()
      end
    end
  end

  -- 合作服务器：停稳在诊所旁自动包扎（生命 <70% 时，花 1 布料 + 2L 水）
  coop.clinicCd = (coop.clinicCd or 0) - dt
  if coop.clinicCd <= 0 and math.abs(rv.speed or 0) < 0.4 and
     serviceClinicAtRv ~= nil then
    local clinicNd = nodeById ~= nil and nodeById("clinic") or nil
    if clinicNd ~= nil then
      local cdx, cdz = rv.x - clinicNd.x, rv.z - clinicNd.z
      if cdx * cdx + cdz * cdz < 13 * 13 then
        coop.clinicCd = 5.0
        local healOk, healCost, healNote = serviceClinicAtRv()
        if healOk then
          print(string.format(
            "[coop-clinic] ok=true health=%.0f cloth=%d water=%.0f",
            needs.health or 0, materials.cloth or 0, water or 0))
          coop.saveDirty = true
          pushState()
        end
      end
    end
  end

  -- 合作服务器：修好水塔后停稳在镇上自动补水
  coop.towerCd = (coop.towerCd or 0) - dt
  if coop.towerCd <= 0 and waterTowerFixed and
     math.abs(rv.speed or 0) < 0.4 then
    local townNd = nodeById ~= nil and nodeById("town") or nil
    if townNd ~= nil then
      local tdx, tdz = rv.x - townNd.x, rv.z - townNd.z
      if tdx * tdx + tdz * tdz < 13 * 13 then
        coop.towerCd = 4.0
        if (water or 0) < waterMax() - 0.5 then
          water = waterMax()
          print(string.format("[coop-tower] refill water=%.1f", water))
          coop.saveDirty = true
          pushState()
        end
      end
    end
  end

  -- 合作服务器：夜间远光招感染者（与单机一致）
  coop.highRiskT = (coop.highRiskT or 0) + dt
  if highBeam and isNight ~= nil and isNight() and
     (math.abs(rv.speed or 0) > 1 or coop.highRiskDemo) then
    if coop.highRiskT > 75 then
      coop.highRiskT = 0
      local chance = coop.highRiskDemo and 1.0 or 0.45
      if math.random() < chance and spawnDriveHorde ~= nil then
        spawnDriveHorde(1)
        setToast("远光灯引来了零散感染者——按 H 关远光")
        print("[coop-highrisk] horde spawned")
      end
    end
  else
    coop.highRiskT = math.max(0, coop.highRiskT - dt * 2)
  end

  -- 合作服务器：修好无线电塔并停稳在废弃小镇时完成信号中继
  if radioMastFixed and not relayDone and math.abs(rv.speed or 0) < 0.4 then
    local nd = nodeById("town")
    if nd ~= nil then
      local dx, dz = rv.x - nd.x, rv.z - nd.z
      if dx * dx + dz * dz < 10 * 10 and completeSignalRelay ~= nil then
        local okRelay = completeSignalRelay()
        print(string.format("[coop-relay] ok=%s jobs=%d km=%.1f",
                            tostring(okRelay), jobDelivered or 0,
                            (tripDistance or 0) / 1000))
        if okRelay then setToast("信号中继已恢复——联系上了外界！") end
        pushState()
      end
    end
  end

  if coop.poiDemo then
    local anyJoined = false
    for i = 1, MAX_SLOTS do
      if coop.slots[i].joined then anyJoined = true end
    end
    if anyJoined then coop.poiT = coop.poiT + dt end
    for i = 1, 2 do
      local s = coop.slots[i]
      if s.joined then
        local px, pz = poiDemoPose(i, coop.poiT)
        if px ~= nil then
          s.x, s.z = px, pz
          s.yaw = (coop.poiT < 8.0) and math.pi or 0
        end
      end
    end
  end

  do
    local nd = nodeById(coop.poiNode or "ruin")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      for i = 1, MAX_SLOTS do
        local s = coop.slots[i]
        local inside = math.abs(s.x - cx) < POI_HALF_X and
                       math.abs(s.z - cz) < POI_HALF_Z
        if inside ~= (coop.poiIn[i] == true) then
          coop.poiIn[i] = inside
          if s.joined then
            print(string.format("[coop-poi] P%d %s %s (%.1f,%.1f)",
                  i, inside and "entered" or "exited", coop.poiNode or "poi",
                  s.x, s.z))
          end
        end
      end
    end
  end

  needs.hunger = math.max(0, needs.hunger - 0.8 * dt)
  needs.thirst = math.max(0, needs.thirst - 1.0 * dt)
  needs.energy = math.max(0, needs.energy - 0.35 * dt)
  needs.hygiene = math.max(0, needs.hygiene - 0.15 * dt)
  if needs.hunger <= 0 or needs.thirst <= 0 then
    needs.health = math.max(0, needs.health - 2.0 * dt)
  end
  clock = clock + dt * 2.0
  while clock >= 1440 do
    clock = clock - 1440
    day = day + 1
  end

  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    local ent = coop.proxies[i]
    if ent ~= nil then
      SetPosition(ent, { x = s.x, y = s.gy or 0, z = s.z })
      SetRotationY(ent, s.yaw)
    end
    s.slotIndex = i
  end

  -- Door collision test: report the stopped / passed positions once per phase.
  if coop.doorDemo then
    local nd = nodeById(coop.doorNode or "depot")
    if nd ~= nil then
      local dtx, dtz = poiCenter(nd)
      local front = dtz + POI_HALF_Z
      local d = poiDoors[nd.id]
      local sb = poiBarnDoors[nd.id]
      local cur = d and d.cur or (sb and sb.cur or -1)
      if coop.doorT >= 4.6 and not coop.doorClosedLogged then
        coop.doorClosedLogged = true
        local z1 = coop.slots[1].z
        print(string.format(
          "[door-test] closed: p1 z=%.2f front=%.2f blocked=%s (door cur=%.2f)",
          z1, front, tostring(z1 > front), cur))
      end
      if coop.doorT > 0.5 and not coop.doorCrossed and
         coop.slots[1].z < front then
        coop.doorCrossed = true
        print(string.format(
          "[door-test] crossed: p1 z=%.2f front=%.2f (door cur=%.2f)",
          coop.slots[1].z, front, cur))
      end
      if coop.doorT >= 7.6 and not coop.doorOpenLogged then
        coop.doorOpenLogged = true
        local z1 = coop.slots[1].z
        print(string.format(
          "[door-test] open: p1 z=%.2f inside=%s (door cur=%.2f)",
          z1, tostring(z1 < front), cur))
      end
    end
  end

  coop.stateT = coop.stateT + dt
  if coop.stateT >= 0.2 then
    coop.stateT = 0
    pushState()
  end
  coop.detailT = (coop.detailT or 0) + dt
  if coop.detailT >= 0.5 then
    coop.detailT = 0
    pushDetail()
  end
  coop.poseT = coop.poseT + dt
  if coop.poseT >= 0.05 then
    coop.poseT = 0
    pushPose()
  end
  coop.worldT = coop.worldT + dt
  if coop.worldT >= 1.0 then
    coop.worldT = 0
    pushWorld()
  end

  coop.logT = coop.logT + dt
  if coop.logT >= 2.0 then
    coop.logT = 0
    serverDebugLog()
  end

  coop.saveT = coop.saveT + dt
  if coop.saveT >= 3.0 then
    coop.saveT = 0
    coop.saveDirty = false
    coopSave()
  end
end

-- ---------------------------------------------------------------------------
-- Client
-- ---------------------------------------------------------------------------

local function clientLog(s)
  local p = s.players or {}
  local shop = 0
  local shopNd = nodeById(coop.poiNode or "ruin")
  if shopNd ~= nil then
    local scx, scz = poiCenter(shopNd)
    for i = 1, MAX_SLOTS do
      local q = p[i]
      if q ~= nil and q.j == 1 and math.abs((q.x or 0) - scx) < POI_HALF_X and
         math.abs((q.z or 0) - scz) < POI_HALF_Z then
        shop = shop + 1
      end
    end
  end
  print(string.format(
    "[coop-main-client] seq=%d name=%s slot=%d id=%.0f rv=(%.2f,%.2f,yaw=%.2f) p1=(%.2f,%.2f) p2=(%.2f,%.2f) p3=(%.2f,%.2f) p4=(%.2f,%.2f) fuel=%.1f water=%.1f metal=%d crates=%d meal=%d waterItem=%d stove=%d fridge=%d bed=%d hunger=%.1f furn=%d in1=%d in2=%d in3=%d in4=%d door=%d shop=%d rollup=%s barndoor=%s glass=%s job=%s batt=%.2f goal=%s high=%s",
    s.seq, tostring(GetVar("playerName")), coop.mySlot, coop.myClientId or 0,
    s.rv.x, s.rv.z, s.rv.yaw,
    (p[1] and p[1][2]) or 0, (p[1] and p[1][3]) or 0,
    (p[2] and p[2][2]) or 0, (p[2] and p[2][3]) or 0,
    (p[3] and p[3][2]) or 0, (p[3] and p[3][3]) or 0,
    (p[4] and p[4][2]) or 0, (p[4] and p[4][3]) or 0,
    s.fuel or 0, s.water or 0, (s.materials and s.materials.metal) or 0,
    s.crates or 0, coop.invMeal or 0, coop.invWater or 0,
    (s.furn and s.furn[1] and s.furn[1].on) or 0,
    (s.furn and s.furn[2] and s.furn[2].on) or 0,
    (s.furn and s.furn[3] and s.furn[3].on) or 0,
    (s.needs and s.needs.hunger) or 0, s.furnCount or 0,
    (p[1] and p[1][7]) or 0, (p[2] and p[2][7]) or 0,
    (p[3] and p[3][7]) or 0, (p[4] and p[4][7]) or 0, s.door or 0, shop,
    tostring(s.rollup or 0), tostring(s.barndoor or 0), tostring(s.glass or "-"),
    tostring(s.job or "-"), batteryCharge or 0, tostring(s.goal or "-"),
    tostring(coop.high)))
end

-- Apply one authoritative RV pose (from game_state or the compact game_pose
-- stream) and derive the replicated velocity for client-side extrapolation.
local function applyPoseTable(rv)
  if type(rv) ~= "table" then return end
  coop.rv.x = tonumber(rv.x) or coop.rv.x
  coop.rv.z = tonumber(rv.z) or coop.rv.z
  coop.rv.yaw = tonumber(rv.yaw) or coop.rv.yaw
  coop.rv.speed = tonumber(rv.speed) or 0
  coop.rv.groundY = tonumber(rv.gy) or coop.rv.groundY or 0
  coop.rv.pitch = tonumber(rv.p) or coop.rv.pitch or 0
  coop.rv.roll = tonumber(rv.r) or coop.rv.roll or 0
  local now = coop.netClock or 0
  local prev = coop.rvNet
  if prev ~= nil then
    local dtNet = now - prev.t
    if dtNet > 0.002 then
      local vx = (coop.rv.x - prev.x) / dtNet
      local vz = (coop.rv.z - prev.z) / dtNet
      local cap = RV_SPEED * 1.6 + 2.0
      local sp = math.sqrt(vx * vx + vz * vz)
      if sp > cap then vx, vz = vx * cap / sp, vz * cap / sp end
      coop.rvVel = { x = vx, z = vz,
                     yawRate = coopAngleDelta(coop.rv.yaw, prev.yaw) / dtNet }
    end
  end
  coop.rvNet = { x = coop.rv.x, z = coop.rv.z, yaw = coop.rv.yaw, t = now }
  if coop.predLog and coop.rvPred ~= nil then
    local dx = coop.rvPred.x - coop.rv.x
    local dz = coop.rvPred.z - coop.rv.z
    print(string.format("[pred] err=%.2f age=%.2f v=(%.1f,%.1f) yawRate=%.2f",
      math.sqrt(dx * dx + dz * dz), prev and (now - prev.t) or 0,
      coop.rvVel and coop.rvVel.x or 0, coop.rvVel and coop.rvVel.z or 0,
      coop.rvVel and coop.rvVel.yawRate or 0))
  end
end

local function applyState(s)
  coop.state = s
  coop.seq = tonumber(s.seq) or coop.seq
  if s.rv ~= nil then applyPoseTable(s.rv) end
  coop.fuel = tonumber(s.fuel) or coop.fuel
  coop.water = tonumber(s.water) or coop.water
  coop.day = tonumber(s.day) or coop.day
  coop.clock = tonumber(s.clock) or coop.clock
  coop.lights = (s.lights == 1 or s.lights == true)
  if s.high ~= nil then
    coop.high = (s.high == 1 or s.high == true)
  end
  if s.relay ~= nil then
    coop.relay = tonumber(s.relay) or 0
    radioMastFixed = (coop.relay >= 1)
    relayDone = (coop.relay >= 2)
  end
  if s.tower ~= nil then
    waterTowerFixed = (s.tower == 1)
  end
  if s.pump ~= nil then
    fuelPumpFixed = (s.pump == 1)
  end
  if s.restored ~= nil then
    local was = wastelandRestored
    wastelandRestored = (s.restored == 1)
    if wastelandRestored and not was then
      setToast("荒原基础设施全部恢复")
    end
  end
  if s.fire ~= nil and setCampfireLit ~= nil then
    local lit = (s.fire == 1 or s.fire == true)
    if lit ~= campfireOn then setCampfireLit(lit) end
  end
  if s.fireFuel ~= nil and setCampfireFuel ~= nil then
    setCampfireFuel(s.fireFuel)
  end
  if s.oil ~= nil and setOilLife ~= nil then
    setOilLife(s.oil)
  end
  if s.coolant ~= nil then
    coolant = math.max(0, math.min(100, tonumber(s.coolant) or 100))
  end
  if s.veh ~= nil and parseVehicleCondition ~= nil then
    coop.veh = parseVehicleCondition(tostring(s.veh))
    if coop.veh ~= nil and not coop.vehLogged then
      coop.vehLogged = true
      print(string.format("[coop-veh] dur=%d engine=%d tires=%d battery=%d temp=%d",
                          coop.veh.dur, coop.veh.engine, coop.veh.tires,
                          coop.veh.battery, coop.veh.temp))
    end
    if coop.veh ~= nil then
      if coop.veh.brake ~= nil then brakeHeat = coop.veh.brake end
      if coop.veh.pressures ~= nil then
        rv.tirePressureCold = rv.tirePressureCold or {}
        rv.tireTemps = rv.tireTemps or {}
        rv.tireWear = rv.tireWear or {}
        for i = 1, 4 do
          rv.tirePressureCold[i] = coop.veh.pressures[i]
          rv.tireTemps[i] = coop.veh.temps[i]
          rv.tireWear[i] = coop.veh.wear[i]
        end
      end
    end
  end
  if s.warm ~= nil and setWarmth ~= nil then
    setWarmth(s.warm)
  end
  if s.rest ~= nil and setRested ~= nil then
    setRested(s.rest)
  end
  if s.wet ~= nil then
    wetness = math.max(0, math.min(100, tonumber(s.wet) or 0))
  end
  if s.chains ~= nil then
    chainsOn = (s.chains == 1 or s.chains == true)
  end
  if type(s.notes) == "string" then
    for i, d in ipairs(LORE_NOTES or {}) do
      notesFound[d.id] = (s.notes:sub(i, i) == "1")
    end
    if refreshLoreNotes ~= nil then refreshLoreNotes() end
  end
  if s.high ~= nil then
    local hb = (s.high == 1 or s.high == true)
    if hb ~= highBeam then
      highBeam = hb
      -- 已点亮的车灯按新 prefab 重建；没开灯则等下次夜间驾驶
      if #rvHeadlights > 0 and setRvHeadlights ~= nil then
        setRvHeadlights(false)
        setRvHeadlights(true)
      end
    end
  end
  if s.battery ~= nil then
    batteryCharge = tonumber(s.battery) or batteryCharge
  end
  if type(s.materials) == "table" then
    for k, v in pairs(s.materials) do materials[k] = tonumber(v) or 0 end
  end
  if type(s.needs) == "table" then
    for k, v in pairs(s.needs) do needs[k] = tonumber(v) or needs[k] end
  end
  if type(s.inv) == "table" then
    local newInv = {}
    for _, row in ipairs(s.inv) do
      if row.id ~= nil then newInv[row.id] = tonumber(row.n) or 0 end
    end
    inv = newInv
  end
  coop.invMeal = (inv.meal or 0)
  coop.invWater = (inv.water or 0)
  if s.weather ~= nil and s.weather ~= coop.weather then
    coop.weather = s.weather
    setWeather(coop.weather)
  end
  -- 货运合同：dest:crates:cond:flags 或 "-"（客户端 HUD 显示节点名/货况/标记）
  if s.job ~= nil then
    local parts = {}
    for p in string.gmatch(tostring(s.job), "([^:]+)") do parts[#parts + 1] = p end
    if parts[1] == nil or parts[1] == "" or parts[1] == "-" then
      coop.jobDest, coop.jobCrates = nil, 0
      coop.jobCond, coop.jobFlags = 1, 0
    else
      coop.jobDest = parts[1]
      coop.jobCrates = tonumber(parts[2]) or 0
      coop.jobCond = (tonumber(parts[3]) or 100) / 100
      coop.jobFlags = tonumber(parts[4]) or 0
    end
  end
  coop.jobsDone = tonumber(s.jobsDone) or coop.jobsDone
  if s.offers ~= nil and parseOfferToken ~= nil then
    coop.offers = parseOfferToken(tostring(s.offers))
  end
  if s.picker ~= nil then
    coop.offerPicker = (s.picker == 1)
  end
  if s.ping ~= nil and parsePingToken ~= nil then
    local p = parsePingToken(tostring(s.ping))
    if p ~= nil then
      coop.pingX, coop.pingZ = p.x, p.z
      coop.pingT, coop.pingSlot = p.t, p.slot
    else
      coop.pingT = 0
    end
  end
  if s.goal ~= nil then
    local parts = {}
    for p in string.gmatch(tostring(s.goal), "([^:]+)") do parts[#parts + 1] = p end
    if parts[1] == nil or parts[1] == "" or parts[1] == "-" then
      coop.goalName, coop.goalProgress, coop.goalTarget, coop.goalDone = nil, 0, 0, false
    else
      coop.goalName = parts[1]
      coop.goalProgress = tonumber(parts[2]) or 0
      coop.goalTarget = tonumber(parts[3]) or 0
      coop.goalDone = (tonumber(parts[4]) or 0) ~= 0
    end
  end

  if type(s.players) == "table" then
    for i, p in ipairs(s.players) do
      local st = coop.slots[i]
      if st ~= nil and type(p) == "table" then
        st.client = p[1] or 0
        st.joined = (p[6] == 1)
        st.x = p[2] or st.x
        st.z = p[3] or st.z
        st.yaw = p[4] or st.yaw
        st.gy = tonumber(p[5]) or st.gy or 0
        st.driving = (p[8] == 2)
        st.inside = (p[7] == 1)
        st.seat = (p[8] == 2) and "driver" or ((p[8] == 1) and "passenger" or nil)
        st.key = p[9] or st.key
      end
    end
  end
  if s.door ~= nil then
    coop.doorTarget = (s.door == 1) and (math.pi * 0.5) or 0
  end

  if type(s.players) == "table" and coop.myClientId ~= nil then
    for i, p in ipairs(s.players) do
      if type(p) == "table" and p[1] == coop.myClientId then
        coop.mySlot = i
        if not coop.haveSelf then
          coop.haveSelf = true
          coop.localPos.x = p[2] or 0
          coop.localPos.z = p[3] or 0
          coop.localPos.yaw = p[4] or 0
          coop.lookYaw = p[4] or 0
        else
          local dx, dz = (p[2] or 0) - coop.localPos.x,
                         (p[3] or 0) - coop.localPos.z
          local d = math.sqrt(dx * dx + dz * dz)
          if d > 1.5 then
            coop.localPos.x, coop.localPos.z = p[2] or 0, p[3] or 0
          else
            coop.localPos.x = coop.localPos.x + dx * 0.25
            coop.localPos.z = coop.localPos.z + dz * 0.25
          end
        end
        if p[9] ~= nil then SetVar("netControlKey", p[9]) end
        break
      end
    end
  end

  if s.seq ~= nil and s.seq % 20 == 0 and s.seq ~= coop.lastLogSeq and s.rv ~= nil then
    coop.lastLogSeq = s.seq
    clientLog(s)
  end
end

local function clientUpdate(dt)
  coop.myClientId = tonumber(GetVar("myClientId")) or coop.myClientId
  coop.netClock = (coop.netClock or 0) + dt

  for _ = 1, 32 do
    local cmd = NetCommand()
    if cmd == nil then break end
    if cmd.name == "game_state" then
      local s = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then s = Json.Parse(cmd.args) end
      if type(s) == "table" then applyState(s) end
    elseif cmd.name == "game_detail" then
      local s = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then s = Json.Parse(cmd.args) end
      if type(s) == "table" then applyState(s) end
    elseif cmd.name == "game_pose" then
      local s = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then s = Json.Parse(cmd.args) end
      if type(s) == "table" and s.rv ~= nil then applyPoseTable(s.rv) end
    elseif cmd.name == "game_event" then
      local s = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then s = Json.Parse(cmd.args) end
      if type(s) == "table" and s.text ~= nil and s.id ~= nil
         and s.id ~= coop.lastEventId then
        coop.lastEventId = s.id
        coop.toast = s.text
        coop.toastT = 3.0
      end
    elseif cmd.name == "game_world" then
      local w = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then w = Json.Parse(cmd.args) end
      if type(w) == "table" and w.furniture ~= nil then
        local seq = tonumber(w.worldSeq) or 0
        if seq ~= coop.worldSeqApplied then
          local part = math.max(1, math.floor(tonumber(w.part) or 1))
          local total = math.max(1, math.floor(tonumber(w.total) or 1))
          if total <= 1 then
            coop.worldSeqApplied = seq
            coop.worldParts = nil
            applyFurnitureList(w.furniture)
          else
            if coop.worldParts == nil or coop.worldParts.seq ~= seq then
              coop.worldParts = { seq = seq, total = total, parts = {} }
            end
            coop.worldParts.parts[part] = w.furniture
            local complete = true
            for i = 1, total do
              if coop.worldParts.parts[i] == nil then complete = false break end
            end
            if complete then
              local all = {}
              for i = 1, total do
                for _, e in ipairs(coop.worldParts.parts[i]) do all[#all + 1] = e end
              end
              coop.worldSeqApplied = seq
              coop.worldParts = nil
              applyFurnitureList(all)
            end
          end
        end
      end
    elseif cmd.name == "game_crates" then
      local w = nil
      if type(cmd.args) == "string" and cmd.args ~= "" then w = Json.Parse(cmd.args) end
      if type(w) == "table" and w.crates ~= nil then
        local seq = tonumber(w.worldSeq) or 0
        coop.crateList = w.crates
        if seq ~= coop.crateSeqApplied then
          coop.crateSeqApplied = seq
          rebuildCrates(w.crates)
        end
      end
    end
  end

  -- Glass is broken by the server, which broadcasts id:seed pairs; the client
  -- rebuilds the exact same layout in applyPoiGlassState (no local prediction,
  -- otherwise the client's random seed would diverge from the server's).

  -- Server-authoritative warehouse roll-up door.
  if setPoiDoorOpen and coop.state ~= nil and coop.state.rollup ~= nil then
    setPoiDoorOpen("depot", tonumber(coop.state.rollup) == 1)
  end

  -- Server-authoritative barn sliding door.
  if setPoiSlidingDoorOpen and coop.state ~= nil and coop.state.barndoor ~= nil then
    setPoiSlidingDoorOpen("farm", tonumber(coop.state.barndoor) == 1)
  end

  -- Server-authoritative broken glass list (comma separated POI ids).
  if applyPoiGlassState and coop.state ~= nil and coop.state.glass ~= nil then
    applyPoiGlassState(tostring(coop.state.glass))
  end

  local mx, my = InputMouseX(), InputMouseY()
  coop.lookYaw = coop.lookYaw - mx * 0.0025
  coop.lookPitch = clamp(coop.lookPitch - my * 0.0025, -0.95, 0.65)

  local f = clamp(InputAxis("forward"), -1, 1)
  local s = clamp(InputAxis("strafe"), -1, 1)
  local driving = false
  local inside = false
  local me = nil
  if coop.state and coop.state.players and coop.state.players[coop.mySlot] then
    me = coop.state.players[coop.mySlot]
    driving = (me.st == 2)
    inside = (me.ins == 1)
  end

  if not coop.buildMode and ActionPressed("b") then
    setCoopBuildMode(true)
  end
  if coop.buildUi and not coop.buildUiDone and coop.haveSelf then
    coop.buildUiDone = true
    setCoopBuildMode(true)
    coop.buildLayer = "roof"
    coop.buildIndex = 9
  end
  if coop.buildMode then
    f, s = 0, 0
    coopBuildUpdate()
  end
  if inside then
    f, s = 0, 0
  end

  if coop.haveSelf and not driving and not coop.buildMode and not inside then
    local fx, fz = math.sin(coop.lookYaw), math.cos(coop.lookYaw)
    -- Right vector = forward x up = (-cos yaw, 0, sin yaw): D strafes right.
    local rx, rz = -math.cos(coop.lookYaw), math.sin(coop.lookYaw)
    local nx = coop.localPos.x + (fx * f + rx * s) * PLAYER_SPEED * (walkSpeedScale and walkSpeedScale(weather) or 1) * dt
    local nz = coop.localPos.z + (fz * f + rz * s) * PLAYER_SPEED * (walkSpeedScale and walkSpeedScale(weather) or 1) * dt
    nx, nz = collidePoiWalls(coop.localPos.x, coop.localPos.z, nx, nz)
    coop.localPos.x, coop.localPos.z = nx, nz
    if coop.clampDemo then
      coop.localPos.x = clamp(coop.localPos.x, -4.0, 4.0)
      coop.localPos.z = clamp(coop.localPos.z, -13.0, -6.5)
    else
      coop.localPos.x = clamp(coop.localPos.x, -WORLD_LIMIT, WORLD_LIMIT)
      coop.localPos.z = clamp(coop.localPos.z, -WORLD_LIMIT, WORLD_LIMIT)
    end
    coop.localPos.yaw = coop.lookYaw
    if terrainHeight ~= nil then
      coop.localGroundY = terrainFollow(coop.localGroundY or 0,
                                        coop.localPos.x, coop.localPos.z, dt, 14)
    end
    local ent = coop.proxies[coop.mySlot]
    if ent ~= nil then
      SetPosition(ent, { x = coop.localPos.x, y = coop.localGroundY or 0,
                         z = coop.localPos.z })
      SetRotationY(ent, coop.lookYaw)
    end
  end

  coop.sendT = coop.sendT + dt
  if coop.sendT >= 0.1 and GetVar("netConnected") == 1 then
    coop.sendT = 0
    -- Test hook: the coop_drive demo holds the throttle from the client so the
    -- server's physical wheel-body path is exercised.
    if coop.autoDrive then f = 1 end
    if coop.walkDemo then f = 1 end
    Rpc("game_cmd", { type = "input", f = f, s = s, yaw = coop.lookYaw })
  end

  if not coop.buildMode then
    if coop.offerPicker then
      -- 货运板打开时按键只作用于面板，避免误触小睡/维修/添柴/水塔。
      if ActionPressed("1") then Rpc("game_cmd", { type = "job_accept", index = 1 }) end
      if ActionPressed("2") then Rpc("game_cmd", { type = "job_accept", index = 2 }) end
      if ActionPressed("3") then Rpc("game_cmd", { type = "job_accept", index = 3 }) end
      if ActionPressed("4") then Rpc("game_cmd", { type = "trade", index = 1 }) end
      if ActionPressed("5") then Rpc("game_cmd", { type = "trade", index = 2 }) end
      if ActionPressed("6") then Rpc("game_cmd", { type = "trade", index = 3 }) end
      if ActionPressed("7") then Rpc("game_cmd", { type = "trade", index = 4 }) end
      if ActionPressed("8") then Rpc("game_cmd", { type = "trade", index = 5 }) end
      if ActionPressed("9") then Rpc("game_cmd", { type = "trade", index = 6 }) end
      if ActionPressed("t") then Rpc("game_cmd", { type = "trade", index = 7 }) end
      if ActionPressed("y") then Rpc("game_cmd", { type = "trade", index = 8 }) end
      if ActionPressed("u") then Rpc("game_cmd", { type = "trade", index = 9 }) end
      if ActionPressed("r") then Rpc("game_cmd", { type = "job_reroll" }) end
      if ActionPressed("e") then Rpc("game_cmd", { type = "job_close" }) end
    else
      if ActionPressed("f") then Rpc("game_cmd", { type = "drive" }) end
      if ActionPressed("l") then Rpc("game_cmd", { type = "lights" }) end
      if ActionPressed("g") then Rpc("game_cmd", { type = "toggle_stove" }) end
      if ActionPressed("1") then Rpc("game_cmd", { type = "eat" }) end
      if ActionPressed("2") then Rpc("game_cmd", { type = "drink" }) end
      if ActionPressed("3") then Rpc("game_cmd", { type = "sleep" }) end
      if ActionPressed("4") then Rpc("game_cmd", { type = "nap" }) end
      if ActionPressed("0") then Rpc("game_cmd", { type = "job_abandon" }) end
      if ActionPressed("x") then Rpc("game_cmd", { type = "horn" }) end
      if ActionPressed("h") then Rpc("game_cmd", { type = "highbeam" }) end
      if ActionPressed("r") then Rpc("game_cmd", { type = "repair" }) end
      if ActionPressed("q") then Rpc("game_cmd", { type = "refuel_can" }) end
      if ActionPressed("k") then Rpc("game_cmd", { type = "workbench_repair" }) end
      if ActionPressed("c") then Rpc("game_cmd", { type = "cook" }) end
      if ActionPressed("n") then Rpc("game_cmd", { type = "mast_repair" }) end
      if ActionPressed("p") then Rpc("game_cmd", { type = "ping" }) end
      if ActionPressed("u") then Rpc("game_cmd", { type = "watertower" }) end
      if ActionPressed("y") then Rpc("game_cmd", { type = "fuelpump" }) end
      if ActionPressed("t") then Rpc("game_cmd", { type = "firewood" }) end
      if ActionPressed("v") then Rpc("game_cmd", { type = "berry" }) end
      if ActionPressed("z") then Rpc("game_cmd", { type = "pond_trap" }) end
      if ActionPressed("j") then Rpc("game_cmd", { type = "toggle_chains" }) end
      if ActionPressed("o") then maintOpen = not maintOpen end
    end
    if coop.highDemo and not coop.highDemoDone then
      coop.highDemoT = (coop.highDemoT or 0) + dt
      if coop.highDemoT >= 3.0 and GetVar("netConnected") == 1 then
        coop.highDemoDone = true
        Rpc("game_cmd", { type = "highbeam" })
        print("[coop-high] client sent")
      end
    end
    if coop.maintDemo and not coop.maintDemoDone then
      coop.maintDemoT = (coop.maintDemoT or 0) + dt
      if coop.maintDemoT >= 3.0 then
        coop.maintDemoDone = true
        maintOpen = true
        print(string.format("[coop-maint] client open=%s rows=%d",
                            tostring(maintOpen),
                            #(maintenanceRows and maintenanceRows() or {})))
      end
    end
    if ActionPressed("e") and not coop.offerPicker then
      if inside then
        Rpc("game_cmd", { type = "exit" })
      else
        local bx, bz = jobBoard and jobBoard.x or 1e9, jobBoard and jobBoard.z or 1e9
        local bd = math.sqrt((coop.localPos.x - bx) ^ 2 + (coop.localPos.z - bz) ^ 2)
        local dx, dz = doorWorld()
        local dd = math.sqrt((coop.localPos.x - dx) ^ 2 + (coop.localPos.z - dz) ^ 2)
        if bd <= JOBS.boardRadius then
          if coop.offerPicker then
            Rpc("game_cmd", { type = "job_close" })
          else
            Rpc("game_cmd", { type = "job" })
          end
        elseif dd <= 3.5 then
          Rpc("game_cmd", { type = "board" })
        else
          local best, bestD = nil, 999
          local p = coop.state and coop.state.players and coop.state.players[coop.mySlot]
          local px, pz = coop.localPos.x, coop.localPos.z
          if p ~= nil then px, pz = p.x or px, p.z or pz end
          for i, c in ipairs(coop.crateList) do
            local d = math.sqrt((c.x - px) ^ 2 + (c.z - pz) ^ 2)
            if d < bestD then best, bestD = i, d end
          end
          local nearWindmill = windmill ~= nil and
            math.sqrt((windmill.x - px) ^ 2 + (windmill.z - pz) ^ 2) <= 3.8
          local nearVending = vendingMachine ~= nil and
            math.sqrt((vendingMachine.x - px) ^ 2 + (vendingMachine.z - pz) ^ 2) <= 3.0
          local nearWoodpile =
            math.sqrt((0.9 - px) ^ 2 + (2.9 - pz) ^ 2) <= 2.3
          local nearCampfire = campfire ~= nil and
            math.sqrt((campfire.x - px) ^ 2 + (campfire.z - pz) ^ 2) <= 3.4
          local noteIdx = nil
          if nearestLoreNote ~= nil then
            noteIdx = nearestLoreNote(px, pz, 2.4)
          end
          if best ~= nil and bestD <= 5.5 then
            Rpc("game_cmd", { type = "search", index = best })
          elseif noteIdx ~= nil then
            Rpc("game_cmd", { type = "read_note", index = noteIdx })
          elseif nearWoodpile then
            Rpc("game_cmd", { type = "woodpile" })
          elseif nearCampfire then
            Rpc("game_cmd", { type = "campfire_cook" })
          elseif nearVending then
            Rpc("game_cmd", { type = "vending" })
          elseif nearWindmill then
            Rpc("game_cmd", { type = "windmill_water" })
          elseif nearestReadyCache ~= nil and
                 nearestReadyCache(px, pz, 2.9) ~= nil then
            Rpc("game_cmd", { type = "search", index = 0 })
          else
            coop.toast = "附近没有车门/物资箱（走近再按 E）"
            coop.toastT = 2.0
          end
        end
      end
    end
  end

  -- Automated co-op build proof: the first client places a roof solar panel,
  -- then a storage box, then removes the storage box. Both clients receive the
  -- resulting game_world broadcasts.
  if coop.buildDemo and coop.haveSelf and coop.mySlot == 1
     and GetVar("netConnected") == 1 then
    coop.buildDemoT = coop.buildDemoT + dt
    if coop.buildDemoStage == 0 and coop.buildDemoT >= 5.0 then
      coop.buildDemoStage = 1
      Rpc("game_cmd", { type = "place", item = "solar", cx = 0, cz = 0, rot = 0,
                        layer = "roof" })
    elseif coop.buildDemoStage == 1 and coop.buildDemoT >= 6.0 then
      coop.buildDemoStage = 2
      Rpc("game_cmd", { type = "place", item = "storage", cx = 0, cz = 0, rot = 0,
                        layer = "floor" })
    elseif coop.buildDemoStage == 2 and coop.buildDemoT >= 8.0 then
      coop.buildDemoStage = 3
      Rpc("game_cmd", { type = "remove", cx = 0, cz = 0, layer = "floor" })
    end
  end

  -- Automated boarding proof: the first client boards at 5s and exits at 9s.
  if coop.boardDemo and coop.haveSelf and coop.mySlot == 1
     and GetVar("netConnected") == 1 then
    coop.boardDemoT = coop.boardDemoT + dt
    if coop.boardDemoStage == 0 and coop.boardDemoT >= 5.0 then
      coop.boardDemoStage = 1
      Rpc("game_cmd", { type = "board" })
    elseif coop.boardDemoStage == 1 and coop.boardDemoT >= 9.0 then
      coop.boardDemoStage = 2
      Rpc("game_cmd", { type = "exit" })
    end
  end

  -- Door swing (authoritative open/close) then the predicted chassis pose.
  local targetAngle = (coop.state and coop.state.door == 1) and (math.pi * 0.5) or 0
  coop.doorAngle = coop.doorAngle + (targetAngle - coop.doorAngle) * math.min(1, dt * 6)
  rvDoorAngle = coop.doorAngle

  -- Chassis prediction: extrapolate the last snapshot by its measured velocity,
  -- then reconcile the local pose toward it. Small errors blend smoothly (the
  -- render stays ahead of the last snapshot instead of lagging behind it); a
  -- large error (teleport/collision) snaps so the model never drifts away.
  if coop.rvPred == nil then
    coop.rvPred = { x = coop.rv.x, z = coop.rv.z, yaw = coop.rv.yaw }
  end
  local net = coop.rvNet
  local age = net and (coop.netClock - net.t) or 0
  local target = coopPredictPose(net, coop.rvVel, age) or
                 { x = coop.rv.x, z = coop.rv.z, yaw = coop.rv.yaw }
  local pred = coop.rvPred
  local ex, ez = target.x - pred.x, target.z - pred.z
  local err = math.sqrt(ex * ex + ez * ez)
  local k
  if err <= 0.25 or err > 2.0 then
    k = 1.0            -- extrapolation is accurate, or this is a teleport
  else
    k = math.min(1.0, dt * 30.0)  -- smooth a medium correction over ~30 ms
  end
  pred.x = pred.x + ex * k
  pred.z = pred.z + ez * k
  pred.yaw = pred.yaw + coopAngleDelta(target.yaw, pred.yaw) * k
  rv.x, rv.z, rv.yaw = pred.x, pred.z, pred.yaw
  rv.speed = coop.rv.speed or 0
  rv.groundY = coop.rv.groundY or 0
  rv.pitch = coop.rv.pitch or 0
  rv.roll = coop.rv.roll or 0
  if updateRvSuspension ~= nil then
    updateRvSuspension(dt)
    -- The server's physical attitude is authoritative; the local suspension
    -- pass only supplies per-wheel plane/travel for the visual wheel meshes.
    rv.groundY = coop.rv.groundY or rv.groundY
    rv.pitch = coop.rv.pitch or rv.pitch
    rv.roll = coop.rv.roll or rv.roll
  elseif updateRvTilt ~= nil then
    updateRvTilt(dt)
  end
  -- Client-side suspension: the chassis pose is authoritative, but the wheel
  -- bodies are predicted locally so the wheels follow the terrain smoothly.
  if rvBody ~= nil then
    PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + (rv.groundY or 0), z = rv.z })
    PhysicsSetVelocity(rvBody, { x = 0, y = 0, z = 0 })
    if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
  end
  if updateWheelPrediction ~= nil then updateWheelPrediction(dt) end
  fuel, water, day, clock = coop.fuel, coop.water, coop.day, coop.clock
  applyRvTransform()
  -- Inside the RV: hide the exterior shell so the first-person view sees the
  -- interior (the door is a separate mesh and keeps swinging).
  if rvShell ~= nil then SetVisible(rvShell, not inside) end
  applyLights()
  updateDayNight(0)
  recomputeStats()

  coop.animT = coop.animT + dt

  -- Avatars: own = local prediction / first-person, remote = replicated proxy.
  for i = 1, MAX_SLOTS do
    local v = coop.visuals[i]
    if v ~= nil then
      local p = coop.state and coop.state.players and coop.state.players[i]
      local joined = p ~= nil and p.j == 1
      local pInside = p ~= nil and p.ins == 1
      local show = joined and not (pInside and i == coop.mySlot)
                   and not (coop.poiView and i == coop.mySlot)
      SetVisible(v, show)
      if show then
        local px, pz, py
        if i == coop.mySlot and coop.haveSelf and not pInside then
          px, pz, py = coop.localPos.x, coop.localPos.z, coop.lookYaw
        elseif pInside and p ~= nil then
          -- Use the authoritative seat position: the replicated proxy can lag
          -- behind the board teleport and would draw the passenger outside.
          px, pz, py = p.x or 0, p.z or 0, p.y or 0
        else
          local proxy = coop.proxies[i]
          local pos = proxy ~= nil and GetPosition(proxy) or nil
          px = pos and pos.x or (p.x or 0)
          pz = pos and pos.z or (p.z or 0)
          py = p.y or 0
        end
        local phase = coop.animPhase[i]
        local carrying = (coop.state and coop.state.carry == i) and not pInside
        if carrying and phase == "idle" then
          coop.animPhase[i] = "carry"
          PlayAnimation(v, "Carry", true, 0.15, 1.0)
          print(string.format("[coop-anim] player %d carries a crate (Carry loop)", i))
        elseif (not carrying) and phase == "carry" then
          coop.animPhase[i] = "idle"
          PlayAnimation(v, "Idle", true, 0.15, 1.0)
          print(string.format("[coop-anim] player %d finishes carrying (Idle loop)", i))
        elseif phase == nil then
          coop.animPhase[i] = pInside and "sit" or "idle"
          PlayAnimation(v, pInside and "Sit" or "Idle", true, 0.0, 1.0)
        elseif pInside and (phase == "idle" or phase == "stand" or
                            phase == "doorclose") then
          -- Reach the door handle first; the door already swings on state.door.
          coop.animPhase[i] = "dooropen"
          local ok = PlayAnimation(v, "DoorOpen", false, 0.1, 1.0)
          print(string.format(
            "[coop-anim] player %d reaches for the door handle (DoorOpen ok=%s)",
            i, tostring(ok)))
        elseif pInside and phase == "dooropen" and AnimationFinished(v) then
          coop.animPhase[i] = "stepup"
          local ok = PlayAnimation(v, "Step", false, 0.1, 1.0)
          print(string.format(
            "[coop-anim] player %d steps up into the RV (Step ok=%s)",
            i, tostring(ok)))
        elseif pInside and phase == "stepup" and AnimationFinished(v) then
          coop.animPhase[i] = "board"
          local ok = PlayAnimation(v, "Board", false, 0.1, 1.0)
          print(string.format("[coop-anim] player %d boards (Board -> Sit, ok=%s)",
                i, tostring(ok)))
        elseif (not pInside) and (phase == "sit" or phase == "board" or
                                  phase == "dooropen" or phase == "stepup") then
          coop.animPhase[i] = "stand"
          PlayAnimation(v, "Stand", false, 0.1, 1.0)
          print(string.format(
            "[coop-anim] player %d exits (Stand -> DoorClose -> Idle)", i))
        elseif (not pInside) and phase == "stand" and AnimationFinished(v) then
          coop.animPhase[i] = "doorclose"
          local ok = PlayAnimation(v, "DoorClose", false, 0.1, 1.0)
          print(string.format(
            "[coop-anim] player %d pushes the door shut (DoorClose ok=%s)",
            i, tostring(ok)))
        elseif phase == "board" and AnimationFinished(v) then
          coop.animPhase[i] = "sit"
          PlayAnimation(v, "Sit", true, 0.1, 1.0)
          print(string.format("[coop-anim] player %d sits down (Sit loop)", i))
        elseif phase == "doorclose" and AnimationFinished(v) then
          coop.animPhase[i] = "idle"
          PlayAnimation(v, "Idle", true, 0.1, 1.0)
          print(string.format("[coop-anim] player %d stands up (Idle loop)", i))
        end
        SetPosition(v, { x = px, y = (p and p.gy) or 0, z = pz })
        SetScale(v, 1.0, 1.0, 1.0)
        -- Seated passengers face out of the side door so the opening shows the
        -- torso/legs; standing players keep their walk direction.
        local face = pInside and (rv.yaw - math.pi * 0.5) or py
        SetRotationY(v, face + math.pi)
      end
    end
  end

  local px, pz, pyaw
  if coop.haveSelf then
    px, pz, pyaw = coop.localPos.x, coop.localPos.z, coop.lookYaw
  else
    px, pz, pyaw = COOP_SPAWN[1].lx, COOP_SPAWN[1].lz, 0
  end
  if coop.glassView then
    -- Test-only close-up of the active POI's front windows.
    local nd = nodeById(coop.poiNode or "ruin")
    local cx, cz = rv.x, rv.z
    if nd ~= nil then cx, cz = poiCenter(nd) end
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = cx, y = 1.45, z = cz + 2.3 })
    SetVar("cameraYaw", 0.12)
    SetVar("cameraPitch", 0.10)
    SetVar("cameraDist", 5.0)
  elseif coop.carryView then
    -- Test-only camera following slot 1 so the wired Carry clip is visible.
    local p1 = coop.state and coop.state.players and coop.state.players[1]
    local fx, fz = p1 and (p1.x or 0) or 0, p1 and (p1.z or 0) or 0
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = fx, y = 1.05, z = fz })
    SetVar("cameraYaw", 0.85)
    SetVar("cameraPitch", 0.05)
    SetVar("cameraDist", 3.6)
  elseif coop.animDemoEnt ~= nil then
    local p = GetPosition(coop.animDemoEnt)
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = p and p.x or 0, y = 1.0, z = p and p.z or 0 })
    SetVar("cameraYaw", 1.55)
    SetVar("cameraPitch", 0.06)
    SetVar("cameraDist", 3.0)
  elseif coop.poiExt then
    -- Test-only exterior overview: shop + forecourt/canopy from the road side.
    local nd = nodeById(coop.poiNode or "ruin")
    local cx, cz = rv.x, rv.z
    if nd ~= nil then cx, cz = poiCenter(nd) end
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = cx - 2.0, y = 1.4, z = cz })
    SetVar("cameraYaw", 0.30)
    SetVar("cameraPitch", 0.28)
    SetVar("cameraDist", 15.0)
  elseif coop.propView then
    -- Test-only close-up of a POI product/crate cluster.
    local nd = nodeById(coop.poiNode or "ruin")
    local cx, cz = rv.x, rv.z
    if nd ~= nil then cx, cz = poiCenter(nd) end
    local fx, fy, fz, yaw, dist = cx, 0.6, cz, 0.0, 2.2
    local kind = nd and nd.id or ""
    if kind == "farm" then
      -- Packaged crates on the back-wall shelf (centre aisle view).
      fx, fy, fz = cx + 0.55, 1.34, cz - 2.20
      yaw, dist = 0.05, 2.0
    elseif kind == "depot" then
      -- Back-left labelled pallet stack, viewed from the central aisle.
      fx, fy, fz = cx - 1.95, 0.60, cz - 1.15
      yaw, dist = 0.60, 2.4
    elseif kind == "clinic" then
      -- Top row of the glass-front medicine cabinet (best lit).
      fx, fy, fz = cx - 1.40, 1.98, cz - 2.10
      yaw, dist = 0.05, 1.9
    elseif kind == "lakecamp" then
      -- Shelves and stacked supply crates on the left wall.
      fx, fy, fz = cx - 2.45, 1.05, cz + 1.45
      yaw, dist = 1.32, 2.4
    end
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = fx, y = fy, z = fz })
    SetVar("cameraYaw", yaw)
    SetVar("cameraPitch", 0.04)
    SetVar("cameraDist", dist)
  elseif coop.poiView then
    local nd = nodeById(coop.poiNode or "ruin")
    local cx, cz = rv.x, rv.z
    if nd ~= nil then cx, cz = poiCenter(nd) end
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = cx - 0.5, y = 1.15, z = cz - 0.6 })
    SetVar("cameraYaw", 0.55)
    SetVar("cameraPitch", 0.04)
    SetVar("cameraDist", 3.0)
  elseif coop.sitView then
    -- Test-only interior camera: look from the cab toward the passenger seat.
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = 0.6, y = 1.10, z = rv.z - 3.00 })
    SetVar("cameraYaw", 0.0)
    SetVar("cameraPitch", 0.04)
    SetVar("cameraDist", 5.2)
  elseif coop.doorView and coop.mySlot == 2 then
    -- Test-only three-quarter rear camera for inspecting the real door mesh,
    -- the cut opening and the seated passenger.
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = 0.9, y = 1.10, z = rv.z - 3.05 })
    SetVar("cameraYaw", 1.57)
    SetVar("cameraPitch", 0.05)
    SetVar("cameraDist", 6.0)
  elseif inside then
    -- First-person interior view: eye at the seat, shell hidden above.
    local fx, fz = math.sin(pyaw), math.cos(pyaw)
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = px + fx * 2.0, y = 1.55, z = pz + fz * 2.0 })
    SetVar("cameraYaw", pyaw + math.pi)
    SetVar("cameraPitch", -coop.lookPitch)
    SetVar("cameraDist", 2.0)
  elseif driving then
    -- Chase view behind the moving RV (kept for outside observers/tests).
    local fx, fz = math.sin(rv.yaw), math.cos(rv.yaw)
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = rv.x + fx * 1.5, y = 1.5 + (rv.groundY or 0),
                            z = rv.z + fz * 1.5 })
    SetVar("cameraYaw", rv.yaw + math.pi)
    SetVar("cameraPitch", 0.32)
    SetVar("cameraDist", 16.0)
  else
    local fx, fz = math.sin(pyaw), math.cos(pyaw)
    local rx, rz = math.cos(pyaw), -math.sin(pyaw)
    SetVar("cameraMouseLock", 1)
    SetVar("cameraFocus", { x = px + fx * 5.0 + rx * 0.5,
                            y = 1.55 + (coop.localGroundY or 0),
                            z = pz + fz * 5.0 + rz * 0.5 })
    SetVar("cameraYaw", pyaw + math.pi)
    SetVar("cameraPitch", -coop.lookPitch)
    SetVar("cameraDist", 10.0)
  end

  coop.toastT = math.max(0, coop.toastT - dt)
end

-- ---------------------------------------------------------------------------
-- Public API used by garage.lua
-- ---------------------------------------------------------------------------

function coopInitWorld(role)
  coop.role = role
  coop.isServer = (role == "server")
  coop.active = true
  coopRole = role
  coop.predLog = readFlag("coop_pred_log.txt")
  -- The client loads the same garage scene, so static scene entities do not
  -- need reliable snapshot spawns; only the four CTransformBind proxies do.
  SetVar("netReplicateStatic", 0)
  rv.speed = 0
  player.active = false
  if player.ent ~= nil then setPlayerVisible(false) end

  for i = 1, MAX_SLOTS do
    local wx, wz = rotOf(COOP_SPAWN[i].lx, COOP_SPAWN[i].lz)
    local kind = (i == 1) and "player" or ("player" .. i)
    local ent = Spawn(kind, { x = wx, y = 0, z = wz })
    if ent ~= nil then SetRotationY(ent, rv.yaw) end
    coop.proxies[i] = ent
    coop.slots[i] = {
      client = 0, joined = false, slotIndex = i,
      key = (ent ~= nil) and EntityKey(ent) or 0,
      x = wx, z = wz, yaw = rv.yaw, f = 0, s = 0, driving = false,
      inside = false, seat = nil,
    }
  end

  if coop.isServer then
    local text = ReadText("saves/layout.json")
    if text == nil or text == "" then text = ReadText("layout.json") end
    local data = nil
    if text ~= nil and text ~= "" then data = jsonDecode(text) end
    if type(data) == "table" and type(data.modules) == "table" then
      loadLayout() -- standard RV/needs/inventory/furniture/POIs
      if type(data.coop) == "table" then
        coop.lights = not (data.coop.lights == 0 or data.coop.lights == false)
        if type(data.coop.slots) == "table" then
          for i, row in ipairs(data.coop.slots) do
            local s = coop.slots[i]
            if s ~= nil and row.name ~= nil then
              s.name = tostring(row.name)
              s.x = tonumber(row.x) or s.x
              s.z = tonumber(row.z) or s.z
              s.yaw = tonumber(row.yaw) or s.yaw
            end
          end
        end
        if type(data.coop.crates) == "table" then
          rebuildCrates(data.coop.crates)
        else
          spawnCrates()
        end
      else
        spawnCrates()
      end
      copyGlobals()
      for i = 1, MAX_SLOTS do
        local s = coop.slots[i]
        if coop.proxies[i] ~= nil then
          SetPosition(coop.proxies[i], { x = s.x, y = s.gy or 0, z = s.z })
          SetRotationY(coop.proxies[i], s.yaw)
        end
      end
      rv.x, rv.z, rv.yaw = coop.rv.x, coop.rv.z, coop.rv.yaw
      if terrainHeight ~= nil then rv.groundY = terrainHeight(rv.x, rv.z) end
      if updateRvSuspension ~= nil then
        updateRvSuspension(1.0)
      elseif updateRvTilt ~= nil then
        updateRvTilt(1.0)
      end
      applyRvTransform()
      if rvBody ~= nil then
        PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + (rv.groundY or 0), z = rv.z })
        PhysicsSetVelocity(rvBody, { x = 0, y = 0, z = 0 })
      end
      applyLights()
      coop.loadedSave = true
      print(string.format("[coop-main] loaded save rv=(%.2f,%.2f) crates=%d slots=%d fuel=%.1f water=%.1f",
            rv.x, rv.z, #crates, #coop.slots, fuel, water))
    else
      copyGlobals()
      spawnCrates()
      print("[coop-main] no co-op save; fresh world")
    end
    coop.worldSeq = 1
    coop.worldT = 0.99
    coop.clampDemo = readFlag("coop_clamp.txt")
    coop.autoDrive = readFlag("coop_drive.txt")
    coop.predLog = readFlag("coop_pred_log.txt")
    coop.actionsDemo = readFlag("coop_actions.txt")
    coop.cookDemo = readFlag("coop_cook.txt")
    coop.boardDemo = readFlag("coop_board.txt")
    coop.jobDemo = readFlag("coop_job.txt")
    coop.lightsDemo = readFlag("coop_lights.txt")
    coop.hornDemo = readFlag("coop_horn.txt")
    coop.refuelDemo = readFlag("coop_refuel.txt")
    coop.serviceDemo = readFlag("coop_service.txt")
    coop.repairDemo = readFlag("coop_repair.txt")
    coop.fuelDemo = readFlag("coop_fuel.txt")
    coop.workbenchDemo = readFlag("coop_workbench.txt")
    coop.cookMealDemo = readFlag("coop_cookmeal.txt")
    coop.mastDemo = readFlag("coop_mast.txt")
    coop.relayDemo = readFlag("coop_relay.txt")
    coop.pingDemo = readFlag("coop_ping.txt")
    coop.fireDemo = readFlag("coop_fire.txt")
    coop.berryDemo = readFlag("coop_berry.txt")
    coop.pondDemo = readFlag("coop_pond.txt")
    coop.cacheDemo = readFlag("coop_cache.txt")
    coop.waterDemo = readFlag("coop_water.txt")
    coop.noteDemo = readFlag("coop_note.txt")
    coop.vendingDemo = readFlag("coop_vending.txt")
    coop.chainsDemo = readFlag("coop_chains.txt")
    coop.woodDemo = readFlag("coop_wood.txt")
    coop.vehDemo = readFlag("coop_veh.txt")
    coop.campfireDemo = readFlag("coop_campfire.txt")
    coop.napDemo = readFlag("coop_nap.txt")
    coop.clinicDemo = readFlag("coop_clinic.txt")
    coop.towerDemo = readFlag("coop_tower.txt")
    coop.highRiskDemo = readFlag("coop_highrisk.txt")
    coop.smokeDemo = readFlag("coop_smoke.txt")
    coop.fuelPumpDemo = readFlag("coop_pump.txt")
    coop.restoreDemo = readFlag("coop_restore.txt")
    coop.offerDemo = readFlag("coop_offer.txt")
    local doorTest = ReadText("coop_doortest.txt")
    if doorTest ~= nil and doorTest ~= "" then
      local v = string.lower((doorTest:gsub("%s+", "")))
      coop.doorDemo = true
      coop.doorNode = (v == "farm") and "farm" or "depot"
      coop.poiNode = coop.doorNode
    end
    coop.poiDemo = readFlag("coop_ruin.txt") or readFlag("coop_gas.txt") or
                    readFlag("coop_depot.txt") or readFlag("coop_farm.txt") or
                    readFlag("coop_mall.txt") or readFlag("coop_lake.txt") or
                    readFlag("coop_clinic.txt")
    if readFlag("coop_gas.txt") then
      coop.poiNode = "gasstop"
    elseif readFlag("coop_ruin.txt") then
      coop.poiNode = "ruin"
    elseif readFlag("coop_depot.txt") then
      coop.poiNode = "depot"
    elseif readFlag("coop_farm.txt") then
      coop.poiNode = "farm"
    elseif readFlag("coop_mall.txt") then
      coop.poiNode = "mall"
    elseif readFlag("coop_lake.txt") then
      coop.poiNode = "lakecamp"
    elseif readFlag("coop_clinic.txt") then
      coop.poiNode = "clinic"
    end
    if coop.poiDemo then
      local nd = nodeById(coop.poiNode or "ruin")
      if nd ~= nil then
        local cx, cz = poiCenter(nd)
        atNode, curNode = nd.id, nd.id
        rv.x, rv.z, rv.yaw = nd.x, nd.z, 0
        coop.rv = { x = nd.x, z = nd.z, yaw = 0, speed = 0,
                    groundY = 0, pitch = 0, roll = 0 }
        spawnCrates() -- re-roll loot inside the shop
        for i = 1, MAX_SLOTS do
          local s = coop.slots[i]
          if i <= 2 then
            s.x, s.z, s.yaw = cx, cz + 5.6 + (i - 1) * 1.1, math.pi
          end
          if coop.proxies[i] ~= nil then
            SetPosition(coop.proxies[i], { x = s.x, y = s.gy or 0, z = s.z })
            SetRotationY(coop.proxies[i], s.yaw)
          end
        end
        applyRvTransform()
        print(string.format(
          "[coop-poi] demo at %s center=(%.1f,%.1f) crates=%d p1=(%.1f,%.1f) p2=(%.1f,%.1f)",
          nd.id, cx, cz, #crates, coop.slots[1].x, coop.slots[1].z,
          coop.slots[2].x, coop.slots[2].z))
      end
    end
    print(string.format("[coop-main] server init proxies=%d/%d/%d/%d crates=%d furniture=%d",
          coop.slots[1].key, coop.slots[2].key, coop.slots[3].key, coop.slots[4].key,
          #crates, #sortedInstances()))
  else
    for i = 1, MAX_SLOTS do
      local wx, wz = rotOf(COOP_SPAWN[i].lx, COOP_SPAWN[i].lz)
      local v = SpawnPrefab("rv_player", { x = wx, y = 0, z = wz })
      if v ~= nil then
        SetRotationY(v, rv.yaw + math.pi)
        SetVisible(v, false)
      end
      coop.visuals[i] = v
    end
    coop.doorAngle = 0
    coop.doorTarget = 0
    coop.animT = 0
    if readFlag("coop_sitdemo.txt") then
      local sx, sz = rotOf(1.5, -5.0)
      local v = SpawnPrefab("rv_player", { x = sx, y = 0, z = sz })
      if v ~= nil then
        SetRotationY(v, rv.yaw + math.pi)
        local ok = PlayAnimation(v, "Sit", true, 0.2, 1.0)
        print("[coop-anim] sit demo avatar=" .. tostring(ok))
      end
    end
    local ad = ReadText("coop_animdemo.txt")
    if ad ~= nil and ad ~= "" then
      local clip = string.lower((ad:gsub("%s+", "")))
      local clipName = nil
      if clip == "sit" then clipName = "Sit"
      elseif clip == "board" then clipName = "Board"
      elseif clip == "stand" then clipName = "Stand"
      elseif clip == "dooropen" then clipName = "DoorOpen"
      elseif clip == "doorclose" then clipName = "DoorClose"
      elseif clip == "step" then clipName = "Step"
      elseif clip == "carry" then clipName = "Carry"
      end
      if clipName ~= nil then
        local sx, sz = rotOf(4.0, -1.0)
        local v = SpawnPrefab("rv_player", { x = sx, y = 0, z = sz })
        if v ~= nil then
          SetRotationY(v, rv.yaw + math.pi)
          local ok = PlayAnimation(v, clipName, true, 0.0, 1.0)
          coop.animDemo = clipName
          coop.animDemoEnt = v
          print("[coop-anim] demo clip=" .. clipName .. " ok=" .. tostring(ok))
        end
      end
    end
    coop.localPos.x, coop.localPos.z = rotOf(COOP_SPAWN[1].lx, COOP_SPAWN[1].lz)
    coop.lookYaw = rv.yaw
    coop.clampDemo = readFlag("coop_clamp.txt")
    coop.buildDemo = readFlag("coop_build.txt")
    coop.walkDemo = readFlag("coop_walk.txt")
    coop.hornDemo = readFlag("coop_horn.txt")
    coop.highDemo = readFlag("coop_highbeam.txt")
    coop.maintDemo = readFlag("coop_maint.txt")
    coop.refuelDemo = readFlag("coop_refuel.txt")
    coop.serviceDemo = readFlag("coop_service.txt")
    coop.repairDemo = readFlag("coop_repair.txt")
    coop.fuelDemo = readFlag("coop_fuel.txt")
    coop.workbenchDemo = readFlag("coop_workbench.txt")
    coop.cookMealDemo = readFlag("coop_cookmeal.txt")
    coop.mastDemo = readFlag("coop_mast.txt")
    coop.relayDemo = readFlag("coop_relay.txt")
    coop.pingDemo = readFlag("coop_ping.txt")
    coop.fireDemo = readFlag("coop_fire.txt")
    coop.berryDemo = readFlag("coop_berry.txt")
    coop.pondDemo = readFlag("coop_pond.txt")
    coop.cacheDemo = readFlag("coop_cache.txt")
    coop.waterDemo = readFlag("coop_water.txt")
    coop.noteDemo = readFlag("coop_note.txt")
    coop.vendingDemo = readFlag("coop_vending.txt")
    coop.chainsDemo = readFlag("coop_chains.txt")
    coop.woodDemo = readFlag("coop_wood.txt")
    coop.vehDemo = readFlag("coop_veh.txt")
    coop.campfireDemo = readFlag("coop_campfire.txt")
    coop.napDemo = readFlag("coop_nap.txt")
    coop.clinicDemo = readFlag("coop_clinic.txt")
    coop.towerDemo = readFlag("coop_tower.txt")
    coop.highRiskDemo = readFlag("coop_highrisk.txt")
    coop.smokeDemo = readFlag("coop_smoke.txt")
    coop.fuelPumpDemo = readFlag("coop_pump.txt")
    coop.restoreDemo = readFlag("coop_restore.txt")
    coop.offerDemo = readFlag("coop_offer.txt")
    coop.buildUi = readFlag("coop_buildmode.txt")
    coop.boardDemo = readFlag("coop_board.txt")
    coop.sitDemo = readFlag("coop_sitdemo.txt")
    coop.lightsDemo = readFlag("coop_lights.txt")
    coop.doorView = readFlag("coop_doorview.txt")
    coop.sitView = readFlag("coop_sitview.txt")
    coop.poiView = readFlag("coop_poiview.txt")
    coop.poiExt = readFlag("coop_poiext.txt")
    coop.carryView = readFlag("coop_carryview.txt")
    coop.glassView = readFlag("coop_glassview.txt")
    coop.propView = readFlag("coop_propview.txt")
    local doorTest = ReadText("coop_doortest.txt")
    if doorTest ~= nil and doorTest ~= "" then
      local v = string.lower((doorTest:gsub("%s+", "")))
      coop.poiNode = (v == "farm") and "farm" or "depot"
    end
    if readFlag("coop_gas.txt") then
      coop.poiNode = "gasstop"
    elseif readFlag("coop_ruin.txt") then
      coop.poiNode = "ruin"
    elseif readFlag("coop_depot.txt") then
      coop.poiNode = "depot"
    elseif readFlag("coop_farm.txt") then
      coop.poiNode = "farm"
    elseif readFlag("coop_mall.txt") then
      coop.poiNode = "mall"
    elseif readFlag("coop_lake.txt") then
      coop.poiNode = "lakecamp"
    elseif readFlag("coop_clinic.txt") then
      coop.poiNode = "clinic"
    end
    -- Prefab shell cubes are spawned before networking starts; re-assert their
    -- transforms once so the co-op client's draw list uses the authored pose.
    if poiShellParts ~= nil then
      local n = 0
      for _, list in pairs(poiShellParts) do
        for _, p in ipairs(list) do
          -- Nudge once: static prefab entities keep their scene-load culling
          -- bounds unless the transform is actually dirtied.
          SetPosition(p.ent, { x = p.x + 0.0015, y = p.y, z = p.z })
          SetPosition(p.ent, { x = p.x, y = p.y, z = p.z })
          SetScale(p.ent, p.sx, p.sy, p.sz)
          SetVisible(p.ent, true)
          n = n + 1
        end
      end
      print(string.format("[coop-poi] refreshed shell parts=%d", n))
    end
    SetVar("cameraMouseLock", 1)
    applyLights()
    print(string.format("[coop-main] client init proxies=%d/%d/%d/%d",
          coop.slots[1].key, coop.slots[2].key, coop.slots[3].key, coop.slots[4].key))
  end
end

function coopUpdate(dt)
  if not coop.active then return end
  if coop.isServer then
    serverUpdate(dt)
  else
    clientUpdate(dt)
  end
  if updateVehicleLights ~= nil then
    local driving = false
    for i = 1, MAX_SLOTS do
      if coop.slots[i].driving then driving = true end
    end
    updateVehicleLights(driving)
  end
  if updateTaillights ~= nil then updateTaillights() end
  if updateCampfireLight ~= nil then updateCampfireLight(dt) end
  if updateCampfireAudio ~= nil then updateCampfireAudio(dt) end
  if updateNightCrickets ~= nil then updateNightCrickets(dt) end
  if updateDayBirds ~= nil then updateDayBirds(dt) end
  if updateNightHowls ~= nil then updateNightHowls(dt) end
  if updateNightOwls ~= nil then updateNightOwls(dt) end
  if updateCampfireSmoke ~= nil then updateCampfireSmoke(dt) end
  if updateCampfireEmbers ~= nil then updateCampfireEmbers(dt) end
  if wildlifeAnchorStep ~= nil then wildlifeAnchorStep() end
  if updateBirds ~= nil then updateBirds(dt) end
  if updateRabbits ~= nil then updateRabbits(dt) end
  if updateAmbientDeer ~= nil then updateAmbientDeer(dt) end
  if updateButterflies ~= nil then updateButterflies(dt) end
  if updateBerryBushes ~= nil then updateBerryBushes(dt) end
  if updateRoadCaches ~= nil then updateRoadCaches(dt) end
  if updatePuddles ~= nil then updatePuddles(dt) end
  if updatePuddleSplash ~= nil then updatePuddleSplash(dt) end
  if updatePondDucks ~= nil then updatePondDucks(dt) end
  if updateWheelDust ~= nil then updateWheelDust(dt) end
  if updateSnowPatches ~= nil then updateSnowPatches(dt) end
  if updateWindmill ~= nil then updateWindmill(dt) end
  if updatePoiSigns ~= nil then updatePoiSigns() end
  if updateRadioMast ~= nil then updateRadioMast(dt) end
  if updateRvSmoke ~= nil then updateRvSmoke(dt) end
  if updateEngineSteam ~= nil then updateEngineSteam(dt) end
  if updateRvExhaust ~= nil then updateRvExhaust(dt) end
  -- 合作客户端：夜间步行时根据本地位置/视角维护手电
  if not coop.isServer and coop.localPos ~= nil and
     updateCoopFlashlight ~= nil then
    local s = coop.slots[coop.mySlot]
    local inside = s ~= nil and s.inside
    local driving = s ~= nil and s.driving
    updateCoopFlashlight(coop.localPos.x, coop.localPos.z, coop.localGroundY,
                         coop.lookYaw, coop.lookPitch, not inside and not driving)
  end
end

local function drawBar(x, y, w, label, frac, r, g, b)
  local f = clamp(frac, 0, 1)
  DrawText(label, x, y, 11, 0.84, 0.84, 0.78, 1)
  if drawGaugeBar ~= nil then
    drawGaugeBar(x + 72, y, w, 10, f, r, g, b, f < 0.25)
  else
    DrawRect(x + 72, y + 1, w, 9, 0.10, 0.11, 0.13, 0.9)
    DrawRect(x + 72, y + 1, w * f, 9, r, g, b, 0.95)
  end
  DrawText(string.format("%.0f", frac * 100), x + 78 + w, y, 11, 0.88, 0.88, 0.80, 1)
end

-- 队友名字标签：把远端角色位置投影到屏幕，在头顶画 Pn 名字
function coopDrawNameTags(vw, vh)
  if coop.isServer or WorldToScreen == nil then return end
  local lx = (coop.localPos and coop.localPos.x) or 0
  local lz = (coop.localPos and coop.localPos.z) or 0
  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    if s.joined and i ~= coop.mySlot then
      local dx, dz = (s.x or 0) - lx, (s.z or 0) - lz
      if dx * dx + dz * dz < 55 * 55 then
        local sp = WorldToScreen(s.x or 0, (s.gy or 0) + 1.9, s.z or 0)
        if sp ~= nil and sp.x ~= nil and sp.y ~= nil then
          local label = string.format("P%d %s", i, tostring(s.name or ""))
          local w = #label * 6.5
          DrawRect(sp.x - w * 0.5 - 6, sp.y - 3, w + 12, 20,
                   0.04, 0.05, 0.06, 0.55)
          DrawText(label, sp.x - w * 0.5, sp.y, 12, 0.92, 0.94, 0.88, 0.95)
        end
      end
    end
  end
end

-- 联机 HUD 的随身物资摘要（绘制/自检共用）
function coopInvSummary()
  return string.format("箱%d 家具%d 店内%d  热%d 水%d 鱼%d 包%d 罐%d 熏%d",
    #crates, #sortedInstances(), poiInsideCount(),
    inv.meal or 0, inv.water or 0, inv.fish or 0,
    inv.repairkit or 0, inv.fuelcan or 0, inv.smokedfish or 0)
end

-- 当前队友位置标记（世界 HUD 与小地图共用）
function coopPingMarker()
  if (coop.pingT or 0) <= 0 then return nil end
  return { x = coop.pingX or 0, z = coop.pingZ or 0,
           t = coop.pingT or 0, slot = coop.pingSlot or 0 }
end

-- 联机货运板交易按键：4-9 对应前 6 条，T/Y/U 对应后 3 条
function coopTradeKey(i)
  if i == nil then return "?" end
  if i <= 6 then return tostring(i + 3) end
  if i == 7 then return "T" end
  if i == 8 then return "Y" end
  return "U"
end

-- 联机合同选择面板：1-3 接单，4-9/T/Y/U 交易，R 刷新，E 关闭
function drawCoopJobOffers()
  if not coop.offerPicker then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local list = coop.offers or {}
  local trades = TRADES or {}
  local pw = 580
  local tradesH = (#trades > 0) and (36 + #trades * 24) or 0
  local ph = 120 + math.max(1, #list) * 44 + tradesH
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5)
  DrawRect(px, py, pw, ph, 0.04, 0.05, 0.06, 0.95)
  DrawRectOutline(px, py, pw, ph, 0.72, 0.62, 0.38, 0.95)
  drawTextCentered("货运板 · 选择合同", vw * 0.5, py + 12, 20, 0.98, 0.90, 0.68, 1)
  DrawText("1-3 接单   R 刷新   E 关闭", px + pw - 216, py + 16, 12,
           0.68, 0.70, 0.64, 1)
  if #list == 0 then
    DrawText("暂时没有合同", px + 24, py + 64, 14, 0.70, 0.70, 0.64, 1)
  end
  for i, o in ipairs(list) do
    local nd = (nodeById ~= nil) and nodeById(o.destId) or nil
    local name = (nd and nd.name) or tostring(o.destId)
    local f = o.flags or 0
    local tags = ""
    if math.floor(f / 1) % 2 == 1 then tags = tags .. "[急]" end
    if math.floor(f / 2) % 2 == 1 then tags = tags .. "[易碎]" end
    if math.floor(f / 8) % 2 == 1 then tags = tags .. "[易腐]" end
    if math.floor(f / 16) % 2 == 1 then tags = tags .. "[活畜]" end
    if math.floor(f / 32) % 2 == 1 then tags = tags .. "[危险品]" end
    if math.floor(f / 4) % 2 == 1 then tags = tags .. "[2站]" end
    local y = py + 56 + (i - 1) * 44
    DrawRect(px + 16, y - 4, pw - 32, 38, 0.08, 0.09, 0.08, 0.8)
    DrawText("[" .. i .. "]", px + 26, y, 16, 0.96, 0.86, 0.52, 1)
    local cargoName = (jobCargoName and jobCargoName(o.cargoId)) or tostring(o.cargoId)
    DrawText(string.format("%s%s x%d → %s", tags, cargoName, o.crates or 1, name),
             px + 70, y, 14, 0.94, 0.92, 0.84, 1)
    drawTextRight(string.format("金属 x%d", o.payMetal or 0),
                  px + pw - 22, y, 13, 0.88, 0.82, 0.62, 1)
  end
  local ty = py + 56 + math.max(1, #list) * 44 + 10
  if #trades > 0 then
    DrawText("以物易物", px + 26, ty, 14, 0.96, 0.84, 0.56, 1)
    ty = ty + 22
    for i, tr in ipairs(trades) do
      local avail = (tradeAvailable == nil) or tradeAvailable(tr)
      DrawRect(px + 16, ty - 2, pw - 32, 22,
               avail and 0.08 or 0.10, 0.09, 0.07, 0.75)
      DrawText(string.format("[%s]", coopTradeKey(i)), px + 26, ty, 13,
               avail and 0.95 or 0.52, avail and 0.86 or 0.52, 0.54, 1)
      DrawText(tr.name, px + 70, ty, 12,
               avail and 0.90 or 0.58, avail and 0.88 or 0.60, 0.76, 1)
      ty = ty + 24
    end
  end
  DrawText("4-9/T/Y/U 以物易物   R 花 1 金属刷新合同", px + 20, py + ph - 26,
           11, 0.70, 0.72, 0.66, 1)
end

function coopDrawHud()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720

  if drawPanel ~= nil then
    drawPanel(14, 14, 390, 416, {
      radius = 12, accent = { 0.98, 0.86, 0.56 }, alpha = 0.90,
    })
  else
    DrawRect(14, 14, 390, 416, 0.035, 0.045, 0.055, 0.90)
    DrawRectOutline(14, 14, 390, 416, 0.52, 0.50, 0.40, 0.95)
  end
  DrawText("房车合作 · 主世界", 28, 24, 18, 0.99, 0.91, 0.70, 1)
  DrawLine(28, 46, 14 + 390 - 16, 46, 1, 0.85, 0.76, 0.50, 0.25)
  DrawText(string.format("角色 %s   槽位 %d   客户端 %.0f", tostring(coop.role), coop.mySlot,
           coop.myClientId or 0), 26, 50, 11, 0.72, 0.74, 0.70, 1)

  DrawText(string.format("房车  X %.1f  Z %.1f  朝向 %.0f°  速度 %.1f", rv.x, rv.z,
           math.deg(rv.yaw), rv.speed or 0), 26, 72, 12, 0.86, 0.88, 0.82, 1)
  local wetTag = ((wetness or 0) >= 30)
    and string.format("   湿透 %.0f%%", wetness) or ""
  DrawText(string.format("燃油 %.0f%%   水 %.1fL   车门 %s   时间 第%d天 %02d:%02d   灯 %s%s",
           fuel, water, (coop.state and coop.state.door == 1) and "开" or "关",
           day, math.floor(clock / 60) % 24, math.floor(clock % 60),
           coop.lights and "开" or "关", wetTag), 26, 91, 12, 0.80, 0.82, 0.76, 1)
  DrawText(string.format("材料 金属%d 电子%d 布料%d 木材%d",
           materials.metal or 0, materials.electronics or 0,
           materials.cloth or 0, materials.wood or 0), 26, 110, 12, 0.80, 0.82, 0.76, 1)
  DrawText(coopInvSummary(), 26, 128, 11, 0.80, 0.82, 0.76, 1)
  if coop.veh ~= nil then
    local blow = ""
    if coop.veh.blowout then
      local names = { "左前", "右前", "左后", "右后" }
      blow = "  爆胎:" .. (names[coop.veh.blowoutWheel or 1] or "?")
    end
    DrawText(string.format("车况 体%d 引%d 胎%d 电%d 水%d°C 洁%d 甲%d%s",
             coop.veh.dur, coop.veh.engine, coop.veh.tires,
             coop.veh.battery, coop.veh.temp,
             math.floor((1 - (coop.veh.dirt or 0)) * 100 + 0.5),
             coop.veh.armor or 0, blow),
             26, 146, 10, 0.74, 0.80, 0.72, 1)
  end

  drawBar(26, 164, 200, "生命", (needs.health or 0) / 100, 0.85, 0.30, 0.30)
  drawBar(26, 184, 200, "饥饿", (needs.hunger or 0) / 100, 0.88, 0.64, 0.28)
  drawBar(26, 204, 200, "口渴", (needs.thirst or 0) / 100, 0.30, 0.58, 0.88)
  drawBar(26, 224, 200, "体力", (needs.energy or 0) / 100, 0.42, 0.80, 0.42)
  drawBar(26, 244, 200, "卫生", (needs.hygiene or 0) / 100, 0.66, 0.52, 0.86)

  DrawText(string.format("家具  灶台%s 冰箱%s 床%s 咖啡%s 种植%s 工作台%s",
           furnMark("stove"), furnMark("fridge"), furnMark("bed"),
           furnMark("coffee"), furnMark("plant"), furnMark("workbench")),
           26, 272, 11, 0.80, 0.82, 0.76, 1)

  DrawText("玩家", 26, 296, 12, 0.95, 0.88, 0.66, 1)
  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    local text
    if s.joined then
      local tag = ""
      if s.seat == "driver" then tag = " [驾驶]"
      elseif s.inside then tag = " [车内]" end
      text = string.format("P%d 客户端%.0f (%.1f, %.1f)%s%s", i, s.client or 0, s.x, s.z,
                           (i == coop.mySlot) and " ←你" or "", tag)
    else
      text = string.format("P%d 等待加入", i)
    end
    DrawText(text, 26, 314 + (i - 1) * 17, 12, 0.80, 0.82, 0.76, 1)
  end
  DrawText("WASD 移动  L 车灯  F 驾驶  E 搜箱  1 吃  2 喝  3 睡  4 小睡",
           26, 382, 9, 0.66, 0.68, 0.64, 1)
  DrawText("G 灶台  R 维修  Q 加油  K 工台  C 做饭  N 修塔  T 柴  V 果  Z 鱼笼  J 链条",
           26, 394, 9, 0.66, 0.68, 0.64, 1)
  DrawText("O 保养  X 鸣笛  H 远光  P 说明  Y 油泵", 26, 406, 9, 0.66, 0.68, 0.64, 1)

  DrawText(string.format("网络 %s", (GetVar("netConnected") == 1) and "已连接" or "未连接"),
           vw - 170, 22, 12, 0.72, 0.78, 0.76, 1)
  if coop.jobDest ~= nil then
    local jnd = nodeById(coop.jobDest)
    local jd = jnd and math.sqrt((jnd.x - rv.x) ^ 2 + (jnd.z - rv.z) ^ 2) or 0
    local f = coop.jobFlags or 0
    local tags = ""
    if math.floor(f / 1) % 2 == 1 then tags = tags .. "[急]" end
    if math.floor(f / 2) % 2 == 1 then tags = tags .. "[易碎]" end
    if math.floor(f / 8) % 2 == 1 then tags = tags .. "[易腐]" end
    if math.floor(f / 16) % 2 == 1 then tags = tags .. "[活畜]" end
    if math.floor(f / 32) % 2 == 1 then tags = tags .. "[危险品]" end
    if math.floor(f / 4) % 2 == 1 then tags = tags .. "[2站]" end
    DrawText(string.format("货运%s 货物 x%d → %s  %.0fm  货况 %.0f%%  （0 放弃）",
             tags, coop.jobCrates or 0, jnd and jnd.name or coop.jobDest, jd,
             (coop.jobCond or 1) * 100),
             vw - 500, 40, 12, 0.96, 0.86, 0.52, 1)
    local bonusTags = (jobDeliveryBonusTags and jobDeliveryBonusTags()) or ""
    if bonusTags ~= "" then
      DrawText(bonusTags, vw - 500, 56, 11, 0.80, 0.82, 0.70, 1)
    end
  elseif (coop.jobsDone or 0) > 0 then
    DrawText(string.format("已完成货运 %d 单", coop.jobsDone),
             vw - 390, 40, 12, 0.78, 0.82, 0.72, 1)
  end
  if coop.goalName ~= nil then
    DrawText(string.format("今日目标 %s  %d/%d%s", coop.goalName,
             math.min(coop.goalProgress or 0, coop.goalTarget or 0),
             coop.goalTarget or 0, coop.goalDone and "  ✓" or ""),
             vw - 390, 60, 12,
             coop.goalDone and 0.60 or 0.94,
             coop.goalDone and 0.86 or 0.82, 0.52, 1)
  end
  if (coop.relay or 0) == 1 then
    DrawText("信号中继：废弃小镇（停靠完成）", vw - 390, 80, 12,
             0.86, 0.74, 0.42, 1)
  elseif (coop.relay or 0) == 2 then
    DrawText("信号中继已恢复", vw - 390, 80, 12, 0.60, 0.86, 0.60, 1)
  end
  if infrastructureStatusText ~= nil then
    local infra = infrastructureStatusText()
    if infra ~= nil then
      DrawText(infra, vw - 390, 96, 12, 0.78, 0.80, 0.66, 1)
    end
  end

  if coop.buildMode then
    local cat = coopBuildCat()
    local bx, by, bw, bh = 14, vh - 258, 640, 144
    DrawRect(bx, by, bw, bh, 0.035, 0.045, 0.055, 0.92)
    DrawRectOutline(bx, by, bw, bh, 0.62, 0.58, 0.42, 0.95)
    DrawText("建造模式", bx + 14, by + 10, 16, 0.98, 0.90, 0.68, 1)
    DrawText("[1]储物箱 [2]电暖器 [3]娱乐柜 [4]药柜 [5]武器架",
             bx + 14, by + 38, 12, 0.90, 0.90, 0.84, 1)
    DrawText("[6]水槽 [7]单人床 [8]咖啡机 [9]太阳能板",
             bx + 14, by + 56, 12, 0.90, 0.90, 0.84, 1)
    local name = cat and cat.name or "?"
    local cost = cat and costText(cat.cost or {}) or ""
    DrawText(string.format("选中 %s   光标 (%d,%d) %s   旋转 %d°   材料 %s",
             name, coop.buildCx, coop.buildCz,
             (coop.buildLayer == "roof") and "车顶" or "地板",
             (coop.buildRot % 2) * 90, cost),
             bx + 14, by + 78, 12, 0.92, 0.94, 0.88, 1)
    DrawText("J/L 左右  I/K 前后  Tab 层  R 旋转  E 放置  X 拆除  B 退出",
             bx + 14, by + 98, 12, 0.76, 0.78, 0.72, 1)
    DrawText("材料 木" .. (materials.wood or 0) .. " 金" .. (materials.metal or 0) ..
             " 电" .. (materials.electronics or 0) .. " 布" .. (materials.cloth or 0),
             bx + 14, by + 118, 12, 0.76, 0.76, 0.70, 1)
  end

  if not coop.buildMode then
    local me = coop.state and coop.state.players and coop.state.players[coop.mySlot]
    local inside = me ~= nil and me.ins == 1
    local dx, dz = doorWorld()
    local dd = math.sqrt((coop.localPos.x - dx) ^ 2 + (coop.localPos.z - dz) ^ 2)
    local hint = nil
    if inside then hint = "E 下车"
    elseif dd <= 3.5 then hint = "E 上车（乘客席）"
    elseif #coop.crateList > 0 then hint = "E 搜物资箱"
    end
    if hint ~= nil then
      local tw = 18 + #hint * 14
      DrawRect((vw - tw) * 0.5, vh - 128, tw, 28, 0.05, 0.06, 0.07, 0.82)
      DrawRectOutline((vw - tw) * 0.5, vh - 128, tw, 28, 0.55, 0.52, 0.42, 0.9)
      DrawText(hint, (vw - tw) * 0.5 + 10, vh - 121, 13, 0.96, 0.90, 0.72, 1)
    end
  end

  if coop.toastT > 0 and coop.toast ~= "" then
    local tw = math.min(620, 18 + #coop.toast * 14)
    DrawRect((vw - tw) * 0.5, vh - 92, tw, 34, 0.06, 0.07, 0.08, 0.9)
    DrawRectOutline((vw - tw) * 0.5, vh - 92, tw, 34, 0.62, 0.58, 0.42, 0.9)
    DrawText(coop.toast, (vw - tw) * 0.5 + 14, vh - 82, 14, 0.98, 0.92, 0.74, 1)
  end

  -- 队友位置标记：P 键标记后 12 秒内在世界里显示金色标记
  local ping = coopPingMarker()
  if not coop.isServer and ping ~= nil and WorldToScreen ~= nil then
    local py = (terrainHeight and terrainHeight(ping.x, ping.z)) or 0
    local sp = WorldToScreen(ping.x, py + 2.2, ping.z)
    if sp ~= nil and sp.x ~= nil and sp.y ~= nil then
      local d = math.sqrt((ping.x - rv.x) ^ 2 + (ping.z - rv.z) ^ 2)
      DrawLine(sp.x, sp.y, sp.x, sp.y - 26, 2, 1.0, 0.82, 0.30, 0.9)
      DrawCircle(sp.x, sp.y, 5, 1.5, 1.0, 0.82, 0.30, 0.95, false)
      DrawText(string.format("P%d 标记 %.0fm", ping.slot, d),
               sp.x - 42, sp.y - 44, 12, 1.0, 0.86, 0.42, 1)
    end
  end

  -- 联机客户端也显示罗盘与小地图（与单机驾驶 HUD 对齐）
  if not coop.isServer then
    if drawCompass ~= nil then drawCompass(vw) end
    if drawMinimap ~= nil then drawMinimap(vw, vh) end
    if coopDrawNameTags ~= nil then coopDrawNameTags(vw, vh) end
  end
  if drawCoopJobOffers ~= nil then drawCoopJobOffers() end
end

function on_player_join(clientId, name)
  if not coop.active or not coop.isServer then return end
  name = (type(name) == "string") and name or ""
  local slot = nil
  local reclaimed = false
  if name ~= "" then
    for i = 1, MAX_SLOTS do
      if coop.slots[i].name == name then
        slot = coop.slots[i]
        reclaimed = true
        break
      end
    end
  end
  if slot == nil then
    for i = 1, MAX_SLOTS do
      local s = coop.slots[i]
      if not s.joined and (s.name == nil or s.name == "") then slot = s break end
    end
  end
  if slot == nil then
    for i = 1, MAX_SLOTS do
      if not coop.slots[i].joined then slot = coop.slots[i] break end
    end
  end
  if slot == nil then
    print(string.format("[coop-main-server] join client=%.0f refused (all 4 slots busy)", clientId))
    return
  end
  local oldClient = slot.client
  if name ~= "" then slot.name = name end
  slot.joined = true
  slot.client = clientId
  slot.driving = false
  slot.f, slot.s = 0, 0
  if coop.proxies[slot.slotIndex] ~= nil then
    BindPlayerToClient(coop.proxies[slot.slotIndex], clientId)
  end
  print(string.format("[coop-main-server] player_join client=%.0f slot=%d key=%.0f name='%s'%s",
        clientId, slot.slotIndex, slot.key, slot.name or "",
        reclaimed and string.format(" (reconnect, old client=%.0f)", oldClient) or ""))
  coop.worldSeq = coop.worldSeq + 1
  coop.worldT = 0.99
  pushState()
  pushWorld()
  coop.saveDirty = true
end

function on_player_leave(clientId)
  if not coop.active or not coop.isServer then return end
  for i = 1, MAX_SLOTS do
    local s = coop.slots[i]
    if s.client == clientId then
      s.joined = false
      s.client = 0
      s.driving = false
      s.f, s.s = 0, 0
      print(string.format("[coop-main-server] player_leave client=%.0f slot=%d name='%s' (slot kept for reconnect)",
            clientId, s.slotIndex, s.name or ""))
      pushState()
      coop.saveDirty = true
      return
    end
  end
end

function on_server_stop()
  if coop.active and coop.isServer then
    coopSave()
    print("[coop-main-server] final save on shutdown")
  end
end
