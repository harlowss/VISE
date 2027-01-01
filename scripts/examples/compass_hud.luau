-- Horizontal compass: the heading follows the camera.
-- Options: VISE menu (F4) > Extensions & Custom Menus > Compass. English, with optional French.
-- Drawn with shapes only, so it also works on the external HUD fallback (frame generation on).
-- It shows the waypoint and, as an option, the mission objective, with their distance.
-- It fades out while aiming (right mouse button) and in the weapon wheel (there is an option for it),
-- and it is hidden in cutscenes, on faded screens and in the pause menu.

local MenuBridge = require("menu_bridge")

local SPAN = 1215 -- length of the line, in units
local DEG = 286 / 45 -- units per degree


-- a: north / south side, m: in between, b: east / west side
local THEMES = {
    { name = "Ice", fr = "Glace", a = { 0.40, 0.88, 1 }, m = { 0.76, 0.91, 1 }, b = { 0.71, 0.64, 0.95 } },
    { name = "Neon", fr = "Néon", a = { 1, 0.28, 0.72 }, m = { 0.80, 0.55, 1 }, b = { 0.25, 0.75, 1 } },
    { name = "Gold", fr = "Or", a = { 1, 0.76, 0.28 }, m = { 1, 0.90, 0.66 }, b = { 0.95, 0.52, 0.22 } },
    { name = "Emerald", fr = "Émeraude", a = { 0.30, 1, 0.62 }, m = { 0.75, 1, 0.87 }, b = { 0.25, 0.80, 0.85 } },
    { name = "Red", fr = "Rouge", a = { 1, 0.25, 0.22 }, m = { 1, 0.72, 0.66 }, b = { 1, 0.48, 0.20 } },
    { name = "White", fr = "Blanc", a = { 1, 1, 1 }, m = { 0.92, 0.95, 1 }, b = { 0.80, 0.85, 0.92 } },
}

local function num(key: string, fallback: number, lo: number, hi: number): number
    local v = vise.storage.get(key)
    return if type(v) == "number" and v == v then math.clamp(v, lo, hi) else fallback
end
local function flag(key: string, fallback: boolean): boolean
    local v = vise.storage.get(key)
    return if type(v) == "boolean" then v else fallback
end

-- Read once: reload the script after changing it.
local french = flag("french", false)
local function T(english: string, in_french: string): string
    return if french then in_french else english
end
local WEST = T("W", "O")
local NAMES = { [0] = "N", [45] = "NE", [90] = "E", [135] = "SE", [180] = "S", [225] = "S" .. WEST, [270] = WEST, [315] = "N" .. WEST }

local shown = flag("shown", true)
local aim_hide = flag("aim_hide", true)
local marker = flag("marker", true)
local degrees = flag("degrees", false)
local show_way = flag("show_way", true)
local show_goal = flag("show_goal", false) -- off by default: reads the mission route, not confirmed in game
local theme = math.floor(num("theme", 1, 1, #THEMES))
local opacity = num("opacity", 100, 20, 100)
local pos_x, pos_y = num("pos_x", 50, 0, 100), num("pos_y", 3, 0, 100)
local size = num("size", 100, 40, 220)

local dirty, save_in = false, 0
local function changed()
    dirty, save_in = true, 1
end
local function save()
    dirty = false
    vise.storage.set("shown", shown)
    vise.storage.set("aim_hide", aim_hide)
    vise.storage.set("french", french)
    vise.storage.set("marker", marker)
    vise.storage.set("degrees", degrees)
    vise.storage.set("show_way", show_way)
    vise.storage.set("show_goal", show_goal)
    vise.storage.set("theme", theme)
    vise.storage.set("opacity", opacity)
    vise.storage.set("pos_x", pos_x)
    vise.storage.set("pos_y", pos_y)
    vise.storage.set("size", size)
end

-- ---------------------------------------------------------------------------
-- Reading the game
-- ---------------------------------------------------------------------------
local heading: number? = nil -- camera heading: 0 = north, 90 = east
local hidden, aiming = true, false
local tick_at = vise.time.clock() -- ticks stop in the pause menu, drawing does not
local frame_seen, frame_at = -1, 0
local timer_seen, timer_at = -1, 0
local paused, wheel = false, false

local function read_time()
    local now = vise.time.clock()
    local ok, count = pcall(vise.native.call, "MISC::GET_FRAME_COUNT", "->i32")
    if not ok or type(count) ~= "number" or count ~= frame_seen then
        frame_seen, frame_at = if ok and type(count) == "number" then count else -1, now
    end
    paused = now - frame_at > 0.15
    -- the weapon / clothes wheel slows the game to a tenth
    local ok_t, ms = pcall(vise.native.call, "MISC::GET_GAME_TIMER", "->i32")
    if not ok_t or type(ms) ~= "number" then
        wheel = false
    elseif timer_seen < 0 then
        timer_seen, timer_at = ms, now
    elseif now - timer_at >= 0.12 then
        wheel = (ms - timer_seen) / ((now - timer_at) * 1000) < 0.2
        timer_seen, timer_at = ms, now
    end
end

type Mark = { bearing: number, dist: number }
local way: Mark? = nil -- the player's waypoint
local goal: Mark? = nil -- end of the mission route
local goal_at: { number }? = nil
local goal_next, goal_logged = 0, false

local function finite(...: any): boolean
    for _, v in { ... } do
        if type(v) ~= "number" or v ~= v or math.abs(v) > 50000 then
            return false
        end
    end
    return true
end

local function mark_to(px: number, py: number, x: number, y: number): Mark
    local dx, dy = x - px, y - py
    return { bearing = math.deg(math.atan2(dx, dy)) % 360, dist = math.sqrt(dx * dx + dy * dy) }
end

-- Slot 1 is the GPS slot of the game's missions (docs/gps-route.md); its last point is the objective.
local function read_goal()
    goal_at = nil
    local ok, has = pcall(vise.native.call, "PATH::_HAS_ROUTE_IN_GPS_SLOT", "i32->b", 1)
    if not ok or has ~= true then
        return
    end
    local length, point, dir = buffer.create(64), buffer.create(64), buffer.create(64)
    if not pcall(vise.native.call, "PATH::_GET_LAST_END_POINT_OF_ROUTE_IN_GPS_SLOT", "i32,buf,buf,buf,i32->", 1, length, point, dir, 0) then
        return
    end
    local x, y, z = buffer.readf32(point, 0), buffer.readf32(point, 4), buffer.readf32(point, 8)
    if not goal_logged then
        goal_logged = true
        vise.log(string.format("compass_hud: mission route ends at %.1f %.1f %.1f", x, y, z))
    end
    if finite(x, y, z) and (x ~= 0 or y ~= 0) then
        goal_at = { x, y }
    end
end

local function read_marks(ped: any)
    way, goal = nil, nil
    if not show_way and not show_goal then
        return
    end
    local ok, px, py = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not ok or not finite(px, py) then
        return
    end
    if show_way then
        local ok_a, active = pcall(vise.native.call, "MAP::IS_WAYPOINT_ACTIVE", "->b")
        if ok_a and active == true then
            local ok_w, x, y = pcall(vise.native.call, "MAP::_GET_WAYPOINT_COORDS", "->v3")
            if ok_w and finite(x, y) and (x ~= 0 or y ~= 0) then
                way = mark_to(px, py, x, y)
            end
        end
    end
    if show_goal then
        local now = vise.time.clock()
        if now >= goal_next then
            goal_next = now + 0.3
            read_goal()
        end
        if goal_at then
            goal = mark_to(px, py, goal_at[1], goal_at[2])
        end
    end
end

local function read_heading(): boolean
    if not vise.native.available() then
        return false
    end
    local ok_p, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
    if not ok_p or not vise.native.handle_valid(ped) then
        return false
    end
    local ok_c, cut = pcall(vise.native.call, "ANIMSCENE::_IS_CUTSCENE_PLAYING", "->b")
    if ok_c and cut == true then
        return false
    end
    local ok_f, faded = pcall(vise.native.call, "CAMERA::IS_SCREEN_FADED_OUT", "->b")
    if ok_f and faded == true then
        return false
    end
    -- GET_GAMEPLAY_CAM_ROT returns RADIANS, counter-clockwise.
    local ok_r, _, _, rz = pcall(vise.native.call, "CAMERA::GET_GAMEPLAY_CAM_ROT", "i32->v3", 2)
    if not ok_r or type(rz) ~= "number" or rz ~= rz or math.abs(rz) == math.huge then
        return false
    end
    heading = -math.deg(rz) % 360
    read_marks(ped)
    return true
end

-- ---------------------------------------------------------------------------
-- Sliders opened from the menu
-- ---------------------------------------------------------------------------
local adjust, idle, held = 0, 0, 0 -- 1 left/right, 2 down/up, 3 size (0 = closed)
local undo = { 0, 0, 0 }

local function adjust_tick(step: number)
    local input = vise.input
    local v = (if input.is_down("RIGHT") or input.pad_is_down("DPAD_RIGHT") then 1 else 0)
        - (if input.is_down("LEFT") or input.pad_is_down("DPAD_LEFT") then 1 else 0)
    if v ~= 0 then
        idle = 0
        held += step
        local by = v * step * (if held < 0.35 then 9 else 34)
        if adjust == 1 then
            pos_x = math.clamp(pos_x + by, 0, 100)
        elseif adjust == 2 then
            pos_y = math.clamp(pos_y - by, 0, 100)
        else
            size = math.clamp(size + by * 1.6, 40, 220)
        end
        changed()
    else
        idle += step
        held = 0
    end
    if input.just_pressed("BACKSPACE") or input.just_pressed("ESC") or input.pad_just_pressed("B") then
        pos_x, pos_y, size = undo[1], undo[2], undo[3]
        adjust = 0
        changed()
    elseif input.just_pressed("UP") or input.just_pressed("DOWN") or input.just_pressed("INSERT") or input.just_pressed("F4")
        or input.pad_just_pressed("DPAD_UP") or input.pad_just_pressed("DPAD_DOWN") or idle > 30 then
        adjust = 0
    end
end

local poll_menu: () -> () = function() end

vise.on_tick(function(dt: number)
    tick_at = vise.time.clock()
    poll_menu()
    read_time()
    hidden = not read_heading()
    aiming = aim_hide and (wheel or vise.input.is_down("RMB"))
    local step = if dt > 0 and dt < 0.25 then dt else 0
    if adjust > 0 then
        adjust_tick(step)
    end
    if dirty then
        save_in -= step
        if save_in <= 0 then
            save()
        end
    end
end)

-- ---------------------------------------------------------------------------
-- Drawing
-- ---------------------------------------------------------------------------
local function smooth(t: number): number
    t = math.clamp(t, 0, 1)
    return t * t * (3 - 2 * t)
end

-- Line colour for a bearing: a to the north and south, b to the east and west.
local function tint(bearing: number): (number, number, number)
    local th = THEMES[theme]
    local k = 0.5 - 0.5 * math.cos(math.rad(bearing) * 2)
    local from, to, t = th.a, th.m, k * 2
    if k > 0.5 then
        from, to, t = th.m, th.b, k * 2 - 1
    end
    return from[1] + (to[1] - from[1]) * t, from[2] + (to[2] - from[2]) * t, from[3] + (to[3] - from[3]) * t
end

local function text(x: number, y: number, label: string, px: number, r: number, g: number, b: number, a: number, weight: number)
    local ui = vise.ui
    local d = math.max(1, px * 0.045)
    y -= px * 0.548
    ui.draw_text_px(x + d, y + d, label, px, 0, 0, 0, a * 0.60, weight, 1)
    ui.draw_text_px(x, y, label, px, r, g, b, a, weight, 1)
end

local WAY_COLOR = { 0.72, 0.45, 1 }
local GOAL_COLOR = { 1, 0.36, 0.66 }

local function far(d: number): string
    if d < 1000 then
        return string.format("%d m", math.floor(d + 0.5))
    end
    local km = string.format("%.1f km", d / 1000)
    return if french then (string.gsub(km, "%.", ",")) else km
end

-- Round for the waypoint, diamond for the objective.
local function badge(x: number, y: number, s: number, diamond: boolean, r: number, g: number, b: number, a: number)
    local ui = vise.ui
    if not diamond then
        ui.draw_rect(x - s, y - s, s * 2, s * 2, r, g, b, a, s)
        return
    end
    local rows = math.max(5, math.floor(s * 2))
    local h = s * 2 / rows
    for i = 0, rows - 1 do
        local half = s * (1 - math.abs((i + 0.5) / rows * 2 - 1))
        ui.draw_rect(x - half, y - s + i * h, half * 2, h, r, g, b, a, 0)
    end
end

-- Returns where its distance was written, so that two marks do not overlap.
local function draw_mark(m: Mark, diamond: boolean, cx: number, cy: number, u: number, cap: number, alpha: number, other: number?): number
    local ui = vise.ui
    local c = if diamond then GOAL_COLOR else WAY_COLOR
    local limit = SPAN / 2 * 0.90
    local raw = ((m.bearing - cap + 180) % 360 - 180) * DEG
    local x = math.clamp(raw, -limit, limit)
    local px, y = cx + x * u, cy + 1.5 * u
    for i = 5, 1, -1 do
        local q = (10 + i * 3) * u
        ui.draw_rect(px - q, y - q, q * 2, q * 2, c[1], c[2], c[3], alpha * 0.05, q)
    end
    badge(px, y, 12 * u, diamond, 0, 0, 0, alpha * 0.55)
    badge(px, y, 9.5 * u, diamond, c[1], c[2], c[3], alpha)
    badge(px, y, 3.6 * u, diamond, 1, 1, 1, alpha)
    if raw ~= x then -- off the strip: an arrow says which way to turn
        local d = if raw > 0 then 1 else -1
        local tip, w = px + d * 26 * u, math.max(1.5, 2.8 * u)
        ui.draw_line(tip - d * 8 * u, y - 8 * u, tip, y, c[1], c[2], c[3], alpha, w)
        ui.draw_line(tip - d * 8 * u, y + 8 * u, tip, y, c[1], c[2], c[3], alpha, w)
    end
    local line = if other and math.abs(other - x) < 90 then 54 else 32
    text(px, cy + line * u, far(m.dist), 21 * u, 0.5 + c[1] / 2, 0.5 + c[2] / 2, 0.5 + c[3] / 2, alpha * 0.95, 1)
    return x
end

local function draw_compass(cx: number, cy: number, u: number, cap: number, alpha: number)
    local ui = vise.ui
    local half = SPAN / 2
    local th = THEMES[theme]
    local function edge(x: number): number
        return smooth((half - math.abs(x)) / (half * 0.34))
    end

    -- line: shadow, then gradient
    local steps = 24
    local w = SPAN / steps
    local thick = math.max(2, 3.4 * u)
    for i = 0, steps - 1 do
        local x0, x1 = -half + i * w, -half + (i + 1) * w
        local a0, a1 = edge(x0) * alpha, edge(x1) * alpha
        ui.draw_rect_gradient(cx + x0 * u, cy + thick, w * u, math.max(1, thick * 0.6), 0, 0, 0, a0 * 0.45, 0, 0, 0, a1 * 0.45, 0)
        local r0, g0, b0 = tint(cap + x0 / DEG)
        local r1, g1, b1 = tint(cap + x1 / DEG)
        ui.draw_rect_gradient(cx + x0 * u, cy, w * u, thick, r0, g0, b0, a0, r1, g1, b1, a1, 0)
    end

    -- a mark every 15 degrees, a letter every 45
    local reach = half / DEG
    for mark = math.ceil((cap - reach) / 15) * 15, cap + reach, 15 do
        local x = (mark - cap) * DEG
        local a = edge(x) * alpha
        local bearing = mark % 360
        local name = NAMES[bearing]
        if a > 0.01 then
            if not name then
                local tw = math.max(1, 1.8 * u)
                ui.draw_rect(cx + x * u - tw / 2 + 1, cy - 16 * u + 1, tw, 12 * u, 0, 0, 0, a * 0.45, 0)
                ui.draw_rect(cx + x * u - tw / 2, cy - 16 * u, tw, 12 * u, 0.80, 0.87, 0.93, a * 0.85, 0)
            else
                local main = bearing % 90 == 0
                local near = smooth(1 - math.abs(x) / (22 * DEG)) -- 1: looking straight at it
                local px = (if main then 44 else 27) * (1 + 0.10 * near) * u
                local y = cy - (if main then 32 else 25) * u
                if bearing == 0 then
                    for i = 22, 1, -1 do -- glow of the north, lighter towards the edge
                        local q = (6 + i * 2.5) * u
                        ui.draw_rect(cx + x * u - q, y - q, q * 2, q * 2, th.a[1], th.a[2], th.a[3], a * 0.042 * (1 - i / 23) ^ 1.3, q)
                    end
                    text(cx + x * u, y, name, px, th.a[1], th.a[2], th.a[3], a, 1)
                else
                    local r, g, b = 0.93, 0.95, 0.98
                    local tr, tg, tb = tint(bearing)
                    text(cx + x * u, y, name, px, r + (tr - r) * near, g + (tg - g) * near, b + (tb - b) * near,
                        a * ((if main then 0.88 else 0.70) + (if main then 0.12 else 0.30) * near), if main then 1 else 0)
                end
            end
        end
    end

    -- marker: where the camera looks
    if marker then
        local y, s, lw = cy + thick + 6 * u, 8 * u, math.max(1.5, 2.6 * u)
        local r, g, b = tint(cap)
        ui.draw_line(cx - s, y + s + 1, cx, y + 1, 0, 0, 0, alpha * 0.5, lw + 1)
        ui.draw_line(cx + s, y + s + 1, cx, y + 1, 0, 0, 0, alpha * 0.5, lw + 1)
        ui.draw_line(cx - s, y + s, cx, y, r, g, b, alpha, lw)
        ui.draw_line(cx + s, y + s, cx, y, r, g, b, alpha, lw)
    end
    local first: number? = nil
    if goal and goal.dist > 5 then
        first = draw_mark(goal, true, cx, cy, u, cap, alpha, nil)
    end
    if way and way.dist > 5 then
        draw_mark(way, false, cx, cy, u, cap, alpha, first)
    end
    if degrees then
        text(cx, cy + (if way or goal then 78 elseif marker then 36 else 22) * u, string.format("%d°", math.floor(cap + 0.5) % 360), 24 * u, 0.93, 0.95, 0.98, alpha * 0.9, 1)
    end
end

local function draw_sliders(sw: number, sh: number, gy: number)
    local ui = vise.ui
    local c = THEMES[theme].a
    local pw, ph = sh * 0.62, sh * 0.27
    local mx = sw * 0.615
    local x0, y0 = mx - pw / 2, if gy > sh * 0.5 then sh * 0.10 else sh * 0.92 - ph
    ui.draw_rect(x0, y0, pw, ph, 0.02, 0.023, 0.03, 0.90, sh * 0.012)
    ui.draw_rect_outline(x0, y0, pw, ph, c[1], c[2], c[3], 0.55, sh * 0.012, math.max(1, sh * 0.0015))
    ui.draw_text_px(mx, y0 + ph * 0.05, T("Place the compass", "Placer la boussole"), ph * 0.125, 1, 1, 1, 1, 2, 1)
    local rows = {
        { T("Left", "Gauche"), T("Right", "Droite"), pos_x / 100, pos_x },
        { T("Down", "Bas"), T("Up", "Haut"), 1 - pos_y / 100, 100 - pos_y },
        { T("Small", "Petit"), T("Large", "Grand"), (size - 40) / 180, size },
    }
    local fs = ph * 0.088
    for i, row in rows do
        local on = adjust == i
        local y = y0 + ph * (0.13 + i * 0.185)
        local bx, bw = x0 + pw * 0.20, pw * 0.52
        local s = if on then 1 else 0.55
        if on then
            ui.draw_rect(x0 + pw * 0.02, y - ph * 0.075, pw * 0.96, ph * 0.15, c[1], c[2], c[3], 0.16, ph * 0.03)
        end
        ui.draw_text_px(bx - pw * 0.025, y - fs * 0.55, row[1] :: string, fs, s, s, s, 1, 0, 2)
        ui.draw_text_px(bx + bw + pw * 0.025, y - fs * 0.55, row[2] :: string, fs, s, s, s, 1, 0, 0)
        ui.draw_text_px(x0 + pw * 0.965, y - fs * 0.55, string.format("%d %%", math.floor((row[4] :: number) + 0.5)), fs, s, s, s, 1, 2, 2)
        local at, h, d = row[3] :: number, ph * 0.034, ph * (if on then 0.095 else 0.07)
        ui.draw_rect(bx, y - h / 2, bw, h, 0.24, 0.26, 0.29, 1, h / 2)
        ui.draw_rect(bx, y - h / 2, math.max(h, bw * at), h, c[1] * s, c[2] * s, c[3] * s, 1, h / 2)
        ui.draw_rect(bx + bw * at - d / 2, y - d / 2, d, d, s, s, s, 1, d / 2)
    end
    ui.draw_text_px(mx, y0 + ph * 0.86, T("Left / Right: adjust     Enter: ", "Gauche / Droite : régler     Entrée : ") .. (if adjust < 3 then T("next slider", "jauge suivante") else T("done", "terminer")) .. T("     Backspace: cancel", "     Retour : annuler"),
        ph * 0.074, 0.74, 0.77, 0.81, 1, 0, 1)
end

local last = vise.time.clock()
local cap: number? = nil -- heading on screen, smoothed
local fade = 0 -- 0: hidden, 1: visible

vise.ui.on_hud(function()
    local now = vise.time.clock()
    local dt = math.clamp(now - last, 0, 0.1)
    last = now
    local halted = paused or now - tick_at > 0.25
    local want = not halted and not hidden and (adjust > 0 or (shown and not aiming))
    fade = math.clamp(fade + (if want then dt / 0.25 else -dt / 0.12), 0, 1)
    if fade <= 0 or not heading then
        cap = nil
        return
    end
    -- shortest way round, so 359 -> 1 does not spin
    local from = cap or heading
    local turn = (heading - from + 180) % 360 - 180
    local at = (from + turn * (1 - math.exp(-dt * 24))) % 360
    cap = at

    local sw, sh = vise.ui.viewport_size()
    if sw <= 0 or sh <= 0 then
        return
    end
    local u = math.min(sh * 0.76 * size / 100 / SPAN, sw * 0.98 / SPAN)
    local up, down = 62 * u, (if show_way or show_goal then (if degrees then 94 else 70) elseif degrees then 52 else 22) * u
    local cx = SPAN / 2 * u + (sw - SPAN * u) * pos_x / 100
    local cy = up + (sh - up - down) * pos_y / 100
    draw_compass(cx, cy, u, at, smooth(fade) * opacity / 100)
    if adjust > 0 then
        draw_sliders(sw, sh, cy)
    end
end)

-- ---------------------------------------------------------------------------
-- Options page in the VISE menu
-- ---------------------------------------------------------------------------
local bridge = MenuBridge.new()
local page = bridge:add_menu("compass_hud", T("Compass", "Boussole"), T("Camera heading at the top of the screen.", "Cap de la caméra en haut de l'écran."))
page:add_toggle("shown", T("Show the compass", "Afficher la boussole"), T("On foot and in vehicles.", "À pied et en véhicule."), shown, function(on)
    shown = on
    changed()
end)
page:add_action("theme", T("Next theme", "Thème suivant"), T("The compass changes on screen right away.", "La boussole change en direct à l'écran."), function()
    theme = theme % #THEMES + 1
    changed()
end)
page:add_action("adjust", T("Place the compass (sliders)", "Placer la boussole (jauges)"), T("Enter opens the left/right, down/up and size sliders. Left / Right to adjust.", "Entrée ouvre les jauges gauche/droite, bas/haut et taille. Gauche / Droite pour régler."), function()
    if adjust == 0 then
        undo = { pos_x, pos_y, size }
    end
    adjust, idle = (adjust + 1) % 4, 0
end)
page:add_action("less", T("More transparent", "Plus transparente"), T("From 20 to 100 %.", "De 20 à 100 %."), function()
    opacity = math.max(20, opacity - 10)
    changed()
end)
page:add_action("more", T("More opaque", "Plus opaque"), T("From 20 to 100 %.", "De 20 à 100 %."), function()
    opacity = math.min(100, opacity + 10)
    changed()
end)
page:add_toggle("marker", T("Centre marker", "Repère central"), T("Small arrow under the line: where you are looking.", "Petite flèche sous la ligne : la direction que tu regardes."), marker, function(on)
    marker = on
    changed()
end)
page:add_toggle("show_way", T("Waypoint", "Repère placé"), T("Purple dot with the distance to the waypoint you set on the map.", "Point violet avec la distance du repère posé sur la carte."), show_way, function(on)
    show_way = on
    changed()
end)
page:add_toggle("show_goal", T("Mission objective (experimental)", "Objectif de mission (expérimental)"), T("Pink diamond, when the mission draws a GPS route. Save the game before the first try.", "Losange rose, quand la mission trace un itinéraire GPS. Sauvegarde avant le premier essai."), show_goal, function(on)
    show_goal = on
    goal_at = nil
    changed()
end)
page:add_toggle("degrees", T("Heading in degrees", "Cap en degrés"), T("Shows the exact heading under the line.", "Affiche le cap exact sous la ligne."), degrees, function(on)
    degrees = on
    changed()
end)
page:add_toggle("aim_hide", T("Hide while aiming or choosing a weapon", "Cacher en visant et au choix d'arme"), T("Fades out while the right mouse button is held or the weapon wheel is open, then comes back.", "S'efface avec le clic droit ou la roue des armes et vêtements, puis revient."), aim_hide, function(on)
    aim_hide = on
    changed()
end)
page:add_toggle("french", "Français", "Reload the script to apply. Recharge le script pour appliquer.", french, function(on)
    french = on
    changed()
end)
page:add_action("reset", T("Reset", "Réinitialiser"), T("Puts back the default place, size and opacity.", "Remet la position, la taille et l'opacité d'origine."), function()
    pos_x, pos_y, size, opacity = 50, 3, 100, 100
    changed()
end)

local shown_labels = ""
local function labels()
    local key = theme .. "/" .. math.floor(opacity)
    if key ~= shown_labels then
        shown_labels = key
        page:set_label("theme", T("Next theme: ", "Thème suivant : ") .. (if french then THEMES[theme].fr else THEMES[theme].name))
        page:set_label("less", string.format(T("More transparent (%d %%)", "Plus transparente (%d %%)"), opacity))
        page:set_label("more", string.format(T("More opaque (%d %%)", "Plus opaque (%d %%)"), opacity))
        bridge:sync()
    end
end
labels()
bridge:sync(true)

poll_menu = function()
    bridge:poll()
    labels()
end

vise.log("compass_hud: loaded")
