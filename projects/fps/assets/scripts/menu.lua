-- NeonOps main menu. Handles mission start, options, persisted settings and
-- routes into the first level scene.

local settings = { mouseSensitivity = 0.004, musicVolume = 0.7, sfxVolume = 0.8 }
local bestScore = 0
local loadoutId = "rifle"
local nextScene = "assets/scenes/level_01.json"

local function clamp(v, lo, hi)
  return math.max(lo, math.min(hi, v))
end

local function read_json(path)
  local text = ReadText(path)
  if text == nil or text == "" then return nil end
  return Json.Parse(text)
end

local function save_settings()
  local text = string.format(
    '{"settings":{"mouseSensitivity":%f,"musicVolume":%f,"sfxVolume":%f},"bestScore":%d,"loadout":"%s","nextScene":"%s"}',
    settings.mouseSensitivity, settings.musicVolume, settings.sfxVolume, bestScore,
    loadoutId, nextScene)
  WriteText("save.json", text)
end

local function apply_audio()
  SetBusVolume(0, 1.0)
  SetBusVolume(1, settings.sfxVolume)
  SetBusVolume(2, settings.musicVolume)
end

local function load_settings()
  local root = read_json("save.json")
  if root ~= nil then
    if root.settings ~= nil then
      settings.mouseSensitivity = root.settings.mouseSensitivity or settings.mouseSensitivity
      settings.musicVolume = root.settings.musicVolume or settings.musicVolume
      settings.sfxVolume = root.settings.sfxVolume or settings.sfxVolume
    end
    bestScore = math.floor(root.bestScore or 0)
    if type(root.loadout) == "string" and root.loadout ~= "" then
      loadoutId = root.loadout
    end
    if type(root.nextScene) == "string" and root.nextScene ~= "" then
      nextScene = root.nextScene
    end
  end
  apply_audio()
end

local function mission_title(scene)
  if string.find(scene, "level_01") ~= nil then return "PERIMETER BREACH" end
  if string.find(scene, "level_02") ~= nil then return "SECTOR HOLD" end
  if string.find(scene, "level_03") ~= nil then return "COMMAND CORE" end
  return "DEPLOYMENT"
end

local function refresh_menu_identity()
  local list = read_json("assets/data/weapons.json")
  local w = nil
  if list ~= nil then
    for _, def in ipairs(list) do
      if def.id == loadoutId then w = def; break end
    end
    if w == nil then w = list[1] end
  end
  if w ~= nil then
    UISetText("MenuLoadoutName", string.upper(w.name or "ASSAULT RIFLE"))
    UISetText("MenuLoadoutRole", string.upper(w.role or "PRIMARY WEAPON"))
    UISetText("MenuLoadoutSpec", string.format("%d DMG // %d RND // %d M",
      math.floor(w.damage or 0), math.floor(w.mag or 0), math.floor(w.range or 0)))
    UISetText("MenuStatDamage", tostring(math.floor(w.damage or 0)))
    UISetText("MenuStatMag", tostring(math.floor(w.mag or 0)))
    UISetText("MenuStatRange", string.format("%d M", math.floor(w.range or 0)))
  end
  UISetText("MenuBestScore", tostring(bestScore))
  UISetText("MenuNextMission", mission_title(nextScene))
end

local function refresh_options()
  UISetText("SensLabel", string.format("Mouse sensitivity: %.2f", settings.mouseSensitivity * 1000))
  UISetText("MusicLabel", string.format("Music: %d%%", math.floor(settings.musicVolume * 100 + 0.5)))
  UISetText("SfxLabel", string.format("SFX: %d%%", math.floor(settings.sfxVolume * 100 + 0.5)))
end

function on_start(e)
  load_settings()
  SetVar("debugOverlay", 0)
  UIShow("assets/ui/main_menu.ui.json")
  UISetVisible("MainMenu", true)
  UISetVisible("Options", false)
  refresh_options()
  refresh_menu_identity()
  PlayMusic("menu", settings.musicVolume)
end

function on_update(e, dt)
  if UIClicked("Start") then
    PlaySfx("click")
    UISetVisible("MainMenu", false)
    nextScene = "assets/scenes/level_01.json"
    save_settings()
    ChangeScene("assets/scenes/loadout.json")
    return
  end

  if UIClicked("OptionsBtn") then
    PlaySfx("click")
    UISetVisible("MainMenu", false)
    UISetVisible("Options", true)
    refresh_options()
    return
  end

  if UIClicked("Back") then
    PlaySfx("click")
    UISetVisible("Options", false)
    UISetVisible("MainMenu", true)
    return
  end

  local changed = false
  if UIClicked("SensDown") then
    settings.mouseSensitivity = clamp(settings.mouseSensitivity - 0.00025, 0.001, 0.01)
    changed = true
  elseif UIClicked("SensUp") then
    settings.mouseSensitivity = clamp(settings.mouseSensitivity + 0.00025, 0.001, 0.01)
    changed = true
  elseif UIClicked("MusicDown") then
    settings.musicVolume = clamp(settings.musicVolume - 0.1, 0, 1)
    changed = true
  elseif UIClicked("MusicUp") then
    settings.musicVolume = clamp(settings.musicVolume + 0.1, 0, 1)
    changed = true
  elseif UIClicked("SfxDown") then
    settings.sfxVolume = clamp(settings.sfxVolume - 0.1, 0, 1)
    changed = true
  elseif UIClicked("SfxUp") then
    settings.sfxVolume = clamp(settings.sfxVolume + 0.1, 0, 1)
    changed = true
  end

  if changed then
    PlaySfx("click")
    apply_audio()
    refresh_options()
    save_settings()
  end
end

function on_render()
  -- Background fills the live game-area design space (not a fixed 1280x720).
  -- Tactical terminal backdrop: warm black, left information band, right grid.
  local vp = GetViewportSize()
  local vw, vh = (vp and vp.w) or 1280, (vp and vp.h) or 720
  DrawRect(0, 0, vw, vh, 0.043, 0.047, 0.035, 1)
  DrawRect(0, 68, 792, vh - 68, 0.031, 0.034, 0.026, 0.55)

  local gridX = 800
  local gridW = math.max(0, vw - gridX - 40)
  local x = gridX
  while x < vw - 40 do
    DrawRect(x, 96, 1, 556, 0.91, 0.902, 0.867, 0.035)
    x = x + 64
  end
  local y = 96
  while y < 652 do
    DrawRect(gridX, y, gridW, 1, 0.91, 0.902, 0.867, 0.035)
    y = y + 64
  end

  -- Ghost wordmark and margin ticks keep the empty side from reading as a bug.
  DrawText("NEONOPS", vw - 40, 596, 96, 0.91, 0.902, 0.867, 0.04, false, true)
  local tick = 96
  while tick < 652 do
    DrawRect(24, tick, 6, 1, 0.812, 0.773, 0.588, 0.30)
    tick = tick + 64
  end

  -- Four corner brackets frame the composition without a heavy vignette.
  DrawRect(20, 88, 14, 1, 0.812, 0.773, 0.588, 0.45)
  DrawRect(20, 88, 1, 14, 0.812, 0.773, 0.588, 0.45)
  DrawRect(vw - 34, 88, 14, 1, 0.812, 0.773, 0.588, 0.45)
  DrawRect(vw - 21, 88, 1, 14, 0.812, 0.773, 0.588, 0.45)
  DrawRect(20, vh - 64, 14, 1, 0.812, 0.773, 0.588, 0.45)
  DrawRect(20, vh - 77, 1, 14, 0.812, 0.773, 0.588, 0.45)
  DrawRect(vw - 34, vh - 64, 14, 1, 0.812, 0.773, 0.588, 0.45)
  DrawRect(vw - 21, vh - 77, 1, 14, 0.812, 0.773, 0.588, 0.45)
end
