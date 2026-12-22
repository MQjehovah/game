-- lc_hud.lua
-- HUD：第一人称生存面板 / 交互提示 / 驾驶仪表 / 改装热栏 / 世界地图

-- 引擎的 DrawText 居中/右对齐按字形宽度测量，中文（UTF-8 多字节）会偏左/被裁。
-- 这里自己做 UTF-8 宽度估算，统一走左对齐绘制。
local function utf8Width(s, size)
  local w, i = 0, 1
  while i <= #s do
    local b = string.byte(s, i)
    local n = (b < 0x80) and 1 or (b < 0xE0) and 2 or (b < 0xF0) and 3 or 4
    local cp = b
    if n == 2 then
      cp = ((b & 0x1F) << 6) | (string.byte(s, i + 1) & 0x3F)
    elseif n == 3 then
      cp = ((b & 0x0F) << 12) | ((string.byte(s, i + 1) & 0x3F) << 6)
           | (string.byte(s, i + 2) & 0x3F)
    elseif n == 4 then
      cp = ((b & 0x07) << 18) | ((string.byte(s, i + 1) & 0x3F) << 12)
           | ((string.byte(s, i + 2) & 0x3F) << 6) | (string.byte(s, i + 3) & 0x3F)
    end
    w = w + ((cp >= 0x2E80) and size * 0.62 or size * 0.52)
    i = i + n
  end
  return w
end

-- 统一文字辅助：y 仍是文字行的顶部（line-box top），但垂直方向交给引擎
-- 用真实字形墨迹居中（centerY=true，锚点 = y + size/2），CJK/拉丁混排也不会偏高偏低。
function drawTextCentered(text, cx, y, size, r, g, b, a)
  DrawText(text, cx - utf8Width(text, size) * 0.5, y + size * 0.5, size,
           r, g, b, a, false, true)
end

function drawTextRight(text, rx, y, size, r, g, b, a)
  DrawText(text, rx - utf8Width(text, size), y + size * 0.5, size,
           r, g, b, a, false, true)
end

-- ===========================================================================
-- UI 视觉增强（Nomad Caravan HUD）
-- 优先使用引擎的渐变/圆角 2D 图元（DrawRectGradient / DrawRoundedRect /
-- DrawRoundedRectOutline），缺失时自动回退到旧的 DrawRect/DrawTriGradient。
-- ===========================================================================
local UI_GOLD  = { 0.98, 0.86, 0.56 }
local UI_AMBER = { 1.00, 0.72, 0.38 }
local UI_RED   = { 1.00, 0.42, 0.34 }
local UI_TEAL  = { 0.48, 0.88, 0.92 }
local UI_GREEN = { 0.50, 0.92, 0.60 }
local UI_BLUE  = { 0.55, 0.80, 0.98 }
local UI_DIM   = { 0.55, 0.45, 0.38 }
local UI_PANEL_BODY = { 0.055, 0.065, 0.078, 0.90 }
local UI_DANGER_BODY = { 0.10, 0.045, 0.045, 0.88 }

function uiTimeNow()
  return uiTime or 0
end

function uiClamp(v, lo, hi)
  lo = lo or 0
  hi = hi or 1
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

function uiPulse(speed, lo, hi)
  local t = uiTimeNow()
  local k = 0.5 + 0.5 * math.sin(t * (speed or 4))
  lo = lo or 0
  hi = hi or 1
  return lo + (hi - lo) * k
end

-- 更新 UI 动画时钟/交互提示滑入/模态面板入场/toast 入场（garage.lua 每帧调用）
function updateUiAnim(dt)
  dt = dt or 0
  uiTime = (uiTime or 0) + dt
  local promptKey = nil
  if nearAction ~= nil then
    promptKey = tostring(nearAction.kind) .. ":" .. tostring(nearAction.verb or "")
  end
  if promptKey ~= nil and promptKey == uiPromptKey then
    uiPromptT = math.min(1, (uiPromptT or 0) + dt * 8)
  else
    uiPromptKey = promptKey
    uiPromptT = 0
  end
  local modalKey = nil
  if invOpen then modalKey = "inv"
  elseif stationUI then modalKey = "station"
  elseif bedMenuOpen then modalKey = "bed"
  elseif campfireMenuOpen then modalKey = "fire"
  elseif jobUI then modalKey = "job"
  elseif mapOpen then modalKey = "map"
  elseif journalOpen then modalKey = "journal"
  elseif fishBookOpen then modalKey = "fish"
  elseif helpOpen then modalKey = "help"
  elseif maintOpen then modalKey = "maint"
  end
  if modalKey ~= nil and modalKey == uiModalKey then
    uiModalT = math.min(1, (uiModalT or 0) + dt * 7)
  else
    uiModalKey = modalKey
    uiModalT = 0
  end
  if toast ~= nil and toast.t > 0 and toast.text ~= uiToastText then
    uiToastText = toast.text
    uiToastAge = 0
  else
    uiToastAge = math.min(1, (uiToastAge or 0) + dt * 9)
  end
end

-- 模态面板入场：返回缓动进度(0..1)与下移像素，用于滑入+淡入
function uiModalEnter()
  local t = uiClamp(uiModalT or 1, 0, 1)
  local e = 1 - (1 - t) * (1 - t) * (1 - t)
  return e, (1 - e) * 10
end

function uiRectGradient(x, y, w, h, c1, c2, horizontal)
  if w <= 0 or h <= 0 then return end
  local a1, a2 = c1[4] or 1, c2[4] or 1
  if DrawRectGradient ~= nil then
    DrawRectGradient(x, y, w, h, c1[1], c1[2], c1[3], a1,
                     c2[1], c2[2], c2[3], a2, horizontal == true)
  elseif DrawTriGradient ~= nil then
    local x2, y2 = x + w, y + h
    if horizontal then
      DrawTriGradient(x, y, x2, y, x2, y2,
                      c1[1], c1[2], c1[3], a1, c2[1], c2[2], c2[3], a2,
                      c2[1], c2[2], c2[3], a2)
      DrawTriGradient(x, y, x2, y2, x, y2,
                      c1[1], c1[2], c1[3], a1, c2[1], c2[2], c2[3], a2,
                      c1[1], c1[2], c1[3], a1)
    else
      DrawTriGradient(x, y, x2, y, x2, y2,
                      c1[1], c1[2], c1[3], a1, c1[1], c1[2], c1[3], a1,
                      c2[1], c2[2], c2[3], a2)
      DrawTriGradient(x, y, x2, y2, x, y2,
                      c1[1], c1[2], c1[3], a1, c2[1], c2[2], c2[3], a2,
                      c2[1], c2[2], c2[3], a2)
    end
  else
    DrawRect(x, y, w, h, c2[1], c2[2], c2[3], a2)
  end
end

function uiRoundedRect(x, y, w, h, radius, r, g, b, a)
  if w <= 0 or h <= 0 then return end
  if DrawRoundedRect ~= nil then
    DrawRoundedRect(x, y, w, h, radius or 0, r, g, b, a or 1)
  else
    DrawRect(x, y, w, h, r, g, b, a or 1)
  end
end

function uiRoundedOutline(x, y, w, h, radius, thickness, r, g, b, a)
  if w <= 0 or h <= 0 then return end
  if DrawRoundedRectOutline ~= nil then
    DrawRoundedRectOutline(x, y, w, h, radius or 0, thickness or 1, r, g, b, a or 1)
  else
    DrawRectOutline(x, y, w, h, thickness or 1, r, g, b, a or 1)
  end
end

-- 统一玻璃面板：投影 -> 圆角深色底 -> 顶部渐层高光 -> 圆角暖色描边 -> 金色角标
function drawPanel(x, y, w, h, opts)
  opts = opts or {}
  local a = opts.alpha or 1
  local radius = opts.radius or 10
  local accent = opts.accent or UI_GOLD
  local body = opts.body or UI_PANEL_BODY
  local border = opts.border or UI_GOLD
  -- 双层柔和投影
  uiRoundedRect(x + 2, y + 4, w, h, radius, 0, 0, 0, 0.30 * a)
  uiRoundedRect(x + 1, y + 2, w, h, radius, 0, 0, 0, 0.22 * a)
  -- 主体
  uiRoundedRect(x, y, w, h, radius, body[1], body[2], body[3], (body[4] or 1) * a)
  -- 顶部玻璃高光
  local sheenH = math.min(h * 0.45, 54)
  if w > radius * 2 + 4 and sheenH > 4 then
    uiRectGradient(x + radius * 0.6, y + 1.5, w - radius * 1.2, sheenH,
                   { 0.72, 0.80, 0.92, 0.11 * a },
                   { 0.72, 0.80, 0.92, 0.0 }, false)
  end
  -- 描边
  uiRoundedOutline(x, y, w, h, radius, 1.4,
                   border[1] * 0.78, border[2] * 0.74, border[3] * 0.62, 0.86 * a)
  if w > 30 then
    DrawLine(x + radius + 4, y + 1.6, x + w - radius - 4, y + 1.6, 1,
             0.98, 0.92, 0.78, 0.16 * a)
  end
  -- 金色角标
  if opts.brackets ~= false and w > 56 and h > 40 then
    local bl = math.min(14, w * 0.16, h * 0.22)
    local bxo, byo = 5, 5
    DrawLine(x + radius, y + byo, x + radius + bl, y + byo, 2,
             accent[1], accent[2], accent[3], 0.80 * a)
    DrawLine(x + bxo, y + radius, x + bxo, y + radius + bl, 2,
             accent[1], accent[2], accent[3], 0.80 * a)
    DrawLine(x + w - radius - bl, y + h - byo, x + w - radius, y + h - byo, 2,
             accent[1], accent[2], accent[3], 0.45 * a)
    DrawLine(x + w - bxo, y + h - radius - bl, x + w - bxo, y + h - radius, 2,
             accent[1], accent[2], accent[3], 0.45 * a)
  end
  if opts.accentBar then
    uiRoundedRect(x + 4, y + 10, 3, h - 20, 1.5,
                  accent[1], accent[2], accent[3], 0.85 * a)
  end
  if opts.glow and opts.glow > 0 then
    uiRoundedOutline(x - 2, y - 2, w + 4, h + 4, radius + 2, 1.5,
                     accent[1], accent[2], accent[3], 0.45 * opts.glow * a)
  end
end

-- 统一进度条：圆角轨道 + 分段刻度 + 渐变填充 + 末端高光 + 告警呼吸光
function drawGaugeBar(x, y, w, h, frac, r, g, b, warn, alpha)
  if w <= 0 or h <= 0 then return end
  local a = alpha or 1
  local f = uiClamp(frac or 0, 0, 1)
  local rad = math.min(h * 0.5, 4)
  uiRoundedRect(x, y, w, h, rad, 0.045, 0.05, 0.06, 0.92 * a)
  uiRoundedOutline(x, y, w, h, rad, 1, 0.42, 0.40, 0.34, 0.55 * a)
  for i = 1, 3 do
    local tx = x + w * (i / 4)
    DrawLine(tx, y + 1, tx, y + h - 1, 1, 0.02, 0.025, 0.03, 0.35 * a)
  end
  if f > 0.001 then
    local fw = math.min(w, w * f)
    if f > 0.02 then
      local glowA = warn and uiPulse(6, 0.28, 0.68) or 0.18
      uiRoundedRect(x - 1, y - 1, fw + 2, h + 2, rad + 1,
                    r, g, b, glowA * 0.45 * a)
    end
    uiRoundedRect(x, y, fw, h, rad, r * 0.62, g * 0.62, b * 0.62, 0.98 * a)
    if fw > 4 then
      uiRectGradient(x + rad * 0.5, y + 1, math.max(0, fw - rad),
                     math.max(1, h * 0.45),
                     { math.min(1, r + 0.18), math.min(1, g + 0.18),
                       math.min(1, b + 0.18), 0.96 * a },
                     { r, g, b, 0.0 }, false)
    end
    if h >= 4 then
      DrawRect(x + fw - 2, y + 1, 2, h - 2, 1, 1, 1, 0.35 * a)
    end
  end
end

-- 列表行/选项底：圆角深底 + 顶部高光 + 左侧状态色条
function drawRow(x, y, w, h, ok, selected, alpha, accent)
  local a = alpha or 1
  local acc = accent or (ok and UI_GOLD or UI_DIM)
  if selected then
    uiRoundedRect(x, y, w, h, 6, 0.26, 0.21, 0.12, 0.85 * a)
    uiRoundedOutline(x - 1, y - 1, w + 2, h + 2, 7, 1.5,
                     acc[1], acc[2], acc[3], 0.90 * a)
  else
    uiRoundedRect(x, y, w, h, 6,
                  ok and 0.085 or 0.070, ok and 0.105 or 0.065,
                  ok and 0.100 or 0.068, 0.72 * a)
    uiRoundedOutline(x, y, w, h, 6, 1, 0.38, 0.36, 0.30, 0.45 * a)
  end
  uiRectGradient(x + 6, y + 1, w - 12, math.min(16, h * 0.45),
                 { 1, 1, 1, 0.045 * a }, { 1, 1, 1, 0 }, false)
  uiRoundedRect(x, y + 4, 3, h - 8, 1.5,
                acc[1], acc[2], acc[3], (ok and 0.92 or 0.42) * a)
end

function hotbarHit(mx, my)
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local slotW, slotH, gap = 96, 46, 6
  local cols = 7
  local rowsN = math.ceil(#CATALOG / cols)
  local barW = cols * slotW + (cols - 1) * gap
  local bx = math.floor(vw * 0.5 - barW * 0.5)
  local by = vh - rowsN * (slotH + gap) - 12
  if mx < bx or my < by then return nil end
  local col = math.floor((mx - bx) / (slotW + gap))
  local row = math.floor((my - by) / (slotH + gap))
  if col < 0 or col >= cols or row < 0 or row >= rowsN then return nil end
  local lx = (mx - bx) - col * (slotW + gap)
  local ly = (my - by) - row * (slotH + gap)
  if lx > slotW or ly > slotH then return nil end
  local idx = row * cols + col + 1
  if idx > #CATALOG then return nil end
  return idx
end

function drawStatBar(x, y, w, label, valueText, frac, warn)
  local pulse = warn and uiPulse(6, 0.86, 1.0) or 1
  DrawText(label, x, y, 14, 0.92, 0.90, 0.84, 1)
  DrawText(valueText, x + w, y, 14, warn and 1 or 0.92, warn and 0.42 or 0.90,
           warn and 0.36 or 0.84, 1, true)
  local br, bg, bb = 0.42, 0.80, 0.48
  if warn then br, bg, bb = 0.96, 0.34, 0.26 end
  drawGaugeBar(x, y + 17, w, 8, frac or 0, br, bg, bb, warn, pulse)
end

function drawBanner(text, y, size, alpha, glow)
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local a = alpha or 1
  local tw = utf8Width(text, size)
  local bw = math.min(820, math.max(260, tw + 84), vw - 40)
  local bh = size + 18
  local bx = math.floor(vw * 0.5 - bw * 0.5)
  local by = y - 8
  local radius = bh * 0.5
  if glow then
    uiRoundedRect(bx - 3, by - 2, bw + 6, bh + 6, radius + 3, 0, 0, 0, 0.34 * a)
    uiRoundedOutline(bx - 2, by - 2, bw + 4, bh + 4, radius + 2, 1.5,
                     1.0, 0.86, 0.56, 0.34 * a)
  else
    uiRoundedRect(bx + 2, by + 3, bw, bh, radius, 0, 0, 0, 0.30 * a)
  end
  uiRoundedRect(bx, by, bw, bh, radius, 0.045, 0.055, 0.07, 0.88 * a)
  if bw > radius * 2 + 8 then
    uiRectGradient(bx + radius, by + 1.5, bw - radius * 2, bh * 0.5,
                   { 0.78, 0.84, 0.94, 0.12 * a },
                   { 0.78, 0.84, 0.94, 0.0 }, false)
  end
  uiRoundedOutline(bx, by, bw, bh, radius, 1.4, 0.80, 0.72, 0.50, 0.85 * a)
  DrawLine(bx + 16, by + bh * 0.5, bx + 30, by + bh * 0.5, 2,
           1.0, 0.84, 0.52, 0.75 * a)
  DrawLine(bx + bw - 30, by + bh * 0.5, bx + bw - 16, by + bh * 0.5, 2,
           1.0, 0.84, 0.52, 0.75 * a)
  drawTextCentered(text, math.floor(vw * 0.5), y, size, 0.99, 0.95, 0.82, a)
end

-- toast 提示：入场下滑 + 淡入/淡出 + 外发光描边
function drawToast(text, y, size)
  if toast == nil or toast.t <= 0 then return end
  local age = uiClamp(uiToastAge or 1, 0, 1)
  local out = uiClamp(toast.t / 0.35, 0, 1)
  local a = math.min(age, out)
  local lift = (1 - age) * 10
  drawBanner(text, y - lift, size, a, true)
end

function drawNeedsPanel(x, y, w)
  local n = needs or {}
  local ph = 202
  drawPanel(x, y, w, ph, { radius = 10, accent = UI_TEAL })
  DrawText("状态", x + 12, y + 7, 14, 0.96, 0.88, 0.62, 1)
  DrawLine(x + 54, y + 16, x + w - 12, y + 16, 1, 0.85, 0.76, 0.50, 0.30)
  local yy = y + 25
  local inner = w - 20
  drawStatBar(x + 10, yy, inner, "生命", string.format("%.0f", n.health or 0),
              (n.health or 0) / 100, (n.health or 0) < 30)
  yy = yy + 28
  drawStatBar(x + 10, yy, inner, "饥饿", string.format("%.0f", n.hunger or 0),
              (n.hunger or 0) / 100, (n.hunger or 0) < 25)
  yy = yy + 28
  drawStatBar(x + 10, yy, inner, "口渴", string.format("%.0f", n.thirst or 0),
              (n.thirst or 0) / 100, (n.thirst or 0) < 25)
  yy = yy + 28
  drawStatBar(x + 10, yy, inner, "体力", string.format("%.0f", n.energy or 0),
              (n.energy or 0) / 100, (n.energy or 0) < 20)
  yy = yy + 28
  drawStatBar(x + 10, yy, inner, "卫生", string.format("%.0f", n.hygiene or 0),
              (n.hygiene or 0) / 100, (n.hygiene or 0) < 20)
  if warmthStatusText ~= nil then
    local wText = warmthStatusText()
    if wText ~= nil then
      DrawText(wText, x + 12, y + 172, 11, 0.98, 0.74, 0.42, 1)
    end
  end
  if restedStatusText ~= nil then
    local rText = restedStatusText()
    if rText ~= nil then
      DrawText(rText, x + 12, y + 186, 11, 0.62, 0.86, 0.78, 1)
    end
  end
end

function drawCrosshair(vw, vh, threat)
  local cx, cy = math.floor(vw * 0.5), math.floor(vh * 0.5)
  local r, g, b = 0.96, 0.93, 0.86
  local pulse = threat and uiPulse(7, 0.55, 1.0) or 1
  if threat then r, g, b = 1.0, 0.38, 0.28 end
  -- 深色描边打底，亮场景里也看得清
  DrawRect(cx - 9, cy - 1.5, 7, 3, 0, 0, 0, 0.35)
  DrawRect(cx + 2, cy - 1.5, 7, 3, 0, 0, 0, 0.35)
  DrawRect(cx - 1.5, cy - 9, 3, 7, 0, 0, 0, 0.35)
  DrawRect(cx - 1.5, cy + 2, 3, 7, 0, 0, 0, 0.35)
  DrawRect(cx - 8, cy - 0.5, 5, 1, r, g, b, 0.92 * pulse)
  DrawRect(cx + 3, cy - 0.5, 5, 1, r, g, b, 0.92 * pulse)
  DrawRect(cx - 0.5, cy - 8, 1, 5, r, g, b, 0.92 * pulse)
  DrawRect(cx - 0.5, cy + 3, 1, 5, r, g, b, 0.92 * pulse)
  DrawCircle(cx, cy, 1.4, 1, r, g, b, 0.95, true)
  if threat then
    local ring = 12 + (1 - pulse) * 5
    DrawCircle(cx, cy, ring, 1.2, 1.0, 0.40, 0.30, 0.35 * pulse, false)
  end
  if hitMarkT > 0 then
    local a = hitMarkT / 0.12
    DrawRect(cx - 14, cy - 1.25, 8, 2.5, 0.1, 0.02, 0.01, a * 0.6)
    DrawRect(cx + 6, cy - 1.25, 8, 2.5, 0.1, 0.02, 0.01, a * 0.6)
    DrawRect(cx - 1.25, cy - 14, 2.5, 8, 0.1, 0.02, 0.01, a * 0.6)
    DrawRect(cx - 1.25, cy + 6, 2.5, 8, 0.1, 0.02, 0.01, a * 0.6)
    DrawRect(cx - 12, cy - 0.75, 6, 1.5, 1, 0.36, 0.30, a)
    DrawRect(cx + 6, cy - 0.75, 6, 1.5, 1, 0.36, 0.30, a)
    DrawRect(cx - 0.75, cy - 12, 1.5, 6, 1, 0.36, 0.30, a)
    DrawRect(cx - 0.75, cy + 6, 1.5, 6, 1, 0.36, 0.30, a)
  end
end

function drawRvStatus(x, y, w)
  drawPanel(x, y, w, 194, { radius = 10, accent = UI_GOLD,
                            glow = (fuel / fuelMax() < 0.2) and uiPulse(5, 0.35, 0.9) or 0 })
  DrawText("房车", x + 12, y + 7, 14, 0.96, 0.88, 0.62, 1)
  DrawLine(x + 54, y + 16, x + w - 12, y + 16, 1, 0.85, 0.76, 0.50, 0.30)
  local yy = y + 26
  local fLow = fuel / fuelMax() < 0.2
  DrawText(string.format("燃油  %.0f / %d L", fuel, fuelMax()), x + 12, yy, 13,
           fLow and 1 or 0.88, fLow and 0.4 or 0.86, fLow and 0.3 or 0.80, 1)
  drawGaugeBar(x + 12, yy + 17, w - 24, 7, fuel / fuelMax(),
               fLow and 0.95 or 0.62, fLow and 0.30 or 0.80, 0.28, fLow)
  yy = yy + 28
  DrawText(string.format("车况  %.0f%%", dur), x + 12, yy, 13,
           dur < 40 and 1 or 0.88, dur < 40 and 0.4 or 0.86, dur < 40 and 0.3 or 0.80, 1)
  drawGaugeBar(x + 12, yy + 17, w - 24, 7, dur / VEH.durMax,
               dur < 40 and 0.95 or 0.58, dur < 40 and 0.28 or 0.80, 0.40, dur < 40)
  yy = yy + 28
  DrawText(string.format("净水  %d / %d L", math.floor(water), waterMax()),
           x + 12, yy, 13, water < 15 and 1 or 0.88, water < 15 and 0.4 or 0.86,
           water < 15 and 0.3 or 0.80, 1)
  drawGaugeBar(x + 12, yy + 17, w - 24, 7, water / waterMax(),
               0.34, 0.66, 0.94, water < 15)
  yy = yy + 28
  local net = (stats.powerGen or 0) - (stats.powerDraw or 0)
  DrawText(string.format("电力  %+.2f kW", net), x + 12, yy, 13,
           net < 0 and 1 or 0.88, net < 0 and 0.4 or 0.86, net < 0 and 0.3 or 0.80, 1)
  yy = yy + 24
  DrawText(string.format("引擎 %.0f%%  轮胎 %.0f%%  电瓶 %.0f%%",
           (parts and parts.engine) or 100, (parts and parts.tires) or 100,
           (parts and parts.battery) or 100),
           x + 12, yy, 11, 0.78, 0.78, 0.72, 1)
  if rv.tireTemps ~= nil then
    local t = rv.tireTemps
    local hottest = math.max(t[1] or 22, t[2] or 22, t[3] or 22, t[4] or 22)
    local tr, tg, tb = 0.78, 0.78, 0.72
    if hottest > 110 then tr, tg, tb = 0.98, 0.45, 0.30
    elseif hottest > 85 then tr, tg, tb = 0.98, 0.78, 0.35 end
    DrawText(string.format("胎温 %.0f/%.0f/%.0f/%.0f°C",
             t[1] or 22, t[2] or 22, t[3] or 22, t[4] or 22),
             x + 12, yy + 16, 11, tr, tg, tb, 1)
  elseif rv.tireTemp ~= nil then
    local t = rv.tireTemp
    local tr, tg, tb = 0.78, 0.78, 0.72
    if t > 110 then tr, tg, tb = 0.98, 0.45, 0.30
    elseif t > 85 then tr, tg, tb = 0.98, 0.78, 0.35 end
    DrawText(string.format("胎温 %.0f°C", t), x + 12, yy + 16, 11, tr, tg, tb, 1)
  end
end

function drawInventoryStrip(x, y)
  local parts = {}
  for _, id in ipairs(ITEM_ORDER) do
    if (inv[id] or 0) > 0 then
      local key = QUICK_ITEM_BY_ID and QUICK_ITEM_BY_ID[id]
      parts[#parts + 1] = (key and ("[" .. key .. "]") or "") ..
                          itemName(id) .. "x" .. inv[id]
    end
  end
  if #parts == 0 then parts[1] = "背包空空" end
  local text = table.concat(parts, "   ")
  local tw = utf8Width(text, 13)
  local pw = tw + 44
  local px = x - pw * 0.5
  uiRoundedRect(px + 2, y - 3, pw, 24, 12, 0, 0, 0, 0.30)
  uiRoundedRect(px, y - 6, pw, 24, 12, 0.055, 0.065, 0.08, 0.80)
  uiRectGradient(px + 12, y - 5, math.max(0, pw - 24), 9,
                 { 0.75, 0.82, 0.92, 0.10 }, { 0.75, 0.82, 0.92, 0 }, false)
  uiRoundedOutline(px, y - 6, pw, 24, 12, 1, 0.72, 0.64, 0.44, 0.55)
  drawTextCentered(text, x, y, 13, 0.94, 0.91, 0.82, 0.98)
end

function drawInteractionPrompt(vw, vh)
  if nearAction == nil then return end
  local t = uiClamp(uiPromptT or 1, 0, 1)
  local ease = 1 - (1 - t) * (1 - t) * (1 - t)
  local lift = (1 - ease) * 12
  local a = 0.35 + 0.65 * ease
  local y = vh - 196 + lift
  local enabled = nearAction.enabled ~= false
  local verb = nearAction.verb or ""
  local keyW = 34
  local verbW = utf8Width(verb, 17)
  local totalW = keyW + 10 + verbW
  local startX = math.floor(vw * 0.5 - totalW * 0.5)
  local pw = math.max(430, totalW + 80)
  local px = math.floor(vw * 0.5 - pw * 0.5)
  local accent = enabled and UI_GOLD or { 0.55, 0.55, 0.55 }
  drawPanel(px, y - 10, pw, 48, {
    radius = 14, accent = accent, alpha = a, brackets = false,
    glow = enabled and uiPulse(4, 0.28, 0.72) or 0,
  })
  -- 键帽：E
  local ky = y - 4
  uiRoundedRect(startX + 1, ky + 2, keyW, 26, 7, 0, 0, 0, 0.42 * a)
  uiRoundedRect(startX, ky, keyW, 26, 7, 0.24, 0.20, 0.11, 0.95 * a)
  uiRectGradient(startX + 4, ky + 1, keyW - 8, 10,
                 { 1.0, 0.92, 0.66, 0.30 * a }, { 1.0, 0.92, 0.66, 0 }, false)
  uiRoundedOutline(startX, ky, keyW, 26, 7, 1.5,
                   enabled and 1.0 or 0.5, enabled and 0.84 or 0.5,
                   enabled and 0.48 or 0.45, 0.95 * a)
  drawTextCentered("E", startX + keyW * 0.5, ky + 5, 16,
                   enabled and 1.0 or 0.6, enabled and 0.90 or 0.6,
                   enabled and 0.62 or 0.55, 1)
  DrawText(verb, startX + keyW + 10, y, 17,
           enabled and 0.99 or 0.65, enabled and 0.94 or 0.65,
           enabled and 0.76 or 0.62, 1)
  if nearAction.detail and nearAction.detail ~= "" then
    drawTextCentered(nearAction.detail, math.floor(vw * 0.5), y + 20, 12,
                     enabled and 0.86 or 0.62, enabled and 0.84 or 0.62,
                     enabled and 0.74 or 0.58, 1)
  end
  -- 世界空间小标记：所有可交互目标都标出，带呼吸光环帮助定位
  if nearAction.x ~= nil and nearAction.z ~= nil then
    local sp = WorldToScreen(nearAction.x, 1.0, nearAction.z)
    if sp then
      local col = enabled and 0.96 or 0.45
      local pulse = uiPulse(4, 0.35, 0.85)
      DrawCircle(sp.x, sp.y, 7 + pulse * 3, 1.2, col, col * 0.85, 0.4, 0.5 * pulse, false)
      DrawCircle(sp.x, sp.y, 5, 1.5, col, col * 0.85, 0.4, 1, true)
      DrawCircle(sp.x, sp.y, 1.8, 1, 0.08, 0.07, 0.05, 0.9, true)
      DrawText("E", sp.x, sp.y - 22, 14, col, col * 0.9, 0.5, 1, true)
    end
  end
end

function drawThreatBadge(vw)
  if #horde == 0 then return end
  local y = ((autoSaveFlashT or 0) > 0) and 242 or 216
  local pulse = uiPulse(5, 0.35, 0.9)
  drawPanel(vw - 292, y, 282, 50, {
    radius = 10, accent = UI_RED, glow = pulse, body = UI_DANGER_BODY,
  })
  drawTextRight(string.format("⚠ 附近感染者 %d", #horde),
                vw - 16, y + 8, 14, 1, 0.58, 0.42, 1)
  drawTextRight("左键 射击", vw - 16, y + 28, 12, 0.96, 0.76, 0.60, 1)
end

-- 首次进入：屏幕底部显示关键按键提示（12 秒后淡出）
function drawNewGameHint(vw, vh)
  local t = newGameHintT or 0
  if t <= 0 then return end
  local a = math.min(1, t)
  local text = "新旅程：P 操作说明 · J 旅行日志 · K 鱼类图鉴 · M 地图"
  local tw = utf8Width(text, 13)
  local pw = tw + 40
  local px = math.floor(vw * 0.5 - pw * 0.5)
  uiRoundedRect(px, 68, pw, 24, 12, 0.04, 0.05, 0.06, 0.72 * a)
  uiRoundedOutline(px, 68, pw, 24, 12, 1, 0.72, 0.70, 0.50, 0.55 * a)
  drawTextCentered(text, math.floor(vw * 0.5), 73, 13,
                   0.90, 0.93, 0.78, 0.95 * a)
end

-- 自动存档：右上角短暂闪一下“已自动保存”，不打断当前提示
function drawAutoSaveHint()
  local t = autoSaveFlashT or 0
  if t <= 0 then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local a = math.min(1, t)
  local text = "已自动保存"
  local tw = utf8Width(text, 11)
  local pw = tw + 28
  local px = vw - 16 - pw
  local py = 216
  uiRoundedRect(px + 1, py + 2, pw, 22, 11, 0, 0, 0, 0.28 * a)
  uiRoundedRect(px, py, pw, 22, 11, 0.07, 0.12, 0.10, 0.80 * a)
  uiRoundedOutline(px, py, pw, 22, 11, 1, 0.45, 0.80, 0.62, 0.72 * a)
  DrawText(text, px + 14, py + 5, 11, 0.74, 0.95, 0.82, 0.95 * a)
end

-- 关键生存警告：低血 / 口渴 / 饥饿 / 体力见底时给出可执行的快捷提示。
-- 只在阈值以下返回，顺序按危险程度排列（最多显示 2 条）。
function survivalAlertLines()
  local out = {}
  local n = needs or {}
  local invTable = inv or {}
  local function held(id) return (invTable[id] or 0) > 0 end
  if lowHealthHintText ~= nil and (n.health or 100) < 30 then
    local px, pz = rv.x, rv.z
    if onFoot and player ~= nil and player.active then
      px, pz = player.x, player.z
    end
    local txt = lowHealthHintText(n.health, px, pz)
    if txt ~= nil then out[#out + 1] = { txt, 1.0, 0.42, 0.36 } end
  end
  if (n.thirst or 100) < 20 then
    local txt
    if held("water") then txt = "口渴！按 [1] 喝瓶装水"
    elseif held("brew") then txt = "口渴！按 [4] 喝热咖啡"
    else txt = "口渴！回房车水槽喝水，或到湖边取水"
    end
    out[#out + 1] = { txt, 1.0, 0.68, 0.34 }
  end
  if (n.hunger or 100) < 20 then
    local txt
    if held("canned") then txt = "饥饿！按 [2] 吃罐头"
    elseif held("meal") then txt = "饥饿！按 [3] 吃热饭"
    elseif held("fish") then txt = "饥饿！按 [9] 吃烤鱼"
    elseif held("fishsoup") then txt = "饥饿！按 [0] 喝鱼汤"
    elseif held("rawfood") then txt = "饥饿！按 [5] 吃生食材（会掉血）"
    else txt = "饥饿！回房车灶台做饭，或搜索补给箱"
    end
    out[#out + 1] = { txt, 1.0, 0.68, 0.34 }
  end
  if (n.energy or 100) < 15 then
    out[#out + 1] = { "体力不支！回房车床上睡一觉", 0.95, 0.78, 0.40 }
  end
  return out
end

-- 把生存警告画在罗盘下方（步行/驾驶共用），最多两条，带深色底条保证可读
function drawSurvivalAlerts(vw, baseY)
  if survivalAlertLines == nil then return end
  -- 常见情况：所有需求都在安全线以上，直接早退避免每帧建表
  local n = needs
  if n ~= nil and (n.health or 100) >= 30 and (n.thirst or 100) >= 20 and
     (n.hunger or 100) >= 20 and (n.energy or 100) >= 15 then return end
  local lines = survivalAlertLines()
  if #lines == 0 then return end
  local cx = math.floor(vw * 0.5)
  local pulse = uiPulse(5, 0.25, 0.75)
  for i = 1, math.min(2, #lines) do
    local l = lines[i]
    local y = baseY + (i - 1) * 22
    local w = utf8Width(l[1], 12)
    local pw = w + 28
    local px = cx - pw * 0.5
    uiRoundedRect(px + 1, y - 2, pw, 20, 10, 0, 0, 0, 0.34)
    uiRoundedRect(px, y - 4, pw, 20, 10, 0.10, 0.045, 0.04, 0.88)
    uiRoundedOutline(px, y - 4, pw, 20, 10, 1.2, l[2], l[3], l[4],
                     0.50 + 0.38 * pulse)
    drawTextCentered(l[1], cx, y, 12, l[2], l[3], l[4], 1)
  end
end

-- 步行时房车方位角差（用于屏幕边缘箭头）
function rvBearingDelta(px, pz, viewYaw)
  local b = dirYaw(rv.x - (px or 0), rv.z - (pz or 0))
  local d = b - (viewYaw or 0)
  while d > math.pi do d = d - 2 * math.pi end
  while d < -math.pi do d = d + 2 * math.pi end
  return d
end

function drawFpHud()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720


  drawNeedsPanel(10, vh - 212, 220)
  drawRvStatus(vw - 230, 10, 220)
  drawThreatBadge(vw)

  local loc = atNode and ("停靠 · " .. nodeName(atNode)) or (nearRv() and "房车旁" or "荒野")
  local wText = weatherName()
  if weatherHoursLeft ~= nil and weatherHoursLeft() > 0 then
    wText = wText .. string.format("（%.1fh）", weatherHoursLeft())
  end
  if weatherNextId ~= nil and WEATHER_NAMES ~= nil and
     WEATHER_NAMES[weatherNextId] ~= nil then
    wText = wText .. " → " .. WEATHER_NAMES[weatherNextId]
  end
  drawBanner(string.format("第 %d 天  %s  ·  %s  ·  %s%s", day, timeString(), loc,
             wText, isNight() and "  夜晚" or ""), 12, 16)

  drawCrosshair(vw, vh, #horde > 0)
  drawInteractionPrompt(vw, vh)
  drawInventoryStrip(math.floor(vw * 0.5), vh - 150)
  if job ~= nil then drawJobTracker(vw) end
  -- 步行罗盘：航向、货运目标、房车与营地方位，避免在荒野里迷失方向
  if player ~= nil and player.x ~= nil then
    drawCompass(vw, player.x, player.z, player.yaw, true)
  else
    drawCompass(vw, rv.x, rv.z, rv.yaw, true)
  end

  local hints = {
    "WASD 移动   Shift 疾跑   E 交互",
    "B 改装   T 驾驶   M 地图   P 说明",
    "J 旅行日志   K 鱼类图鉴",
    "1-0 快速使用物品   F5/F9 存/读",
  }
  drawPanel(vw - 298, 248, 288, 102, {
    radius = 10, accent = UI_TEAL, alpha = 0.82, brackets = false,
  })
  for i, h in ipairs(hints) do
    drawTextRight(h, vw - 18, 258 + (i - 1) * 20, 12, 0.88, 0.86, 0.80, 0.96)
  end

  if fishingT > 0 then
    local frac = 1 - fishingT / math.max(0.01, fishingTotal)
    local bx = math.floor(vw * 0.5 - 150)
    drawPanel(bx, vh - 252, 300, 52, {
      radius = 10, accent = UI_TEAL, brackets = false,
      glow = uiPulse(4, 0.25, 0.75),
    })
    drawTextCentered(string.format("钓鱼中… %.1f 秒", fishingT), math.floor(vw * 0.5),
                     vh - 245, 15, 0.88, 0.95, 0.98, 1)
    drawGaugeBar(bx + 16, vh - 224, 268, 7, frac, 0.38, 0.78, 0.92, false)
  end

  if atNode then drawScavengeOverlay() end

  if toast.t > 0 then drawToast(toast.text, 120, 16) end
  if hurtT > 0 then
    local a = math.min(0.42, hurtT * 0.6)
    uiRectGradient(0, 0, vw, 26, { 0.82, 0.06, 0.03, a }, { 0.82, 0.06, 0.03, 0 }, false)
    uiRectGradient(0, vh - 26, vw, 26, { 0.82, 0.06, 0.03, 0 }, { 0.82, 0.06, 0.03, a }, false)
    uiRectGradient(0, 0, 26, vh, { 0.82, 0.06, 0.03, a }, { 0.82, 0.06, 0.03, 0 }, true)
    uiRectGradient(vw - 26, 0, 26, vh, { 0.82, 0.06, 0.03, 0 }, { 0.82, 0.06, 0.03, a }, true)
  end

  -- 走远后：屏幕边缘箭头指向房车，避免在荒野迷路
  if onFoot and player ~= nil and player.active then
    local dx, dz = rv.x - player.x, rv.z - player.z
    local dist = math.sqrt(dx * dx + dz * dz)
    if dist > 12 then
      local delta = rvBearingDelta(player.x, player.z, player.yaw)
      local ax2, ay2 = -math.sin(delta), -math.cos(delta)
      local cx, cy = vw * 0.5, vh * 0.5
      local ex, ey = cx + ax2 * 190, cy + ay2 * 145
      DrawLine(ex - ax2 * 12 - ay2 * 9, ey - ay2 * 12 + ax2 * 9, ex, ey,
               8, 0.02, 0.04, 0.06, 0.45)
      DrawLine(ex - ax2 * 12 + ay2 * 9, ey - ay2 * 12 - ax2 * 9, ex, ey,
               8, 0.02, 0.04, 0.06, 0.45)
      DrawLine(ex - ax2 * 12 - ay2 * 9, ey - ay2 * 12 + ax2 * 9, ex, ey,
               3, 0.62, 0.88, 1.0, 0.95)
      DrawLine(ex - ax2 * 12 + ay2 * 9, ey - ay2 * 12 - ax2 * 9, ex, ey,
               3, 0.62, 0.88, 1.0, 0.95)
      local label = string.format("房车 %.0fm", dist)
      local lw = utf8Width(label, 12) + 18
      uiRoundedRect(ex - lw * 0.5, ey + 10, lw, 20, 10, 0.04, 0.06, 0.08, 0.72)
      uiRoundedOutline(ex - lw * 0.5, ey + 10, lw, 20, 10, 1, 0.55, 0.82, 0.98, 0.65)
      drawTextCentered(label, ex, ey + 14, 12, 0.72, 0.90, 1.0, 0.98)
    end
  end

  -- 篝火燃料：低燃料/熄灭时在屏幕底部提示添柴
  if campfireHintText ~= nil then
    local fireHint = campfireHintText()
    if fireHint ~= nil then
      local fw = utf8Width(fireHint, 12) + 28
      local fcx = math.floor(vw * 0.5)
      uiRoundedRect(fcx - fw * 0.5, vh - 114, fw, 22, 11, 0.10, 0.06, 0.03, 0.82)
      uiRoundedOutline(fcx - fw * 0.5, vh - 114, fw, 22, 11, 1.2, 1.0, 0.72, 0.42, 0.72)
      drawTextCentered(fireHint, fcx, vh - 108, 12, 1.0, 0.76, 0.46, 0.98)
    end
  end
  drawSurvivalAlerts(vw, 198)
  if drawNewGameHint ~= nil then drawNewGameHint(vw, vh) end
end

-- 快速使用物品：1 水瓶 / 2 罐头 / 3 热饭 / 4 热咖啡 / 5 生食材
-- 映射定义在 lc_config（QUICK_ITEM_KEYS），与物品条/背包面板保持一致。
function handleQuickItem()
  if QUICK_ITEM_KEYS == nil or QUICK_ITEM_ORDER == nil then return false end
  for _, key in ipairs(QUICK_ITEM_ORDER) do
    local id = QUICK_ITEM_KEYS[key]
    if id ~= nil and ActionPressed(key) then
      if id == "repairkit" then
        toast.text = "修理包要在工作台使用"
        toast.t = 2.0
      elseif id == "seed" then
        toast.text = "种子要在种植箱使用"
        toast.t = 2.0
      elseif id == "coffee" then
        toast.text = "咖啡豆要在咖啡机煮"
        toast.t = 2.0
      elseif hasItem(id, 1) then
        useItem(id)
      else
        toast.text = "没有 " .. itemName(id)
        toast.t = 1.6
      end
      return true
    end
  end
  return false
end

-- 通用家具/改装快捷栏槽位（place/build 共用）：圆角渐变底 + 选中呼吸金边
function drawHotbarSlot(x, y, slotW, slotH, c, sel, isRoof, key, hovered)
  local pulse = sel and uiPulse(4, 0.35, 0.85) or 0
  if sel then
    uiRoundedRect(x - 2, y - 2, slotW + 4, slotH + 4, 10,
                  0.98, 0.82, 0.42, 0.10 + 0.22 * pulse)
  end
  uiRoundedRect(x, y, slotW, slotH, 8,
                sel and 0.18 or 0.075, sel and 0.16 or 0.082,
                sel and 0.10 or 0.095, 0.90)
  uiRectGradient(x + 5, y + 1.5, slotW - 10, slotH * 0.45,
                 { 1, 0.95, 0.8, sel and 0.10 or 0.05 }, { 1, 1, 1, 0 }, false)
  uiRoundedOutline(x, y, slotW, slotH, 8, sel and 1.6 or 1,
                   sel and 0.98 or 0.45, sel and 0.84 or 0.43,
                   sel and 0.52 or 0.36, sel and 1.0 or 0.70)
  local mr, mg, mb = hexColor(c.color)
  uiRoundedRect(x + 6, y + 6, 8, slotH - 12, 3, mr, mg, mb, 1)
  uiRoundedRect(x + 6, y + 6, 8, 4, 2, 1, 1, 1, 0.25)
  DrawText(c.name, x + 20, y + 5, 14, sel and 1.0 or 0.92,
           sel and 0.95 or 0.90, sel and 0.78 or 0.84, 1)
  local tag = key and ("[" .. key .. "]") or "点击"
  if isRoof then tag = tag .. " 顶" end
  DrawText(tag, x + 20, y + 24, 11, sel and 0.92 or 0.62,
           sel and 0.80 or 0.62, sel and 0.45 or 0.60, 1)
  if hovered then
    drawTextCentered(c.desc or "", x + slotW * 0.5, y - 18, 13,
                     0.96, 0.92, 0.78, 1)
  end
end

-- 第一人称自由摆放 HUD
function drawPlaceHud()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local cat = CATALOG[selected]

  drawBanner("改装模式 · 自由摆放（第一人称）  ·  " .. weatherName(), 12, 16)

  local px, py, pw, ph = 10, 44, 300, 154
  drawPanel(px, py, pw, ph, { radius = 10, accent = UI_GOLD, alpha = 0.90 })
  DrawText("正在摆放：" .. cat.name, px + 12, py + 8, 16, 0.96, 0.90, 0.72, 1)
  DrawText(cat.desc or "", px + 12, py + 30, 12, 0.78, 0.76, 0.70, 1)
  DrawText(string.format("尺寸 %d×%d 格   重量 %d kg", cat.w, cat.h, cat.weight or 0),
           px + 12, py + 52, 12, 0.78, 0.76, 0.70, 1)
  DrawText(string.format("旋转 %d°   层：%s", math.floor(placeRot * 180 / math.pi),
           curLayer == "roof" and "车顶" or "地板"),
           px + 12, py + 74, 13, 0.86, 0.84, 0.76, 1)
  DrawText("材料 " .. costText(cat.cost or {}), px + 12, py + 96, 12, 0.82, 0.80, 0.72, 1)
  DrawText(placeValid and "✓ 可以放置" or "✗ 位置冲突 / 越界 / 材料不足",
           px + 12, py + 120, 13,
           placeValid and 0.55 or 1, placeValid and 0.92 or 0.35,
           placeValid and 0.55 or 0.28, 1)

  drawCrosshair(vw, vh, false)
  local placeHint = "[左键] 放置    [右键/X] 拆除    [R] 旋转 15°    [滚轮/1-0] 换家具    [Tab] 地板/车顶    [B/E] 退出"
  local phw = utf8Width(placeHint, 13) + 44
  local phx = math.floor(vw * 0.5 - phw * 0.5)
  uiRoundedRect(phx + 1, vh - 195, phw, 28, 14, 0, 0, 0, 0.30)
  uiRoundedRect(phx, vh - 198, phw, 28, 14, 0.05, 0.06, 0.075, 0.84)
  uiRoundedOutline(phx, vh - 198, phw, 28, 14, 1, 0.72, 0.64, 0.44, 0.62)
  drawTextCentered(placeHint, math.floor(vw * 0.5), vh - 193, 13,
                   0.94, 0.90, 0.76, 1)
  if hover and hover.inst then
    drawTextCentered("准星： " .. hover.inst.cat.name .. "（右键拆除）",
                     math.floor(vw * 0.5), vh - 176, 13, 1, 0.65, 0.45, 1)
  end

  -- 底部家具选择栏（与热栏同布局）
  local slotW, slotH, gap = 96, 46, 6
  local cols = 7
  local rowsN = math.ceil(#CATALOG / cols)
  local barW = cols * slotW + (cols - 1) * gap
  local bx = math.floor(vw * 0.5 - barW * 0.5)
  local by = vh - rowsN * (slotH + gap) - 12
  for i, c in ipairs(CATALOG) do
    local row = math.floor((i - 1) / cols)
    local col = (i - 1) % cols
    local x = bx + col * (slotW + gap)
    local y = by + row * (slotH + gap)
    drawHotbarSlot(x, y, slotW, slotH, c, i == selected,
                   c.layer == "roof", HOTKEYS[i], hover and hover.uiSlot == i)
  end

  if toast.t > 0 then drawToast(toast.text, 120, 16) end
end

function drawBuildHud()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local sprinting = onFoot and (player.anim == "Run")
  local pw, ph = 250, 270
  drawPanel(10, 10, pw, ph, { radius = 10, accent = UI_AMBER, alpha = 0.88 })
  DrawText("改装模式 · Nomad Caravan", 22, 16, 17, 0.97, 0.90, 0.70, 1)
  DrawLine(22, 39, 10 + pw - 14, 39, 1, 0.85, 0.76, 0.50, 0.30)
  local pad = 12
  local rowY = 46
  local innerW = pw - pad * 2
  local s = stats
  local netPower = s.powerGen - s.powerDraw
  drawStatBar(10 + pad, rowY, innerW, "电力",
    string.format("%+.2f kW · 电 %.1f/%.1f kWh", netPower,
                  batteryCharge or 0, batteryCapacity or 0),
    s.powerDraw > 0 and math.min(1, s.powerDraw / math.max(s.powerGen, 0.001)) or 0,
    netPower < 0)
  rowY = rowY + 34
  drawStatBar(10 + pad, rowY, innerW, "水",
    string.format("%d / %d L%s", math.floor(water), waterMax(),
                  s.waterDraw > 0 and string.format(" (耗%d/h)", s.waterDraw) or ""),
    water / waterMax(), water < 15)
  rowY = rowY + 34
  drawStatBar(10 + pad, rowY, innerW, "载重",
    string.format("%.0f / %d kg", s.weight, weightMax()),
    s.weight / weightMax(), s.weight > weightMax())
  rowY = rowY + 34
  drawStatBar(10 + pad, rowY, innerW, "储物",
    string.format("%d L", s.storage), math.min(1, s.storage / 400), false)
  rowY = rowY + 34
  drawStatBar(10 + pad, rowY, innerW, "舒适",
    string.format("%d%%", math.min(100, s.comfort)),
    math.min(1, s.comfort / 100), false)
  rowY = rowY + 34
  drawStatBar(10 + pad, rowY, innerW, "车体",
    string.format("%.0f%%", dur), dur / VEH.durMax, dur < 40)

  if #unreachableNames > 0 then
    DrawText("不可达: " .. table.concat(unreachableNames, "、"),
             10 + pad, 10 + ph - 10, 13, 1, 0.45, 0.3, 1)
  end

  local slotW, slotH, gap = 96, 46, 6
  local cols = 7
  local rowsN = math.ceil(#CATALOG / cols)
  local barW = cols * slotW + (cols - 1) * gap
  local bx = math.floor(vw * 0.5 - barW * 0.5)
  local by = vh - rowsN * (slotH + gap) - 12
  for i, cat in ipairs(CATALOG) do
    local row = math.floor((i - 1) / cols)
    local col = (i - 1) % cols
    local x = bx + col * (slotW + gap)
    local y = by + row * (slotH + gap)
    drawHotbarSlot(x, y, slotW, slotH, cat, i == selected,
                   cat.layer == "roof", HOTKEYS[i], hover and hover.uiSlot == i)
  end

  local hints = {
    "左键 放置   右键/X 拆除   R 旋转",
    "Tab 地板/车顶   G 网格   工作台修车",
    "B 退出改装   T 上路   M 地图   F5/F9 存/读",
  }
  drawPanel(vw - 430, 8, 420, 68, {
    radius = 8, accent = UI_GOLD, alpha = 0.72, brackets = false,
  })
  for i, h in ipairs(hints) do
    drawTextRight(h, vw - 18, 15 + (i - 1) * 20, 14, 0.90, 0.88, 0.82, 0.94)
  end

  local mw, mh2 = 150, 118
  local mx0 = vw - mw - 10
  local my0 = 86
  drawPanel(mx0, my0, mw, mh2, { radius = 10, accent = UI_TEAL, alpha = 0.86 })
  DrawText("材料库存", mx0 + 12, my0 + 8, 14, 0.90, 0.85, 0.66, 1)
  DrawLine(mx0 + 12, my0 + 29, mx0 + mw - 12, my0 + 29, 1, 0.85, 0.76, 0.50, 0.28)
  local mats = {
    { MAT_NAMES.metal, materials.metal },
    { MAT_NAMES.electronics, materials.electronics },
    { MAT_NAMES.cloth, materials.cloth },
    { MAT_NAMES.wood, materials.wood },
  }
  for i, mv in ipairs(mats) do
    local yy = my0 + 30 + (i - 1) * 21
    DrawText(mv[1], mx0 + 10, yy, 14, 0.88, 0.86, 0.80, 1)
    DrawText(tostring(mv[2]), mx0 + mw - 14, yy, 14, 0.95, 0.92, 0.82, 1, true)
  end

  drawTextCentered(curLayer == "roof" and "【车顶层】" or "【地板层】",
                   math.floor(vw * 0.5), 14, 16, 0.55, 0.85, 0.98, 1)

  if hover and hover.inst then
    local c = hover.inst.cat
    drawTextCentered(c.name .. "  ·  " .. (c.desc or "") .. "  ·  " .. costText(c.cost or {}),
                     math.floor(vw * 0.5), vh - rowsN * (slotH + gap) - 40,
                     14, 0.95, 0.90, 0.78, 1)
  end

  if toast.t > 0 then drawToast(toast.text, 120, 16) end
end

-- 罗盘方位投影：目标相对当前朝向的方位差在 ±60° 内时返回屏幕 x，否则 nil
function compassMarkerX(cx, half, x, z, tx, tz, yaw)
  local b = dirYaw(tx - x, tz - z)
  local d = b - (yaw or 0)
  while d > math.pi do d = d - 2 * math.pi end
  while d < -math.pi do d = d + 2 * math.pi end
  local deg = -math.deg(d)
  if math.abs(deg) <= 60 then
    return cx + deg / 60 * half
  end
  return nil
end

-- 驾驶/步行罗盘：顶部一条 ±60° 的刻度带，标 N/E/S/W、货运目标方位、
-- 低油加油站、低血诊所、营地（绿）与步行时的房车（蓝）。
-- 可选参数：原点 x/z、朝向 yaw、是否步行模式。
function drawCompass(vw, originX, originZ, viewYaw, onFootFlag)
  local x0 = originX or rv.x
  local z0 = originZ or rv.z
  local yaw = viewYaw or (rv.yaw + (driveLookYaw or 0))
  local heading = compassHeading(yaw)
  local cw, ch = 340, 24
  local cx = vw * 0.5
  local cy = 150
  local rad = ch * 0.5
  uiRoundedRect(cx - cw * 0.5 + 1, cy + 3, cw, ch, rad, 0, 0, 0, 0.34)
  uiRoundedRect(cx - cw * 0.5, cy, cw, ch, rad, 0.045, 0.055, 0.07, 0.76)
  uiRectGradient(cx - cw * 0.5 + rad, cy + 1.5, cw - rad * 2, ch * 0.45,
                 { 0.75, 0.82, 0.92, 0.11 }, { 0.75, 0.82, 0.92, 0 }, false)
  uiRoundedOutline(cx - cw * 0.5, cy, cw, ch, rad, 1.4, 0.80, 0.72, 0.50, 0.82)
  local half = cw * 0.5
  local first = math.floor((heading - 60) / 10) * 10
  for deg = first, heading + 60, 10 do
    local diff = deg - heading
    local x = cx + diff / 60 * half
    if x >= cx - half and x <= cx + half then
      local major = (deg % 90 == 0)
      DrawLine(x, cy + 2, x, cy + (major and 13 or 8), 1,
               0.85, 0.85, 0.78, major and 0.9 or 0.5)
    end
  end
  local pts = { { 0, "N" }, { 45, "NE" }, { 90, "E" }, { 135, "SE" },
                { 180, "S" }, { 225, "SW" }, { 270, "W" }, { 315, "NW" } }
  for _, p in ipairs(pts) do
    local diff = p[1] - heading
    while diff > 180 do diff = diff - 360 end
    while diff < -180 do diff = diff + 360 end
    if math.abs(diff) <= 60 then
      local x = cx + diff / 60 * half
      local col = (p[2] == "N" and 1.0) or 0.86
      drawTextCentered(p[2], x, cy + 2, 11, col,
                       p[2] == "N" and 0.72 or 0.86,
                       p[2] == "N" and 0.35 or 0.78, 1)
    end
  end
  -- 货运目标方位：金色三角
  if job ~= nil and jobBearingDelta ~= nil then
    local delta = jobBearingDelta(x0, z0, yaw)
    local deg = -math.deg(delta)
    if math.abs(deg) <= 60 then
      local x = cx + deg / 60 * half
      DrawLine(x - 5, cy + ch - 2, x, cy + ch - 8, 2, 1.0, 0.82, 0.32, 1)
      DrawLine(x + 5, cy + ch - 2, x, cy + ch - 8, 2, 1.0, 0.82, 0.32, 1)
    end
  end
  -- 营地（安全区）方位：绿色方块，始终指引回家方向
  local camp = (nodeById ~= nil) and nodeById("camp") or nil
  local campDist = nil
  if camp ~= nil then
    local cdx, cdz = camp.x - x0, camp.z - z0
    campDist = math.sqrt(cdx * cdx + cdz * cdz)
    local x = compassMarkerX(cx, half, x0, z0, camp.x, camp.z, yaw)
    if x ~= nil then
      DrawRect(x - 3, cy + 7, 6, 6, 0.45, 0.92, 0.58, 1)
      DrawRectOutline(x - 4, cy + 6, 8, 8, 0.12, 0.28, 0.18, 0.9)
    end
  end
  -- 低油量：青色小三角标出最近的加油站
  if lowFuelCompassActive ~= nil and
     lowFuelCompassActive((fuel or 0) / fuelMax()) and
     nearestFuelStop ~= nil then
    local st = nearestFuelStop(x0, z0)
    local nd = (st ~= nil and nodeById ~= nil) and nodeById(st.id) or nil
    if nd ~= nil then
      local x = compassMarkerX(cx, half, x0, z0, nd.x, nd.z, yaw)
      if x ~= nil then
        DrawLine(x - 4, cy + 2, x, cy + 7, 2, 0.45, 0.90, 0.95, 1)
        DrawLine(x + 4, cy + 2, x, cy + 7, 2, 0.45, 0.90, 0.95, 1)
      end
    end
  end
  -- 生命垂危：红色小三角标出最近的诊所
  if lowHealthCompassActive ~= nil and
     lowHealthCompassActive(needs and needs.health) and nodeById ~= nil then
    local nd = nodeById("clinic")
    if nd ~= nil then
      local x = compassMarkerX(cx, half, x0, z0, nd.x, nd.z, yaw)
      if x ~= nil then
        DrawLine(x - 4, cy + 2, x, cy + 7, 2, 0.98, 0.42, 0.40, 1)
        DrawLine(x + 4, cy + 2, x, cy + 7, 2, 0.98, 0.42, 0.40, 1)
      end
    end
  end
  -- 步行时：蓝色圆点标出房车方位
  local rvDist = nil
  if onFootFlag then
    local rdx, rdz = rv.x - x0, rv.z - z0
    rvDist = math.sqrt(rdx * rdx + rdz * rdz)
    if rvDist > 0.5 then
      local x = compassMarkerX(cx, half, x0, z0, rv.x, rv.z, yaw)
      if x ~= nil then
        DrawCircle(x, cy + ch - 7, 4, 1.5, 0.55, 0.82, 0.98, 1, true)
        DrawCircle(x, cy + ch - 7, 6.5, 1.2, 0.55, 0.82, 0.98, 0.55, false)
      end
    end
  end
  -- 中心刻度装饰
  DrawLine(cx, cy + 2, cx, cy + 6, 1, 1.0, 0.86, 0.50, 0.35)
  uiRoundedRect(cx - 1.5, cy + ch - 5, 3, 9, 1.5, 1.0, 0.84, 0.48, 0.94)
  -- 罗盘下方读出行车/步行时到营地的距离（步行时并显示到房车距离）
  local readout = ""
  if onFootFlag and rvDist ~= nil and rvDist > 3 then
    readout = string.format("房车 %.0fm", rvDist)
  end
  if campDist ~= nil and campDist > 8 then
    local cpart = string.format("营地 %.0fm", campDist)
    if readout ~= "" then readout = readout .. " · " .. cpart
    else readout = cpart end
  end
  if readout ~= "" then
    local rw = utf8Width(readout, 11) + 20
    uiRoundedRect(cx - rw * 0.5, cy + ch + 2, rw, 17, 8, 0.03, 0.04, 0.05, 0.62)
    uiRoundedOutline(cx - rw * 0.5, cy + ch + 2, rw, 17, 8, 1,
                     0.55, 0.78, 0.66, 0.45)
    drawTextCentered(readout, cx, cy + ch + 5, 11,
                     0.76, 0.92, 0.82, 0.98)
  end
end

-- 今日目标短文案（HUD 用）
function dailyGoalHudText()
  if dailyGoal == nil then return nil end
  local name = dailyGoal.name or "今日目标"
  if dailyGoal.done then
    return string.format("今日目标 ✓ %s", name)
  end
  return string.format("今日目标 %s %d/%d", name,
                       math.floor(dailyGoal.progress or 0),
                       dailyGoal.target or 0)
end

-- 小地图额外标记：未搜刮补给箱 / 鱼笼（绘制/自检共用）
function minimapMarkers()
  local out = {}
  for _, c in ipairs(roadCaches or {}) do
    if c.ready then
      out[#out + 1] = { kind = "cache", x = c.x, z = c.z }
    end
  end
  if pondTrap ~= nil then
    out[#out + 1] = { kind = "trap", x = pondTrap.x, z = pondTrap.z,
                      ready = pondTrap.ready == true }
  end
  if coopPingMarker ~= nil then
    local p = coopPingMarker()
    if p ~= nil then
      out[#out + 1] = { kind = "ping", x = p.x, z = p.z }
    end
  end
  return out
end

-- 小地图道路连线：返回两端都在范围内的节点对（绘制/自检共用）
function minimapRoadPairs(range)
  local out = {}
  local r2 = (range or 140) * (range or 140)
  local seen = {}
  for _, nd in ipairs(NODES) do
    local dx, dz = nd.x - rv.x, nd.z - rv.z
    if dx * dx + dz * dz <= r2 then
      for _, lid in ipairs(nd.links or {}) do
        local o = nodeById(lid)
        if o ~= nil then
          local ox, oz = o.x - rv.x, o.z - rv.z
          if ox * ox + oz * oz <= r2 then
            local key = (nd.id < lid) and (nd.id .. "|" .. lid)
                                    or (lid .. "|" .. nd.id)
            if not seen[key] then
              seen[key] = true
              out[#out + 1] = { a = nd, b = o }
            end
          end
        end
      end
    end
  end
  return out
end

-- 右下角小地图：附近地点、未知 POI、货运目标与 RV 朝向（北在上）
function drawMinimap(vw, vh)
  local size = 150
  local mx = vw - size - 16
  local my = vh - size - 96
  if dailyGoalHudText ~= nil then
    local g = dailyGoalHudText()
    if g ~= nil then
      local gw = utf8Width(g, 11) + 18
      uiRoundedRect(vw - 16 - gw, my - 22, gw, 18, 9, 0.04, 0.05, 0.06, 0.68)
      uiRoundedOutline(vw - 16 - gw, my - 22, gw, 18, 9, 1, 0.72, 0.68, 0.44, 0.45)
      DrawText(g, vw - 16 - gw + 9, my - 19, 11, 0.82, 0.84, 0.68, 0.95)
    end
  end
  drawPanel(mx, my, size, size, {
    radius = 10, accent = UI_TEAL, alpha = 0.84, brackets = false,
  })
  local cx, cy = mx + size * 0.5, my + size * 0.5
  local range = 140
  local scale = (size * 0.5 - 10) / range
  -- 雷达参考环与十字刻度
  DrawCircle(cx, cy, size * 0.25, 1, 0.48, 0.68, 0.76, 0.16, false)
  DrawCircle(cx, cy, size * 0.5 - 10, 1, 0.48, 0.68, 0.76, 0.20, false)
  DrawLine(cx - size * 0.45, cy, cx + size * 0.45, cy, 1, 0.50, 0.68, 0.76, 0.10)
  DrawLine(cx, cy - size * 0.45, cx, cy + size * 0.45, 1, 0.50, 0.68, 0.76, 0.10)
  for _, nd in ipairs(NODES) do
    local dx, dz = nd.x - rv.x, nd.z - rv.z
    if dx * dx + dz * dz <= range * range then
      local px2, py2 = cx + dx * scale, cy - dz * scale
      local danger = nd.danger or 0
      if mapNodeKnown == nil or mapNodeKnown(nd) then
        DrawCircle(px2, py2, 3, 1.5, 0.45 + danger * 0.17,
                   0.85 - danger * 0.18, 0.32, 1, true)
      else
        DrawCircle(px2, py2, 2.5, 1, 0.55, 0.57, 0.55, 0.9, false)
      end
    end
  end
  -- 附近道路连线：让局部地图看起来像路网
  for _, pair in ipairs(minimapRoadPairs and minimapRoadPairs(range) or {}) do
    local ax = cx + (pair.a.x - rv.x) * scale
    local ay = cy - (pair.a.z - rv.z) * scale
    local bx2 = cx + (pair.b.x - rv.x) * scale
    local by2 = cy - (pair.b.z - rv.z) * scale
    DrawLine(ax, ay, bx2, by2, 1, 0.58, 0.57, 0.50, 0.40)
  end
  if job ~= nil then
    local nd = nodeById(job.destId)
    if nd ~= nil then
      local dx, dz = nd.x - rv.x, nd.z - rv.z
      local d = math.sqrt(dx * dx + dz * dz)
      local px2, py2
      if d <= range then
        px2, py2 = cx + dx * scale, cy - dz * scale
      else
        px2 = cx + dx / d * (size * 0.5 - 10)
        py2 = cy - dz / d * (size * 0.5 - 10)
      end
      -- 从小地图中心（房车）到目标的路线线
      DrawLine(cx, cy, px2, py2, 2, 0.92, 0.78, 0.36, 0.55)
      DrawCircle(px2, py2, 6, 1.5, 1.0, 0.80, 0.30, 1, false)
    end
  end
  -- 鱼笼位置：成熟时青色高亮，未成熟灰色
  if pondTrap ~= nil then
    local dx, dz = pondTrap.x - rv.x, pondTrap.z - rv.z
    local d = math.sqrt(dx * dx + dz * dz)
    local px2, py2
    if d <= range then
      px2, py2 = cx + dx * scale, cy - dz * scale
    elseif d > 0.01 then
      px2 = cx + dx / d * (size * 0.5 - 10)
      py2 = cy - dz / d * (size * 0.5 - 10)
    end
    if px2 ~= nil then
      local ready = pondTrap.ready == true
      DrawCircle(px2, py2, ready and 4.5 or 3, 1.5,
                 ready and 0.45 or 0.62, ready and 0.95 or 0.62,
                 ready and 0.82 or 0.62, 1, ready)
    end
  end
  -- 路边补给箱：未搜刮时标出位置
  for _, c in ipairs(roadCaches or {}) do
    if c.ready then
      local dx, dz = c.x - rv.x, c.z - rv.z
      local d = math.sqrt(dx * dx + dz * dz)
      local px2, py2
      if d <= range then
        px2, py2 = cx + dx * scale, cy - dz * scale
      elseif d > 0.01 then
        px2 = cx + dx / d * (size * 0.5 - 10)
        py2 = cy - dz / d * (size * 0.5 - 10)
      end
      if px2 ~= nil then
        DrawCircle(px2, py2, 3, 1.5, 0.92, 0.72, 0.36, 0.95, false)
      end
    end
  end
  -- 未读路牌笔记：已探索地点才标出
  for _, n in ipairs(loreNotes or {}) do
    if loreNoteMapVisible ~= nil and loreNoteMapVisible(n) then
      local dx, dz = n.x - rv.x, n.z - rv.z
      local d = math.sqrt(dx * dx + dz * dz)
      local px2, py2
      if d <= range then
        px2, py2 = cx + dx * scale, cy - dz * scale
      elseif d > 0.01 then
        px2 = cx + dx / d * (size * 0.5 - 10)
        py2 = cy - dz / d * (size * 0.5 - 10)
      end
      if px2 ~= nil then
        DrawCircle(px2, py2, 2.5, 1.5, 0.95, 0.95, 0.88, 0.95, true)
      end
    end
  end
  -- 路边事件：搭车客（青）/ 抛锚车（橙）
  for _, e in ipairs((roadEventMarkers and roadEventMarkers()) or {}) do
    local dx, dz = e.x - rv.x, e.z - rv.z
    local d = math.sqrt(dx * dx + dz * dz)
    local px2, py2
    if d <= range then
      px2, py2 = cx + dx * scale, cy - dz * scale
    elseif d > 0.01 then
      px2 = cx + dx / d * (size * 0.5 - 10)
      py2 = cy - dz / d * (size * 0.5 - 10)
    end
    if px2 ~= nil then
      if e.kind == "hitchhiker" then
        DrawCircle(px2, py2, 3.5, 1.5, 0.45, 0.92, 0.95, 1, false)
      else
        DrawCircle(px2, py2, 3.0, 1.5, 0.95, 0.62, 0.30, 1, false)
      end
    end
  end
  -- 未搜刮补给箱（琥珀）/ 鱼笼（青绿，可收时实心）
  for _, m in ipairs((minimapMarkers and minimapMarkers()) or {}) do
    local dx, dz = m.x - rv.x, m.z - rv.z
    local d = math.sqrt(dx * dx + dz * dz)
    local px2, py2
    if d <= range then
      px2, py2 = cx + dx * scale, cy - dz * scale
    elseif d > 0.01 then
      px2 = cx + dx / d * (size * 0.5 - 10)
      py2 = cy - dz / d * (size * 0.5 - 10)
    end
    if px2 ~= nil then
      if m.kind == "cache" then
        DrawCircle(px2, py2, 3.0, 1.5, 0.95, 0.75, 0.35, 1, false)
      elseif m.kind == "ping" then
        DrawCircle(px2, py2, 4.0, 1.5, 1.0, 0.82, 0.30, 1, false)
        DrawCircle(px2, py2, 1.5, 1.0, 1.0, 0.88, 0.45, 1, true)
      else
        DrawCircle(px2, py2, 3.2, 1.5, 0.45, 0.90, 0.85,
                   m.ready and 1 or 0.7, m.ready)
      end
    end
  end
  -- 营地（安全区）：绿色双环；超出小地图范围时贴边显示，方便随时找回营地
  local camp = (nodeById ~= nil) and nodeById("camp") or nil
  if camp ~= nil then
    local dx, dz = camp.x - rv.x, camp.z - rv.z
    local d = math.sqrt(dx * dx + dz * dz)
    if d > 0.01 then
      local px2, py2
      if d <= range then
        px2, py2 = cx + dx * scale, cy - dz * scale
      else
        px2, py2 = cx + dx / d * (size * 0.5 - 10),
                   cy - dz / d * (size * 0.5 - 10)
      end
      local cpulse = uiPulse(4, 0.25, 0.85)
      DrawCircle(px2, py2, 6 + cpulse * 2, 1, 0.45, 0.92, 0.58, 0.35 * (1 - cpulse), false)
      DrawCircle(px2, py2, 5, 1.5, 0.45, 0.92, 0.58, 1, false)
      DrawCircle(px2, py2, 1.8, 1.2, 0.45, 0.92, 0.58, 1, true)
    end
  end
  -- 房车位置：呼吸光环 + 朝向箭头
  local pp = uiPulse(4, 0.2, 0.8)
  DrawCircle(cx, cy, 7 + pp * 5, 1.2, 1.0, 0.85, 0.35, 0.30 * (1 - pp) + 0.08, false)
  DrawLine(cx, cy, cx + math.sin(rv.yaw) * 11,
           cy - math.cos(rv.yaw) * 11, 2, 1.0, 0.86, 0.38, 1)
  DrawCircle(cx, cy, 3, 2, 1.02, 0.88, 0.40, 1, true)
  drawTextCentered("N", cx, my + 3, 10, 0.78, 0.80, 0.74, 0.95)
end

-- 睡醒晨报：天数、累计货运、今日目标进度、当前油量
function drawMorningReport()
  if morningReport == nil then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local pw, ph = 440, 170
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor(vh * 0.24)
  local a = math.min(1, (morningReport.t or 0) * 1.6)
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_AMBER, alpha = a,
                              glow = uiPulse(3, 0.25, 0.6) })
  drawTextCentered(string.format("第 %d 天 · %s清晨", morningReport.day or 1,
                   morningReport.camp and "营地" or ""),
                   vw * 0.5, py + 12, 22, 0.99, 0.91, 0.66, a)
  DrawLine(px + 22, py + 42, px + pw - 22, py + 42, 1,
           0.90, 0.78, 0.48, 0.30 * a)
  local fc = morningReport.forecast
  local fcName = (fc ~= nil and WEATHER_NAMES ~= nil and WEATHER_NAMES[fc]) or nil
  DrawText(string.format("天气 %s%s   油量 %.0f / %d L",
           (weatherName and weatherName()) or "晴",
           fcName and ("  →  " .. fcName) or "",
           morningReport.fuel or 0, fuelMax()),
           px + 22, py + 48, 13, 0.82, 0.84, 0.78, a)
  DrawText(string.format("累计完成货运 %d 单", morningReport.jobs or 0),
           px + 22, py + 70, 13, 0.82, 0.84, 0.78, a)
  if morningReport.goal ~= nil then
    local ok = morningReport.goalDone
    DrawText(string.format("今日目标：%s  %d/%d%s", morningReport.goal,
             math.min(morningReport.goalProgress or 0, morningReport.goalTarget or 0),
             morningReport.goalTarget or 0, ok and "  ✓" or ""),
             px + 22, py + 94, 13,
             ok and 0.58 or 0.95, ok and 0.85 or 0.82, ok and 0.58 or 0.50, a)
  end
  local extra = {}
  if morningReport.notes ~= nil then extra[#extra + 1] = morningReport.notes end
  if morningReport.oil ~= nil then
    extra[#extra + 1] = string.format("机油 %.0f%%", morningReport.oil)
  end
  if #extra > 0 then
    DrawText(table.concat(extra, "   "), px + 22, py + 116, 12,
             0.72, 0.78, 0.70, a)
  end
  DrawText("W 上车出发 / E 下车活动 / M 看地图", px + 22, py + 140, 12,
           0.68, 0.70, 0.64, a)
end

-- 信号中继恢复：旅程总结卡
function drawRelayCard()
  if relayCard == nil then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local pw, ph = 480, 236
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor(vh * 0.22)
  local a = math.min(1, (relayCard.t or 0) * 1.4)
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_AMBER, alpha = a,
                              glow = uiPulse(3, 0.35, 0.85) })
  drawTextCentered("信号中继已恢复", vw * 0.5, py + 14, 22, 0.99, 0.91, 0.66, a)
  DrawLine(px + 24, py + 44, px + pw - 24, py + 44, 1,
           0.95, 0.82, 0.48, 0.35 * a)
  uiRoundedRect(px + 22, py + 100, pw - 44, 30, 8, 0.10, 0.09, 0.05, 0.75 * a)
  uiRoundedOutline(px + 22, py + 100, pw - 44, 30, 8, 1, 0.85, 0.72, 0.40, 0.60 * a)
  DrawText(string.format("第 %d 天 · 累计货运 %d 单 · 里程 %.1fkm",
           relayCard.day or 1, relayCard.jobs or 0, relayCard.km or 0),
           px + 26, py + 52, 13, 0.86, 0.86, 0.78, a)
  DrawText(string.format("钓鱼 %d 条 · 探索 %d / %d",
           relayCard.fish or 0, relayCard.explored or 0, relayCard.total or 0),
           px + 26, py + 74, 13, 0.86, 0.86, 0.78, a)
  DrawText(string.format("奖励：金属 +10 · 电子件 +5 · 燃料 +%.0fL",
           relayCard.fuelGain or 0), px + 26, py + 104, 13, 0.80, 0.90, 0.70, a)
  DrawText("你联系上了外界——这片荒野不再只有你一个人。",
           px + 26, py + 142, 13, 0.92, 0.82, 0.58, a)
  DrawText("可以继续跑单、探索，或回营地休整。", px + 26, py + 168, 12,
           0.72, 0.74, 0.68, a)
end

function drawDriveHud()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local kmh = math.floor(math.abs(rv.speed) * 3.6)
  local ratio = stats.weight / weightMax()
  local over = ratio > 1.0

  local pw, ph = 210, 216
  local px, py = 10, vh - ph - 10
  drawPanel(px, py, pw, ph, {
    radius = 10, accent = UI_AMBER, alpha = 0.88,
    glow = over and uiPulse(5, 0.35, 0.9) or 0,
  })
  local gear, rpm = 1, VEH.gearRpmMin or 850
  if rvGearInfo ~= nil then gear, rpm = rvGearInfo(rv.speed or 0) end
  local gearText
  if (rv.speed or 0) < -0.05 then
    gearText = "R"
  elseif math.abs(rv.speed or 0) < 0.05 then
    gearText = "N"
  else
    gearText = tostring(gear)
  end
  DrawText(string.format("%d", kmh), px + 14, py + 10, 34,
           over and 1.0 or 0.95, over and 0.5 or 0.92, over and 0.35 or 0.78, 1)
  DrawText("km/h", px + 84, py + 26, 15, 0.7, 0.68, 0.62, 1)
  DrawText("挡位 " .. gearText, px + 140, py + 26, 15, 0.6, 0.85, 0.95, 1)
  DrawText(string.format("%.0f rpm", rpm), px + 140, py + 44, 11, 0.55, 0.75, 0.82, 1)
  if carRadio then
    DrawText(string.format("车载电台 %d（R）", radioStation or 1),
             px + 140, py + 6, 10, 0.52, 0.86, 0.96, 1)
  end
  local fLow = fuel / fuelMax() < 0.2
  DrawText(string.format("燃料 %.0f / %d L%s", fuel, fuelMax(),
           fuel <= 0 and "  没油了! 龟速" or (fLow and "  油量低!" or "")),
           px + 14, py + 60, 13, fLow and 1 or 0.87,
           fLow and 0.4 or 0.86, fLow and 0.3 or 0.82, 1)
  drawGaugeBar(px + 14, py + 78, pw - 28, 6, fuel / fuelMax(),
               0.66, 0.84, 0.28, fLow)
  DrawText(string.format("车体 %.0f%%%s", dur, dur < 40 and "  需修理" or ""),
           px + 14, py + 92, 13, dur < 40 and 1 or 0.87,
           dur < 40 and 0.4 or 0.86, dur < 40 and 0.3 or 0.82, 1)
  drawGaugeBar(px + 14, py + 110, pw - 28, 6, dur / VEH.durMax,
               0.58, 0.84, 0.48, dur < 40)
  DrawText(string.format("载重 %.0f / %d kg", stats.weight, weightMax()),
           px + 14, py + 124, 12, 0.8, 0.8, 0.78, 1)
  DrawText(string.format("引擎 %.0f%%  轮胎 %.0f%%  电瓶 %.0f%%",
           (parts and parts.engine) or 100, (parts and parts.tires) or 100,
           (parts and parts.battery) or 100),
           px + 14, py + 142, 11, 0.74, 0.74, 0.70, 1)
  if rv.tireTemps ~= nil then
    local t = rv.tireTemps
    local hottest = math.max(t[1] or 22, t[2] or 22, t[3] or 22, t[4] or 22)
    local pAvg = 2.4
    if rv.tirePressureCold ~= nil then
      local sum = 0
      for i = 1, 4 do sum = sum + (rv.tirePressureCold[i] or 2.4) end
      pAvg = sum / 4
    end
    local tr, tg, tb = 0.74, 0.74, 0.70
    if rv.blowout then tr, tg, tb = 1.0, 0.35, 0.28
    elseif hottest > 110 then tr, tg, tb = 0.95, 0.45, 0.30
    elseif hottest > 85 then tr, tg, tb = 0.95, 0.78, 0.35 end
    DrawText(string.format("胎温 %.0f°C · 胎压 %.1fbar%s", hottest, pAvg,
             rv.blowout and "  爆胎!" or ""),
             px + 14, py + 158, 11, tr, tg, tb, 1)
  end
  -- 水温：过热变红提示散热；冷车标蓝提示动力/油耗受限
  local et = engineTemp or 20
  local hot = et >= (VEH.tempOverheat or 110)
  local cold = et < 45
  local tr2, tg2, tb2 = 0.74, 0.82, 0.86
  if cold then tr2, tg2, tb2 = 0.55, 0.78, 0.95 end
  if et > (VEH.tempOverheat or 110) - 18 then tr2, tg2, tb2 = 0.95, 0.78, 0.35 end
  if hot then tr2, tg2, tb2 = 0.98, 0.40, 0.30 end
  DrawText(string.format("水温 %.0f°C%s%s", et, cold and "  冷车" or "",
           hot and "  过热!" or ""),
           px + 14, py + 172, 11, tr2, tg2, tb2, 1)
  -- 行程电脑：累计里程 + 百公里油耗 + 剩余续航（车速/载重曲线的直观反馈）
  local l100 = tripL100 and tripL100() or 0
  local rangeKm = (rangeEstimateM and rangeEstimateM() or 0) / 1000
  if (tripDistance or 0) >= 20 then
    DrawText(string.format("行程 %.1fkm · %.1fL/100km · 续航 %.1fkm",
             tripDistance / 1000, l100, rangeKm),
             px + 14, py + 186, 11, 0.74, 0.80, 0.72, 1)
  else
    DrawText(string.format("行程 %.0fm · 续航 %.1fkm", tripDistance or 0, rangeKm),
             px + 14, py + 186, 11, 0.68, 0.70, 0.64, 1)
  end
  -- 机油/冷却液：过低分别变黄/红
  local oil = oilLife or 100
  local orr, og, ob = 0.74, 0.80, 0.72
  if oil < 20 then
    orr, og, ob = 1.0, 0.45, 0.30
  elseif oil < 40 then
    orr, og, ob = 0.95, 0.78, 0.35
  end
  local cool = coolant or 100
  local cr, cg, cb = 0.74, 0.80, 0.72
  if cool < 20 then
    cr, cg, cb = 1.0, 0.45, 0.30
  elseif cool < 40 then
    cr, cg, cb = 0.95, 0.78, 0.35
  end
  DrawText(string.format("机油 %.0f%%", oil),
           px + 14, py + 200, 11, orr, og, ob, 1)
  DrawText(string.format("冷却液 %.0f%%", cool),
           px + 76, py + 200, 11, cr, cg, cb, 1)
  local dirt = rv.dirt or 0
  local dr, dg, db = 0.74, 0.80, 0.72
  if dirt >= 0.8 then dr, dg, db = 1.0, 0.45, 0.30
  elseif dirt >= 0.6 then dr, dg, db = 0.95, 0.78, 0.35 end
  DrawText(string.format("清洁 %.0f%%", (1 - dirt) * 100),
           px + 150, py + 200, 11, dr, dg, db, 1)

  drawNeedsPanel(vw - 230, 10, 220)
  drawCompass(vw)
  drawMinimap(vw, vh)
  if job ~= nil then drawJobTracker(vw) end

  local hints = {
    "W 油门   S 刹车/倒车   A/D 转向   Shift 手刹",
    "鼠标 张望   空格 停车   R 车载电台   V 定速",
    "C " .. (driveView == "cab" and "追逐视角" or "驾驶席视角") ..
      "   M 世界地图   P 说明   1-0 快捷物品",
  }
  drawPanel(vw - 430, vh - 86, 420, 72, {
    radius = 8, accent = UI_TEAL, alpha = 0.70, brackets = false,
  })
  for i, h in ipairs(hints) do
    drawTextRight(h, vw - 18, vh - 79 + (i - 1) * 20, 12, 0.86, 0.84, 0.78, 0.94)
  end

  local top = string.format("第 %d 天  %s  ·  %s%s", day, timeString(), weatherName(),
                            (weatherHoursLeft and weatherHoursLeft() > 0) and
                            string.format("（%.1fh）", weatherHoursLeft()) or "")
  if surfaceInfo ~= nil and surfaceLabel ~= nil then
    local sname = surfaceInfo(rv.x, rv.z)
    top = top .. "   · 路面 " .. surfaceLabel(sname)
  end
  if tractionStatusText ~= nil then
    local traction = tractionStatusText()
    if traction ~= nil then top = top .. "   · " .. traction end
  end
  if windActive ~= nil and windActive(weather, rv.speed) then
    top = top .. "   · 侧风"
  end
  if (brakeHeat or 0) > 0.6 then
    top = top .. string.format("   · 刹车过热 %.0f%%", (brakeHeat or 0) * 100)
  end
  if highBeam and isNight ~= nil and isNight() then
    top = top .. "   · 远光（招感染者）"
  end
  if (coffeeBoostMin or 0) > 0 then
    top = top .. string.format("   · 咖啡清醒 %.0f 分钟", coffeeBoostMin)
  end
  if (wetness or 0) >= 30 then
    top = top .. string.format("   · 湿透 %.0f%%", wetness)
  end
  if infrastructureStatusText ~= nil then
    local infra = infrastructureStatusText()
    if infra ~= nil then top = top .. "   · " .. infra end
  end
  if maintenanceWarningActive ~= nil and maintenanceWarningActive() then
    top = top .. "   · 保养!"
  end
  if cruiseOn then
    top = top .. string.format("   · 定速 %.0f km/h",
                               (cruiseSpeed or 0) * 3.6)
  end
  if weatherNextId ~= nil and WEATHER_NAMES ~= nil and
     WEATHER_NAMES[weatherNextId] ~= nil then
    top = top .. "  →  " .. WEATHER_NAMES[weatherNextId]
  end
  if nearNode then
    top = top .. "   ▶ 临近 " .. nearNode.name .. "（空格停靠）"
  end
  if radioMastFixed and not relayDone then
    top = top .. "   ▶ 信号中继：废弃小镇"
  end
  drawBanner(top, 14, 16)

  if toast.t > 0 then drawToast(toast.text, 120, 16) end

  -- 低油量：续航 + 最近加油站距离；金属不足时提示营地免费补给
  -- 有货运合同时任务追踪条占据顶部 44-94，提示下移到 96 避免文字重叠
  if (fuel or 0) / fuelMax() < 0.2 and lowFuelHintText ~= nil then
    local hint = lowFuelHintText()
    if hint ~= nil then
      local hy = (job ~= nil) and 96 or 50
      local hw = math.min(vw - 40, utf8Width(hint, 13) + 32)
      local hx = math.floor(vw * 0.5 - hw * 0.5)
      local hp = uiPulse(5, 0.35, 0.85)
      uiRoundedRect(hx, hy, hw, 20, 10, 0.11, 0.06, 0.03, 0.84)
      uiRoundedOutline(hx, hy, hw, 20, 10, 1.2, 1.0, 0.72, 0.38, 0.50 + 0.40 * hp)
      drawTextCentered(hint, vw * 0.5, hy + 4, 13, 1.0, 0.78, 0.44, 0.98)
    end
  end
  drawSurvivalAlerts(vw, 198)
  if drawNewGameHint ~= nil then drawNewGameHint(vw, vh) end
end

-- 停靠搜刮叠加：物资箱标记 / 搜获袋 / 感染者
function drawScavengeOverlay()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720

  local cats = 0
  for _ in pairs(stopBag) do cats = cats + 1 end
  local bw = 190
  local bh = 38 + 21 * math.max(1, cats)
  local bx, by = 10, vh - 212 - bh - 8
  drawPanel(bx, by, bw, bh, { radius = 10, accent = UI_AMBER, alpha = 0.88 })
  DrawText("本次搜获", bx + 14, by + 8, 14, 0.90, 0.84, 0.64, 1)
  DrawLine(bx + 14, by + 28, bx + bw - 14, by + 28, 1, 0.85, 0.76, 0.50, 0.28)
  if cats == 0 then
    DrawText("（按 E 搜物资箱）", bx + 14, by + 33, 12, 0.64, 0.64, 0.58, 1)
  else
    local yy = by + 33
    for mat, n in pairs(stopBag) do
      DrawText(MAT_NAMES[mat], bx + 14, yy, 13, 0.90, 0.88, 0.82, 1)
      DrawText("x" .. n, bx + bw - 14, yy, 13, 0.97, 0.94, 0.84, 1, true)
      yy = yy + 21
    end
  end

  for _, c in ipairs(crates) do
    local sp = WorldToScreen(c.x, 0.75, c.z)
    if sp then
      local sz = 7 + uiPulse(4, 0.2, 0.8) * 3
      DrawCircle(sp.x, sp.y, sz, 1.2, 1.0, 0.78, 0.38, 0.45, false)
      DrawText("□ 搜", math.floor(sp.x), math.floor(sp.y), 14,
               1, 0.78, 0.38, 1, true)
    end
  end
end

-- 背包面板
-- 背包面板布局：物品多时自动两栏，保证 720p 不溢出
function inventoryPanelLayout(count, vw, vh)
  local n = math.max(0, count or 0)
  local cols = (n > 9) and 2 or 1
  local perCol = math.max(1, math.ceil(n / cols))
  local pw = (cols == 2) and 760 or 540
  local ph = 104 + perCol * 44 + 34
  return pw, ph, cols, perCol
end

function drawInventoryPanel()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local rows = {}
  for _, id in ipairs(ITEM_ORDER) do
    if (inv[id] or 0) > 0 then rows[#rows + 1] = id end
  end
  local pw, ph, cols, perCol = inventoryPanelLayout(#rows, vw, vh)
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_TEAL,
                              alpha = 0.60 + 0.36 * ma })
  drawTextCentered("背包 · 随身物资", vw * 0.5, py + 14, 20, 0.99, 0.91, 0.68, 1)
  DrawText("按数字快速使用；种子/咖啡豆/修理包要去对应家具", px + 22, py + 46, 12,
           0.78, 0.78, 0.72, 1)
  DrawLine(px + 20, py + 66, px + pw - 20, py + 66, 1, 0.78, 0.72, 0.48, 0.25)
  local colW = (pw - 32) / cols
  local key = QUICK_ITEM_BY_ID or {}
  if #rows == 0 then
    DrawText("背包空空如也", px + 26, py + 82, 15, 0.68, 0.68, 0.62, 1)
  end
  for i, id in ipairs(rows) do
    local it = ITEMS[id]
    local col = math.floor((i - 1) / perCol)
    local rowIdx = (i - 1) % perCol
    local cx = px + 16 + col * colW
    local cy = py + 72 + rowIdx * 44
    local rowW = colW - 12
    local isQuick = key[id] ~= nil
    drawRow(cx, cy - 4, rowW, 40, true, false, 1,
            isQuick and UI_GOLD or { 0.55, 0.62, 0.68 })
    DrawText((key[id] and ("[" .. key[id] .. "] ") or "    ") .. it.name,
             cx + 14, cy, 14, 0.97, 0.94, 0.86, 1)
    drawTextRight("x" .. (inv[id] or 0), cx + rowW - 12, cy, 14, 1.0, 0.92, 0.70, 1)
    DrawText(it.desc or "", cx + 14, cy + 18, 10, 0.76, 0.76, 0.70, 1)
  end
  DrawLine(px + 20, py + ph - 42, px + pw - 20, py + ph - 42, 1,
           0.78, 0.72, 0.48, 0.22)
  DrawText(string.format("材料  金属%d  电子%d  布料%d  木材%d",
           materials.metal or 0, materials.electronics or 0,
           materials.cloth or 0, materials.wood or 0),
           px + 22, py + ph - 31, 12, 0.78, 0.78, 0.72, 1)
  drawTextRight("I / E 关闭", px + pw - 22, py + ph - 31, 12, 0.76, 0.76, 0.70, 1)
end

-- 灶台配方菜单
function drawStationMenu()
  if stationUI == nil then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local isStove = (stationUI.kind == "stove")
  local rows = isStove and #RECIPES or (#REPAIR_PARTS + 7)
  local pw = 540
  local ph = 118 + rows * 54
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12,
                              accent = isStove and UI_AMBER or UI_TEAL,
                              alpha = 0.62 + 0.34 * ma })
  drawTextCentered(isStove and "灶台 · 做饭" or "工作台 · 维修",
                   vw * 0.5, py + 14, 20, 0.99, 0.91, 0.68, 1)
  if isStove then
    DrawText(string.format("水 %.1fL   电 %s", water, powerOk() and "正常" or "不足"),
             px + 22, py + 48, 13, 0.82, 0.82, 0.76, 1)
  else
    DrawText("选择要维修的部件（修理包优先）", px + 22, py + 48, 13, 0.82, 0.82, 0.76, 1)
  end
  DrawLine(px + 20, py + 68, px + pw - 20, py + 68, 1, 0.80, 0.72, 0.48, 0.25)
  local yy = py + 78
  if isStove then
    for i, r in ipairs(RECIPES) do
      local ok, why = recipeAvailable(r)
      local cost = {}
      for id, n in pairs(r.cost or {}) do cost[#cost + 1] = itemName(id) .. "x" .. n end
      cost[#cost + 1] = string.format("水%.1fL", r.water or 0)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[" .. i .. "]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText(r.name, px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(r.desc, px + 66, yy + 21, 12, 0.78, 0.76, 0.70, 1)
      drawTextRight(table.concat(cost, "  ") .. (ok and "" or ("  ✗ " .. why)),
                    px + pw - 24, yy + 8, 12, ok and 0.85 or 1,
                    ok and 0.82 or 0.35, ok and 0.72 or 0.28)
      yy = yy + 54
    end
    drawTextCentered("按 1-5 选择配方    E 关闭", vw * 0.5, py + ph - 30, 13, 0.75, 0.75, 0.68, 1)
  else
    for i, part in ipairs(REPAIR_PARTS) do
      local value = partValue(part.id)
      local full = value >= VEH.partMax
      local lv = upgrades and upgrades[part.id]
      local canUp = full and lv ~= nil and lv < 3
      local kit = hasItem("repairkit", 1)
      local cost = partRepairCost(part.id)
      local ok = (not full) and (kit or canAfford(cost))
      local costStr = kit and "修理包x1" or costText(cost)
      if canUp then
        local ucost = partUpgradeCost(part.id)
        costStr = costText(ucost)
        ok = canAfford(ucost)
      end
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[" .. i .. "]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText(part.name, px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      local status = string.format("%.0f%%", value)
      if full and lv ~= nil then status = "Lv" .. lv end
      DrawText(status, px + 66, yy + 21, 12,
               value < 40 and 1 or 0.8, value < 40 and 0.35 or 0.8, 0.35, 1)
      local rightText = "正常"
      if canUp then
        rightText = "升级 Lv" .. lv .. "->" .. (lv + 1) .. "  " .. costStr
      elseif full and lv ~= nil then
        rightText = "满级 Lv3"
      elseif not full then
        rightText = costStr
      end
      drawTextRight(rightText, px + pw - 24, yy + 8, 12,
                    (ok or full) and 0.85 or 1, (ok or full) and 0.82 or 0.35,
                    (ok or full) and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 货架升级（第 5 项）：提高载重上限
    do
      local lv = (upgrades and upgrades.cargo) or 0
      local maxed = lv >= 3
      local cost = { metal = 3 + lv * 2, wood = 2 + lv }
      local ok = (not maxed) and canAfford(cost)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[5]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("货架", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(string.format("Lv%d · 载重上限 %dkg", lv, weightMax()),
               px + 66, yy + 21, 12, 0.80, 0.80, 0.74, 1)
      local rightText = maxed and "满级 Lv3" or
        ("升级 Lv" .. lv .. "->" .. (lv + 1) .. "  " .. costText(cost))
      drawTextRight(rightText, px + pw - 24, yy + 8, 12,
                    (ok or maxed) and 0.85 or 1, (ok or maxed) and 0.82 or 0.35,
                    (ok or maxed) and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 鱼竿升级（第 6 项）
    do
      local lv = (upgrades and upgrades.rod) or 0
      local maxed = lv >= 3
      local cost = { wood = 2 + lv * 2, cloth = 1 + lv }
      local ok = (not maxed) and canAfford(cost)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[6]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("鱼竿", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(string.format("Lv%d · 上钩率 +%d%% · 尺寸 +%dcm",
               lv, lv * 7, lv * 4), px + 66, yy + 21, 12, 0.80, 0.80, 0.74, 1)
      local rightText = maxed and "满级 Lv3" or
        ("升级 Lv" .. lv .. "->" .. (lv + 1) .. "  " .. costText(cost))
      drawTextRight(rightText, px + pw - 24, yy + 8, 12,
                    (ok or maxed) and 0.85 or 1, (ok or maxed) and 0.82 or 0.35,
                    (ok or maxed) and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 制作修理包（第 7 项）
    do
      local cost = { metal = 2, cloth = 1 }
      local ok = canAfford(cost)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[7]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("修理包", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText("制作 1 个修理包（金属 2 + 布料 1）", px + 66, yy + 21, 12,
               0.80, 0.80, 0.74, 1)
      drawTextRight(costText(cost), px + pw - 24, yy + 8, 12,
                    ok and 0.85 or 1, ok and 0.82 or 0.35, ok and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 制作防雨篷布（第 8 项）
    do
      local cost = { metal = 2, cloth = 3 }
      local ok = canAfford(cost)
      local owned = (inv.tarp or 0) > 0
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[8]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("防雨篷布", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(string.format("保护易碎货不受雨水%s", owned and "（已携带）" or ""),
               px + 66, yy + 21, 12, 0.80, 0.80, 0.74, 1)
      drawTextRight(costText(cost), px + pw - 24, yy + 8, 12,
                    ok and 0.85 or 1, ok and 0.82 or 0.35, ok and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 水箱升级（第 9 项）
    do
      local lv = (upgrades and upgrades.water) or 0
      local maxed = lv >= 3
      local cost = { metal = 2 + lv, cloth = 2 + lv }
      local ok = (not maxed) and canAfford(cost)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[9]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("水箱", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(string.format("Lv%d · 容量 %dL", lv, waterMax()),
               px + 66, yy + 21, 12, 0.80, 0.80, 0.74, 1)
      local rightText = maxed and "满级 Lv3" or
        ("升级 Lv" .. lv .. "->" .. (lv + 1) .. "  " .. costText(cost))
      drawTextRight(rightText, px + pw - 24, yy + 8, 12,
                    (ok or maxed) and 0.85 or 1, (ok or maxed) and 0.82 or 0.35,
                    (ok or maxed) and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 油箱升级（第 10 项，按 0）
    do
      local lv = (upgrades and upgrades.fuel) or 0
      local maxed = lv >= 3
      local cost = { metal = 3 + lv, electronics = 1 + lv }
      local ok = (not maxed) and canAfford(cost)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[0]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("油箱", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(string.format("Lv%d · 容量 %dL", lv, fuelMax()),
               px + 66, yy + 21, 12, 0.80, 0.80, 0.74, 1)
      local rightText = maxed and "满级 Lv3" or
        ("升级 Lv" .. lv .. "->" .. (lv + 1) .. "  " .. costText(cost))
      drawTextRight(rightText, px + pw - 24, yy + 8, 12,
                    (ok or maxed) and 0.85 or 1, (ok or maxed) and 0.82 or 0.35,
                    (ok or maxed) and 0.72 or 0.28)
      yy = yy + 54
    end
    -- 车体装甲升级（按 A）
    do
      local lv = (upgrades and upgrades.armor) or 0
      local maxed = lv >= 3
      local cost = { metal = 4 + lv * 2, cloth = 2 + lv }
      local ok = (not maxed) and canAfford(cost)
      drawRow(px + 16, yy - 4, pw - 32, 52, ok, false)
      DrawText("[A]", px + 26, yy, 16, ok and 0.95 or 0.5, ok and 0.85 or 0.5, 0.55, 1)
      DrawText("车体装甲", px + 66, yy, 16, ok and 0.96 or 0.6, ok and 0.92 or 0.6, 0.82, 1)
      DrawText(string.format("Lv%d · 碰撞损失 -%d%%", lv, lv * 15),
               px + 66, yy + 21, 12, 0.80, 0.80, 0.74, 1)
      local rightText = maxed and "满级 Lv3" or
        ("升级 Lv" .. lv .. "->" .. (lv + 1) .. "  " .. costText(cost))
      drawTextRight(rightText, px + pw - 24, yy + 8, 12,
                    (ok or maxed) and 0.85 or 1, (ok or maxed) and 0.82 or 0.35,
                    (ok or maxed) and 0.72 or 0.28)
      yy = yy + 54
    end
    drawTextCentered("1-4 维修 / 5 货架 / 6 鱼竿 / 7 修理包 / 8 篷布 / 9 水箱 / 0 油箱 / A 装甲    E 关闭",
                     vw * 0.5, py + ph - 30, 13, 0.75, 0.75, 0.68, 1)
  end
end

-- 夜空星星透明度：只有深夜才明显（纯函数，自检用）
function starAlpha()
  local a = (nightAmount and nightAmount()) or 0
  if a <= 0.55 then return 0 end
  return math.min(1, (a - 0.55) / 0.45) * 0.9
end

-- 夜空：确定性星点 + 月亮（画在夜幕之后，避免被蓝色遮罩压掉）
-- 流星：每 14s 出现一次，持续 0.8s（返回进度和透明度；不在窗口返回 nil）
function shootingStar(t)
  local period = 14.0
  local localT = (t or 0) % period
  if localT > 0.8 then return nil end
  local p = localT / 0.8
  local a = math.sin(math.pi * p) * 0.85
  return p, a
end

function drawNightSky(vw, vh)
  local sa = starAlpha()
  if sa <= 0.01 then return end
  local t = ((weatherT or 0) * 0.6)
  for i = 1, 90 do
    local h1 = math.abs(math.sin(i * 12.9898) * 43758.5453) % 1
    local h2 = math.abs(math.sin(i * 78.233) * 12543.123) % 1
    local x = h1 * vw
    local y = h2 * vh * 0.46
    local tw = 0.55 + 0.45 * math.abs(math.sin(t + i * 1.7))
    local r = (i % 11 == 0) and 2.0 or 1.0
    DrawCircle(x, y, r, 1, 0.90, 0.93, 1.0, sa * tw * 0.8, true)
  end
  -- 月亮：柔光 + 圆盘
  local mx, my = vw * 0.76, vh * 0.16
  DrawCircle(mx, my, 34, 1, 0.55, 0.62, 0.80, sa * 0.10, true)
  DrawCircle(mx, my, 20, 1, 0.72, 0.78, 0.92, sa * 0.16, true)
  DrawCircle(mx, my, 12, 2, 0.94, 0.95, 0.88, sa * 0.85, true)
  DrawCircle(mx + 4, my - 3, 10, 1, 0.02, 0.04, 0.10, sa * 0.35, true)
  -- 流星：偶尔划过一道短线
  local sp, sAlpha = shootingStar(weatherT or 0)
  if sp ~= nil then
    local x0 = vw * (0.16 + 0.48 * sp)
    local y0 = vh * (0.10 + 0.16 * sp)
    DrawLine(x0, y0, x0 - 54, y0 - 16, 2, 1.0, 1.0, 1.0, sAlpha * sa)
    DrawLine(x0, y0, x0 - 20, y0 - 6, 1, 1.0, 1.0, 1.0, sAlpha * sa * 0.7)
  end
end

-- 太阳弧线：返回屏幕比例坐标（06:00 东边、12:00 最高、18:00 西边）
function sunArc(clockMin)
  local t = math.max(0, math.min(1, ((clockMin or 720) - 6 * 60) / (12 * 60)))
  return 0.14 + 0.72 * t, 0.40 - math.sin(math.pi * t) * 0.26
end

-- 白天天空：太阳光晕 + 缓慢飘动的云（画在天气层之下、场景之上）
-- 日出/日落暖色强度（0–1）：清晨 5–8 点、傍晚 16–20 点最强
function skyWarmth(clockMin)
  local hour = (clockMin or 720) / 60
  local warm = 0
  if hour >= 5 and hour < 8 then
    warm = 1 - math.abs(hour - 6.5) / 1.5
  elseif hour >= 16 and hour < 20 then
    warm = 1 - math.abs(hour - 18) / 2
  end
  return math.max(0, math.min(1, warm))
end

function drawDaySky()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local a = (nightAmount and nightAmount()) or 0
  local day = 1 - a
  if day <= 0.02 then return end
  local vis = day
  if weather == "rain" or weather == "fog" then
    vis = vis * 0.12
  elseif weather == "snow" then
    vis = vis * 0.25
  elseif weather == "cloudy" then
    vis = vis * 0.45
  end
  if vis <= 0.02 then return end
  local fx, fy = sunArc(clock or 720)
  local sx, sy = vw * fx, vh * fy
  -- 日出/日落：太阳和云染成暖橙色，并加一层地平线辉光
  local warm = skyWarmth(clock or 720)
  local sr = 1.0
  local sg = 0.96 - 0.34 * warm
  local sb = 0.80 - 0.45 * warm
  DrawCircle(sx, sy, 54, 1, sr, sg, sb, 0.10 * vis, true)
  DrawCircle(sx, sy, 30, 1, sr, sg, sb, 0.16 * vis, true)
  DrawCircle(sx, sy, 15, 2, 1.0, 0.96 - 0.20 * warm, 0.80 - 0.35 * warm,
             0.92 * vis, true)
  if warm > 0.05 then
    DrawCircle(sx, vh * 0.46, vh * 0.40, 1, 1.0, 0.58, 0.34,
               0.07 * warm * vis, true)
  end
  local cr = 0.94 + 0.06 * warm
  local cg = 0.96 - 0.10 * warm
  local cb = 0.98 - 0.20 * warm
  local drift = ((weatherT or 0) * 6.0) % (vw + 300)
  for i = 1, 4 do
    local cx = (i * 331 + drift) % (vw + 260) - 130
    local cy = vh * (0.10 + 0.05 * i) + math.sin(i * 1.7) * 12
    local al = (0.10 + 0.02 * (i % 2)) * vis
    DrawCircle(cx, cy, 42, 1, cr, cg, cb, al, true)
    DrawCircle(cx + 38, cy + 6, 30, 1, cr, cg, cb, al * 0.9, true)
    DrawCircle(cx - 34, cy + 8, 26, 1, cr, cg, cb, al * 0.8, true)
  end
end

-- 雨停后的彩虹：白天可见，随时间淡出
function rainbowAlpha()
  local t = rainbowT or 0
  if t <= 0 then return 0 end
  local day = 1 - ((nightAmount and nightAmount()) or 0)
  return math.min(1, t / 2) * day * 0.5
end

function drawRainbow()
  local a = rainbowAlpha()
  if a <= 0.01 then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local cx, cy = vw * 0.30, vh * 1.12
  local bands = {
    { 1.00, 0.35, 0.30 }, { 1.00, 0.68, 0.30 }, { 0.98, 0.90, 0.35 },
    { 0.38, 0.86, 0.48 }, { 0.38, 0.68, 0.96 }, { 0.56, 0.46, 0.92 },
  }
  for bi, c in ipairs(bands) do
    local r = vh * 0.72 - bi * 6
    local prevX, prevY = nil, nil
    for i = 0, 40 do
      local ang = math.pi + (i / 40) * math.pi
      local x = cx + math.cos(ang) * r
      local y = cy + math.sin(ang) * r
      if prevX ~= nil then
        DrawLine(prevX, prevY, x, y, 4, c[1], c[2], c[3], a)
      end
      prevX, prevY = x, y
    end
  end
end

-- 夜间疲劳：屏幕四周逐渐变暗并随呼吸节奏轻微脉动
function drawFatigueVignette()
  if fatigueAlpha == nil then return end
  local a = fatigueAlpha(nightDriveMin or 0)
  if a <= 0.01 then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local pulse = 0.82 + 0.18 * math.sin((weatherT or 0) * 1.6)
  local alpha = 0.42 * a * pulse
  local band = 90
  uiRectGradient(0, 0, vw, band, { 0.02, 0.03, 0.06, alpha }, { 0.02, 0.03, 0.06, 0 }, false)
  uiRectGradient(0, vh - band, vw, band, { 0.02, 0.03, 0.06, 0 }, { 0.02, 0.03, 0.06, alpha }, false)
  uiRectGradient(0, 0, band, vh, { 0.02, 0.03, 0.06, alpha }, { 0.02, 0.03, 0.06, 0 }, true)
  uiRectGradient(vw - band, 0, band, vh, { 0.02, 0.03, 0.06, 0 }, { 0.02, 0.03, 0.06, alpha }, true)
  if a > 0.55 then
    drawTextCentered("眼皮有点沉……停车睡一觉或喝杯热咖啡",
                     math.floor(vw * 0.5), vh - 46, 12,
                     0.86, 0.88, 0.96, 0.75 * a)
  end
end

function drawNightOverlay()
  local a = nightAmount()
  if a <= 0.01 then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  DrawRect(0, 0, vw, vh, 0.02, 0.04, 0.10, 0.46 * a)
  drawNightSky(vw, vh)
  if isNight() then
    drawTextCentered("夜深了 — 回车里睡觉，或放慢车速", math.floor(vw * 0.5), vh - 34,
                     13, 0.72, 0.78, 0.95, 0.85 * a)
  end
end

-- 旅行日志面板（J）：最近 12 条事件，带天数/时间
function drawJournal()
  if not journalOpen then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local pw, ph = 640, 440
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_GOLD,
                              alpha = 0.60 + 0.38 * ma })
  drawTextCentered("旅行日志", vw * 0.5, py + 12, 20, 0.99, 0.91, 0.68, 1)
  DrawText("J / E 关闭", px + pw - 108, py + 16, 12, 0.70, 0.72, 0.66, 1)
  local summary = (journalSummaryText and journalSummaryText()) or
    string.format("货运 %d 单 · 里程 %.1fkm · 钓鱼 %d 条 · 探索 %d/%d",
                  jobDelivered or 0, (tripDistance or 0) / 1000, fishCaught or 0,
                  visitedCount or 0, #NODES)
  local sw = utf8Width(summary, 11) + 26
  uiRoundedRect(vw * 0.5 - sw * 0.5, py + 40, sw, 20, 10, 0.10, 0.10, 0.07, 0.70)
  uiRoundedOutline(vw * 0.5 - sw * 0.5, py + 40, sw, 20, 10, 1, 0.82, 0.72, 0.44, 0.50)
  drawTextCentered(summary, vw * 0.5, py + 44, 11, 0.84, 0.84, 0.74, 1)
  local n = #journal
  local show = math.min(12, n)
  local yy = py + 72
  if n == 0 then
    DrawText("还没有记录——去跑一单、钓条鱼或探索新地点",
             px + 24, yy, 13, 0.72, 0.74, 0.68, 1)
  else
    for i = n - show + 1, n do
      local e = journal[i]
      local hh = math.floor((e.clock or 0) / 60)
      local mm = math.floor((e.clock or 0) % 60)
      local col = { 0.80, 0.82, 0.76 }
      if e.kind == "job" then col = { 0.92, 0.84, 0.60 }
      elseif e.kind == "fail" then col = { 0.96, 0.56, 0.44 }
      elseif e.kind == "goal" then col = { 0.62, 0.90, 0.62 }
      elseif e.kind == "fish" then col = { 0.58, 0.84, 0.96 }
      elseif e.kind == "explore" then col = { 0.92, 0.76, 0.52 }
      end
      uiRoundedRect(px + 14, yy - 4, pw - 28, 24, 5, 0.065, 0.075, 0.09, 0.55)
      uiRoundedRect(px + 16, yy + 2, 3, 12, 1.5, col[1], col[2], col[3], 0.75)
      DrawText(string.format("第%d天 %02d:%02d", e.day or 1, hh, mm),
               px + 26, yy, 12, 0.64, 0.66, 0.60, 1)
      DrawText(e.text or "", px + 136, yy, 13, col[1], col[2], col[3], 1)
      yy = yy + 28
    end
  end
  DrawText(string.format("共 %d 条记录（最多保留 30 条）", n),
           px + 22, py + ph - 26, 12, 0.66, 0.68, 0.62, 1)
end

-- 鱼类图鉴（K）：各鱼种纪录、条数与尺寸区间
function drawFishBook()
  if not fishBookOpen then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local rows = (fishBookRows and fishBookRows()) or {}
  local pw, ph = 600, 130 + #rows * 38
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_TEAL,
                              alpha = 0.60 + 0.38 * ma })
  drawTextCentered("鱼类图鉴", vw * 0.5, py + 12, 20, 0.99, 0.91, 0.68, 1)
  local found = 0
  for _, r in ipairs(rows) do
    if (r.count or 0) > 0 then found = found + 1 end
  end
  DrawText(string.format("已记录 %d / %d 种   累计 %d 条", found, #rows,
                         fishCaught or 0),
           px + 22, py + 46, 13, 0.82, 0.86, 0.78, 1)
  DrawText("K / E 关闭", px + pw - 96, py + 18, 12, 0.70, 0.72, 0.66, 1)
  DrawLine(px + 22, py + 68, px + pw - 22, py + 68, 1, 0.75, 0.70, 0.48, 0.28)
  local yy = py + 82
  for _, r in ipairs(rows) do
    local caught = (r.count or 0) > 0
    local col = caught and 0.94 or 0.55
    drawRow(px + 18, yy - 4, pw - 36, 34, caught, false, 1,
            caught and UI_TEAL or { 0.45, 0.45, 0.45 })
    local label = r.name .. (r.hint and (" · " .. r.hint) or "")
    DrawText(label, px + 34, yy, 14, col, col, caught and 0.86 or col, 1)
    DrawText(string.format("纪录 %s", caught and
             string.format("%.0fcm", r.record) or "—"),
             px + 184, yy + 2, 13, col, col, caught and 0.76 or col, 1)
    DrawText(string.format("%d 条", r.count or 0),
             px + 334, yy + 2, 13, col, col, caught and 0.76 or col, 1)
    DrawText(string.format("尺寸 %.0f–%.0fcm", r.min or 0, r.max or 0),
             px + 414, yy + 2, 12, 0.68, 0.70, 0.64, 1)
    yy = yy + 38
  end
  DrawText(string.format("总纪录：%s %.0fcm", bestFishName or "—", bestFish or 0),
           px + 22, py + ph - 28, 12, 0.86, 0.80, 0.56, 1)
end

-- 操作说明（P）：驾驶/步行/工作台按键与生存提示
local HELP_SECTIONS = {
  { title = "驾驶", lines = {
      "W / S      油门 / 刹车",
      "A / D      左转 / 右转",
      "空格       停车",
      "Shift      手刹",
      "C          切换驾驶席/追逐视角",
      "H          远光灯",
      "X          喇叭（吓退附近感染者）",
      "Y          呼叫拖车（4 金属，回营地）",
      "R          车载电台（引擎声/电台）",
      "V          定速巡航（再按取消）",
      "G          喷玻璃水（消耗 1L 水）",
      "1-0        快捷吃喝（驾驶/步行均可）",
    } },
  { title = "步行 / 营地", lines = {
      "WASD       移动，鼠标张望",
      "E          交互（上车/搜箱/篝火菜单/货运板/收音机）",
      "T          回到房车旁上路",
      "B          合作改装/建造",
      "R          现场维修（消耗修理包）",
      "G          篝火添柴（消耗木材）",
      "F / L      手电 / 车内灯",
      "C          防滑链取下/装上",
      "X          喇叭（需在房车旁）",
      "Q          水塘取浑浊水",
      "1 / 2 / 3  吃 / 喝 / 睡觉",
      "4          在床上小睡 2 小时",
      "0          放弃当前货运合同",
      "联机客机：T 添柴 / V 采浆果",
    } },
  { title = "界面", lines = {
      "M          世界地图",
      "J          旅行日志",
      "K          鱼类图鉴",
      "I          背包",
      "O          车辆保养",
      "P / E      开关本说明",
      "1-0        快捷物品：[1]水 [2]罐头 [3]热饭 [4]热咖啡",
      "罗盘       绿=营地 蓝=房车 金=货运 青=加油站 红=诊所",
    } },
  { title = "工作台", lines = {
      "1-4        维修 车体/引擎/轮胎/电瓶",
      "5 / 6      升级货架 / 鱼竿",
      "7 / 8      制作修理包 / 防雨篷布",
      "9 / 0      升级水箱 / 油箱",
      "A          升级车体装甲",
    } },
}

-- 帮助面板文本汇总（自检用）
function helpText()
  local parts = {}
  for _, sec in ipairs(HELP_SECTIONS) do
    for _, line in ipairs(sec.lines) do parts[#parts + 1] = line end
  end
  return table.concat(parts, "\n")
end

-- 帮助面板布局：按列累计行数，避免章节互相覆盖
function helpPanelLayout()
  local colLines = { 0, 0 }
  for i, sec in ipairs(HELP_SECTIONS) do
    local col = (i - 1) % 2 + 1
    colLines[col] = colLines[col] + 1 + #sec.lines +
                    (colLines[col] > 0 and 1 or 0)
  end
  local maxLines = math.max(colLines[1], colLines[2])
  local lineH = 19
  local ph = 82 + maxLines * lineH + 36
  return ph, lineH, colLines
end

function drawHelp()
  if not helpOpen then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local pw = 860
  local ph, lineH = helpPanelLayout()
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_GOLD,
                              alpha = 0.60 + 0.39 * ma })
  drawTextCentered("操作说明", vw * 0.5, py + 12, 20, 0.99, 0.91, 0.68, 1)
  DrawText("P / E 关闭", px + pw - 100, py + 16, 12, 0.70, 0.72, 0.66, 1)
  local colW = (pw - 48) * 0.5
  DrawLine(px + pw * 0.5, py + 48, px + pw * 0.5, py + ph - 42, 1,
           0.80, 0.72, 0.48, 0.22)
  local colOff = { 0, 0 }
  for i, sec in ipairs(HELP_SECTIONS) do
    local col = (i - 1) % 2
    local x = px + 24 + col * (colW + 24)
    local y = py + 52 + colOff[col + 1] * lineH
    uiRoundedRect(x - 6, y - 2, 4, 16, 2, UI_GOLD[1], UI_GOLD[2], UI_GOLD[3], 0.85)
    DrawText(sec.title, x + 4, y, 15, 0.98, 0.86, 0.58, 1)
    for j, line in ipairs(sec.lines) do
      DrawText(line, x + 8, y + 26 + (j - 1) * lineH, 12, 0.82, 0.84, 0.78, 1)
    end
    colOff[col + 1] = colOff[col + 1] + 1 + #sec.lines + 1
  end
  local tip = "提示：营地油/水免费；加油站加油消耗金属；夜间/雨天送达有额外报酬"
  local tw = utf8Width(tip, 12) + 28
  uiRoundedRect(vw * 0.5 - tw * 0.5, py + ph - 40, tw, 22, 11, 0.10, 0.095, 0.06, 0.72)
  uiRoundedOutline(vw * 0.5 - tw * 0.5, py + ph - 40, tw, 22, 11, 1, 0.85, 0.74, 0.44, 0.55)
  drawTextCentered(tip, vw * 0.5, py + ph - 35, 12, 0.88, 0.80, 0.56, 1)
end

-- 地图地点服务标签（帮助快速找到营地/加油站/诊所等）
function mapServiceTag(nd)
  if nd == nil then return nil end
  local id = nd.id or ""
  local nm = nd.name or ""
  if id == "camp" then return "营" end
  if id == "gasstop" or nm:find("加油站", 1, true) then return "油" end
  if id == "clinic" or nm:find("诊所", 1, true) or nm:find("医院", 1, true) then
    return "医"
  end
  if id == "depot" or nm:find("仓库", 1, true) then return "仓" end
  if id == "mall" or nm:find("商场", 1, true) then return "商" end
  if id == "farm" or nm:find("农场", 1, true) then return "农" end
  if id == "lakecamp" or nm:find("湖边", 1, true) then return "湖" end
  if id == "town" or nm:find("小镇", 1, true) then return "镇" end
  if nm:find("木屋", 1, true) then return "屋" end
  if nm:find("邮局", 1, true) then return "邮" end
  return nil
end

function drawMapHud()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  DrawRect(0, 0, vw, vh, 0.02, 0.03, 0.04, 0.55)
  local pw, ph = 560, 420
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_GOLD,
                              alpha = 0.62 + 0.34 * ma })
  DrawText("公路地图", px + 18, py + 10, 16, 0.98, 0.90, 0.72, 1)
  if weatherForecastText ~= nil then
    DrawText(weatherForecastText(), px + 102, py + 14, 12, 0.80, 0.84, 0.76, 1)
  end
  drawTextRight("M 关闭", px + pw - 18, py + 13, 13, 0.66, 0.66, 0.60, 1)
  DrawLine(px + 18, py + 34, px + pw - 18, py + 34, 1, 0.85, 0.76, 0.50, 0.26)
  -- 地图内衬底（让路线与节点在深色玻璃上更清晰）
  uiRoundedRect(px + 14, py + 38, pw - 28, ph - 100, 8, 0.025, 0.032, 0.042, 0.55)
  uiRoundedOutline(px + 14, py + 38, pw - 28, ph - 100, 8, 1, 0.45, 0.42, 0.32, 0.35)

  -- 动态边界：包含所有节点与房车
  local wx0, wx1, wz0, wz1 = rv.x, rv.x, rv.z, rv.z
  for _, nd in ipairs(NODES) do
    wx0 = math.min(wx0, nd.x); wx1 = math.max(wx1, nd.x)
    wz0 = math.min(wz0, nd.z); wz1 = math.max(wz1, nd.z)
  end
  local padw = math.max(40, (wx1 - wx0) * 0.12)
  wx0, wx1 = wx0 - padw, wx1 + padw
  wz0, wz1 = wz0 - padw, wz1 + padw
  local function mapXY(x, z)
    return px + 26 + (x - wx0) / math.max(1, wx1 - wx0) * (pw - 52),
           py + 44 + (z - wz0) / math.max(1, wz1 - wz0) * (ph - 84)
  end
  for _, nd in ipairs(NODES) do
    for _, lid in ipairs(nd.links or {}) do
      local o = nodeById(lid)
      if o then
        local ax, ay = mapXY(nd.x, nd.z)
        local bx2, by2 = mapXY(o.x, o.z)
        DrawLine(ax, ay, bx2, by2, 2, 0.42, 0.46, 0.4, 0.85)
      end
    end
  end
  for _, nd in ipairs(NODES) do
    local mx2, my2 = mapXY(nd.x, nd.z)
    local cur = (nd.id == (atNode or curNode))
    local danger = nd.danger or 0
    local known = (mapNodeKnown == nil) or mapNodeKnown(nd)
    if known then
      if nd.id == "camp" then
        -- 营地：绿色双环 + 安全区标注，在地图上一眼可辨
        DrawCircle(mx2, my2, 10, 2, 0.45, 0.92, 0.58, 1, false)
        DrawCircle(mx2, my2, 5, 2, 0.45, 0.92, 0.58, 1, true)
      else
        DrawCircle(mx2, my2, cur and 7 or 5, cur and 2 or 1.5,
                   0.45 + danger * 0.17, 0.85 - danger * 0.18, 0.32, 1, true)
      end
      local tag = mapServiceTag(nd)
      if tag ~= nil then
        drawTextCentered(tag, mx2 + 13, my2 - 5, 10, 0.95, 0.86, 0.52, 0.95)
      end
      local label = nd.name .. (danger > 0 and string.rep("!", danger) or "")
      if nd.id == "camp" then label = nd.name .. " · 安全区" end
      drawTextCentered(label,
                       mx2, my2 - 20, 12, cur and 1 or 0.82,
                       cur and 0.9 or 0.78, cur and 0.6 or 0.68, 1)
    else
      -- 未探索的程序化地点：只给一个灰色“?”，去过之后才显示名字
      DrawCircle(mx2, my2, 4, 1.5, 0.55, 0.57, 0.55, 0.9, false)
      drawTextCentered("?", mx2, my2 - 18, 13, 0.62, 0.64, 0.62, 1)
    end
  end
  local rx, ry = mapXY(rv.x, rv.z)
  DrawLine(rx, ry, rx + math.sin(rv.yaw) * 20, ry + math.cos(rv.yaw) * 20,
           2, 0.98, 0.85, 0.4, 1)
  DrawCircle(rx, ry, 4, 2, 0.98, 0.85, 0.4, 1, true)
  -- 当前货运合同：地图上标出当前站（高亮）与双站的另一站
  if job ~= nil then
    local stops = job.stops or { { id = job.destId, name = job.destName } }
    local cur = job.stopIndex or 1
    -- 路线线：从房车画到当前目标站
    local activeNd = nodeById((stops[cur] or stops[1]).id)
    if activeNd ~= nil then
      local ax2, ay2 = mapXY(activeNd.x, activeNd.z)
      DrawLine(rx, ry, ax2, ay2, 7, 0.95, 0.78, 0.32, 0.14)
      DrawLine(rx, ry, ax2, ay2, 2, 0.98, 0.82, 0.36, 0.72)
    end
    for i, s in ipairs(stops) do
      local nd2 = nodeById(s.id)
      if nd2 then
        local jx, jy = mapXY(nd2.x, nd2.z)
        local active = (i == cur)
        DrawCircle(jx, jy, active and 12 or 9, 2,
                   1.0, active and 0.80 or 0.58, active and 0.28 or 0.30,
                   active and 1.0 or 0.65, false)
        drawTextCentered(#stops > 1 and tostring(i) or "货运目标",
                         jx, jy + 13, 12,
                         active and 1.0 or 0.70, active and 0.88 or 0.68,
                         0.50, 1)
      end
    end
  end
  -- 鱼笼位置：成熟时青色高亮
  if pondTrap ~= nil then
    local tx, ty = mapXY(pondTrap.x, pondTrap.z)
    local ready = pondTrap.ready == true
    DrawCircle(tx, ty, ready and 7 or 5, 1.5,
               ready and 0.42 or 0.60, ready and 0.95 or 0.60,
               ready and 0.80 or 0.60, 1, ready)
    drawTextCentered(ready and "鱼笼（可收）" or "鱼笼",
                     tx, ty + 13, 11,
                     ready and 0.55 or 0.66, ready and 0.92 or 0.66,
                     ready and 0.78 or 0.66, 1)
  end
  -- 路边补给箱：未搜刮时标出位置
  for _, c in ipairs(roadCaches or {}) do
    if c.ready then
      local cx2, cy2 = mapXY(c.x, c.z)
      DrawCircle(cx2, cy2, 5, 1.5, 0.92, 0.72, 0.36, 0.95, false)
      drawTextCentered("补给箱", cx2, cy2 + 12, 10, 0.86, 0.72, 0.46, 1)
    end
  end
  -- 未读路牌笔记：已探索地点才标出
  for _, n in ipairs(loreNotes or {}) do
    if loreNoteMapVisible ~= nil and loreNoteMapVisible(n) then
      local nx2, ny2 = mapXY(n.x, n.z)
      DrawCircle(nx2, ny2, 4, 1.5, 0.95, 0.95, 0.88, 0.95, true)
      drawTextCentered("笔记", nx2, ny2 + 12, 10, 0.90, 0.90, 0.82, 1)
    end
  end
  DrawLine(px + 18, py + ph - 38, px + pw - 18, py + ph - 38, 1,
           0.85, 0.76, 0.50, 0.22)
  DrawText("● 房车  ● 地点（越红越危险）  ? 未探索  — 公路  ◎ 货运目标  营/油/医/仓=服务",
           px + 18, py + ph - 24, 11, 0.74, 0.74, 0.68, 1)
  local exploreText = string.format("已探索 %d / %d 个地点", visitedCount or 0, #NODES)
  local campNd = (nodeById ~= nil) and nodeById("camp") or nil
  if campNd ~= nil then
    local cdx, cdz = campNd.x - rv.x, campNd.z - rv.z
    exploreText = exploreText .. string.format(" · 距营地 %.0fm",
                                               math.sqrt(cdx * cdx + cdz * cdz))
  end
  if loreProgressText ~= nil then
    local lp = loreProgressText()
    if lp ~= nil then exploreText = exploreText .. " · " .. lp end
  end
  DrawText(exploreText, px + pw - 16, py + ph - 24, 12, 0.7, 0.7, 0.65, 1, true)
  if fishingRecordText ~= nil then
    drawTextCentered(fishingRecordText(), px + pw * 0.5, py + ph - 42, 12,
                     0.72, 0.76, 0.68, 1)
  end
  if milestoneHint ~= nil then
    local hint = milestoneHint()
    if hint ~= nil and hint ~= "" then
      drawTextCentered("下一里程碑  " .. hint, px + pw * 0.5, py + ph - 60, 12,
                       0.78, 0.74, 0.58, 1)
    end
  end
  if jobHistory ~= nil and #jobHistory > 0 then
    DrawText("最近货运", px + 20, py + ph - 96, 12, 0.82, 0.78, 0.62, 1)
    local shown = math.min(3, #jobHistory)
    for i = 1, shown do
      local line = jobHistory[#jobHistory - shown + i]
      DrawText(line, px + 20, py + ph - 78 + (i - 1) * 16, 11,
               0.72, 0.76, 0.70, 1)
    end
  end
  if dailyGoal ~= nil then
    local p = math.min(dailyGoal.progress or 0, dailyGoal.target or 1)
    DrawText(string.format("今日目标：%s  %d/%d%s", dailyGoal.name or "",
             p, dailyGoal.target or 0,
             dailyGoal.done and "  ✓" or ""),
             px + 20, py + ph - 114, 12,
             dailyGoal.done and 0.55 or 0.92,
             dailyGoal.done and 0.85 or 0.82,
             dailyGoal.done and 0.55 or 0.55, 1)
  end
end

-- ===========================================================================
-- 顺路货运合同 HUD
-- ===========================================================================

-- 驾车/步行时顶部紧凑追踪条：货物、目的地、剩余距离、报酬
function drawJobTracker(vw)
  if job == nil then return end
  local dist, nd = jobRemaining()
  local done = job.distance and job.distance > 1
                and math.max(0, 1 - dist / job.distance) or 0
  local bw = 430
  local bx = math.floor((vw - bw) * 0.5)
  drawPanel(bx, 44, bw, 50, {
    radius = 10, accent = UI_GOLD, alpha = 0.86, brackets = false,
    glow = job.urgent and uiPulse(5, 0.30, 0.85) or 0,
  })
  local urgentTag = ""
  local tracR, tracG, tracB = 0.96, 0.90, 0.72
  if job.urgent and job.deadlineAbs ~= nil then
    local remain = math.max(0, job.deadlineAbs - jobNowAbs())
    urgentTag = string.format("  [急 %d分]", math.floor(remain + 0.5))
    if remain <= 60 then tracR, tracG, tracB = 1.0, 0.52, 0.40 end
  end
  local fragTag = ""
  if job.fragile then
    fragTag = " [易碎]"
  elseif job.livestock then
    fragTag = " [活畜]"
  elseif job.hazmat then
    fragTag = " [危险品]"
  end
  local stopTag = ""
  if job.stops ~= nil then
    stopTag = string.format(" [%d/%d]", job.stopIndex or 1, #job.stops)
  end
  DrawText(string.format("货运%s%s%s  %s x%d  →  %s", urgentTag, fragTag, stopTag,
           job.cargo, job.crates, job.destName or (nd and nd.name) or "?"),
           bx + 12, 50, 13, tracR, tracG, tracB, 1)
  local payText = jobPayText(job.pay or {})
  if (job.fuel or 0) > 0 then
    payText = payText .. (payText ~= "" and "  " or "") .. "燃料+" .. job.fuel .. "L"
  end
  local cond = math.max(0, math.min(1, job.condition or 1.0))
  local cr, cg, cb = 0.80, 0.84, 0.78
  if cond < 0.5 then
    cr, cg, cb = 0.95, 0.42, 0.34
  elseif cond < 0.8 then
    cr, cg, cb = 0.95, 0.76, 0.36
  end
  local bonusTags = (jobDeliveryBonusTags and jobDeliveryBonusTags()) or ""
  if bonusTags ~= "" then bonusTags = " · " .. bonusTags end
  local eta = (jobEtaMinutes and jobEtaMinutes(dist, rv.speed)) or 0
  DrawText(string.format("%.0fm · 约 %d 分钟 · 货况 %.0f%% · %s%s",
           dist, eta, cond * 100, payText, bonusTags),
           bx + 12, 68, 12, cr, cg, cb, 1)
  drawGaugeBar(bx + 12, 84, bw - 24, 4, done, 0.96, 0.80, 0.36, false)
  drawJobWaypoint(vw)
end

-- 交付/失败结算卡：屏幕中上方的短时面板
function drawJobResult()
  if jobResult == nil then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local ok = jobResult.ok == true
  local pw, ph = 430, 148
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor(vh * 0.30)
  local a = math.min(1, (jobResult.t or 0) * 2)
  drawPanel(px, py, pw, ph, {
    radius = 12, accent = ok and UI_GREEN or UI_RED, alpha = a,
    glow = uiPulse(3, 0.30, 0.75),
  })
  drawTextCentered(ok and "货运完成" or "合同超时", vw * 0.5, py + 12, 22,
                   ok and 0.99 or 1.0, ok and 0.91 or 0.48, ok and 0.64 or 0.40, a)
  DrawLine(px + 20, py + 42, px + pw - 20, py + 42, 1,
           ok and 0.62 or 0.92, ok and 0.86 or 0.42, 0.42, 0.32 * a)
  DrawText(string.format("%s x%d", jobResult.cargo or "货物", jobResult.crates or 0),
           px + 20, py + 48, 15, 0.90, 0.90, 0.84, a)
  if ok then
    local cond = math.max(0, math.min(1, jobResult.cond or 1))
    DrawText(string.format("货况 %.0f%%", cond * 100), px + 20, py + 72, 13,
             cond < 0.5 and 0.95 or 0.80, cond < 0.5 and 0.42 or 0.82,
             cond < 0.5 and 0.34 or 0.74, a)
    drawGaugeBar(px + 20, py + 92, pw - 40, 6, cond,
                 cond < 0.5 and 0.95 or 0.72, cond < 0.5 and 0.30 or 0.66,
                 cond < 0.5 and 0.26 or 0.34, cond < 0.5, a)
    DrawText(string.format("报酬 %s%s%s%s%s%s%s%s%s%s%s%s", jobResult.got or "",
             (jobResult.fuel or 0) > 0 and
               string.format("   燃料+%dL", jobResult.fuel) or "",
             jobResult.item ~= nil and
               ("   " .. itemName(jobResult.item) .. "+1") or "",
             jobResult.bonus and "   （今日首单 +25%）" or "",
             jobResult.night and "   （夜间 +10%）" or "",
             jobResult.rain and "   （雨天 +8%）" or "",
             jobResult.snow and "   （雪天 +12%）" or "",
             jobResult.fog and "   （雾天 +6%）" or "",
             jobResult.eco and "   （省油 +5%）" or "",
             jobResult.pristine and "   （完好 +5%）" or "",
             jobResult.early and "   （急单提前 +10%）" or "",
             (jobResult.streak or 0) >= 3 and
               string.format("   （连送 %d 单）", jobResult.streak) or ""),
             px + 20, py + 106, 13, 0.88, 0.86, 0.72, a)
    drawTextCentered(string.format("累计完成 %d 单", jobResult.jobs or 0),
                     vw * 0.5, py + 128, 12, 0.72, 0.76, 0.70, a)
  else
    DrawText("货物已退回，报酬取消", px + 20, py + 74, 14, 0.86, 0.70, 0.60, a)
    DrawText("下次注意合同上的限时提示", px + 20, py + 100, 12, 0.70, 0.72, 0.66, a)
  end
end

function drawJobWaypoint(vw)
  if job == nil then return end
  local nd = nodeById(job.destId)
  if nd == nil then return end
  local vp = GetViewportSize()
  local vh = (vp and vp.h) or 720
  local sp = WorldToScreen(nd.x, 3.4, nd.z)
  local dist = jobRemaining()
  local onScreen = sp ~= nil and sp.x >= 34 and sp.x <= vw - 34 and
                   sp.y >= 104 and sp.y <= vh - 90
  if onScreen then
    DrawLine(sp.x, sp.y - 10, sp.x, sp.y - 24, 2, 1.0, 0.82, 0.32, 0.9)
    DrawCircle(sp.x, sp.y, 9, 2, 1.0, 0.82, 0.32, 1, false)
    DrawCircle(sp.x, sp.y, 4, 2, 1.0, 0.82, 0.32, 1, true)
    drawTextCentered(string.format("货运目标 · %s · %.0fm", nd.name or "", dist),
                     sp.x, sp.y - 42, 13, 1.0, 0.90, 0.55, 1)
    return
  end
  -- 目标在视野外：屏幕中上方给一个指向箭头 + 距离
  local px, pz, viewYaw
  if phase == "driving" then
    px, pz = rv.x, rv.z
    viewYaw = rv.yaw + (driveLookYaw or 0)
  else
    px, pz, viewYaw = player.x, player.z, player.yaw
  end
  local delta = jobBearingDelta(px, pz, viewYaw)
  local dx, dy = -math.sin(delta), -math.cos(delta)
  local cx, cy = vw * 0.5, vh * 0.5
  local ax, ay = cx + dx * 150, cy + dy * 110
  DrawLine(ax - dx * 12 - dy * 9, ay - dy * 12 + dx * 9, ax, ay,
           3, 1.0, 0.82, 0.32, 0.95)
  DrawLine(ax - dx * 12 + dy * 9, ay - dy * 12 - dx * 9, ax, ay,
           3, 1.0, 0.82, 0.32, 0.95)
  drawTextCentered(string.format("%s  %.0fm", nd.name or "货运目标", dist),
                   ax, ay + 14, 12, 1.0, 0.88, 0.52, 0.95)
end

-- 营地货运板菜单：列 3 张合同，1-3 接单，0 放弃当前，E 关闭
-- 货运板布局：按合同数/交易数动态算高度，避免交易列表溢出
function jobPanelLayout(offerCount, tradeCount, hasJob)
  local rows = math.max(1, offerCount or 0)
  local startY = hasJob and 112 or 70
  local trades = math.max(0, tradeCount or 0)
  local ph = startY + rows * 62 + 26 + trades * 30 + 52
  return ph, startY
end

function drawJobPanel()
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local rows = math.max(1, #jobOffers)
  local tradeRows = (TRADES ~= nil) and #TRADES or 0
  local pw = 620
  local ph, startY = jobPanelLayout(rows, tradeRows, job ~= nil)
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_GOLD,
                              alpha = 0.60 + 0.34 * ma })
  drawTextCentered("货运板 · 顺路合同", vw * 0.5, py + 12, 20, 0.99, 0.91, 0.68, 1)
  DrawText("把货送到指定地点即可结算；载重会拉低加速与极速，也增加油耗",
           px + 22, py + 42, 12, 0.78, 0.78, 0.72, 1)
  DrawLine(px + 20, py + 38, px + pw - 20, py + 38, 1, 0.85, 0.76, 0.50, 0.25)
  local bonusAvail = (jobDailyBonusAvailable == nil) or jobDailyBonusAvailable()
  DrawText(bonusAvail and "今日首单 +25% 待领取" or "今日首单加成已用",
           px + 20, py + 60, 12,
           bonusAvail and 0.95 or 0.64, bonusAvail and 0.82 or 0.66,
           bonusAvail and 0.45 or 0.62, 1)
  if jobReputation ~= nil then
    local rep = jobReputation()
    local rank = (jobReputationRank and jobReputationRank()) or ""
    local repText = string.format("信誉 x%.2f · %s（%d 单）", rep, rank,
                                  jobDelivered or 0)
    if (jobStreak or 0) >= 3 then
      repText = string.format("信誉 x%.2f · %s · 连送 %d 单 x%.2f", rep,
                              rank, jobStreak,
                              jobStreakBonus and jobStreakBonus() or 1)
    end
    drawTextRight(repText, px + pw - 20, py + 60, 12, 0.80, 0.78, 0.62, 1)
  end

  if job ~= nil then
    local dist = jobRemaining()
    drawRow(px + 16, py + 66, pw - 32, 34, true, true, 1, UI_AMBER)
    DrawText(string.format("当前：%s x%d → %s（%.0fm）  按 0 放弃",
             job.cargo, job.crates, nodeName(job.destId), dist),
             px + 30, py + 74, 13, 1, 0.88, 0.56, 1)
  elseif #jobOffers == 0 then
    DrawText("这一带暂时没有可接的合同，跑远一点再回来看",
             px + 24, py + 78, 14, 0.68, 0.68, 0.62, 1)
  end

  local yy = py + startY
  for i, o in ipairs(jobOffers) do
    local hot = job == nil
    drawRow(px + 16, yy, pw - 32, 54, hot, false, 1, hot and UI_GOLD or nil)
    DrawText(string.format("[%d]", i), px + 28, yy + 15, 16,
             hot and 0.98 or 0.5, hot and 0.86 or 0.5, hot and 0.52 or 0.48, 1)
    DrawText(string.format("%s%s%s%s%s%s%s  ·  %s x%d  ·  %.0fkg",
             (o.urgent and "[急] " or ""), (o.fragile and "[易碎] " or ""),
             (o.perishable and "[易腐] " or ""),
             (o.livestock and "[活畜] " or ""),
             (o.hazmat and "[危险品] " or ""),
             (o.stops and "[2站] " or ""), o.destName, o.cargo, o.crates, o.weight),
             px + 64, yy + 7, 14, 0.94, 0.92, 0.84, 1)
    local payText = jobPayText(o.pay or {})
    local fuelEst = (jobFuelEstimate ~= nil) and jobFuelEstimate(o.distance) or 0
    DrawText(string.format("距离 %.0fm   报酬 %s   燃料+%dL   往返约耗 %.1fL%s%s%s",
             o.distance, payText, o.fuel or 0, fuelEst,
             o.bonusItem ~= nil and ("   物品+" .. itemName(o.bonusItem)) or "",
             (o.danger or 0) >= 2 and "   危险" or "",
             o.urgent and "   限时" or ""),
             px + 64, yy + 28, 12, 0.78, 0.82, 0.76, 1)
    yy = yy + 62
  end
  -- 以物易物：把多余物资换成燃油/金属
  if TRADES ~= nil then
    DrawText("以物易物", px + 20, yy + 4, 14, 0.90, 0.84, 0.66, 1)
    yy = yy + 26
    for i, t in ipairs(TRADES) do
      local ok2 = (tradeAvailable == nil) or tradeAvailable(t)
      local keyLabel = (i <= 6) and tostring(i + 3)
                       or (i == 7 and "T")
                       or (i == 8 and "Y")
                       or "U"
      drawRow(px + 16, yy - 4, pw - 32, 24, ok2, false, 1,
              ok2 and UI_GOLD or nil)
      DrawText("[" .. keyLabel .. "]", px + 28, yy, 13,
               ok2 and 0.95 or 0.55, ok2 and 0.85 or 0.55, 0.55, 1)
      DrawText(t.name, px + 68, yy, 13,
               ok2 and 0.92 or 0.60, ok2 and 0.90 or 0.62, 0.80, 1)
      yy = yy + 30
    end
  end
  DrawText("1-3 接单   0 放弃   4-9/T/Y/U 以物易物   R 刷新(1金属)   E 关闭",
           px + 20, py + ph - 26, 11, 0.70, 0.72, 0.66, 1)
end

-- 车辆保养面板（O）：各子系统状态 + 四轮胎压/胎温 + 服务费用提示
function drawMaintenancePanel()
  if not maintOpen then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local rows = maintenanceRows and maintenanceRows() or {}
  local pw, ph = 460, 108 + #rows * 24 + 96
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_TEAL,
                              alpha = 0.60 + 0.36 * ma })
  drawTextCentered("车辆保养", vw * 0.5, py + 12, 20, 0.99, 0.91, 0.68, 1)
  DrawText("O 关闭", px + pw - 76, py + 16, 12, 0.70, 0.72, 0.66, 1)
  DrawLine(px + 20, py + 40, px + pw - 20, py + 40, 1, 0.78, 0.72, 0.48, 0.25)
  local yy = py + 46
  for i = 1, #rows, 2 do
    local a = rows[i]
    local b = rows[i + 1]
    local function cell(r, x)
      if r == nil then return end
      DrawText(r.label, x, yy, 13, 0.74, 0.76, 0.70, 1)
      DrawText(r.value, x + 62, yy, 13,
               r.ok and 0.78 or 1.0, r.ok and 0.92 or 0.45,
               r.ok and 0.74 or 0.32, 1)
    end
    cell(a, px + 22)
    cell(b, px + 236)
    yy = yy + 24
  end
  -- 四轮
  local wheels = wheelConditionRows and wheelConditionRows() or {}
  local names = { "左前", "右前", "左后", "右后" }
  yy = yy + 8
  DrawLine(px + 20, yy - 2, px + pw - 20, yy - 2, 1, 0.78, 0.72, 0.48, 0.22)
  DrawText("轮胎  压 / 温 / 磨损", px + 22, yy + 4, 12, 0.92, 0.86, 0.68, 1)
  yy = yy + 24
  for i = 1, 4 do
    local w = wheels[i] or {}
    local bad = (w.pressure or 2.4) < 1.95
    DrawText(string.format("%s  %.1fbar  %.0f°C  %.0f%%",
             names[i] or ("轮" .. i), w.pressure or 2.4, w.temp or 22,
             w.wear or 100),
             px + 30 + ((i - 1) % 2) * 210, yy + math.floor((i - 1) / 2) * 20,
             12, bad and 1.0 or 0.78, bad and 0.45 or 0.86,
             bad and 0.32 or 0.74, 1)
  end
  yy = yy + 52
  local tips = {}
  if (oilLife or 100) < 40 then tips[#tips + 1] = "机油" end
  if (coolant or 100) < 40 then tips[#tips + 1] = "冷却液" end
  if (parts and parts.tires or 100) < 40 then tips[#tips + 1] = "轮胎" end
  local tip = (#tips > 0)
    and ("建议到加油站/工作台处理：" .. table.concat(tips, "、"))
    or "各系统状态良好，继续上路"
  DrawText(tip, px + 22, yy, 12, 0.80, 0.86, 0.72, 1)
  local cost = maintenanceCostText and maintenanceCostText() or nil
  if cost ~= nil then
    DrawText(cost, px + 22, yy + 20, 11, 0.86, 0.78, 0.52, 1)
  end
end

-- 床铺菜单：1 睡到早上 / 2 小睡 2 小时 / 0 或 E 关闭
function drawBedMenu()
  if not bedMenuOpen then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local pw, ph = 430, 220
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_BLUE,
                              alpha = 0.60 + 0.36 * ma })
  drawTextCentered("床铺", vw * 0.5, py + 12, 20, 0.98, 0.94, 0.80, 1)
  DrawText("0 / E 关闭", px + pw - 96, py + 16, 12, 0.70, 0.72, 0.66, 1)
  DrawText(string.format("当前 第%d天 %02d:%02d   体力 %.0f",
           day or 1, math.floor((clock or 0) / 60) % 24,
           math.floor((clock or 0) % 60), needs.energy or 0),
           px + 22, py + 44, 12, 0.82, 0.84, 0.78, 1)
  drawRow(px + 16, py + 68, pw - 32, 30, true, false, 1, UI_AMBER)
  DrawText("[1] 睡到早上 07:00（恢复最多，可能跨天）", px + 30, py + 76, 14,
           0.96, 0.90, 0.68, 1)
  drawRow(px + 16, py + 104, pw - 32, 30, true, false, 1, UI_BLUE)
  DrawText("[2] 小睡 2 小时（少量恢复，不弹晨报）", px + 30, py + 112, 14,
           0.82, 0.90, 0.96, 1)
  drawRow(px + 16, py + 140, pw - 32, 30, true, false, 1, { 0.86, 0.68, 0.94 })
  DrawText("[3] 睡到傍晚 19:00（夜晚跑单）", px + 30, py + 148, 14,
           0.94, 0.82, 0.94, 1)
end

-- 篝火烹饪菜单：1-N 选择料理，0 / E 关闭
function drawCampfireMenu()
  if not campfireMenuOpen then return end
  local vp = GetViewportSize()
  local vw = (vp and vp.w) or 1280
  local vh = (vp and vp.h) or 720
  local list = campfireRecipeList and campfireRecipeList() or {}
  local pw, ph = 470, 100 + #list * 30
  local ma, mdy = uiModalEnter()
  local px = math.floor((vw - pw) * 0.5)
  local py = math.floor((vh - ph) * 0.5) + mdy
  drawPanel(px, py, pw, ph, { radius = 12, accent = UI_AMBER,
                              alpha = 0.60 + 0.36 * ma })
  drawTextCentered("篝火烹饪", vw * 0.5, py + 12, 20, 0.99, 0.90, 0.66, 1)
  DrawText(string.format("1-%d 选择   0 / E 关闭", #list),
           px + pw - 186, py + 16, 12, 0.70, 0.72, 0.66, 1)
  DrawText(string.format("燃料 %.0f 分钟", campfireFuelMin or 0),
           px + 22, py + 44, 12, 0.84, 0.86, 0.76, 1)
  DrawLine(px + 20, py + 62, px + pw - 20, py + 62, 1, 0.82, 0.64, 0.36, 0.25)
  local yy = py + 70
  for i, rec in ipairs(list) do
    local ok2 = (campfireCan == nil) or campfireCan(rec.kind)
    drawRow(px + 16, yy - 4, pw - 32, 24, ok2, false, 1,
            ok2 and UI_AMBER or nil)
    DrawText("[" .. i .. "]", px + 28, yy, 13,
             ok2 and 0.95 or 0.55, ok2 and 0.85 or 0.55, 0.55, 1)
    DrawText(rec.label, px + 68, yy, 13,
             ok2 and 0.94 or 0.58, ok2 and 0.90 or 0.60, 0.76, 1)
    yy = yy + 30
  end
end

