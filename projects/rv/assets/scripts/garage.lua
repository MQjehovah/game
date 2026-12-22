-- ===========================================================================
-- Last Caravan 主脚本（Nomad Drive 式第一人称生存改造）
-- 阶段状态机 / 输入编排 / 生命周期
-- 功能模块在 scripts/lc/（加载顺序见 garage.json scripts.items）
-- ===========================================================================

function setBuildMode(on)
  if buildMode == on then return end
  buildMode = on
  gridVisible = false
  if gridFloorEnt ~= nil then SetVisible(gridFloorEnt, false) end
  if gridRoofEnt ~= nil then SetVisible(gridRoofEnt, false) end
  if on then
    SetVar("cameraMouseLock", 1)
    placeRot = 0
    selected = 8
    fishingT = 0
    stationUI = nil  -- 默认选储物箱（1x1，车内最容易放下）
    toast.text = "自由摆放 — 准星对准地面，左键放置 / 右键拆除 / R 旋转"
    toast.t = 4.0
  else
    if ghostEnt ~= nil then SetVisible(ghostEnt, false) end
    if hoverDecalEnt ~= nil then SetVisible(hoverDecalEnt, false) end
    hover = nil
    placeValid = false
    toast.text = "回到探索 — E 交互 / T 驾驶"
    toast.t = 2.5
  end
end

function setPhase(m)
  if phase == m then return end
  local prev = phase
  phase = m
  if m == "parked" then
    rv.speed = 0
    if rvBody then PhysicsSetVelocity(rvBody, { x = 0, y = 0, z = 0 }) end
    if prev == "driving" then
      if nearNode then
        atNode = nearNode.id
        curNode = atNode
        stopBag, stopThreat, evacT = {}, 0, -1
        killCount, hordeT, fireT, turretT, raidT = 0, 0, 0, 0, 0
        despawnHorde()
        -- 停靠流程交给 stop_cycle 图（生成物资箱/提示，可热调）
        LC.flow.emit("arrive")
        local nd = nodeById(atNode)
        local stars = string.rep("★", nd and nd.danger or 0)
        toast.text = "停靠 " .. nodeName(atNode)
                     .. (stars ~= "" and ("（危险 " .. stars .. "）") or "")
                     .. " — E 搜物资箱"
        if atNode == "gasstop" or atNode == "camp" then
          water = waterMax()
          local filled, cost, note = true, 0, nil
          if refuelAtNode ~= nil then filled, cost, note = refuelAtNode(atNode) end
          if filled then
            toast.text = toast.text .. " · ⛽ " .. (note or "油/水已补满")
          else
            toast.text = toast.text .. " · ⛽ 金属不足，未加油"
          end
          if atNode == "gasstop" and serviceOilAtGasstop ~= nil then
            local oilOk, oilCost, oilNote = serviceOilAtGasstop()
            if oilOk then
              toast.text = toast.text .. " · 🛢 " .. (oilNote or "机油已满")
            elseif oilCost ~= nil and oilCost > 0 then
              toast.text = toast.text .. " · 🛢 " .. (oilNote or "机油未更换")
            end
          end
          if atNode == "gasstop" and serviceTiresAtGasstop ~= nil then
            local airOk, airCost, airNote = serviceTiresAtGasstop()
            if airOk and (airCost or 0) > 0 then
              toast.text = toast.text .. " · 🛞 " .. (airNote or "已充气")
            elseif not airOk then
              toast.text = toast.text .. " · 🛞 " .. (airNote or "胎压未充")
            end
          end
          if atNode == "gasstop" and serviceCoolantAtGasstop ~= nil then
            local coolOk, coolCost, coolNote = serviceCoolantAtGasstop()
            if coolOk and (coolCost or 0) > 0 then
              toast.text = toast.text .. " · 🧊 " .. (coolNote or "冷却液已补")
            elseif not coolOk then
              toast.text = toast.text .. " · 🧊 " .. (coolNote or "冷却液未补")
            end
          end
          if atNode == "gasstop" and serviceRepairAtGasstop ~= nil then
            local repOk, repCost, repNote = serviceRepairAtGasstop()
            if repOk and (repCost or 0) > 0 then
              toast.text = toast.text .. " · 🔧 " .. (repNote or "已维修")
            elseif not repOk then
              toast.text = toast.text .. " · 🔧 " .. (repNote or "未维修")
            end
          end
        end
        if atNode == "clinic" and serviceClinicAtRv ~= nil then
          local healOk, healCost, healNote = serviceClinicAtRv()
          if healOk then
            toast.text = toast.text .. " · 🩹 " .. (healNote or "已包扎")
          elseif (healCost or 0) > 0 then
            toast.text = toast.text .. " · 🩹 " .. (healNote or "未包扎")
          end
        end
        if atNode == "camp" and washAtCampWithWater ~= nil then
          local washOk, _, washNote = washAtCampWithWater()
          if washOk then
            toast.text = toast.text .. " · 🧼 " .. (washNote or "已洗车")
          end
        end
        if atNode == "gasstop" and serviceWashAtGasstop ~= nil then
          local washOk, washCost, washNote = serviceWashAtGasstop()
          if washOk and (washCost or 0) > 0 then
            toast.text = toast.text .. " · 🧼 " .. (washNote or "已洗车")
          elseif not washOk then
            toast.text = toast.text .. " · 🧼 " .. (washNote or "未洗车")
          end
        end
        if atNode == "town" and waterTowerFixed then
          if (water or 0) < waterMax() - 0.5 then
            water = waterMax()
            toast.text = toast.text .. " · 🚰 水塔供水"
          end
        end
        -- 首次抵达的一次性补给（每个地点只发一次）
        local visitText = firstVisitBonus ~= nil and firstVisitBonus(nd) or nil
        if visitText ~= nil then
          toast.text = toast.text .. " · " .. visitText
          if PlaySfx then PlaySfx("pickup") end
        end
      else
        atNode = nil
        toast.text = "荒野停车 — E 交互 / B 改装 / T 继续上路"
      end
    end
    buildMode = false
    driveLookYaw, driveLookPitch = 0, 0
    if not onFoot then spawnPlayer() end
    setPlayerVisible(false)
    SetVar("cameraMouseLock", 1)
    applyRvTransform()
    updateInteraction()
    toast.t = 4.5
  else  -- driving
    if buildMode then setBuildMode(false) end
    stationUI = nil
    fishingT = 0
    if atNode then
      g_bankKeep = 1.0
      LC.flow.emit("raid_end")
      LC.flow.call("stop_cycle", "leave")
    end
    atNode = nil
    despawnHorde()
    if onFoot then despawnPlayer() end
    driveView = "cab"
    driveLookYaw, driveLookPitch = 0, 0
    SetVar("cameraMouseLock", 1)
    if playEngineStart ~= nil then playEngineStart() end
    toast.text = "上路！W 油门  S 刹车  A/D 转向  空格 停车  C 视角"
    toast.t = 4.5
  end
  if ghostEnt ~= nil then SetVisible(ghostEnt, false) end
  if hoverDecalEnt ~= nil then SetVisible(hoverDecalEnt, false) end
  hover = nil
  if gridFloorEnt ~= nil then SetVisible(gridFloorEnt, false) end
  if gridRoofEnt ~= nil then SetVisible(gridRoofEnt, false) end
end

-- 环境音乐：按驾驶/天气切换 wind / engine / rain，只在轨道变化时重播
function updateAmbientMusic()
  if PlayMusic == nil or desiredMusic == nil then return end
  local name, vol = desiredMusic(phase, weather, radioOn, radioStation, carRadio)
  if ambientTrack == name then return end
  ambientTrack = name
  PlayMusic(name, vol or 0.12)
  if SetBusVolume ~= nil then
    if name == "engine" and engineAudioGain ~= nil then
      SetBusVolume(2, engineAudioGain(rv.speed or 0))
    else
      SetBusVolume(2, 1.0)
    end
  end
end

function saveLayout(silent)
  local rows = {}
  for _, inst in pairs(instances) do
    if inst.free then
      rows[#rows + 1] = { id = inst.cat.id, free = true, lx = inst.lx, lz = inst.lz,
                          rot = inst.lrot or 0, layer = inst.layer,
                          plant = inst.plant, on = inst.on }
    else
      rows[#rows + 1] = { id = inst.cat.id, cx = inst.cx, cz = inst.cz,
                          rot = inst.rot, layer = inst.layer, plant = inst.plant,
                          on = inst.on }
    end
  end
  local data = {
    cell = CELL, gw = GW, gh = GH, materials = materials,
    rv = { x = rv.x, z = rv.z, yaw = rv.yaw, node = atNode or curNode },
    vehicle = { fuel = fuel, dur = dur, parts = parts, upgrades = upgrades,
                temp = engineTemp or 20,
                oil = oilLife or 100,
                coolant = coolant or 100,
                pressures = rv.tirePressureCold,
                blowout = rv.blowout and 1 or 0,
                dirt = rv.dirt or 0 },
    survival = { health = needs.health, hunger = needs.hunger, thirst = needs.thirst,
                 energy = needs.energy, hygiene = needs.hygiene,
                 wetness = wetness or 0 },
    inventory = inv, water = water,
    day = day, clock = clock, modules = rows, pois = generatedPois,
    world = { seed = WORLD_SEED or 1337 },
    weather = { id = weather, t = weatherT, next = weatherNext,
                forecast = weatherNextId },
    lights = { interior = interiorLightsOn and 1 or 0,
               high = highBeam and 1 or 0 },
  }
  do
    local visitedList = {}
    for id, seen in pairs(visitedPois) do
      if seen then visitedList[#visitedList + 1] = id end
    end
    local notesList = {}
    for id, seen in pairs(notesFound) do
      if seen then notesList[#notesList + 1] = id end
    end
    data.progress = {
      tripDistance = tripDistance or 0,
      tripFuel = tripFuel or 0,
      jobs = jobDelivered or 0,
      visited = visitedList,
      bestFish = bestFish or 0,
      bestFishName = bestFishName,
      fishRecords = fishRecords,
      fishCounts = fishCounts,
      fishCaught = fishCaught or 0,
      lastJobDay = lastJobDay or 0,
      jobStreak = jobStreak or 0,
      battery = batteryCharge or 0,
      rawAge = rawFoodAge or 0,
      milestones = milestones,
      notes = notesList,
      loreDone = loreRewardDone and true or false,
      windmillUpgraded = windmillUpgraded and true or false,
      radioMastFixed = radioMastFixed and true or false,
      waterTowerFixed = waterTowerFixed and true or false,
      fuelPumpFixed = fuelPumpFixed and true or false,
      wastelandRestored = wastelandRestored and true or false,
      relayDone = relayDone and true or false,
      relaySupplyDay = relaySupplyDay or 0,
      campfireFuel = campfireFuelMin or 0,
      campfireOn = campfireOn and true or false,
      fishCollectionDone = fishCollectionDone and true or false,
      bigFishRewardDone = bigFishRewardDone and true or false,
      allUpgradesDone = allUpgradesDone and true or false,
      exploreAllDone = exploreAllDone and true or false,
      journal = journal,
      daily = dailyGoal and {
        id = dailyGoal.id, name = dailyGoal.name, target = dailyGoal.target,
        progress = dailyGoal.progress, done = dailyGoal.done,
        day = dailyGoal.day, reward = dailyGoal.reward,
      } or nil,
    }
  end
  if coopRole == "server" and coopSaveExtra ~= nil then
    local extra = coopSaveExtra()
    if extra ~= nil then data.coop = extra end
  end
  local ok = WriteText("saves/layout.json", jsonEncode(data))
  local where = "saves/layout.json"
  if not ok then
    -- 打包运行时 saves/ 可能还没建目录：退回数据根目录
    ok = WriteText("layout.json", jsonEncode(data))
    where = "layout.json"
  end
  if not silent then
    toast.text = ok and ("已保存 (" .. where .. ")") or "保存失败"
    toast.t = 2.5
  end
  return ok
end

-- 关键事件后静默自动存档（不覆盖当前提示，只在角落闪一下“已保存”）
function autoSave()
  local ok = saveLayout(true)
  if ok then autoSaveFlashT = 2.0 end
  return ok
end

function clearAll()
  for _, inst in pairs(instances) do Despawn(inst.ent) end
  instances = {}
  occupancy = {}
  roofOcc = {}
end

function loadLayout()
  local text = ReadText("saves/layout.json")
  if not text or text == "" then text = ReadText("layout.json") end
  if not text or text == "" then
    toast.text = "没有存档 (saves/layout.json)"
    toast.t = 2.5
    return
  end
  local data = jsonDecode(text)
  if type(data) ~= "table" or type(data.modules) ~= "table" then
    toast.text = "存档格式无效"
    toast.t = 2.5
    return
  end
  if type(data.world) == "table" and tonumber(data.world.seed) ~= nil then
    WORLD_SEED = tonumber(data.world.seed)
  else
    WORLD_SEED = WORLD_SEED or 1337   -- v5 老档：默认种子
  end
  if type(data.materials) == "table" then
    for k, v in pairs(data.materials) do
      materials[k] = math.max(materials[k] or 0, v or 0)
    end
  end
  clearAll()
  local byId = {}
  for _, cat in ipairs(CATALOG) do byId[cat.id] = cat end
  for _, row in ipairs(data.modules) do
    local cat = byId[row.id]
    if cat then
      local saved = curLayer
      curLayer = row.layer or cat.layer or "floor"
      if row.free then
        placeFree(cat, tonumber(row.lx) or 0, tonumber(row.lz) or 0,
                  tonumber(row.rot) or 0, true)
      else
        place(cat, math.floor(row.cx or 0), math.floor(row.cz or 0),
              math.floor(row.rot or 0), true)
      end
      if lastPlacedInst then
        if type(row.plant) == "table" then lastPlacedInst.plant = row.plant end
        if type(row.on) == "boolean" then lastPlacedInst.on = row.on end
      end
      curLayer = saved
    end
  end
  computeReachability()

  -- 程序化地点存档
  if type(data.pois) == "table" then
    generatedPois = {}
    for _, p in ipairs(data.pois) do
      if type(p) == "table" and p.id and nodeById(p.id) == nil then
        -- Old saves may hold POIs on what is now a mountainside; relocate them
        -- to the nearest flat spot before spawning the y=0 shell.
        local px, pz = tonumber(p.x) or 0, tonumber(p.z) or 0
        if safePoiGround ~= nil then
          local sx, sz = safePoiGround(px, pz)
          if sx ~= nil then px, pz = sx, sz end
        end
        local nd = { id = p.id, name = p.name or p.id, x = px,
                     z = pz, danger = tonumber(p.danger) or 1,
                     loot = p.loot or { cloth = { 1, 2 } },
                     links = p.links or {}, generated = true }
        NODES[#NODES + 1] = nd
        generatedPois[#generatedPois + 1] = p
        spawnMarkerFor(nd)
        spawnRuinFor(nd)
        for _, lid in ipairs(nd.links or {}) do
          local o = nodeById(lid)
          if o then spawnRoadBetween(o.x, o.z, nd.x, nd.z) end
        end
      end
    end
  end

  if type(data.rv) == "table" then
    rv.x = tonumber(data.rv.x) or 0
    rv.z = tonumber(data.rv.z) or 0
    rv.yaw = tonumber(data.rv.yaw) or 0
    curNode = tostring(data.rv.node or "camp")
    atNode = nil  -- 读档回到纯建造/驻车状态
    applyRvTransform()
    if rvBody then
      local gy = (terrainHeight and terrainHeight(rv.x, rv.z)) or 0
      PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + gy, z = rv.z })
      PhysicsSetVelocity(rvBody, { x = 0, y = 0, z = 0 })
      if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
      rv.susp = nil
      if resetRvWheelBodies ~= nil then resetRvWheelBodies() end
    end
  end
  if type(data.vehicle) == "table" then
    fuel = math.min(fuelMax(), tonumber(data.vehicle.fuel) or fuelMax())
    dur = math.min(VEH.durMax, tonumber(data.vehicle.dur) or VEH.durMax)
    if type(data.vehicle.parts) == "table" then
      for k, v in pairs(data.vehicle.parts) do
        if parts[k] ~= nil then
          parts[k] = math.max(0, math.min(VEH.partMax, tonumber(v) or 100))
        end
      end
    end
    if type(data.vehicle.upgrades) == "table" then
      for k, v in pairs(data.vehicle.upgrades) do
        if upgrades[k] ~= nil then
          upgrades[k] = math.max(0, math.min(3, tonumber(v) or 0))
        end
      end
    end
    engineTemp = math.max(20, math.min(VEH.tempMax or 125,
                       tonumber(data.vehicle.temp) or engineTemp or 20))
    if type(data.vehicle.pressures) == "table" then
      rv.tirePressureCold = rv.tirePressureCold or { 2.4, 2.4, 2.4, 2.4 }
      for i = 1, 4 do
        rv.tirePressureCold[i] = math.max(1.2, math.min(2.8,
          tonumber(data.vehicle.pressures[i]) or 2.4))
      end
    end
    rv.blowout = (tonumber(data.vehicle.blowout) or 0) ~= 0
    if data.vehicle.oil ~= nil then
      oilLife = math.max(0, math.min(100, tonumber(data.vehicle.oil) or 100))
    end
    if data.vehicle.coolant ~= nil then
      coolant = math.max(0, math.min(100, tonumber(data.vehicle.coolant) or 100))
    end
    rv.dirt = math.max(0, math.min(1, tonumber(data.vehicle.dirt) or 0))
  end
  if type(data.survival) == "table" then
    needs.health = tonumber(data.survival.health) or needs.health
    needs.hunger = tonumber(data.survival.hunger) or needs.hunger
    needs.thirst = tonumber(data.survival.thirst) or needs.thirst
    needs.energy = tonumber(data.survival.energy) or needs.energy
    needs.hygiene = tonumber(data.survival.hygiene) or needs.hygiene
    wetness = math.max(0, math.min(100, tonumber(data.survival.wetness) or 0))
  end
  if type(data.lights) == "table" then
    interiorLightsOn = (tonumber(data.lights.interior) or 1) ~= 0
    highBeam = (tonumber(data.lights.high) or 0) ~= 0
    if setInteriorLights ~= nil then setInteriorLights(interiorLightsOn) end
  end
  if type(data.weather) == "table" then
    weather = tostring(data.weather.id or "clear")
    weatherT = tonumber(data.weather.t) or 0
    weatherNext = tonumber(data.weather.next) or
                  (weatherDuration and weatherDuration() or 120)
    if data.weather.forecast ~= nil then
      weatherNextId = tostring(data.weather.forecast)
    elseif rollWeather ~= nil then
      weatherNextId = rollWeather()
    end
    if recomputeStats then recomputeStats() end
  end
  if type(data.progress) == "table" then
    tripDistance = tonumber(data.progress.tripDistance) or tripDistance
    tripFuel = tonumber(data.progress.tripFuel) or tripFuel
    jobDelivered = math.floor(tonumber(data.progress.jobs) or jobDelivered)
    bestFish = tonumber(data.progress.bestFish) or bestFish
    fishCaught = math.floor(tonumber(data.progress.fishCaught) or fishCaught)
    bestFishName = data.progress.bestFishName or bestFishName
    if type(data.progress.fishRecords) == "table" then
      fishRecords = {}
      for k, v in pairs(data.progress.fishRecords) do
        if type(k) == "string" then fishRecords[k] = tonumber(v) or 0 end
      end
    end
    if type(data.progress.fishCounts) == "table" then
      fishCounts = {}
      for k, v in pairs(data.progress.fishCounts) do
        if type(k) == "string" then fishCounts[k] = tonumber(v) or 0 end
      end
    end
    lastJobDay = math.floor(tonumber(data.progress.lastJobDay) or lastJobDay)
    jobStreak = math.floor(tonumber(data.progress.jobStreak) or jobStreak or 0)
    batteryCharge = tonumber(data.progress.battery) or batteryCharge
    rawFoodAge = tonumber(data.progress.rawAge) or rawFoodAge
    if rawFoodAge ~= nil then
      rawSpoilWarned = rawFoodAge > (SURVIVAL.rawSpoilMinutes or 2880) * 0.75
    end
    if type(data.progress.milestones) == "table" then
      milestones = {}
      for k, v in pairs(data.progress.milestones) do
        if type(k) == "string" and v == true then milestones[k] = true end
      end
    end
    radioMastFixed = data.progress.radioMastFixed == true
    waterTowerFixed = data.progress.waterTowerFixed == true
    fuelPumpFixed = data.progress.fuelPumpFixed == true
    wastelandRestored = data.progress.wastelandRestored == true
    relayDone = data.progress.relayDone == true
    relaySupplyDay = tonumber(data.progress.relaySupplyDay) or 0
    if data.progress.campfireFuel ~= nil then
      campfireFuelMin = math.max(0, tonumber(data.progress.campfireFuel) or 0)
    end
    if data.progress.campfireOn ~= nil then
      campfireOn = data.progress.campfireOn == true
      for _, f in ipairs(campfireFlames or {}) do SetVisible(f.ent, campfireOn) end
      if campfireLight ~= nil then SetVisible(campfireLight, campfireOn) end
    end
    fishCollectionDone = data.progress.fishCollectionDone == true
    bigFishRewardDone = data.progress.bigFishRewardDone == true
    allUpgradesDone = data.progress.allUpgradesDone == true
    exploreAllDone = data.progress.exploreAllDone == true
    notesFound = {}
    if type(data.progress.notes) == "table" then
      for _, id in ipairs(data.progress.notes) do
        if type(id) == "string" then notesFound[id] = true end
      end
    end
    loreRewardDone = data.progress.loreDone == true
    windmillUpgraded = data.progress.windmillUpgraded == true
    if refreshLoreNotes ~= nil then refreshLoreNotes() end
    if type(data.progress.journal) == "table" then
      journal = {}
      for _, e in ipairs(data.progress.journal) do
        if type(e) == "table" and type(e.text) == "string" then
          journal[#journal + 1] = {
            text = e.text, kind = tostring(e.kind or "note"),
            day = tonumber(e.day) or 1, clock = tonumber(e.clock) or 0,
          }
        end
      end
      while #journal > 30 do table.remove(journal, 1) end
    end
    if type(data.progress.daily) == "table" then
      local d = data.progress.daily
      dailyGoal = {
        id = d.id, name = d.name, target = tonumber(d.target) or 1,
        progress = tonumber(d.progress) or 0, done = d.done == true,
        day = tonumber(d.day) or day, reward = d.reward or {},
      }
    elseif dailyGoal == nil and rollDailyGoal ~= nil then
      rollDailyGoal()
    end
    if type(data.progress.visited) == "table" then
      visitedPois = {}
      visitedCount = 0
      for _, id in ipairs(data.progress.visited) do
        if type(id) == "string" and id ~= "" then
          visitedPois[id] = true
          visitedCount = visitedCount + 1
        end
      end
    end
  end
  if type(data.inventory) == "table" then
    inv = {}
    for k, v in pairs(data.inventory) do
      if ITEMS[k] then inv[k] = tonumber(v) or 0 end
    end
  end
  water = math.min(waterMax(), tonumber(data.water) or water)
  day = tonumber(data.day) or day
  clock = tonumber(data.clock) or clock
  if onFoot and player.active then
    player.x, player.z = rotOf(0, -5.0)
    player.yaw = rv.yaw
    player.pitch = 0
  end
  recomputeStats()
  toast.text = "存档已读取"
  toast.t = 2.5
end

function setGhostColor(valid)
  if ghostEnt ~= nil then Despawn(ghostEnt) end
  ghostEnt = SpawnPrefab(valid and "rv_ghost_ok" or "rv_ghost_bad",
                         { x = 0, y = 0, z = 0 })
end

function ensureHelpers()
  if ghostEnt == nil then
    setGhostColor(true)
    SetVisible(ghostEnt, false)
  end
  if gridFloorEnt == nil then
    gridFloorEnt = SpawnDecal("assets/sprites/grid_4x14.png", 0, FLOOR_Y, 0,
                              1.0, 0.55, 1, 1, 1, true, 0.1)
    SetScale(gridFloorEnt, 2.0, 1.0, 7.0)
    SetVisible(gridFloorEnt, false)
  end
  if gridRoofEnt == nil then
    gridRoofEnt = SpawnDecal("assets/sprites/grid_4x14.png", 0, ROOF_Y, 0,
                             1.0, 0.55, 1, 1, 1, true, 0.1)
    SetScale(gridRoofEnt, 2.0, 1.0, 7.0)
    SetVisible(gridRoofEnt, false)
  end
  if hoverDecalEnt == nil then
    hoverDecalEnt = SpawnDecal("assets/sprites/decal_disc.png", 0, FLOOR_Y, 0,
                               1.0, 0.45, 1, 0.95, 0.75, true, 0.6)
    SetVisible(hoverDecalEnt, false)
  end
end

function on_start()
  local nr = GetVar("netRole")
  if nr == "server" or nr == "client" or nr == "spectate" then
    coopRole = nr
  else
    coopRole = nil
  end
  local saveText = ReadText("saves/layout.json")
  if not saveText or saveText == "" then saveText = ReadText("layout.json") end
  local hasSave = saveText ~= nil and saveText ~= ""
  if coopRole ~= nil then hasSave = false end
  camEnt = FindNamedEntity("Main Camera")
  groundEnt = FindNamedEntity("Ground")
  collectRvParts()
  if spawnRvTaillights ~= nil then spawnRvTaillights() end
  spawnRvShell()
  spawnRvWheels()
  spawnInterior()
  -- 合并 worldmap.json：名字/危险度/战利品表/链接
  do
    local text = ReadText("assets/data/worldmap.json")
    if text and text ~= "" then
      local data = jsonDecode(text)
      if type(data) == "table" and type(data.nodes) == "table" then
        for _, nd in ipairs(data.nodes) do
          local mine = nodeById(nd.id)
          if mine then
            mine.name = nd.name or mine.name
            mine.danger = nd.danger or 0
            mine.loot = nd.loot or {}
            mine.links = nd.links or {}
          end
        end
      end
    end
  end
  if groundEnt ~= nil then SetScale(groundEnt, 800, 0.1, 800) end
  -- 用薄立方体而不是贴花：贴花是深度投影，会把路面画到房车/家具上。
  -- 世界固定公路网 + 开局固定生成的地点（驾驶中不再改路）
  spawnRoadNetwork()
  -- 有存档时由 loadLayout 恢复已发现地点，避免每次启动又随机生成一批
  if not hasSave then preGeneratePois(6) end
  spawnRoadsidePoles()
  spawnRoadMarkers()
  spawnRoadDebris()
  LC.flow.load("assets/flow/raid_wave.flow.json")
  LC.flow.load("assets/flow/stop_cycle.flow.json")
  LC.flow.load("assets/flow/drive_event.flow.json")
  LC.flow.load("assets/flow/zombie_death.flow.json")
  LC.flow.load("assets/flow/vehicle_warnings.flow.json")
  LC.flow.load("assets/flow/difficulty_scaling.flow.json")
  spawnPonds()
  if spawnPondDucks ~= nil then spawnPondDucks() end
  spawnScenery()
  spawnHillPlants()
  -- Camp-wide heightfield (rolling knolls + the roadside ridge) generated by
  -- tools/gen_rv_terrain.py; lc_terrain samples the same grid. The visible mesh
  -- is split into 4x4 chunks so each has a distance LOD chain (4 m near,
  -- 8 m / 12 m far) and can be frustum-culled independently.
  terrainChunks = {}
  if WORLD_PROCEDURAL then
    -- 引擎 TerrainStreamer 负责地面；隐藏旧的 60x60 Ground 板。
    local g = FindNamedEntity("Ground")
    if g ~= nil then SetVisible(g, false) end
  else
  local span = 72.0
  for iz = 0, 3 do
    for ix = 0, 3 do
      local cx = -144.0 + span * (ix + 0.5)
      local cz = -144.0 + span * (iz + 0.5)
      local stage = string.format("rv_terrain_%d%d", ix, iz)
      local levels = {}
      for _, suffix in ipairs({ "", "_lod2", "_lod3" }) do
        local chunk = SpawnPrefab(stage .. suffix, { x = cx, y = 0, z = cz })
        if chunk ~= nil then
          SetRotationY(chunk, 0)
          SetVisible(chunk, false)
        end
        levels[#levels + 1] = chunk
      end
      terrainChunks[#terrainChunks + 1] = { x = cx, z = cz, stage = stage,
                                           levels = levels }
    end
  end
  if updateTerrainLod ~= nil then updateTerrainLod(0, true) end
  end -- WORLD_PROCEDURAL
  spawnMarkers()
  if spawnCampProps ~= nil then spawnCampProps() end
  if spawnBirds ~= nil then spawnBirds() end
  if spawnRabbits ~= nil then spawnRabbits() end
  if spawnAmbientDeer ~= nil then spawnAmbientDeer() end
  if spawnButterflies ~= nil then spawnButterflies() end
  if spawnBerryBushes ~= nil then spawnBerryBushes() end
  if spawnRoadCaches ~= nil then spawnRoadCaches() end
  if spawnLoreNotes ~= nil then spawnLoreNotes() end
  if spawnVendingMachine ~= nil then spawnVendingMachine() end
  if spawnJobBoard ~= nil then spawnJobBoard() end
  do  -- 验证钩子
    local flag = ReadText("autopilot_on.txt")
    autoPilot = (flag ~= nil and flag ~= "")
    local sm = ReadText("start_mode.txt")
    if sm and sm ~= "" then
      startMode = string.lower((sm:gsub("%s+", "")))
    end
    if startMode == "glassbreak" and breakPoiWindows ~= nil then
      local gnd = nodeById and nodeById("ruin")
      if gnd ~= nil then breakPoiWindows(gnd, "test") end
    end
    if startMode == "sinkview" then
      -- Test-only: the sculpted lathed sink basin in front of the camera.
      SpawnPrefab("rv_furn_sink", { x = 5.0, y = 0.0, z = 1.8 })
    end

    -- Test-only: start in the outside chase camera (autopilot screenshots).
    if startMode == "chase" or startMode == "tiretest" or
       startMode == "northdrive" then
      driveView = "chase"
    end
    -- Test-only: print surface/grip/temperature while driving.
    local tl = ReadText("tire_log.txt")
    rv.tireLog = (tl ~= nil and tl ~= "")
    -- Test-only: steering sweep demo (assist + self-centering) and log.
    local sd = ReadText("steer_demo.txt")
    if sd ~= nil and sd ~= "" then
      rv.steerDemo = true
      rv.steerLog = true
      driveView = "chase"
    end
    local sl = ReadText("steer_log.txt")
    if sl ~= nil and sl ~= "" then rv.steerLog = true end
  end
  ensureHelpers()
  initSurvival()
  initWeather()
  initDayNight()
  if startMode == "rain" then setWeather("rain") end
  if startMode == "fog" then setWeather("fog") end

  -- 初始示例布局：车尾卧室 + 灶台/水槽/冰箱 + 车顶太阳能
  place(CATALOG[2], 2, 0, 0, true)   -- 单人床（右侧，留出 1m 走道）
  place(CATALOG[11], 3, 3, 0, true)  -- 水槽
  place(CATALOG[3], 2, 4, 0, true)   -- 灶台（右侧）
  place(CATALOG[5], 2, 6, 0, true)   -- 净水箱（右侧）
  place(CATALOG[7], 2, 8, 0, true)   -- 工作台（右侧）
  place(CATALOG[20], 3, 11, 0, true) -- 咖啡机（右侧）
  place(CATALOG[21], 3, 12, 0, true) -- 种植箱（右侧）
  local savedLayer = curLayer
  curLayer = "roof"
  place(CATALOG[17], 0, 8, 0, true)  -- 太阳能板
  place(CATALOG[19], 2, 9, 0, true)  -- 车顶行李架
  curLayer = savedLayer
  if startMode == "furnall" then
    -- Test-only: place the authored furniture set along the left wall so a
    -- single screenshot shows TV/bathroom/medicine cabinet/rack/heater.
    place(CATALOG[10], 0, 0, 0, true)   -- tv
    place(CATALOG[14], 0, 1, 0, true)   -- med_cabinet
    place(CATALOG[12], 0, 2, 0, true)   -- bathroom (2x3)
    place(CATALOG[15], 0, 5, 0, true)   -- gun_rack
    place(CATALOG[9],  0, 6, 0, true)   -- heater
    place(CATALOG[8],  2, 11, 0, true)  -- storage
    place(CATALOG[4],  2, 12, 0, true)  -- fridge
  end
  if startMode == "utilall" then
    -- Test-only: place the utility furniture along the left wall.
    place(CATALOG[5],  0, 0, 0, true)   -- water_tank (2x2)
    place(CATALOG[6],  0, 2, 0, true)   -- battery (2x1)
    place(CATALOG[13], 0, 3, 0, true)   -- generator (2x2)
    place(CATALOG[16], 0, 5, 1, true)   -- turret (2x2, barrels sideways)
    place(CATALOG[21], 0, 7, 0, true)   -- plant (1x2)
    place(CATALOG[20], 1, 7, 0, true)   -- coffee (1x1)
  end
  if startMode == "utilclose" then
    place(CATALOG[6],  0, 1, 0, true)   -- battery (2x1)
    place(CATALOG[13], 0, 3, 0, true)   -- generator (2x2)
    place(CATALOG[16], 0, 5, 1, true)   -- turret (2x2, barrels sideways)
  end
  if startMode == "utilroof" then
    -- Test-only: add a roof vent next to the default solar array.
    curLayer = "roof"
    place(CATALOG[18], 0, 3, 0, true)   -- roof_vent
    curLayer = savedLayer
  end
  computeReachability()
  recomputeStats()

  if hasSave then loadLayout() end
  if not hasSave and startMode == "" then newGameHintT = 12 end
  applyRvTransform()
  -- RV 动态刚体：质量随载重
  rv.mass = math.max(800, 1200 + stats.weight * 0.8)
  rv.yawInertia = rv.mass * (2.4 * 2.4 + 8.6 * 8.6) / 12
  local chassisDesc = { mass = rv.mass,
                        friction = 0.15, restitution = 0.05,
                        layer = 4, mask = 0xFD }
  rvBody = PhysicsAddBox({ x = rv.x, y = 0.9, z = rv.z },
                         { x = 1.2, y = 0.64, z = 4.3 }, true, chassisDesc)

  if startMode == "rvslope" or startMode == "rvslope_in" then
    -- Test-only: park the RV on the steep part of the embankment so height
    -- following and pitch/roll tilt are visible in a screenshot.
    rv.x, rv.z = 13.0, 10.0
    rv.groundY = terrainHeight and terrainHeight(rv.x, rv.z) or 0
    rv.susp = nil
    if updateRvSuspension ~= nil then
      updateRvSuspension(1.0)
    elseif updateRvTilt ~= nil then
      updateRvTilt(1.0)
    end
    applyRvTransform()
    if rvBody ~= nil then
      PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + rv.groundY, z = rv.z })
      if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
    end
  end
  if startMode == "rvhill" then
    -- Test-only: the RV on a rounded meadow knoll (four wheel contacts).
    rv.x, rv.z, rv.yaw = -26.0, -20.0, 0.7
    rv.groundY = terrainHeight and terrainHeight(rv.x, rv.z) or 0
    rv.susp = nil
    if updateRvSuspension ~= nil then
      updateRvSuspension(1.0)
    elseif updateRvTilt ~= nil then
      updateRvTilt(1.0)
    end
    applyRvTransform()
    if rvBody ~= nil then
      PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + rv.groundY, z = rv.z })
      if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
    end
  end

  if startMode == "rvfar" then
    -- Test-only: the RV on the west highland of the extended 288 m terrain.
    rv.x, rv.z, rv.yaw = -95.0, 15.0, 0.7
    rv.groundY = terrainHeight and terrainHeight(rv.x, rv.z) or 0
    rv.susp = nil
    if updateRvSuspension ~= nil then
      updateRvSuspension(1.0)
    elseif updateRvTilt ~= nil then
      updateRvTilt(1.0)
    end
    applyRvTransform()
    if rvBody ~= nil then
      PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + rv.groundY, z = rv.z })
      if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
    end
  end

  if startMode == "northdrive" then
    -- Test-only: start on the north meadow facing south so the far chunks
    -- first stream out and then reload while autopilot drives back to camp.
    rv.x, rv.z, rv.yaw = 0.0, 110.0, math.pi
    rv.groundY = terrainHeight and terrainHeight(rv.x, rv.z) or 0
    rv.susp = nil
    if updateRvSuspension ~= nil then
      updateRvSuspension(1.0)
    elseif updateRvTilt ~= nil then
      updateRvTilt(1.0)
    end
    applyRvTransform()
    if rvBody ~= nil then
      PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + rv.groundY, z = rv.z })
      if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
    end
  end

  if startMode == "tiretest" then
    -- Test-only: start on flat open meadow (grass) so the tire model can be
    -- compared against the asphalt run.
    rv.x, rv.z, rv.yaw = -8.0, -18.0, 0.0
    rv.groundY = terrainHeight and terrainHeight(rv.x, rv.z) or 0
    rv.susp = nil
    if updateRvSuspension ~= nil then
      updateRvSuspension(1.0)
    elseif updateRvTilt ~= nil then
      updateRvTilt(1.0)
    end
    applyRvTransform()
    if rvBody ~= nil then
      PhysicsSetPosition(rvBody, { x = rv.x, y = 0.9 + rv.groundY, z = rv.z })
      if rvQuat ~= nil then PhysicsSetRotation(rvBody, rvQuat()) end
    end
  end

  if coopRole ~= nil then
    coopInitWorld(coopRole)
  end
  -- Server, single-player and clients all keep local wheel bodies: the server
  -- simulates them authoritatively, clients use them for local suspension
  -- prediction from the replicated chassis pose.
  spawnRvWheelBodies()

  if coopRole == nil then
  -- 第一人称出生：车右后侧，面朝房车（Nomad Drive 式开场）
  local px, pz, pyaw = 2.2, -8.0, dirYaw(-2.2, 8.0)
  if startMode == "look_back" then
    px, pz = -1.8, -7.5
  end
  if startMode == "inside" or startMode == "inside_night" or startMode == "inside_dark"
     or startMode == "place" or startMode == "place_night"
     or startMode == "stove" or startMode == "bench" then
    px, pz, pyaw = -0.5, -2.6, 0
  end
  if startMode == "side" or startMode == "side_night" then
    px, pz, pyaw = 6.2, 0.0, -math.pi * 0.5
  end
  if startMode == "rvfront" or startMode == "smoketest" then
    -- Test-only front three-quarter view of the RV.
    px, pz = 2.6, 9.2
    pyaw = dirYaw(-2.6, -9.2)
  end
  if startMode == "rvrear" or startMode == "brakeview" then
    -- Test-only rear three-quarter view of the RV (curved rear cap).
    px, pz = 2.8, -9.0
    pyaw = dirYaw(-2.8, 5.4)
  end
  if startMode == "jobview" then
    -- Test-only: stand at the camp contract board.
    px, pz = 4.0, -5.8
    pyaw = dirYaw(2.6, 2.8)
  end
  if startMode == "roadside" then
    -- Test-only: look down the main road past the reflective delineators.
    px, pz = 5.6, -18.0
    pyaw = dirYaw(-1.4, 12.0)
  end
  if startMode == "nightbeam" or startMode == "nightoff" or
     startMode == "nightbeam_high" then
    -- Test-only: stand in front of the RV at night so the headlight cones
    -- point back toward the camera and the lit road is visible.
    px, pz = 7.4, 7.6
    pyaw = dirYaw(-7.4, -3.4)
  end
  if startMode == "jobmarker" or startMode == "urgentjob" then
    -- Test-only: stand at camp looking north at the gas-stop contract target.
    px, pz = 4.6, -10.5
    pyaw = dirYaw(-4.6, 70.5)
  end
  if startMode == "jobaway" then
    -- Test-only: face away from the gas-stop target so the edge arrow shows.
    px, pz = 4.6, -10.5
    pyaw = dirYaw(4.6, -70.5)
  end
  if startMode == "campview" then
    -- Test-only: look from the east side into the camp props (awning/table/lamp).
    px, pz = 8.2, -1.5
    pyaw = dirYaw(-3.7, 6.5)
  end
  if startMode == "flashlight" or startMode == "flashlight_off" then
    -- Test-only: night walk toward the RV side; the beam should light the body.
    px, pz = 6.6, -8.2
    pyaw = dirYaw(-6.6, 8.2)
  end
  if startMode == "campnight" or startMode == "fireview" then
    -- Test-only: the camp at night with the campfire glow and awning lamp.
    if startMode == "fireview" then
      px, pz = 0.2, 4.3
      pyaw = dirYaw(1.6, -2.3)
    else
      px, pz = 8.2, -1.5
      pyaw = dirYaw(-3.7, 6.5)
    end
  end
  if startMode == "furnview" then
    -- Test-only interior view down the furniture wall.
    px, pz = -0.72, 1.30
    pyaw = math.pi
  end
  if startMode == "furnall" then
    -- Test-only view of the authored furniture showcase along the left wall.
    px, pz = -0.72, 3.20
    pyaw = math.pi
  end
  if startMode == "utilall" then
    -- Test-only view down the left wall from the middle of the aisle.
    px, pz = -0.28, 2.60
    pyaw = math.pi
  end
  if startMode == "utilclose" then
    -- Test-only close-up of the battery/generator/turret cluster.
    px, pz = -0.28, 1.90
    pyaw = math.pi
  end
  if startMode == "sinkview" then
    -- Test-only close-up of the revolved sink basin.
    px, pz = 5.0, 3.4
    pyaw = math.pi
  end
  if startMode == "texclose" then
    -- Test-only close-up of the workbench (wood/pegboard normal maps).
    px, pz = -0.35, 1.00
    pyaw = math.pi * 0.5
  end
  if startMode == "texbody" then
    -- Test-only close-up of the RV body side (rib/panel normal map).
    px, pz = 3.40, 0.00
    pyaw = -math.pi * 0.5
  end
  if startMode == "embankment" then
    -- Test-only view of the roadside dirt embankment from the road.
    px, pz = 1.50, 6.00
    pyaw = math.pi * 0.5
  end
  if startMode == "slope" then
    -- Test-only: stand on the dirt slope (camera/eye follow terrain height).
    px, pz = 13.0, 8.0
    pyaw = -math.pi * 0.5
  end
  if startMode == "glassview" or startMode == "glassbreak" then
    -- Test-only: stand in front of the ruin shop window (glassbreak also
    -- shatters it at start for the before/after fracture comparison).
    local nd = nodeById and nodeById("ruin")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz = cx, cz + 5.4
      pyaw = math.pi
    end
  end
  if startMode == "hills" then
    -- Test-only: look across the rolling meadow knolls south-west of camp.
    px, pz = -14.0, -34.0
    pyaw = dirYaw(-12.0, 14.0)
  end
  if startMode == "hilltop" then
    -- Test-only: on the south-west knoll, looking back at the camp/RV.
    px, pz = -26.0, -20.0
    pyaw = dirYaw(26.0, 20.0)
  end
  if startMode == "farhills" then
    -- Test-only: on the extended terrain (north meadow), looking south to camp.
    px, pz = 28.0, 96.0
    pyaw = dirYaw(-28.0, -96.0)
  end
  if startMode == "rvfar" then
    -- Test-only: three-quarter view of the RV on the west highland.
    px, pz = -8.0, -8.0
    pyaw = dirYaw(8.0, 8.0)
  end
  if startMode == "rvslope" then
    -- Test-only: the RV is parked on the embankment (see rvBody block).
    px, pz = -7.0, -5.0
    pyaw = dirYaw(7.0, 5.0)
  end
  if startMode == "rvhill" then
    -- Test-only: three-quarter view of the RV resting on the meadow knoll.
    px, pz = 7.5, 7.5
    pyaw = dirYaw(-7.5, -7.5)
  end
  if startMode == "rvslope_in" then
    -- Test-only: first-person view from inside the RV on the slope; the eye
    -- follows the leaning floor (rvFloorOffset) instead of the flat ground.
    px, pz = -0.5, -2.6
    pyaw = 0
  end
  if startMode == "poi" then
    -- 路边商店门口：用于检查可进入建筑（门洞/内衬/战利品）
    local nd = nodeById("ruin")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz, pyaw = cx, cz + 3.6, math.pi
    end
  end
  if startMode == "roadhouse" then
    -- 生成一个普通程序化地点，站到正门前检查 Blender 建筑
    clock = 12 * 60
    for _ = 1, 8 do
      if trySpawnPoi ~= nil then trySpawnPoi(true) end
    end
    local target = nil
    for _, nd in ipairs(NODES) do
      if nd.generated and poiDecorStyle ~= nil and
         poiDecorStyle(nd.name) == nil then
        target = nd
      end
    end
    if target == nil then
      for _, nd in ipairs(NODES) do
        if nd.generated then target = nd break end
      end
    end
    if target ~= nil then
      local cx, cz = poiCenter(target)
      px, pz = cx - 10.0, cz + 10.0
      pyaw = dirYaw(cx - px, cz - pz)
    end
  end
  if startMode == "ranger" then
    -- 展示 Blender 建模的护林站瞭望塔
    clock = 12 * 60
    local tx, tz = 0.0, 16.0
    local gy = (terrainHeight and terrainHeight(tx, tz)) or 0
    SpawnPrefab("rv_ranger_tower", { x = tx, y = gy, z = tz })
    px, pz = tx - 9.0, tz + 10.0
    pyaw = dirYaw(tx - px, tz - pz)
  end
  if startMode == "watertower" then
    -- 展示 Blender 建模的小镇水塔
    clock = 12 * 60
    local tx, tz = 8.0, 18.0
    local gy = (terrainHeight and terrainHeight(tx, tz)) or 0
    SpawnPrefab("rv_water_tower", { x = tx, y = gy, z = tz })
    px, pz = tx - 10.0, tz + 12.0
    pyaw = dirYaw(tx - px, tz - pz)
  end
  if startMode == "gas" or startMode == "poinight" then
    -- 加油站商店门口
    local nd = nodeById("gasstop")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz, pyaw = cx, cz + (startMode == "poinight" and 9.0 or 3.6), math.pi
    end
  end
  if startMode == "warehouse" then
    -- 物流仓库装卸门门口
    local nd = nodeById("depot")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz, pyaw = cx, cz + 4.2, math.pi
    end
  end
  if startMode == "mastview" or startMode == "mastday" then
    -- Test-only: radio mast beside the warehouse.
    local nd = nodeById("depot")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz = cx - 13.0, cz + 13.0
      pyaw = dirYaw(4.0, -20.0)
    end
  end
  if startMode == "farm" or startMode == "windmillview" or
     startMode == "farmfield" then
    -- 旧农场谷仓门口
    local nd = nodeById("farm")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      if startMode == "windmillview" then
        px, pz = cx + 20.0, cz + 10.0
        pyaw = dirYaw(-11.5, -15.5)
      elseif startMode == "farmfield" then
        px, pz = cx - 6.5, cz + 9.0
        pyaw = dirYaw(-0.5, -10.0)
      else
        px, pz, pyaw = cx, cz + 3.6, math.pi
      end
    end
  end
  if startMode == "townview" then
    -- Test-only: look at the town water tower from the south.
    local nd = nodeById("town")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz = cx + 8.5, cz + 9.0
      pyaw = dirYaw(0, -14.5)
    end
  end
  if startMode == "tableview" then
    clock = 12 * 60
    px, pz = 4.4, 9.2
    pyaw = dirYaw(0.1, -4.2)
  end
  if startMode == "poleview" then
    -- Test-only: roadside utility pole on the north stretch of the highway.
    clock = 12 * 60
    px, pz = -1.3, -57.0
    pyaw = dirYaw(7.5, -11.0)
  end
  if startMode == "wildlife" then
    -- Test-only: line up the four Blender-authored wildlife models.
    rv.x, rv.z, rv.yaw = 0.0, 0.0, 0.0
    clock = 15 * 60
    local camx, camz = 0.0, -19.0
    local bz = -24.0
    local line = { { "rv_rabbit", -2.6, 0.0 }, { "rv_duck", -1.3, 0.0 },
                   { "rv_bird", 0.0, 0.8 }, { "rv_deer", 1.9, 0.0 } }
    for _, a in ipairs(line) do
      local ax = a[2]
      local gy = (terrainHeight and terrainHeight(ax, bz)) or 0
      local e = SpawnPrefab(a[1], { x = ax, y = gy + a[3], z = bz })
      if e ~= nil then
        SetRotationY(e, dirYaw(camx - ax, camz - bz))
      end
    end
    px, pz = camx, camz
    pyaw = dirYaw(0, -7.0)
  end
  local animalPrefab = nil
  local animalLift = 0.0
  if startMode == "rabbitview" then
    animalPrefab = "rv_rabbit"
  elseif startMode == "duckview" then
    animalPrefab = "rv_duck"
  elseif startMode == "birdview" then
    animalPrefab, animalLift = "rv_bird", 0.9
  elseif startMode == "deerview" then
    animalPrefab = "rv_deer"
  end
  if animalPrefab ~= nil then
    -- Test-only: single wildlife model close-up, facing the camera.
    rv.x, rv.z, rv.yaw = 0.0, 0.0, 0.0
    clock = 15 * 60
    local ax, az = 0.0, -24.0
    local camz = -21.2
    if startMode == "birdview" then camz = -21.8 end
    if startMode == "deerview" then camz = -18.5 end
    local gy = (terrainHeight and terrainHeight(ax, az)) or 0
    local e = SpawnPrefab(animalPrefab, { x = ax, y = gy + animalLift, z = az })
    if e ~= nil then
      SetRotationY(e, dirYaw(0.0 - ax, camz - az))
    end
    px, pz = 0.0, camz
    pyaw = dirYaw(0.0, az - camz)
  end
  if startMode == "pondview" then
    -- Test-only: fishing dock on the camp pond.
    px, pz = -18.0, -2.5
    pyaw = dirYaw(0, -6.0)
  end
  if startMode == "mall" then
    -- 购物中心店门口
    local nd = nodeById("mall")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz, pyaw = cx, cz + 4.0, math.pi
    end
  end
  if startMode == "lake" then
    -- 湖边木屋门廊
    local nd = nodeById("lakecamp")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz, pyaw = cx, cz + 4.0, math.pi
    end
  end
  if startMode == "clinic" then
    -- 路边诊所门口
    local nd = nodeById("clinic")
    if nd ~= nil then
      local cx, cz = poiCenter(nd)
      px, pz, pyaw = cx, cz + 3.6, math.pi
    end
  end
  if startMode == "side_night" then clock = 22 * 60 end
  if startMode == "night" or startMode == "inside_night" or startMode == "inside_dark"
     or startMode == "place_night" or startMode == "night_drive"
     or startMode == "poinight" or startMode == "mastview" then
    clock = 22 * 60
  end
  ambientTrack = nil  -- 由 updateAmbientMusic 按驾驶/天气切换
  local sx, sz = rotOf(px, pz)
  spawnPlayerAt(sx, sz, rv.yaw + pyaw)
  player.pitch = -0.05
  if startMode == "look_back" then player.yaw = player.yaw + math.pi
  elseif startMode == "look_left" then player.yaw = player.yaw + math.pi * 0.5
  elseif startMode == "look_right" then player.yaw = player.yaw - math.pi * 0.5
  elseif startMode == "look_down" then player.pitch = -0.9
  elseif startMode == "look_up" then player.pitch = 0.7
  elseif startMode == "utilclose" then player.pitch = -0.34
  elseif startMode == "sinkview" then player.pitch = -0.35
  elseif startMode == "texclose" then player.pitch = -0.28
  elseif startMode == "texbody" then player.pitch = 0.05
  elseif startMode == "poinight" then player.pitch = 0.14
  elseif startMode == "windmillview" then player.pitch = 0.28
  elseif startMode == "townview" then player.pitch = 0.20
  elseif startMode == "watertower" then player.pitch = 0.14
  elseif startMode == "poleview" then player.pitch = 0.06
  elseif startMode == "tableview" then player.pitch = -0.10
  elseif startMode == "wildlife" then player.pitch = -0.06
  elseif startMode == "rabbitview" or startMode == "duckview" then
    player.pitch = -0.16
  elseif startMode == "deerview" then
    player.pitch = -0.04
  elseif startMode == "birdview" then player.pitch = 0.02
  elseif startMode == "mastview" or startMode == "mastday" then
    player.pitch = 0.30
  end
  if startMode == "spin" then
    local a = tonumber(ReadText("spin_angle.txt") or "0") or 0
    player.yaw = (rv.yaw or 0) + math.rad(a)
    if ReadText("spin_sunset.txt") ~= nil and
       ReadText("spin_sunset.txt") ~= "" then
      clock = 18 * 60 + 20
    end
  end
  SetVar("cameraMouseLock", 1)
  updateInteraction()

  local selftestFlag = ReadText("selftest_on.txt")
  if selftestFlag and selftestFlag ~= "" then runSelfTest() end

  if startMode == "inv" then
    invOpen = true
  elseif startMode == "invall" then
    for _, id in ipairs(ITEM_ORDER) do inv[id] = 3 end
    invOpen = true
  elseif startMode == "stove" then
    stationUI = { kind = "stove", inst = hasModule("stove") }
  elseif startMode == "bench" then
    stationUI = { kind = "workbench", inst = hasModule("workbench") }
  elseif startMode == "build" or startMode == "place" or startMode == "place_night" then
    setBuildMode(true)
  elseif startMode == "map" then
    trySpawnPoi()
    trySpawnPoi()
    mapOpen = true
  elseif startMode == "jobview" then
    jobRefreshOffers()
    jobUI = true
  elseif startMode == "journal" then
    journal = {}
    day = 4
    clock = 9 * 60 + 20
    addJournal("完成货运：医疗箱 → 废弃加油站（货况 92%）", "job")
    addJournal("首次抵达：湖边木屋", "explore")
    addJournal("钓鱼新纪录：鲤鱼 46cm", "fish")
    addJournal("里程碑：货运 10 · 电子件+2 燃料+20L", "goal")
    addJournal("合同超时：粮袋", "fail")
    journalOpen = true
  elseif startMode == "fishbook" then
    fishRecords = { ["鲫鱼"] = 26, ["鲤鱼"] = 48, ["鲶鱼"] = 62 }
    fishCounts = { ["鲫鱼"] = 9, ["鲤鱼"] = 4, ["鲶鱼"] = 1 }
    bestFish, bestFishName, fishCaught = 62, "鲶鱼", 14
    fishBookOpen = true
  elseif startMode == "help" then
    helpOpen = true
  elseif startMode == "jobdrive" then
    jobRefreshOffers()
    jobAccept(1)
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "cruiseview" then
    setPhase("driving")
    driveView = "chase"
    cruiseOn, cruiseSpeed = true, 6.0
  elseif startMode == "nighthead" then
    clock = 22 * 60
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "highbeam" then
    clock = 22 * 60
    highBeam = true
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "nightbeam" then
    clock = 22 * 60
    rv.forceHeadlights = true
    flashlightOn = false
  elseif startMode == "nightbeam_high" then
    clock = 22 * 60
    rv.forceHeadlights = true
    highBeam = true
    flashlightOn = false
  elseif startMode == "nightoff" then
    clock = 22 * 60
  elseif startMode == "jobmarker" then
    jobRefreshOffers("gasstop")
    jobAccept(1)
  elseif startMode == "urgentjob" then
    jobRefreshOffers("gasstop")
    jobAccept(1)
    job.urgent = true
    job.deadlineAbs = jobNowAbs() + 420
  elseif startMode == "jobmap" then
    jobRefreshOffers("gasstop")
    jobAccept(1)
    mapOpen = true
  elseif startMode == "routemap" then
    jobRefreshOffers("gasstop")
    jobAccept(1)
    local a, b = nodeById("gasstop"), nodeById("ruin")
    if job ~= nil and a ~= nil and b ~= nil then
      job.stops = { { id = a.id, name = a.name }, { id = b.id, name = b.name } }
      job.stopIndex = 1
      job.destId, job.destName = a.id, a.name
    end
    mapOpen = true
  elseif startMode == "brakeview" then
    rv.brakeTest = true
  elseif startMode == "raindrive" then
    setWeather("rain")
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "fogdrive" then
    setWeather("fog")
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "lightning" then
    setWeather("rain")
    triggerLightning()
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "rainbow" then
    setWeather("clear")
    clock = 10 * 60
    rainbowT = 10
    setPhase("parked")
  elseif startMode == "sunset" then
    clock = 18 * 60 + 20
    setPhase("parked")
  elseif startMode == "snow" then
    setWeather("snow")
    clock = 10 * 60
    setPhase("parked")
  elseif startMode == "relay" then
    radioMastFixed = true
    relayDone = false
    local nd = nodeById("town")
    if nd ~= nil then
      rv.x, rv.z, rv.yaw = nd.x, nd.z, 0
      if applyRvTransform ~= nil then applyRvTransform() end
    end
    atNode, phase = "town", "parked"
    if updateRelay ~= nil then updateRelay() end
  elseif startMode == "tired" then
    clock = 23 * 60
    nightDriveMin = 300
    setPhase("driving")
    driveView = "cab"
  elseif startMode == "newgame" then
    newGameHintT = 12
    clock = 8 * 60
    setPhase("parked")
  elseif startMode == "saveflash" then
    autoSaveFlashT = 3
    clock = 9 * 60
    setPhase("parked")
  elseif startMode == "trapmap" then
    local p = ponds and ponds[1] or nil
    local lc = nodeById("lakecamp")
    if p ~= nil then
      pondTrap = { x = p.x, z = p.z, t = 0, ready = true }
    elseif lc ~= nil then
      pondTrap = { x = lc.x, z = lc.z, t = 0, ready = true }
    end
    if lc ~= nil then rv.x, rv.z = lc.x, lc.z end
    mapOpen = true
    setPhase("parked")
  elseif startMode == "cachemap" then
    local c = roadCaches and roadCaches[1] or nil
    if c ~= nil then rv.x, rv.z = c.x, c.z end
    mapOpen = true
    setPhase("parked")
  elseif startMode == "notemap" then
    -- Test-only: reveal all note nodes so the map shows the note markers.
    for _, def in ipairs(LORE_NOTES or {}) do
      visitedPois[def.node] = true
    end
    local n = loreNotes and loreNotes[1] or nil
    if n ~= nil then rv.x, rv.z = n.x, n.z end
    mapOpen = true
    setPhase("parked")
  elseif startMode == "maintview" then
    maintOpen = true
    setPhase("parked")
  elseif startMode == "lowfuelview" then
    fuel = fuelMax() * 0.12
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "bedmenu" then
    bedMenuOpen = true
    setPhase("parked")
  elseif startMode == "campfiremenu" then
    addItem("rawfish", 2)
    addItem("rawfood", 1)
    addItem("berry", 3)
    addItem("coffee", 1)
    water = math.max(water or 0, 30)
    campfireMenuOpen = true
    setPhase("parked")
  elseif startMode == "raincab" then
    setWeather("rain")
    setPhase("driving")
    driveView = "cab"
  elseif startMode == "dirtycab" then
    rv.dirt = 0.9
    setWeather("clear")
    setPhase("driving")
    driveView = "cab"
  elseif startMode == "wet" then
    wetness = 85
    setWeather("rain")
    setPhase("driving")
    driveView = "cab"
  elseif startMode == "inside_dark" then
    setInteriorLights(false)
  elseif startMode == "tripview" then
    tripDistance, tripFuel = 1240, 42
    rv.speed = 6.4
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "flashlight" then
    clock = 22 * 60
    flashlightOn = true
  elseif startMode == "flashlight_off" then
    clock = 22 * 60
    flashlightOn = false
  elseif startMode == "campnight" or startMode == "fireview" then
    clock = 22 * 60
    if startMode == "fireview" then player.pitch = -0.12 end
  elseif startMode == "jobresult" then
    jobRefreshOffers("gasstop")
    jobAccept(1)
    job.condition = 0.72
    jobComplete()
  elseif startMode == "morning" then
    clock = 21 * 60
    sleepInBed()
  elseif startMode == "roadblock" then
    setPhase("driving")
    driveView = "chase"
    spawnDriveRoadblock()
  elseif startMode == "dustview" then
    rv.x, rv.z, rv.yaw = 10.0, 25.0, 0.4
    rv.speed = 7.0
    setPhase("driving")
    driveView = "chase"
  elseif startMode == "jobaway" then
    jobRefreshOffers("gasstop")
    jobAccept(1)
  elseif startMode == "smoketest" then
    dur = 25
    parts.engine = 15
  elseif startMode == "drive" or startMode == "night_drive" or autoPilot or rv.steerDemo then
    setPhase("driving")
  elseif startMode == "utilroof" then
    -- Roof furniture is invisible from the ground; drive in chase view.
    setPhase("driving")
    driveView = "chase"
  else
    toast.text = string.format("第 %d 天 %s — E 交互 / B 改装 / T 驾驶 / M 地图",
                               day, timeString())
    toast.t = 5.0
  end
  end
end

-- 改装模式：放置/旋转/拆除（沿用网格系统）
function updateBuildInteraction()
  for i, key in ipairs(HOTKEYS) do
    if ActionPressed(key) then selected = i end
  end
  if ActionPressed("r") then rot = (rot + 1) % 2 end
  if ActionPressed("tab") then
    curLayer = (curLayer == "roof") and "floor" or "roof"
    SetVisible(gridFloorEnt, curLayer == "floor" and gridVisible or false)
    SetVisible(gridRoofEnt, curLayer == "roof" and gridVisible or false)
  end
  if ActionPressed("g") then
    gridVisible = not gridVisible
    SetVisible(gridFloorEnt, gridVisible and curLayer == "floor")
    SetVisible(gridRoofEnt, gridVisible and curLayer == "roof")
  end

  local mp = InputMousePos()
  local hitSlot = hotbarHit(mp.x, mp.y)
  local overUi = hitSlot ~= nil
  local pick = PickGround(mp)
  hover = nil
  if pick then
    local cx, cz = worldToCell(pick.x, pick.z)
    if cx then
      local inst = findInstanceAt(cx, cz)
      local cat = CATALOG[selected]
      local layerOk = (cat.layer == "roof") == (curLayer == "roof")
      local valid = layerOk and fits(cat, cx, cz, rot) and not overUi
      hover = { cx = cx, cz = cz, valid = valid, inst = inst, uiSlot = hitSlot }
      local w, h = footprint(cat, rot)
      local baseY = (curLayer == "roof") and ROOF_Y or FLOOR_Y
      local ox = ORIGIN_X + cx * CELL + w * CELL * 0.5
      local oz = ORIGIN_Z + cz * CELL + h * CELL * 0.5
      local gwx, gwz = rotOf(ox, oz)
      SetVisible(ghostEnt, true)
      SetPosition(ghostEnt, { x = gwx, y = baseY + 0.035, z = gwz })
      SetRotationY(ghostEnt, rv.yaw)
      SetScale(ghostEnt, w * CELL - 0.04, 0.06, h * CELL - 0.04)
      if ghostValidLast ~= valid then
        setGhostColor(valid)
        ghostValidLast = valid
      end
      SetVisible(hoverDecalEnt, inst ~= nil)
      if inst then
        local iw, ih = footprint(inst.cat, inst.rot)
        local baseYI = (inst.layer == "roof") and ROOF_Y or FLOOR_Y
        local hlx = ORIGIN_X + inst.cx * CELL + iw * CELL * 0.5
        local hlz = ORIGIN_Z + inst.cz * CELL + ih * CELL * 0.5
        local hwx, hwz = rotOf(hlx, hlz)
        SetPosition(hoverDecalEnt, { x = hwx, y = baseYI, z = hwz })
        SetRotationY(hoverDecalEnt, rv.yaw)
        SetScale(hoverDecalEnt, iw * CELL, 1.0, ih * CELL)
        SetDecal(hoverDecalEnt, 1.0, 0.45, inst.cat.mh + 0.25)
      end
    end
  end
  if hover == nil then
    SetVisible(ghostEnt, false)
    SetVisible(hoverDecalEnt, false)
  end

  if InputMousePressed(0) then
    if hitSlot then
      selected = hitSlot
    elseif hover and hover.valid then
      if place(CATALOG[selected], hover.cx, hover.cz, rot) then
        recomputeStats()
      end
    elseif hover and not hover.valid and not overUi then
      local cat = CATALOG[selected]
      if fits(cat, hover.cx, hover.cz, rot) and not canAfford(cat.cost or {}) then
        toast.text = "材料不足: 需要 " .. costText(cat.cost or {})
        toast.t = 1.6
      end
    end
  end
  if InputMousePressed(1) and not overUi and hover then
    if removeAt(hover.cx, hover.cz) then recomputeStats() end
  end
  if ActionPressed("x") and hover then
    if removeAt(hover.cx, hover.cz) then recomputeStats() end
  end
end

-- 第一人称自由摆放：准星拾取地面，家具不再吸附网格
function updateFreePlacement()
  if ActionPressed("e") then setBuildMode(false) return end

  for i, key in ipairs(HOTKEYS) do
    if ActionPressed(key) then selected = i end
  end
  local wheel = MouseWheel()
  if wheel and wheel ~= 0 then
    local n = #CATALOG
    selected = ((selected - 1) + (wheel > 0 and 1 or -1)) % n + 1
  end
  if ActionPressed("r") then
    placeRot = (placeRot + math.pi / 12) % (math.pi * 2)
  end
  if ActionPressed("tab") then
    curLayer = (curLayer == "roof") and "floor" or "roof"
    placeRot = 0
  end

  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local cat = CATALOG[selected]
  local aimed = findAimedInstance(4.6)
  hover = nil

  local pick = PickGround({ x = vw * 0.5, y = vh * 0.5 })
  if pick then
    local lx, lz = worldToLocal(pick.x, pick.z)
    placeLx, placeLz = lx, lz
    local layerOk = (cat.layer == "roof") == (curLayer == "roof")
    placeValid = layerOk and freeFits(cat, lx, lz, placeRot)
                 and canAfford(cat.cost or {})
    if ghostValidLast ~= placeValid then
      setGhostColor(placeValid)
      ghostValidLast = placeValid
    end
    local baseY = (curLayer == "roof") and ROOF_Y or FLOOR_Y
    local wx, wz = rotOf(lx, lz)
    SetVisible(ghostEnt, true)
    SetPosition(ghostEnt, { x = wx, y = baseY + 0.04, z = wz })
    SetRotationY(ghostEnt, rv.yaw + placeRot)
    SetScale(ghostEnt, cat.w * CELL - 0.02, 0.05, cat.h * CELL - 0.02)
    hover = { valid = placeValid, cat = cat, lx = lx, lz = lz }
  else
    SetVisible(ghostEnt, false)
    placeValid = false
  end

  if aimed then
    local ex, ez = instanceExtents(aimed)
    local wx, wz = rotOf(aimed.lx, aimed.lz)
    local baseY = (aimed.layer == "roof") and ROOF_Y or FLOOR_Y
    SetVisible(hoverDecalEnt, true)
    SetPosition(hoverDecalEnt, { x = wx, y = baseY, z = wz })
    SetRotationY(hoverDecalEnt, rv.yaw + (aimed.lrot or 0))
    SetScale(hoverDecalEnt, ex * 2, 1, ez * 2)
    SetDecal(hoverDecalEnt, 1.0, 0.45, aimed.cat.mh + 0.25)
    if hover then hover.inst = aimed end
  else
    SetVisible(hoverDecalEnt, false)
  end

  local mp = InputMousePos()
  local hitSlot = hotbarHit(mp.x, mp.y)
  if InputMousePressed(0) then
    if hitSlot then
      selected = hitSlot
    elseif placeValid then
      local ok, why = placeFree(cat, placeLx, placeLz, placeRot)
      if ok then
        toast.text = "已放置 " .. cat.name
        toast.t = 1.6
        SetVisible(ghostEnt, false)
      elseif why == "cost" then
        toast.text = "材料不足: 需要 " .. costText(cat.cost or {})
        toast.t = 1.8
      else
        toast.text = "这里放不下 — 换个位置或旋转"
        toast.t = 1.6
      end
    end
  end
  if InputMousePressed(1) or ActionPressed("x") then
    if aimed then
      local name = aimed.cat.name
      if removeInstance(aimed) then
        toast.text = "拆下 " .. name .. "（材料已退还）"
        toast.t = 1.8
      end
    elseif InputMousePressed(1) then
      toast.text = "准星对着家具再按右键拆除"
      toast.t = 1.6
    end
  end
end

function on_update(ent, dt)
  if updateTerrainLod ~= nil then updateTerrainLod(dt) end
  if updateJobs ~= nil then updateJobs(dt) end
  if updateVehicleLights ~= nil then updateVehicleLights() end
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
  if updatePondDucks ~= nil then updatePondDucks(dt) end
  if updateSnowPatches ~= nil then updateSnowPatches(dt) end
  if updateAmbientMusic ~= nil then updateAmbientMusic() end
  if updateWindmill ~= nil then updateWindmill(dt) end
  if updatePoiSigns ~= nil then updatePoiSigns() end
  if updateRadioMast ~= nil then updateRadioMast(dt) end
  if updateRvSmoke ~= nil then updateRvSmoke(dt) end
  if updateEngineSteam ~= nil then updateEngineSteam(dt) end
  if updateRvExhaust ~= nil then updateRvExhaust(dt) end
  if rv.shakeT ~= nil and rv.shakeT > 0 then
    rv.shakeT = math.max(0, rv.shakeT - dt)
  end
  if rv.honkCd ~= nil and rv.honkCd > 0 then
    rv.honkCd = math.max(0, rv.honkCd - dt)
  end
  if jobResult ~= nil then
    jobResult.t = jobResult.t - dt
    if jobResult.t <= 0 then jobResult = nil end
  end
  if morningReport ~= nil then
    morningReport.t = morningReport.t - dt
    if morningReport.t <= 0 then morningReport = nil end
  end
  if relayCard ~= nil then
    relayCard.t = relayCard.t - dt
    if relayCard.t <= 0 then relayCard = nil end
  end
  if updateRelay ~= nil then updateRelay() end
  if updateUiAnim ~= nil then updateUiAnim(dt) end
  if coopRole ~= nil then
    coopUpdate(dt)
    if updatePoiWindows then updatePoiWindows(dt) end
    if updatePoiDoors then updatePoiDoors(dt) end
    if updatePoiSlidingDoors then updatePoiSlidingDoors(dt) end
    if updateMeadowWind then updateMeadowWind(dt) end
    return
  end
  if toast.t > 0 then toast.t = toast.t - dt end
  if (newGameHintT or 0) > 0 then
    newGameHintT = math.max(0, newGameHintT - dt)
  end
  if (autoSaveFlashT or 0) > 0 then
    autoSaveFlashT = math.max(0, autoSaveFlashT - dt)
  end
  ensureHelpers()
  if ActionPressed("m") then mapOpen = not mapOpen end
  if ActionPressed("i") then invOpen = not invOpen end
  if ActionPressed("o") then maintOpen = not maintOpen end
  if ActionPressed("j") then journalOpen = not journalOpen; fishBookOpen = false; helpOpen = false end
  if ActionPressed("k") then fishBookOpen = not fishBookOpen; journalOpen = false; helpOpen = false end
  if ActionPressed("p") then helpOpen = not helpOpen; journalOpen = false; fishBookOpen = false end
  if journalOpen and ActionPressed("e") then journalOpen = false end
  if fishBookOpen and ActionPressed("e") then fishBookOpen = false end
  if helpOpen and ActionPressed("e") then helpOpen = false end
  if ActionPressed("l") and setInteriorLights ~= nil then
    setInteriorLights(not interiorLightsOn)
    toast.text = interiorLightsOn and "车内灯已打开" or "车内灯已关闭"
    toast.t = 2.0
  end
  if ActionPressed("f") then
    flashlightOn = not flashlightOn
    toast.text = flashlightOn and "手电已打开（F 关闭）" or "手电已关闭（F 打开）"
    toast.t = 2.0
  end
  if ActionPressed("h") and toggleHighBeam ~= nil then toggleHighBeam() end
  if updateFlashlight ~= nil then updateFlashlight() end
  if hitMarkT > 0 then hitMarkT = hitMarkT - dt end
  if recoilT > 0 then recoilT = recoilT - dt end
  if fireT > 0 then fireT = fireT - dt end
  updateGrenades(dt)
  local turretOn = hasModule("turret") and 1 or 0
  if turretFlowState ~= turretOn then
    turretFlowState = turretOn
    LC.flow.setvar("turret_combat", "turret_active", turretOn)
  end
  LC.flow.tick(dt)
  updateSurvival(dt)
  if updatePower ~= nil then updatePower(dt) end
  updateWeather(dt)
  updateDayNight(dt)

  if ActionPressed("f5") then saveLayout() end
  if ActionPressed("f9") then loadLayout() end

  -- ======================= 行驶 =======================
  if phase == "driving" then
    -- Test-only: keep the outside chase camera for autopilot screenshots.
    if startMode == "chase" or startMode == "tiretest" or
       startMode == "northdrive" then
      driveView = "chase"
    end
    if rv.steerDemo then driveView = "chase" end
    if ActionPressed("c") then
      driveView = (driveView == "cab") and "chase" or "cab"
    end
    if ActionPressed("space") then
      cruiseOn, cruiseSpeed = false, 0
      if playDoorSfx ~= nil then playDoorSfx() end
      setPhase("parked")
    end
    if ActionPressed("x") and honk ~= nil then honk() end
    if ActionPressed("g") and coopRole == nil and
       useWindshieldWasher ~= nil then
      useWindshieldWasher()
    end
    if ActionPressed("y") and callTow ~= nil then callTow() end
    if ActionPressed("v") then
      if cruiseOn then
        cruiseOn, cruiseSpeed = false, 0
        toast.text = "定速巡航关闭"
      elseif math.abs(rv.speed or 0) > 2.0 then
        cruiseOn, cruiseSpeed = true, math.abs(rv.speed or 0)
        toast.text = string.format("定速巡航 %.0f km/h（V 取消，刹车自动退出）",
                                   cruiseSpeed * 3.6)
      else
        toast.text = "车速太低，无法开启定速巡航"
      end
      toast.t = 2.4
      if PlaySfx then PlaySfx("click") end
    end
    if ActionPressed("r") then
      carRadio = not carRadio
      toast.text = carRadio
        and string.format("车载电台 %d 已打开（R 关闭）", radioStation or 1)
        or "车载电台关闭"
      toast.t = 2.4
      if PlaySfx then PlaySfx("click") end
    end
    -- 驾驶中也能用数字键快捷吃喝（水瓶/罐头/热饭/热咖啡等），不用先停车
    handleQuickItem()
    updateDrive(dt)
    if updateGearShiftFx ~= nil then updateGearShiftFx() end
    if updateReverseBeep ~= nil then updateReverseBeep(dt) end
    if updateWheelDust ~= nil then updateWheelDust(dt) end
    if updatePuddleSplash ~= nil then updatePuddleSplash(dt) end
    updateCamera(dt)
    return
  end

  -- 停车时引擎自然冷却（不在驾驶分支里，水温也会慢慢降下来）
  if updateEngineTemp ~= nil then
    updateEngineTemp(dt, stats.weight / weightMax())
  end

  -- Parked: settle the body onto its four wheel contacts so a stop on a knoll
  -- or a slope keeps the wheels grounded. Prefer the physical spring/damper
  -- path (height/pitch/roll from Jolt), fall back to the plane fit.
  if rvBody ~= nil and updateRvPhysics ~= nil and updateRvPhysics(dt) then
    rv.steerCmd = nil
    local v = PhysicsGetVelocity(rvBody)
    if v ~= nil then
      PhysicsSetVelocity(rvBody, { x = 0, y = v.y, z = 0 })
    end
    local w = PhysicsGetAngularVelocity ~= nil and
              PhysicsGetAngularVelocity(rvBody) or nil
    if w ~= nil and PhysicsAddAngularImpulse ~= nil then
      local inertia = rv.yawInertia or 8000
      PhysicsAddAngularImpulse(rvBody, { x = 0, y = -w.y * inertia, z = 0 })
    end
    applyRvTransform()
  elseif updateRvSuspension ~= nil and rvShell ~= nil then
    updateRvSuspension(dt)
    applyRvTransform()
  end

  -- ======================= 驻车：改装 / 第一人称 =======================
  if ActionPressed("b") then
    if buildMode then
      setBuildMode(false)
    elseif nearRv() then
      setBuildMode(true)
      nearAction = nil
    else
      toast.text = "回到房车旁才能改装（B）"
      toast.t = 2.2
    end
  end
  if ActionPressed("t") then
    if nearRv() then
      if buildMode then setBuildMode(false) end
      setPhase("driving")
    else
      toast.text = "回到房车旁才能上路（T）"
      toast.t = 2.2
    end
  end
  if not buildMode and ActionPressed("r") and nearRv() and
     fieldRepair ~= nil then
    fieldRepair()
  end
  -- 风车旁按 R 升级水泵（与房车维修互不冲突）
  if not buildMode and ActionPressed("r") and windmill ~= nil and
     onFoot and upgradeWindmill ~= nil then
    local wdx, wdz = windmill.x - player.x, windmill.z - player.z
    if wdx * wdx + wdz * wdz <= 3.8 * 3.8 then
      upgradeWindmill()
    end
  end
  if not buildMode and ActionPressed("g") and addCampfireWood ~= nil then
    addCampfireWood()
  end
  -- 步行在房车旁按 X 也能鸣笛
  if ActionPressed("x") and honk ~= nil and
     canHonkFromFoot(onFoot, nearRv(), buildMode) then
    honk()
  end
  -- 步行时按 C 取下/装上防滑链（避免干路车速惩罚）
  if not buildMode and onFoot and ActionPressed("c") and
     hasItem ~= nil and hasItem("chains", 1) then
    chainsOn = not (chainsOn ~= false)
    toast.text = chainsOn and "已装上防滑链（雨雪抓地提高）"
                          or "已取下防滑链（干路车速恢复）"
    toast.t = 2.6
    if PlaySfx then PlaySfx("click") end
  end

  if buildMode then
    updatePlayer(dt)
    updateFreePlacement()
    updateCamera(dt)
    return
  end

  if invOpen then
    if ActionPressed("e") then invOpen = false end
    handleQuickItem()
    updateCamera(dt)
    return
  end

  -- 床铺菜单：1 睡到早上 / 2 小睡 / 0 或 E 关闭
  if bedMenuOpen then
    if ActionPressed("e") or ActionPressed("0") then
      bedMenuOpen = false
    elseif ActionPressed("1") then
      bedMenuOpen = false
      if sleepInBed ~= nil then sleepInBed() end
    elseif ActionPressed("2") then
      bedMenuOpen = false
      if napInBed ~= nil then napInBed() end
    elseif ActionPressed("3") then
      bedMenuOpen = false
      if sleepUntilEvening ~= nil then sleepUntilEvening() end
    end
    updateCamera(dt)
    return
  end

  -- 篝火烹饪菜单：1-5 选择料理，0 / E 关闭
  if campfireMenuOpen then
    if ActionPressed("e") or ActionPressed("0") then
      campfireMenuOpen = false
    else
      local list = campfireRecipeList and campfireRecipeList() or {}
      for i = 1, #list do
        if ActionPressed(tostring(i)) then
          if cookAtCampfire ~= nil then cookAtCampfire(list[i].kind) end
          campfireMenuOpen = false
          break
        end
      end
    end
    updateCamera(dt)
    return
  end

  -- 灶台菜单打开时暂停移动/交互，只处理配方按键
  if stationUI then
    if ActionPressed("e") then stationUI = nil end
    if stationUI.kind == "stove" then
      for i, r in ipairs(RECIPES) do
        if ActionPressed(tostring(i)) then cookRecipe(r.id) end
      end
    elseif stationUI.kind == "workbench" then
      for i, part in ipairs(REPAIR_PARTS) do
        if ActionPressed(tostring(i)) then repairPart(part.id) end
      end
      if ActionPressed("5") and upgradeCargo ~= nil then upgradeCargo() end
      if ActionPressed("6") and upgradeRod ~= nil then upgradeRod() end
      if ActionPressed("7") and craftRepairKit ~= nil then craftRepairKit() end
      if ActionPressed("8") and craftTarp ~= nil then craftTarp() end
      if ActionPressed("9") and upgradeWater ~= nil then upgradeWater() end
      if ActionPressed("0") and upgradeFuel ~= nil then upgradeFuel() end
      if ActionPressed("a") and upgradeArmor ~= nil then upgradeArmor() end
    end
    updateCamera(dt)
    return
  end

  -- 货运板菜单：1-3 接单 / 0 放弃当前合同 / E 关闭
  if jobUI then
    if ActionPressed("e") then jobUI = false end
    for i = 1, #jobOffers do
      if ActionPressed(tostring(i)) then jobAccept(i) end
    end
    if ActionPressed("0") then jobAbandon() end
    if ActionPressed("4") and doTrade ~= nil then doTrade(1) end
    if ActionPressed("5") and doTrade ~= nil then doTrade(2) end
    if ActionPressed("6") and doTrade ~= nil then doTrade(3) end
    if ActionPressed("7") and doTrade ~= nil then doTrade(4) end
    if ActionPressed("8") and doTrade ~= nil then doTrade(5) end
    if ActionPressed("9") and doTrade ~= nil then doTrade(6) end
    if ActionPressed("t") and doTrade ~= nil then doTrade(7) end
    if ActionPressed("y") and doTrade ~= nil then doTrade(8) end
    if ActionPressed("u") and doTrade ~= nil then doTrade(9) end
    if ActionPressed("r") and jobReroll ~= nil then jobReroll() end
    updateCamera(dt)
    return
  end

  -- 第一人称：移动 / 交互 / 射击 / 钓鱼
  updatePlayer(dt)
  if updatePoiWindows then updatePoiWindows(dt) end
  if updatePoiDoorProximity then updatePoiDoorProximity(player.x, player.z) end
  if updatePoiDoors then updatePoiDoors(dt) end
  if updatePoiBarnDoorProximity then updatePoiBarnDoorProximity(player.x, player.z) end
  if updatePoiSlidingDoors then updatePoiSlidingDoors(dt) end
  if updateMeadowWind then updateMeadowWind(dt) end
  updateFishing(dt)
  updateInteraction()
  if ActionPressed("e") then doInteract() end
  -- 水塘取浑水（Q）：需要到篝火煮沸才能补水
  if nearAction ~= nil and nearAction.kind == "fish" and ActionPressed("q") then
    addItem("dirtywater", 2)
    if PlaySfx then PlaySfx("drink") end
    toast.text = "取了 2 份浑浊水 — 到篝火按 E 煮沸"
    toast.t = 2.8
  end
  -- 湖边鱼笼（Z）：放置 / 收取
  if nearAction ~= nil and nearAction.kind == "fish" and ActionPressed("z") and
     togglePondTrapAt ~= nil then
    togglePondTrapAt(nearAction.x, nearAction.z)
    updateInteraction()
  end

  local vp = GetViewportSize()
  local cx = (vp and vp.w or 1280) * 0.5
  local cy = (vp and vp.h or 720) * 0.5
  if InputMousePressed(0) then
    if #horde > 0 and fireT <= 0 then
      fireT = RAID.fireCd
      shootAt(cx, cy)
    elseif huntRabbitAtScreen ~= nil and huntRabbitAtScreen(cx, cy) then
      -- 打猎成功：huntRabbit 内部已播放枪声/结算
    elseif huntDeerAtScreen ~= nil and huntDeerAtScreen(cx, cy) then
      -- 打猎成功：huntAmbientDeer 内部已播放枪声/结算
    else
      -- Attacking inside a POI shatters its display windows.
      if breakPoiWindowsAt then breakPoiWindowsAt(player.x, player.z, "attack") end
      if nearAction and nearAction.kind == "crate" then
        doInteract()
      end
    end
  elseif InputMouseDown(0) and #horde > 0 and fireT <= 0 then
    fireT = RAID.fireCd
    shootAt(cx, cy)
  end

  updateHorde(dt)
  turretFire(dt)
  handleQuickItem()

  -- 验证钩子：自动搜箱
  if autoPilot and atNode then
    autoT = autoT + dt
    if autoT > 1.0 then
      autoT = 0
      if #crates > 0 then
        searchCrate(1)
      else
        autoPilot = false
        endScavenge(1.0)
      end
    end
  end

  updateCamera(dt)
end

-- 2D HUD 必须在 on_render 里画：draw2d 上下文只在渲染期接线
function on_render()
  if coopRole ~= nil then
    if coopRole ~= "server" then
      -- 客户端也要有雨幕/闪电/夜幕/星空，否则联机夜晚和雨天会明显“少一层”
      if drawDaySky ~= nil then drawDaySky() end
      if drawRainbow ~= nil then drawRainbow() end
      drawWeatherOverlay()
      drawNightOverlay()
      if drawFatigueVignette ~= nil then drawFatigueVignette() end
      coopDrawHud()
      if drawMaintenancePanel ~= nil then drawMaintenancePanel() end
      if drawAutoSaveHint ~= nil then drawAutoSaveHint() end
    end
    return
  end
  if drawDaySky ~= nil then drawDaySky() end
  if drawRainbow ~= nil then drawRainbow() end
  drawWeatherOverlay()
  drawNightOverlay()
  if drawFatigueVignette ~= nil then drawFatigueVignette() end
  if phase == "driving" then
    drawDriveHud()
  elseif buildMode then
    drawPlaceHud()
  else
    drawFpHud()
  end
  if invOpen then drawInventoryPanel() end
  if stationUI then drawStationMenu() end
  if bedMenuOpen then drawBedMenu() end
  if campfireMenuOpen then drawCampfireMenu() end
  if jobUI then drawJobPanel() end
  if jobResult then drawJobResult() end
  if morningReport then drawMorningReport() end
  if relayCard then drawRelayCard() end
  if mapOpen then drawMapHud() end
  if journalOpen then drawJournal() end
  if fishBookOpen then drawFishBook() end
  if helpOpen then drawHelp() end
  if drawMaintenancePanel ~= nil then drawMaintenancePanel() end
  if drawAutoSaveHint ~= nil then drawAutoSaveHint() end
end
