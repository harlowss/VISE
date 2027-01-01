-- Realistic dashboard for GTA VI: speedometer, rev counter and turbo gauge on the road, a full
-- flight panel (airspeed, artificial horizon, altimeter, heading, G, gear) in planes and helicopters.
-- 11 car themes, 4 aircraft themes, live previews, free placement, opacity, start-up and shut-down effects.
--
-- Keys (keyboard, all with Ctrl held):
--   Page Up / Page Down : bigger / smaller
--   Arrows              : move
--   Home                : show / hide
--   End                 : next needle colour
--   Delete              : theme picker (keep Ctrl held; Delete or Left / Right to browse, release Ctrl
--                         to apply, Backspace to cancel)
-- Everything is also on its own page: VISE Menu > Extensions & Custom Menus > Dashboard.
--
-- Shapes and text only, except the "Modern" and "Green arc" themes: they use the pictures in
-- scripts/dashboard_hud (copy the folder too). On the external HUD fallback (frame generation active)
-- pictures need VISE 1.2.1; without them these two themes draw a plain dial.
-- Needs scripts/lib/menu_bridge.luau.

local MenuBridge = require("menu_bridge")

-- Two languages; the choice is saved and read when the script loads.
local french = vise.storage.get("french") == true
local function T(english: string, in_french: string): string
    return if french then in_french else english
end

local MAX_KMH, MAX_RPM, RED_RPM = 260, 8000, 6400
local BASE = 0.30 -- diameter of the main dial at 100 %, as a share of the screen height

local COLORS = {
    { name = T("Red", "Rouge"), 1, 0.14, 0.14 },
    { name = "Orange", 1, 0.50, 0.08 },
    { name = T("Blue", "Bleu"), 0.15, 0.60, 1 },
    { name = T("Green", "Vert"), 0.20, 0.95, 0.35 },
    { name = T("Purple", "Violet"), 0.75, 0.30, 1 },
    { name = T("White", "Blanc"), 0.92, 0.95, 1 },
}

local function num(key: string, fallback: number, lo: number, hi: number): number
    local v = vise.storage.get(key)
    return if type(v) == "number" and v == v then math.clamp(v, lo, hi) else fallback
end
local function flag(key: string, fallback: boolean): boolean
    local v = vise.storage.get(key)
    return if type(v) == "boolean" then v else fallback
end

local shown = flag("shown", true)
local show_turbo = flag("show_turbo", true)
local show_rpm = flag("show_rpm", true)
local shift_light = flag("shift_light", true)
local size = num("size", 100, 40, 250) -- %
local op_back = num("op_back", 100, 0, 100) -- % : dial faces and housing
local op_all = num("op_all", 100, 20, 100) -- % : the whole dashboard
-- Position: 0 to 100 % of the free travel (0 = left / top edge, 100 = right / bottom edge).
local pos_x = num("place_x", 97, 0, 100)
local pos_y = num("place_y", 94, 0, 100)
local color = math.floor(num("color", 1, 1, #COLORS))
local THEME_COUNT = 9
local MODERN = 14 -- picture themes, stored after the aircraft ones
local theme = math.floor(num("theme", 1, 1, MODERN + 1))
if theme > THEME_COUNT and theme < MODERN then
    theme = 1
end
local AIR_FIRST, AIR_LAST = 10, 13 -- aircraft themes
local air_theme = math.floor(num("air_theme", AIR_FIRST, AIR_FIRST, AIR_LAST))
local show_air = flag("show_air", true)
local spare = { num("air_x", 50, 0, 100), num("air_y", 97, 0, 100), num("air_size", 100, 40, 250) } -- placement of the mode that is not active
local in_air = false -- true: pos_x, pos_y and size belong to the aircraft panel
local pick_air = false
local flight = { kt = 0, alt = 0, pitch = 0, roll = 0, hdg = 0, vs = 0, g = 1, gear = -1, eng = 0, hp = 1, ground = nil :: number? }
local last_vel: { number }? = nil
local rpm_seen = 2500
local model_seen, model_flies = "", false
local top_kmh = 0 -- top speed of this session
local pick = 0 -- theme shown in the picker (0 = picker closed)
local pick_menu = false -- opened from VISE Menu (otherwise with Ctrl + Delete)
local pick_idle = 0
local adjust = 0 -- slider being set from the menu: 1 left/right, 2 down/up, 3 size (0 = closed)
local adjust_idle, adjust_undo = 0, { 0, 0, 0 }
local moving, held = 0, 0 -- time the slider panel stays up, how long the key has been held

local driving = false
local start_fx = flag("start_fx", true) -- start-up and shut-down effects
local aim_hide = flag("aim_hide", true) -- clears the view while aiming (right mouse button) and in the weapon wheel
local engine_on, seen_veh = false, ""
local off_for = 0 -- how long the engine has been off
local phase, phase_at = "off", 0 -- "off", "open" (starting up), "on", "close" (shutting down)
local replay = false -- play the start-up again
local visible = 0 -- 0: nothing on screen
local speed_kmh, rpm, boost, mode = 0, 0, 0, "N" -- N stopped, D forward, R reverse
local last_kmh, accel = 0, 0
-- Vehicle state behind the warning lights (fuel: 0 to 1, nil when the game does not give it).
local ext = { left = false, right = false, head = 0, brake = false, engine = 1, body = 1, tyre = false, fuel = nil :: number? }
local odo = { total = num("km_total", 0, 0, 1e7), full = 800 } -- full: range of a full tank, estimated then measured
local dirty, save_in = false, 0

local function changed()
    dirty, save_in = true, 1
end
local function save()
    dirty = false
    vise.storage.set("shown", shown)
    vise.storage.set("show_turbo", show_turbo)
    vise.storage.set("show_rpm", show_rpm)
    vise.storage.set("shift_light", shift_light)
    local mine = { pos_x, pos_y, size }
    local car, air = if in_air then spare else mine, if in_air then mine else spare
    vise.storage.set("op_back", op_back)
    vise.storage.set("op_all", op_all)
    vise.storage.set("place_x", car[1])
    vise.storage.set("place_y", car[2])
    vise.storage.set("size", car[3])
    vise.storage.set("air_x", air[1])
    vise.storage.set("air_y", air[2])
    vise.storage.set("air_size", air[3])
    vise.storage.set("air_theme", air_theme)
    vise.storage.set("show_air", show_air)
    vise.storage.set("start_fx", start_fx)
    vise.storage.set("aim_hide", aim_hide)
    vise.storage.set("color", color)
    vise.storage.set("theme", theme)
    vise.storage.set("km_total", odo.total)
end

local function active_theme(): number
    return if in_air then air_theme else theme
end
-- Switches between car and aircraft; each keeps its own place and size.
local function swap_mode()
    local mine = { pos_x, pos_y, size }
    pos_x, pos_y, size = spare[1], spare[2], spare[3]
    spare = mine
    in_air = not in_air
    adjust, moving, pick = 0, 0, 0
end

-- True for a plane or a helicopter (asked once per model).
local function flies(veh: string): boolean
    local ok, model = pcall(vise.native.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    if not ok or type(model) ~= "string" then
        return false
    end
    if model ~= model_seen then
        model_seen = model
        rpm_seen = 2500
        local ok1, plane = pcall(vise.native.call, "VEHICLE::IS_THIS_MODEL_A_PLANE", "u64->b", model)
        local ok2, heli = pcall(vise.native.call, "VEHICLE::IS_THIS_MODEL_A_HELI", "u64->b", model)
        model_flies = (ok1 and plane == true) or (ok2 and heli == true)
    end
    return model_flies
end

local function read_flight(veh: string, dt: number)
    local call = vise.native.call
    local f = flight
    f.kt = speed_kmh / 1.852
    local ok, _, _, z = pcall(call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", veh, true)
    if ok and type(z) == "number" then
        f.alt = z * 3.28084
    end
    -- radians: x pitch, y roll, z heading (0 = north, counter-clockwise)
    local ok_r, rx, ry, rz = pcall(call, "ENTITY::GET_ENTITY_ROTATION", "h,i32->v3", veh, 2)
    if ok_r and type(rx) == "number" and type(ry) == "number" and type(rz) == "number" then
        f.pitch, f.roll, f.hdg = math.deg(rx), math.deg(ry), -math.deg(rz) % 360
    end
    local ok_v, vx, vy, vz = pcall(call, "ENTITY::GET_ENTITY_SPEED_VECTOR", "h,b->v3", veh, false)
    if ok_v and type(vx) == "number" and type(vy) == "number" and type(vz) == "number" and dt > 0 then
        local k = 1 - math.exp(-dt * 4)
        f.vs += (vz * 196.85 - f.vs) * k
        if last_vel then
            local ax, ay, az = (vx - last_vel[1]) / dt, (vy - last_vel[2]) / dt, (vz - last_vel[3]) / dt + 9.81
            local up = if math.cos(math.rad(f.roll)) * az >= 0 or math.abs(f.roll) > 60 then 1 else -1
            f.g += (math.clamp(up * math.sqrt(ax * ax + ay * ay + az * az) / 9.81, -5, 15) - f.g) * k
        end
        last_vel = { vx, vy, vz }
    end
    rpm_seen = math.max(rpm_seen, rpm)
    f.eng += (rpm / rpm_seen - f.eng) * math.min(1, dt * 6)
    local ok_h, hp = pcall(call, "VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", veh)
    if ok_h and type(hp) == "number" then
        f.hp = math.clamp(if hp > 1.5 then hp / 1000 else hp, 0, 1)
    end
    local ok_g, gear = pcall(call, "VEHICLE::GET_LANDING_GEAR_STATE", "h->i32", veh)
    f.gear = if ok_g and type(gear) == "number" then gear else -1
    local ok_a, above = pcall(call, "ENTITY::GET_ENTITY_HEIGHT_ABOVE_GROUND", "h,b->f32", veh, false)
    f.ground = if ok_a and type(above) == "number" and above == above and above >= 0 and above < 20000 then above else nil
end

local read_extras: (string, number) -> ()
do
local sig_veh = ""
local seen_left, seen_right, ext_at = -10, -10, 0
local was_left, was_right = false, false
local km_mark, fuel_ref, fuel_km = odo.total, nil :: number?, 0
local LEFT_LIGHT, RIGHT_LIGHT = 0xE91D4563, 0xF9C8D7FC
local broken_native: { [string]: boolean } = {}
local function ask(veh: string, name: string, abi: string, ...: any): any
    if broken_native[name] then
        return nil
    end
    local ok, v = pcall(vise.native.call, name, abi, veh, ...)
    if not ok then
        broken_native[name] = true
        vise.log("dashboard_hud: " .. name .. " unavailable: " .. tostring(v))
        return nil
    end
    return v
end
local head_seen = -1
function read_extras(veh: string, dt: number)
    local now = vise.time.clock()
    if veh ~= sig_veh then
        sig_veh = veh
        seen_left, seen_right, ext_at = -10, -10, 0
        fuel_ref, fuel_km = nil, 0
    end
    local km = speed_kmh * dt / 3600
    odo.total += km
    fuel_km += km
    if odo.total - km_mark > 1 then
        km_mark = odo.total
        changed()
    end
    if now - ext_at < 0.1 then
        return
    end
    ext_at = now
    local l = ask(veh, "VEHICLE::_GET_LIGHTS_STATE", "h,u32->b", LEFT_LIGHT) == true
    local r = ask(veh, "VEHICLE::_GET_LIGHTS_STATE", "h,u32->b", RIGHT_LIGHT) == true
    if l then
        seen_left = now
        seen_right = if r then now else -10 -- one side lit alone: the other one is really off
    elseif r then
        seen_left, seen_right = -10, now
    end
    -- remember 0.6 s: the game's lamp goes dark between two flashes
    ext.left = now - seen_left < 0.6
    ext.right = now - seen_right < 0.6
    if ext.left ~= was_left or ext.right ~= was_right then
        was_left, was_right = ext.left, ext.right
        vise.log("dashboard_hud: turn signals " .. tostring(was_left) .. " " .. tostring(was_right))
    end
    local head = ask(veh, "VEHICLE::_GET_HEADLIGHT_STATE", "h->u32")
    ext.head = if type(head) == "number" then head else 0
    if ext.head ~= head_seen then
        head_seen = ext.head
        vise.log("dashboard_hud: headlight state " .. tostring(head_seen))
    end
    ext.brake = ask(veh, "VEHICLE::_IS_VEHICLE_HANDBRAKE_ON", "h->b") == true
    ext.tyre = ask(veh, "VEHICLE::_IS_VEHICLE_ANY_TYRE_BURST", "h->b") == true
    local e, b = ask(veh, "VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32"), ask(veh, "VEHICLE::GET_VEHICLE_BODY_HEALTH", "h->f32")
    ext.engine = if type(e) == "number" then e else 1
    ext.body = if type(b) == "number" then b else 1
    local cap, level = buffer.create(16), buffer.create(16)
    ask(veh, "VEHICLE::_GET_VEHICLE_PETROL_CAPACITY_AND_LEVEL", "h,buf,buf->", cap, level)
    local full, left = buffer.readf32(cap, 0), buffer.readf32(level, 0)
    local had = ext.fuel ~= nil
    ext.fuel = if full > 0 and full < 1e5 and left >= 0 and left <= full * 1.01 then math.min(1, left / full) else nil
    if ext.fuel and not had then
        vise.log(string.format("dashboard_hud: fuel %.2f / %.2f", left, full))
    end
    local f = ext.fuel
    if f then
        local ref = fuel_ref
        if not ref or f > ref + 0.001 then -- refuelled, or first reading
            fuel_ref, fuel_km = f, 0
        elseif ref - f > 0.02 and fuel_km > 0.5 then
            odo.full = math.clamp(fuel_km / (ref - f), 5, 5000)
        end
    end
end
end

local function read_vehicle(dt: number): boolean
    if not vise.native.available() then
        return false
    end
    local ok_p, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
    if not ok_p or not vise.native.handle_valid(ped) then
        return false
    end
    local ok_v, veh = pcall(vise.native.call, "PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    if not ok_v or not vise.native.handle_valid(veh) then
        return false
    end
    local ok_e, exists = pcall(vise.native.call, "ENTITY::DOES_ENTITY_EXIST", "h->b", veh)
    if not ok_e or exists ~= true then
        return false
    end
    -- passenger: somebody else is driving
    local ok_w, driver = pcall(vise.native.call, "VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
    if ok_w and vise.native.handle_valid(driver) then
        if driver ~= ped then
            return false
        end
    else
        -- driver seat empty or unknown: use the player's own seat (0 and up: passenger)
        local ok_i, seat = pcall(vise.native.call, "PED::GET_SEAT_PED_IS_USING", "h->i32", ped)
        if ok_i and type(seat) == "number" and seat >= 0 then
            return false
        end
    end
    local ok_s, mps = pcall(vise.native.call, "ENTITY::GET_ENTITY_SPEED", "h->f32", veh)
    if ok_s and type(mps) == "number" and mps == mps then
        speed_kmh = math.max(0, mps * 3.6)
        top_kmh = math.max(top_kmh, speed_kmh)
    end
    -- Misleading name: in GTA VI it returns the engine rpm (-1 when unknown).
    local ok_r, r = pcall(vise.native.call, "VEHICLE::GET_VEHICLE_ENVEFF_SCALE", "h->f32", veh)
    rpm = if ok_r and type(r) == "number" and r == r and r > 0 then r else 0
    local ok_d, _, forward = pcall(vise.native.call, "ENTITY::GET_ENTITY_SPEED_VECTOR", "h,b->v3", veh, true)
    if speed_kmh < 1 then
        mode = "N"
    elseif ok_d and type(forward) == "number" and forward < -0.2 then
        mode = "R"
    else
        mode = "D"
    end

    -- The game exposes no boost pressure: it is simulated from rpm and acceleration.
    if dt > 0 then
        accel += ((speed_kmh - last_kmh) / dt - accel) * (1 - math.exp(-dt * 5))
        last_kmh = speed_kmh
        local target = 0
        if rpm > 300 then
            local load = math.clamp(accel / 12, 0, 1)
            local spool = math.clamp((rpm - 1500) / 3000, 0, 1)
            target = -0.65 + load * (0.75 + 1.75 * spool)
        end
        boost += (target - boost) * (1 - math.exp(-dt * (if target > boost then 3 else 7)))
    end
    -- engine: a new vehicle or an engine start plays the start-up effect
    if veh ~= seen_veh then
        seen_veh, engine_on, off_for = veh, false, 0
    end
    local ok_m, running = pcall(vise.native.call, "VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", veh)
    if not ok_m or running == true then
        engine_on, off_for = true, 0
    else
        off_for += dt
        if off_for > 0.3 then -- ignores very short cuts
            engine_on = false
        end
    end
    local flying = show_air and flies(veh)
    if flying ~= in_air then
        swap_mode()
        last_vel, flight.g, flight.vs = nil, 1, 0
    end
    if flying then
        read_flight(veh, dt)
    end
    read_extras(veh, dt)
    return true
end

-- Moves slowly at first (fine setting), then faster while the key is held.
local function nudge(dx: number, dy: number, grow: number, step: number)
    if dx == 0 and dy == 0 and grow == 0 then
        held = 0
        return
    end
    held += step
    local speed = if held < 0.35 then 6 else math.min(60, 6 + (held - 0.35) * 60)
    pos_x = math.clamp(pos_x + dx * speed * step, 0, 100)
    pos_y = math.clamp(pos_y + dy * speed * step, 0, 100)
    size = math.clamp(size + grow * math.min(60, speed * 2) * step, 40, 250)
    moving = 1.5
    changed()
end

local function axis(minus: string, plus: string, pad_minus: string?, pad_plus: string?): number
    local input = vise.input
    local v = (if input.is_down(plus) then 1 else 0) - (if input.is_down(minus) then 1 else 0)
    if v == 0 and pad_minus and pad_plus then
        v = (if input.pad_is_down(pad_plus) then 1 else 0) - (if input.pad_is_down(pad_minus) then 1 else 0)
    end
    return v
end

-- Sliders opened from the menu: Left / Right changes the value, Enter goes to the next one.
local function adjust_tick(step: number)
    local input = vise.input
    local v = axis("LEFT", "RIGHT", "DPAD_LEFT", "DPAD_RIGHT")
    adjust_idle = if v ~= 0 then 0 else adjust_idle + step
    nudge(if adjust == 1 then v else 0, if adjust == 2 then -v else 0, if adjust == 3 then v else 0, step)
    if input.just_pressed("BACKSPACE") or input.just_pressed("ESC") or input.pad_just_pressed("B") then
        pos_x, pos_y, size = adjust_undo[1], adjust_undo[2], adjust_undo[3]
        adjust, moving = 0, 0
        changed()
    elseif input.just_pressed("UP") or input.just_pressed("DOWN") or input.just_pressed("INSERT") or input.just_pressed("F4")
        or input.pad_just_pressed("DPAD_UP") or input.pad_just_pressed("DPAD_DOWN") or adjust_idle > 30 then
        adjust, moving = 0, 0
    end
end

local CARS, PLANES = { MODERN, MODERN + 1, 1, 2, 3, 4, 5, 6, 7, 8, 9 }, { 10, 11, 12, 13 }
local function pick_step(from: number, by: number): number
    local list = if pick_air then PLANES else CARS
    return list[((table.find(list, from) or 1) - 1 + by) % #list + 1]
end
local function pick_open(air: boolean, menu: boolean)
    pick_air, pick_menu, pick_idle = air, menu, 0
    pick = if air then air_theme else theme
    adjust, moving = 0, 0
end
local function pick_close(accept: boolean)
    if accept and pick > 0 then
        if pick_air then
            air_theme = pick
        else
            theme = pick
        end
        changed()
    end
    pick = 0
end

-- Picker open: browse, apply or cancel.
local function pick_tick(step: number)
    local input = vise.input
    local move = 0
    if input.just_pressed("RIGHT") or input.just_pressed("NUMPAD6") or input.pad_just_pressed("DPAD_RIGHT") then
        move = 1
    elseif input.just_pressed("LEFT") or input.just_pressed("NUMPAD4") or input.pad_just_pressed("DPAD_LEFT") then
        move = -1
    elseif not pick_menu and input.just_pressed("DELETE") then
        move = 1
    end
    if move ~= 0 then
        pick = pick_step(pick, move)
        pick_idle = 0
    end
    pick_idle += step
    if input.just_pressed("BACKSPACE") or input.just_pressed("ESC") then
        pick_close(false)
    elseif pick_menu then
        -- Enter comes back through the menu; leaving the row or the menu cancels
        if input.just_pressed("UP") or input.just_pressed("DOWN") or input.just_pressed("INSERT") or input.just_pressed("F4")
            or input.pad_just_pressed("DPAD_UP") or input.pad_just_pressed("DPAD_DOWN") or input.pad_just_pressed("B")
            or pick_idle > 30 then
            pick_close(false)
        end
    elseif not input.is_down("CTRL") then
        pick_close(true)
    end
end

local poll_menu: () -> () = function() end

local aiming = false
local aim_fade = 0 -- 1: hidden
local paused = false
local tick_at = vise.time.clock() -- ticks can stop in the pause menu while the HUD is still drawn
local frame_seen, frame_at = -1, 0

-- The game's frame counter stands still in the pause menu; scripts go on.
local function read_pause()
    local now = vise.time.clock()
    local ok, count = pcall(vise.native.call, "MISC::GET_FRAME_COUNT", "->i32")
    if not ok or type(count) ~= "number" or count ~= frame_seen then
        frame_seen, frame_at = if ok and type(count) == "number" then count else -1, now
    end
    paused = now - frame_at > 0.15
end

local wheel = false
local timer_seen, timer_at = -1, 0

-- The weapon / outfit wheel slows the game to a tenth, whatever key opens it.
local function read_wheel()
    local now = vise.time.clock()
    local ok, ms = pcall(vise.native.call, "MISC::GET_GAME_TIMER", "->i32")
    if not ok or type(ms) ~= "number" then
        wheel = false
        return
    end
    local real = (now - timer_at) * 1000
    if timer_seen >= 0 and real < 120 then
        return
    end
    local rate = if timer_seen >= 0 then (ms - timer_seen) / real else 1
    wheel = rate < 0.2 -- 0 in the pause menu
    timer_seen, timer_at = ms, now
end

-- Auto-drive or cinematic camera: get out of the way. Held for one second between two shots.
local auto_at = -10
local function read_auto(): boolean
    local now = vise.time.clock()
    if vise.native.available() then
        local ok_a, auto = pcall(vise.native.call, "PLAYER::_IS_PLAYER_IN_VEHICLE_USING_AUTO_DRIVE", "->b")
        local ok_c, cinema = pcall(vise.native.call, "CAMERA::IS_CINEMATIC_CAM_RENDERING", "->b")
        if (ok_a and auto == true) or (ok_c and cinema == true) then
            auto_at = now
        end
    end
    return now - auto_at < 1
end

-- Repair shop, garage: vehicle standing still inside an interior. Back as soon as it moves (tunnel, car park).
local still_at = vise.time.clock()
local room_at, indoors = 0, false
local function read_shop(): boolean
    local now = vise.time.clock()
    if not driving or speed_kmh > 4 then
        still_at = now
        return false
    end
    if now - room_at > 0.5 and vise.native.available() then
        room_at = now
        indoors = false
        local ok_p, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
        if ok_p and vise.native.handle_valid(ped) then
            local ok_i, room = pcall(vise.native.call, "INTERIOR::GET_INTERIOR_FROM_ENTITY", "h->i32", ped)
            indoors = ok_i and type(room) == "number" and room > 0
        end
    end
    return indoors and now - still_at > 0.7
end

-- Phone open or call in progress. (phone.messages() stalls the game for 20 ms: not here.)
local phone_poll, phone_at = 0, -10
local function read_phone(): boolean
    local now = vise.time.clock()
    if now - phone_poll > 0.2 then
        phone_poll = now
        local ok_o, open = pcall(function()
            return vise.gameui.phone.is_open()
        end)
        local ok_c, call = pcall(function()
            return vise.gameui.phone.call_state()
        end)
        if (ok_o and open == true) or (ok_c and type(call) == "table" and ((call :: any).screen_registered == true or (call :: any).is_on_call == true)) then
            phone_at = now
        end
    end
    return now - phone_at < 0.5
end

vise.on_tick(function(dt: number)
    tick_at = vise.time.clock()
    poll_menu()
    read_pause()
    read_wheel()
    local shop, phone = read_shop(), read_phone()
    aiming = shop or phone or read_auto() or aim_hide and (wheel or vise.input.is_down("RMB"))
    local step = if dt > 0 and dt < 0.25 then dt else 0
    local was = driving
    driving = read_vehicle(step)
    if not driving then
        speed_kmh, rpm, boost, mode, accel, last_kmh = 0, 0, 0, "N", 0, 0
        seen_veh, engine_on = "", false
        if in_air and visible <= 0 then -- wait for the shut-down effect
            swap_mode()
        end
    elseif not was then
        last_kmh, accel = speed_kmh, 0
    end

    if pick > 0 then
        pick_tick(step)
    elseif adjust > 0 then
        adjust_tick(step)
    elseif vise.input.is_down("CTRL") then
        if vise.input.just_pressed("HOME") then
            shown = not shown
            changed()
        end
        if vise.input.just_pressed("DELETE") then
            pick_open(in_air, false)
            pick = pick_step(pick, 1)
        end
        if vise.input.just_pressed("END") then
            color = color % #COLORS + 1
            changed()
        end
        nudge(axis("LEFT", "RIGHT"), axis("UP", "DOWN"), axis("PAGEDOWN", "PAGEUP"), step)
    else
        held = 0
    end
    moving = math.max(0, moving - step)

    if dirty then
        save_in -= step
        if save_in <= 0 then
            save()
        end
    end
end)

-- ---------------------------------------------------------------------------
-- Drawing. Units: 1024 = diameter of the main dial, origin = its centre.
-- The static part is recorded once, then only placed and scaled.
-- ---------------------------------------------------------------------------
local ox, oy, u = 0, 0, 1
local ops: { any } = {}
local recording = false
local back = false -- true: the shape being recorded belongs to the background
local a_back, a_all = 1, 1

local shift = 0 -- vertical offset (turbo gauge of the European themes)
local clear = false -- see-through version (no overlapping shapes)

local function line(x1: number, y1: number, x2: number, y2: number, w: number, r: number, g: number, b: number, a: number?)
    if recording then
        table.insert(ops, { 1, x1, y1 + shift, x2, y2 + shift, w, r, g, b, a or 1, back })
    else
        vise.ui.draw_line(ox + x1 * u, oy + (y1 + shift) * u, ox + x2 * u, oy + (y2 + shift) * u, r, g, b, (a or 1) * a_all, math.max(1, w * u))
    end
end
local function rect(x: number, y: number, w: number, h: number, r: number, g: number, b: number, a: number?, round: number?)
    if recording then
        table.insert(ops, { 2, x, y + shift, w, h, round or 0, r, g, b, a or 1, back })
    else
        vise.ui.draw_rect(ox + x * u, oy + (y + shift) * u, w * u, h * u, r, g, b, (a or 1) * a_all, (round or 0) * u)
    end
end
local function disc(x: number, y: number, rad: number, r: number, g: number, b: number, a: number?)
    rect(x - rad, y - rad, rad * 2, rad * 2, r, g, b, a, rad)
end
-- Ring in one stroke, so no joints show when it is see-through.
local function ring(x: number, y: number, rad: number, w: number, r: number, g: number, b: number, a: number?)
    if recording then
        table.insert(ops, { 4, x, y + shift, rad, w, 0, r, g, b, a or 1, back })
    else
        local q = rad * u
        vise.ui.draw_rect_outline(ox + x * u - q, oy + (y + shift) * u - q, q * 2, q * 2, r, g, b, (a or 1) * a_all, q, w * u)
    end
end
-- Text centred on (x, y); cap = height of the capitals.
local function label(x: number, y: number, text: string, cap: number, r: number, g: number, b: number, weight: number)
    table.insert(ops, { 3, x, y + shift, text, cap / 0.526, weight, r, g, b, 1, false })
end
local function arc(cx: number, cy: number, rad: number, d0: number, d1: number, w: number, r: number, g: number, b: number, a: number?)
    local n = math.max(2, math.ceil(math.abs(d1 - d0) / 5))
    local px, py = cx + math.cos(math.rad(d0)) * rad, cy + math.sin(math.rad(d0)) * rad
    for i = 1, n do
        local t = math.rad(d0 + (d1 - d0) * i / n)
        local x, y = cx + math.cos(t) * rad, cy + math.sin(t) * rad
        line(px, py, x, y, w, r, g, b, a)
        px, py = x, y
    end
end
local function tick(cx: number, cy: number, deg: number, r0: number, r1: number, w: number, r: number, g: number, b: number)
    local c, s = math.cos(math.rad(deg)), math.sin(math.rad(deg))
    line(cx + c * r0, cy + s * r0, cx + c * r1, cy + s * r1, w, r, g, b)
end
-- Metal ring: the shade changes with the angle, like a reflection.
local function steel(cx: number, cy: number, rad: number, w: number)
    local n = 120
    for i = 0, n - 1 do
        local d0 = i * 360 / n
        local a = math.rad(d0 + 180 / n)
        local v = 0.37 + 0.13 * math.cos(a + 2.2) + 0.09 * math.cos(2 * a + 0.9)
        local p, q = math.rad(d0 - 0.7), math.rad(d0 + 360 / n + 0.7)
        line(cx + math.cos(p) * rad, cy + math.sin(p) * rad, cx + math.cos(q) * rad, cy + math.sin(q) * rad,
            w, v, v * 1.03, v * 1.06)
    end
end
local function face(cx: number, cy: number, rad: number)
    for i = 0, 7 do
        local v = 0.036 + 0.006 * i
        disc(cx, cy - rad * 0.028 * i, rad * (1 - i * 0.11), v, v * 1.17, v * 1.3)
    end
end
-- Fills a shape between two edges, slice by slice.
local function fill(y0: number, y1: number, step: number, left: (number) -> number, right: (number) -> number, shade: (number) -> (number, number, number))
    local y = y0
    while y < y1 do
        local h = math.min(step, y1 - y)
        local m = y + h / 2
        local a, b = left(m), right(m)
        if b > a then
            local r, g, bl = shade((m - y0) / (y1 - y0))
            rect(a, y, b - a, if clear then h else h + 0.6, r, g, bl)
        end
        y += step
    end
end
local function path(points: { number }, w: number, r: number, g: number, b: number)
    for i = 1, #points - 3, 2 do
        line(points[i], points[i + 1], points[i + 2], points[i + 3], w, r, g, b)
    end
end

local TX = -775 -- centre of the turbo gauge

local function chord(rad: number, y: number): number
    return math.sqrt(math.max(0, rad * rad - y * y))
end

-- See-through version: a dial made of rings side by side, nothing overlaps.
local function clear_dial(cx: number, rad: number, inner: number, band: number, glass: number, th: any?)
    local metal = if th then th.metal else { 0.39, 0.405, 0.42 }
    local bc = if th then th.band else { 0.17, 0.185, 0.195 }
    local gc = if th then th.glass else { 0.05, 0.058, 0.065 }
    local k = rad / 508
    local out = rad - 9 * k
    ring(cx, 0, (out + rad) / 2, rad - out + 1, 0.10, 0.115, 0.125)
    ring(cx, 0, (out + inner) / 2, out - inner, metal[1], metal[2], metal[3])
    local n = 60 -- light sheen on the metal
    for i = 0, n - 1 do
        local a0, a1 = i * 2 * math.pi / n, (i + 1) * 2 * math.pi / n
        local m = (a0 + a1) / 2
        local v = 0.13 * math.cos(m + 2.2) + 0.09 * math.cos(2 * m + 0.9)
        local c = if v > 0 then 1 else 0
        local q = (out + inner) / 2
        line(cx + math.cos(a0) * q, math.sin(a0) * q, cx + math.cos(a1) * q, math.sin(a1) * q, out - inner - 2, c, c, c, math.abs(v))
    end
    ring(cx, 0, (inner + band) / 2, inner - band, 0.11, 0.12, 0.13)
    back = true
    ring(cx, 0, (band + glass) / 2, band - glass, bc[1], bc[2], bc[3])
    disc(cx, 0, glass, gc[1], gc[2], gc[3])
    back = false
end

local function build_turbo()
    -- bridge between the two dials
    local function half(x: number): number
        local t = math.clamp((x + 560) / 190, 0, 1)
        return 176 + 190 * t * t
    end
    if clear then
        back = true
        local x = -640
        while x < -400 do
            local h = half(x + 2)
            local low = math.max(chord(290, x + 2 - TX), chord(508, x + 2))
            if h > low then
                rect(x, -h, 4, h - low, 0.20, 0.215, 0.23)
                rect(x, low, 4, h - low, 0.20, 0.215, 0.23)
            end
            x += 4
        end
        back = false
    end
    local x = -640
    local top, bottom = {}, {}
    while x < -400 and (x < -500 or half(x) > math.sqrt(508 * 508 - x * x) - 30) do
        local h = half(x + 2)
        if not clear then
            rect(x, -h, 4.6, h * 2, 0.10, 0.115, 0.125)
            rect(x, -h + 9, 4.6, h * 2 - 18, 0.20, 0.215, 0.23)
        end
        if not clear or h > math.max(chord(290, x + 2 - TX), chord(508, x + 2)) then
            table.insert(top, x + 2)
            table.insert(top, -h + 1)
            table.insert(bottom, x + 2)
            table.insert(bottom, h - 1)
        end
        x += 4
    end
    for _, side in { top, bottom } do
        path(side, 6, 0.10, 0.115, 0.125)
        local inner = table.clone(side)
        for i = 2, #inner, 2 do
            inner[i] += if side == top then 7 else -7
        end
        path(inner, 6, 0.38, 0.40, 0.415)
    end
    if clear then
        clear_dial(TX, 290, 260, 240, 200)
    else
        disc(TX, 0, 290, 0.10, 0.115, 0.125)
        steel(TX, 0, 272, 25)
    end
    ring(TX, 0, 283, 2.5, 0.60, 0.63, 0.65)
    ring(TX, 0, 260, 4, 0.50, 0.53, 0.55)
    if not clear then
        disc(TX, 0, 258, 0.105, 0.115, 0.125)
        disc(TX, 0, 240, 0.17, 0.185, 0.195)
    end
    back = true
    arc(TX, 0, 218, 0, 45, 34, 0.36, 0.05, 0.06)
    if not clear then
        face(TX, 0, 200)
    end
    back = false
    arc(TX, 0, 234, 90, 360, 4, 0.80, 0.82, 0.83)
    arc(TX, 0, 234, 0, 45, 5, 0.91, 0.18, 0.18)
    arc(TX, 0, 201, 0, 45, 4, 0.91, 0.18, 0.18)
    for k = 0, 35 do
        local v = -1 + k * 0.1
        local major = k % 5 == 0
        local w = if major then 7 else 3
        local r0, r1 = if major then 200 else 214, if major then 236 else 228
        if v > 1.99 then
            tick(TX, 0, 180 + 90 * v, r0, r1, w, 0.91, 0.18, 0.18)
        else
            local c = if major then 0.82 else 0.62
            tick(TX, 0, 180 + 90 * v, r0, r1, w, c, c, c)
        end
        if major then
            local a = math.rad(180 + 90 * v)
            label(TX + math.cos(a) * 166, math.sin(a) * 166, if math.abs(v) < 0.01 then "0" else string.format("%.1f", v),
                25, 0.95, 0.96, 0.97, 2)
        end
    end
    label(TX, -94, "TURBO", 22, 0.82, 0.84, 0.86, 2)
    label(TX, 88, "BAR", 18, 0.52, 0.55, 0.57, 0)
end

local function rpm_angle(v: number): number
    return 24 - 46 * v / 8
end

local function build_rpm()
    -- housing: curved right edge, rounded corners
    local function edge(rad: number, h: number): (number) -> number
        return function(y: number): number
            local k = math.max(0, math.abs(y) - (h - 46)) / 46
            return chord(rad, y) - 46 * (1 - math.sqrt(math.max(0, 1 - k * k)))
        end
    end
    local function start(_: number): number
        return 300
    end
    if not clear then
        fill(-388, 388, 6, start, edge(774, 388), function() return 0.10, 0.115, 0.125 end)
        fill(-381, 381, 6, start, edge(767, 381), function(t)
            local v = 0.42 - 0.16 * math.sin(t * math.pi)
            return v, v * 1.03, v * 1.06
        end)
        fill(-374, 374, 6, start, edge(759, 374), function(t)
            local v = 0.30 - 0.10 * math.sin(t * math.pi)
            return v, v * 1.04, v * 1.08
        end)
    end
    -- smooth outline of an edge
    local function outline(f: (number) -> number, h: number, w: number, r: number, g: number, b: number, close_x: number?)
        local pts = {}
        if close_x then
            table.insert(pts, close_x)
            table.insert(pts, -h)
        end
        for i = 0, 60 do
            local y = -h * math.cos(i * math.pi / 60) -- points closer together in the corners
            table.insert(pts, f(y))
            table.insert(pts, y)
        end
        if close_x then
            table.insert(pts, close_x)
            table.insert(pts, h)
        end
        path(pts, w, r, g, b)
    end
    outline(edge(760, 375), 375, 6, 0.42, 0.44, 0.46, 350)
    outline(edge(771, 385), 385, 7, 0.10, 0.115, 0.125, 336)
    -- glass
    local function win(d: number, r: number, g: number, b: number)
        local h = 340 + d
        local right = edge(726 + d, h)
        fill(-h, h, 6, function(y)
            local k = math.max(0, math.abs(y) - (h - 26)) / 26
            return chord(540 - d, y) + 24 * (1 - math.sqrt(math.max(0, 1 - k * k)))
        end, right, function() return r, g, b end)
    end
    local function win_left(y: number): number
        local k = math.max(0, math.abs(y) - 316) / 26
        return chord(538, y) + 24 * (1 - math.sqrt(math.max(0, 1 - k * k)))
    end
    if clear then
        local outer, right = edge(774, 388), edge(728, 342)
        local function main(y: number): number
            return chord(507, y)
        end
        local function steel_plate() return 0.23, 0.24, 0.25 end
        back = true
        fill(-388, -342, 4, main, outer, steel_plate)
        fill(-342, 342, 4, main, win_left, steel_plate)
        fill(-342, 342, 4, win_left, right, function() return 0.05, 0.06, 0.067 end)
        fill(-342, 342, 4, right, outer, steel_plate)
        fill(342, 388, 4, main, outer, steel_plate)
        back = false
    else
        win(12, 0.10, 0.11, 0.12)
        win(6, 0.40, 0.43, 0.45)
        win(2, 0.05, 0.06, 0.067)
    end
    outline(edge(730, 344), 344, 6, 0.40, 0.43, 0.45)
    outline(win_left, 342, 6, 0.40, 0.43, 0.45)
    local xl, xr = win_left(342), edge(730, 344)(344)
    line(xl, -343, xr, -343, 6, 0.40, 0.43, 0.45)
    line(xl, 343, xr, 343, 6, 0.40, 0.43, 0.45)

    arc(0, 0, 697, rpm_angle(6), rpm_angle(8), 15, 0.50, 0.07, 0.08)
    arc(0, 0, 708, rpm_angle(0), rpm_angle(6), 4, 0.80, 0.82, 0.83)
    arc(0, 0, 708, rpm_angle(6), rpm_angle(8), 5, 0.91, 0.18, 0.18)
    for k = 0, 16 do
        local v = k / 2
        local major = k % 2 == 0
        local a = rpm_angle(v)
        local r0, w = if major then 686 else 694, if major then 6 else 3
        if v > 6 then
            tick(0, 0, a, r0, 710, w, 0.91, 0.18, 0.18)
        else
            tick(0, 0, a, r0, 710, w, 0.80, 0.82, 0.83)
        end
        if major then
            label(math.cos(math.rad(a)) * 663, math.sin(math.rad(a)) * 663, tostring(k // 2), 25, 0.95, 0.96, 0.97, 2)
        end
    end
    label(560, -306, "RPM", 23, 0.86, 0.88, 0.90, 2)
    label(560, -276, "x1000", 17, 0.55, 0.58, 0.60, 0)
end

local function build_main()
    if clear then
        clear_dial(0, 508, 466, 445, 392)
    else
        disc(0, 0, 508, 0.10, 0.115, 0.125)
        steel(0, 0, 484, 35)
    end
    ring(0, 0, 497, 3, 0.60, 0.63, 0.65)
    ring(0, 0, 468, 5, 0.52, 0.55, 0.57)
    if not clear then
        disc(0, 0, 465, 0.17, 0.185, 0.195)
        disc(0, 0, 459, 0.11, 0.12, 0.13)
        disc(0, 0, 445, 0.17, 0.185, 0.195)
    end
    for q = 0, 7 do
        tick(0, 0, q * 45, 466, 480, 5, 0.03, 0.035, 0.04)
    end
    local function angle(v: number): number
        return 135 + 270 * v / MAX_KMH
    end
    back = true
    arc(0, 0, 415, angle(220), angle(260), 46, 0.34, 0.05, 0.06)
    if not clear then
        face(0, 0, 392)
    end
    back = false
    arc(0, 0, 441, angle(0), angle(220), 5, 0.80, 0.82, 0.83)
    arc(0, 0, 441, angle(220), angle(260), 6, 0.91, 0.18, 0.18)
    arc(0, 0, 394, angle(220), angle(260), 5, 0.91, 0.18, 0.18)
    for v = 0, 260, 5 do
        local major, mid = v % 20 == 0, v % 10 == 0
        local r0 = if major then 392 elseif mid then 414 else 420
        local w = if major then 9 elseif mid then 4 else 3
        if v >= 220 then
            tick(0, 0, angle(v), r0, if major then 443 else 432, w, 0.91, 0.18, 0.18)
        else
            local c = if mid then 0.81 else 0.56
            tick(0, 0, angle(v), r0, if major then 443 else 432, w, c, c, c)
        end
        if major then
            local a, rad = math.rad(angle(v)), if v < 100 then 350 else 334
            label(math.cos(a) * rad, math.sin(a) * rad, tostring(v), 38, 0.95, 0.96, 0.97, 2)
        end
    end
    arc(0, 0, 236, 132, 408, 4, 0.32, 0.34, 0.36)

    -- digital display
    local function bottom(y: number): number -- half width
        if y < 356 then
            return 164 + (y - 266) * 0.82
        end
        return math.sqrt(math.max(0, 448 * 448 - y * y)) * 0.88
    end
    back = true
    fill(266, 440, 5, function(y) return -bottom(y) end, bottom, function(t)
        return 0.043 - 0.015 * t, 0.083 + 0.042 * t, 0.106 + 0.062 * t
    end)
    back = false
    local border = { -164, 266, 164, 266 }
    for y = 280, 440, 10 do
        table.insert(border, bottom(y))
        table.insert(border, y)
    end
    for y = 440, 280, -10 do
        table.insert(border, -bottom(y))
        table.insert(border, y)
    end
    table.insert(border, -164)
    table.insert(border, 266)
    path(border, 5, 0.33, 0.36, 0.38)
    path({ 98, 280, 160, 280, 194, 326, 194, 340, 110, 340, 94, 324, 94, 284, 98, 280 }, 3, 0.33, 0.38, 0.40)
    label(124, 374, "km/h", 25, 0.62, 0.70, 0.73, 0)
end

local cut_top, cut_bottom = -math.huge, math.huge -- visible band (effects), in units
-- Picture from scripts/dashboard_hud. x, y: top left corner.
local pic_state = 0 -- 0 unknown, 1 drawn, -1 refused
local function pic(name: string, x: number, y: number, w: number, h: number, c: { number }, a: number)
    local ok, drawn = pcall(vise.ui.draw_image, "dashboard_hud/" .. name .. ".png", ox + x * u, oy + y * u, w * u, h * u, c[1], c[2], c[3], a)
    local state = if ok and drawn == true then 1 else -1
    if string.sub(name, -5) == "marks" and state ~= pic_state then
        pic_state = state
        vise.log("dashboard_hud: pictures " .. (if state == 1 then "drawn" else "refused " .. tostring(drawn)))
    end
end
local function draw_static()
    local ui = vise.ui
    for _, o in ipairs(ops) do
        local kind = o[1]
        if cut_top > -9999 then
            local y0, y1
            if kind == 1 then
                y0, y1 = math.min(o[3], o[5]) - o[6], math.max(o[3], o[5]) + o[6]
            elseif kind == 2 then
                y0, y1 = o[3], o[3] + o[5]
            elseif kind == 4 then
                y0, y1 = o[3] - o[4] - o[5], o[3] + o[4] + o[5]
            elseif kind == 5 then
                y0, y1 = o[3], o[3] + o[6]
            else
                y0, y1 = o[3] - o[5], o[3] + o[5]
            end
            if y1 < cut_top or y0 > cut_bottom then
                continue
            end
        end
        local a = o[10] * (if o[11] then a_back else a_all)
        if a <= 0 then
            continue
        end
        if kind == 1 then
            ui.draw_line(ox + o[2] * u, oy + o[3] * u, ox + o[4] * u, oy + o[5] * u, o[7], o[8], o[9], a, math.max(1, o[6] * u))
        elseif kind == 2 then
            ui.draw_rect(ox + o[2] * u, oy + o[3] * u, o[4] * u, o[5] * u, o[7], o[8], o[9], a, o[6] * u)
        elseif kind == 4 then
            local q = o[4] * u
            ui.draw_rect_outline(ox + o[2] * u - q, oy + o[3] * u - q, q * 2, q * 2, o[7], o[8], o[9], a, q, o[5] * u)
        elseif kind == 5 then
            pic(o[4], o[2], o[3], o[5], o[6], { 1, 1, 1 }, a)
        else
            local px = o[5] * u
            ui.draw_text_px(ox + o[2] * u, oy + o[3] * u - px * 0.548, o[4], px, o[7], o[8], o[9], a, o[6], 1)
        end
    end
end

-- 7-segment digits: top, top right, bottom right, bottom, bottom left, top left, middle.
local SEG = {
    ["0"] = "1111110", ["1"] = "0110000", ["2"] = "1101101", ["3"] = "1111001", ["4"] = "0110011",
    ["5"] = "1011011", ["6"] = "1011111", ["7"] = "1110000", ["8"] = "1111111", ["9"] = "1111011",
    ["N"] = "0010101", ["D"] = "0111101", ["R"] = "0000101", [" "] = "0000000",
}
local LINES = { { 0, 0, 1, 0 }, { 1, 0, 1, 1 }, { 1, 1, 1, 2 }, { 0, 2, 1, 2 }, { 0, 1, 0, 2 }, { 0, 0, 0, 1 }, { 0, 1, 1, 1 } }

local function digit(char: string, x: number, y: number, w: number, h: number)
    local on = SEG[char] or SEG[" "]
    local th = w * 0.17
    local gap = th * 0.65
    for i, l in ipairs(LINES) do
        local x1, y1, x2, y2 = x + l[1] * w, y + l[2] * h / 2, x + l[3] * w, y + l[4] * h / 2
        if l[2] == l[4] then
            x1 += gap
            x2 -= gap
        else
            y1 += gap
            y2 -= gap
        end
        if string.sub(on, i, i) == "1" then
            line(x1, y1, x2, y2, th * 2.1, 0.45, 0.85, 1, 0.22) -- halo
            line(x1, y1, x2, y2, th, 0.88, 0.98, 1)
        else
            line(x1, y1, x2, y2, th, 0.45, 0.60, 0.66, 0.13)
        end
    end
end

-- Tapered, glowing needle.
local function needle(cx: number, deg: number, from: number, to: number, thick: number)
    local c = COLORS[color]
    local ux, uy = math.cos(math.rad(deg)), math.sin(math.rad(deg))
    local function seg(s: number, e: number, w: number, r: number, g: number, b: number, a: number)
        line(cx + ux * s, uy * s, cx + ux * e, uy * e, w, r, g, b, a)
    end
    for i = 1, 4 do
        seg(from, to, thick * (0.7 + i * 0.35), c[1], c[2], c[3], 0.08) -- glow
    end
    local step = (to - from) / 10
    for i = 0, 9 do
        seg(from + step * i, from + step * (i + 1) + 1, thick * (1 - 0.07 * i), c[1], c[2], c[3], 1)
    end
    seg(from, from + (to - from) * 0.95, thick * 0.27, c[1] * 0.4 + 0.6, c[2] * 0.4 + 0.6, c[3] * 0.4 + 0.6, 0.9)
end

local function hub(cx: number, k: number)
    local c = COLORS[color]
    for i = 0, 7 do
        ring(cx, 0, (88 + i * 4.5) * k, 5 * k, c[1], c[2], c[3], 0.46 * (1 - i / 8) ^ 1.4) -- glow
    end
    ring(cx, 0, 83 * k, 7 * k, 0.33, 0.35, 0.365)
    ring(cx, 0, 75 * k, 10 * k, 0.17, 0.18, 0.19)
    ring(cx, 0, 66 * k, 9 * k, 0.10, 0.11, 0.12)
    ring(cx, 0, 59.5 * k, 5 * k, 0.012, 0.014, 0.017)
    disc(cx, 0, 57.5 * k, 0.095, 0.105, 0.115)
end

-- Rev bar: blue, then yellow, then red.
local BARS = 34
local function rpm_bar(value: number, blink: boolean)
    for i = 0, BARS - 1 do
        local t = (i + 0.5) / BARS
        local r, g, b
        if t < 0.45 then
            local k = t / 0.45
            r, g, b = 0.20 + 0.45 * k, 0.88 + 0.07 * k, 1 - 0.25 * k
        elseif t < 0.75 then
            local k = (t - 0.45) / 0.30
            r, g, b = 0.65 + 0.35 * k, 0.95 - 0.15 * k, 0.75 - 0.45 * k
        else
            r, g, b = 1, 0.20, 0.16
        end
        local lit = value * BARS > i + 0.25
        if blink then
            lit, r, g, b = true, 1, 0.15, 0.12
        end
        local a = math.rad(24 - 46 * t)
        local ux, uy = math.cos(a), math.sin(a)
        if lit then
            line(ux * 578, uy * 578, ux * 636, uy * 636, 20, r, g, b, 0.16)
        end
        line(ux * 578, uy * 578, ux * 636, uy * 636, 9.5, r, g, b, if lit then 1 else 0.20)
    end
end

-- ---------------------------------------------------------------------------
-- Themes (1 = classic, drawn above)
-- ---------------------------------------------------------------------------
local WX = -742 -- centre of the turbo gauge in the themes
local EX, EY = -690, 205 -- and in the European themes

local function mix(a: { number }, b: { number }, t: number): (number, number, number)
    t = math.clamp(t, 0, 1)
    return a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t
end

local CYAN, ORANGE, MAGENTA = { 0.25, 0.88, 1 }, { 1, 0.45, 0.15 }, { 1, 0.28, 0.86 }
local WHITE, YELLOW, RED = { 0.95, 0.96, 0.98 }, { 1, 0.80, 0.12 }, { 0.95, 0.16, 0.14 }

-- Right side of the housing, from the top (the left side is its mirror).
local ANGULAR = { 300, -396, 418, -440, 1018, -205, 1046, -168, 952, 296, 926, 316, 400, 474, 300, 400 }
local SMOOTH = { 300, -396, 390, -372, 900, -236, 1010, -150, 1024, 0, 990, 190, 880, 320, 390, 424, 300, 400 }

-- European housing: turbo gauge lower left, rev panel on the right.
local EURO_LEFT = { -360, -340, -470, -266, -640, -156, -700, -64, -740, 40, -690, 205, -640, 426, -420, 426, -300, 396 }
local EURO_RIGHT = { 300, -396, 380, -384, 800, -300, 872, -236, 896, -50, 868, 330, 800, 410, 420, 426, 300, 396 }

local function euro_bar(low: { number }, high: { number }): (number) -> (number, number, number)
    return function(t: number)
        if t > 0.75 then
            return RED[1], RED[2], RED[3]
        end
        return mix(low, high, t / 0.6)
    end
end
local function plain(r: number, g: number, b: number): (number) -> (number, number, number)
    return function(_: number) return r, g, b end
end

local THEMES: { any } = {
    { name = T("Classic", "Classique") },
    {
        name = T("Telemetry", "GTA 6 télémétrie"),
        data = true,
        shape = ANGULAR,
        plate = { 0.105, 0.115, 0.13 },
        edges = { { 14, 0.05, 0.055, 0.065 }, { 5, 0.36, 0.40, 0.45 } },
        metal = { 0.27, 0.30, 0.33 },
        glass = { 0.035, 0.05, 0.065 },
        band = { 0.07, 0.09, 0.11 },
        tick = function(v: number) return mix(CYAN, ORANGE, (v - 0.62) / 0.16) end,
        text = function(_: number) return 0.95, 0.96, 0.98 end,
        inner = { CYAN, ORANGE },
        glow = 0.16,
        bar = function(t: number) return mix({ 0.20, 0.60, 1 }, ORANGE, (t - 0.35) / 0.4) end,
        digits = { 0.80, 0.95, 1 },
        gear = { 0.80, 0.95, 1 },
        panel = { 0.06, 0.10, 0.13 },
    },
    {
        name = "Manga JDM",
        shape = SMOOTH,
        plate = { 0.10, 0.10, 0.105 },
        edges = { { 30, 0.05, 0.05, 0.05 }, { 21, 0.74, 0.75, 0.76 }, { 7, 0.93, 0.94, 0.95 } },
        metal = { 0.68, 0.69, 0.70 },
        glass = { 0.045, 0.045, 0.045 },
        band = { 0.075, 0.075, 0.075 },
        tick = function(v: number) return mix(YELLOW, RED, if v > 0.80 then 1 else 0) end,
        text = function(_: number) return 1, 1, 1 end,
        inner_ticks = YELLOW,
        bar = function(t: number) return mix(RED, YELLOW, (t - 0.12) / 0.4) end,
        digits = { 1, 1, 1 },
        gear = { 0.86, 0.10, 0.08 },
        gear_box = { 1, 0.80, 0.12 },
        streaks = true,
    },
    {
        name = T("Minimal hypercar", "Hypercar minimaliste"),
        shape = SMOOTH,
        plate = { 0.13, 0.135, 0.14 },
        edges = { { 14, 0.06, 0.06, 0.065 }, { 6, 0.50, 0.51, 0.52 } },
        metal = { 0.42, 0.43, 0.44 },
        glass = { 0.075, 0.078, 0.08 },
        band = { 0.10, 0.104, 0.108 },
        tick = function(v: number) return mix({ 0.86, 0.87, 0.88 }, { 0.95, 0.30, 0.15 }, if v > 0.88 then 1 else 0) end,
        text = function(_: number) return 0.90, 0.91, 0.92 end,
        inner = { { 0.50, 0.51, 0.52 }, { 0.50, 0.51, 0.52 } },
        bar = function(t: number) return mix({ 1, 0.32, 0.12 }, WHITE, (t - 0.15) / 0.3) end,
        digits = { 0.95, 0.95, 0.96 },
        gear = { 0.95, 0.95, 0.96 },
        gear_box = { 0.06, 0.063, 0.066 },
        panel = { 0.045, 0.047, 0.05 },
    },
    {
        name = T("Neon cyberpunk", "Cyberpunk néon"),
        shape = ANGULAR,
        plate = { 0.055, 0.06, 0.13 },
        edges = { { 14, 0.04, 0.04, 0.10 }, { 6, 0.22, 0.24, 0.42 } },
        metal = { 0.17, 0.18, 0.32 },
        glass = { 0.028, 0.03, 0.085 },
        band = { 0.05, 0.055, 0.13 },
        tick = function(v: number) return mix(CYAN, MAGENTA, (v - 0.45) / 0.35) end,
        text = function(v: number) return mix({ 0.55, 0.93, 1 }, { 1, 0.60, 0.92 }, (v - 0.45) / 0.35) end,
        inner = { CYAN, MAGENTA },
        glow = 0.24,
        neon = true,
        bar = function(t: number) return mix({ 0.30, 0.55, 1 }, MAGENTA, t / 0.6) end,
        digits = CYAN,
        segments = true,
        gear = MAGENTA,
        gear_box = { 0.09, 0.04, 0.15 },
    },
    {
        name = T("German sport", "Sport allemand"),
        euro = true,
        plate = { 0.085, 0.088, 0.092 },
        edges = { { 14, 0.05, 0.052, 0.055 }, { 5, 0.27, 0.28, 0.29 } },
        trim = RED,
        metal = { 0.20, 0.205, 0.21 },
        glass = { 0.052, 0.054, 0.057 },
        band = { 0.075, 0.078, 0.082 },
        accent = RED,
        red_band = true,
        tick = plain(0.92, 0.93, 0.94),
        text = plain(0.95, 0.96, 0.97),
        bar = euro_bar({ 0.93, 0.94, 0.95 }, { 0.93, 0.94, 0.95 }),
        digits = WHITE,
        gear = WHITE,
        panel = { 0.02, 0.022, 0.025 },
    },
    {
        name = T("French sport", "Sport français"),
        euro = true,
        plate = { 0.07, 0.078, 0.095 },
        edges = { { 14, 0.045, 0.05, 0.06 }, { 6, 0.55, 0.59, 0.66 } },
        metal = { 0.54, 0.57, 0.63 },
        glass = { 0.035, 0.045, 0.065 },
        band = { 0.05, 0.065, 0.10 },
        glow = 0.30,
        glow_color = { 0.16, 0.45, 0.90 },
        tick = plain(0.78, 0.89, 1),
        text = plain(0.95, 0.97, 1),
        inner = { { 0.30, 0.62, 1 }, { 0.30, 0.62, 1 } },
        bar = euro_bar({ 0.16, 0.46, 1 }, { 0.50, 0.80, 1 }),
        digits = WHITE,
        gear = { 0.45, 0.75, 1 },
        panel = { 0.02, 0.03, 0.05 },
    },
    {
        name = T("Italian sport", "Sport italien"),
        euro = true,
        stacked = true,
        plate = { 0.08, 0.082, 0.086 },
        edges = { { 14, 0.045, 0.047, 0.05 }, { 6, 0.55, 0.56, 0.58 } },
        metal = { 0.50, 0.51, 0.53 },
        glass = { 0.05, 0.052, 0.055 },
        band = { 0.07, 0.072, 0.076 },
        scale_arc = RED,
        red_band = true,
        tick = plain(0.93, 0.94, 0.95),
        text = plain(0.95, 0.96, 0.97),
        inner = { { 0.17, 0.175, 0.18 }, { 0.17, 0.175, 0.18 } },
        bar = euro_bar({ 0.93, 0.94, 0.95 }, { 0.93, 0.94, 0.95 }),
        digits = WHITE,
        gear = WHITE,
        panel = { 0.02, 0.022, 0.025 },
    },
    {
        name = T("Rally", "Rallye"),
        euro = true,
        stacked = true,
        plate = { 0.10, 0.102, 0.104 },
        edges = { { 26, 0.05, 0.052, 0.054 }, { 14, 0.17, 0.174, 0.178 } },
        carbon = true,
        metal = { 0.17, 0.175, 0.18 },
        glass = { 0.055, 0.057, 0.058 },
        band = { 0.075, 0.077, 0.078 },
        scale_arc = { 0.95, 0.80, 0.30 },
        red_band = true,
        tick = plain(0.94, 0.92, 0.84),
        text = plain(0.96, 0.95, 0.92),
        inner = { { 0.95, 0.80, 0.30 }, { 0.95, 0.80, 0.30 } },
        bar = euro_bar({ 1, 0.42, 0.12 }, { 1, 0.86, 0.32 }),
        digits = WHITE,
        gear = WHITE,
        panel = { 0.02, 0.022, 0.023 },
    },
}

-- Rounds the corners of an open outline.
local function soften(p: { number }): { number }
    local out = { p[1], p[2] }
    for i = 1, #p - 3, 2 do
        local x1, y1, x2, y2 = p[i], p[i + 1], p[i + 2], p[i + 3]
        for _, v in { x1 * 0.75 + x2 * 0.25, y1 * 0.75 + y2 * 0.25, x1 * 0.25 + x2 * 0.75, y1 * 0.25 + y2 * 0.75 } do
            table.insert(out, v)
        end
    end
    table.insert(out, p[#p - 1])
    table.insert(out, p[#p])
    return out
end

-- Fills a polygon, leaving out circles { x, radius, y } and rectangles { x0, x1, y0, y1, rect = true }.
local function fill_poly(p: { number }, step: number, holes: { any }, r: number, g: number, b: number)
    local y0, y1 = math.huge, -math.huge
    for i = 2, #p, 2 do
        y0, y1 = math.min(y0, p[i]), math.max(y1, p[i])
    end
    local y = y0
    while y < y1 do
        local h = math.min(step, y1 - y)
        local m = y + h / 2
        local xs = {}
        for i = 1, #p, 2 do
            local ax, ay = p[i], p[i + 1]
            local j = if i + 2 <= #p then i + 2 else 1
            local bx, by = p[j], p[j + 1]
            if (ay <= m) ~= (by <= m) then
                table.insert(xs, ax + (m - ay) / (by - ay) * (bx - ax))
            end
        end
        table.sort(xs)
        for i = 1, #xs - 1, 2 do
            local spans = { { xs[i], xs[i + 1] } }
            for _, c in holes do
                local w = if c.rect then (if m > c[3] and m < c[4] then (c[2] - c[1]) / 2 else 0) else chord(c[2], m - (c[3] or 0))
                local mid = if c.rect then (c[1] + c[2]) / 2 else c[1]
                if w > 0 then
                    local cut = {}
                    for _, s in spans do
                        if s[1] < mid - w then
                            table.insert(cut, { s[1], math.min(s[2], mid - w) })
                        end
                        if s[2] > mid + w then
                            table.insert(cut, { math.max(s[1], mid + w), s[2] })
                        end
                    end
                    spans = cut
                end
            end
            for _, s in spans do
                if s[2] > s[1] then
                    rect(s[1], y, s[2] - s[1], h, r, g, b)
                end
            end
        end
        y += step
    end
end

-- Draws an outline, stopping where it goes under a dial.
local function trace(p: { number }, w: number, r: number, g: number, b: number, a: number?, holes: { any }?)
    for i = 1, #p - 3, 2 do
        local x1, y1, x2, y2 = p[i], p[i + 1], p[i + 2], p[i + 3]
        local n = math.max(1, math.ceil(math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2) / 24))
        local from: number? = nil
        for k = 0, n do
            local hidden = k == n
            if not hidden then
                local t = (k + 0.5) / n
                local mx, my = x1 + (x2 - x1) * t, y1 + (y2 - y1) * t
                for _, c in holes or {} do
                    if (mx - c[1]) ^ 2 + (my - (c[3] or 0)) ^ 2 < c[2] * c[2] then
                        hidden = true
                    end
                end
            end
            if hidden and from then
                local s, e = from / n, k / n
                line(x1 + (x2 - x1) * s, y1 + (y2 - y1) * s, x1 + (x2 - x1) * e, y1 + (y2 - y1) * e, w, r, g, b, a)
                from = nil
            elseif not hidden and not from then
                from = k
            end
        end
    end
end
local function neon(p: { number }, w: number, c: { number }, holes: { any }?)
    trace(p, w * 5, c[1], c[2], c[3], 0.10, holes)
    trace(p, w * 2.8, c[1], c[2], c[3], 0.20, holes)
    trace(p, w, c[1], c[2], c[3], 1, holes)
end
local function box(x: number, y: number, w: number, h: number, cut: number): { number }
    return { x + cut, y, x + w, y, x + w, y + h - cut, x + w - cut, y + h, x, y + h, x, y + cut, x + cut, y }
end

local function theme_dial(th: any, cx: number, rad: number, inner: number, band: number, glass: number)
    clear_dial(cx, rad, inner, band, glass, th)
    if th.neon then
        local k = rad / 508
        for i, s in { { 26, 0.12 }, { 14, 0.25 }, { 6, 1 } } do
            arc(cx, 0, (rad + inner) / 2, 100, 260, s[1] * k, CYAN[1], CYAN[2], CYAN[3], s[2])
            arc(cx, 0, (rad + inner) / 2, 280, 440, s[1] * k, MAGENTA[1], MAGENTA[2], MAGENTA[3], s[2])
        end
    end
end

local function build_theme(th: any)
    local dials = { { 0, 507 } }
    if show_turbo then
        table.insert(dials, if th.euro then { EX, 239, EY } else { WX, 239 })
    end
    local shape = th.shape
    if shape == SMOOTH then
        shape = soften(soften(shape))
    end

    for side = -1, 1, 2 do
        if (side < 0 and show_turbo) or (side > 0 and show_rpm) then
            local p
            if th.euro then
                p = soften(if side < 0 then EURO_LEFT else EURO_RIGHT)
            else
                p = table.clone(shape)
                for i = 1, #p, 2 do
                    p[i] *= side
                end
            end
            back = true
            fill_poly(p, 4, dials, th.plate[1], th.plate[2], th.plate[3])
            back = false
            if th.carbon then
                for i = 0, 5 do
                    if side > 0 then
                        trace({ 560 + i * 52, -330 + i * 11, 590 + i * 52, -290 + i * 11 }, 5, 0.22, 0.225, 0.23, 0.8)
                        trace({ 470 + i * 58, 404, 500 + i * 58, 368 }, 5, 0.22, 0.225, 0.23, 0.8)
                    end
                end
            end
            -- inner line
            local q = table.clone(p)
            for i = 1, #q, 2 do
                q[i], q[i + 1] = side * 560 + (q[i] - side * 560) * 0.90, q[i + 1] * 0.88
            end
            if th.euro and side < 0 then
                -- cut-out in the left arm
                local w = soften({ -530, -186, -636, -112, -664, -40, -590, -46, -548, -96, -530, -186 })
                back = true
                fill_poly(w, 4, {}, 0.03, 0.032, 0.035)
                back = false
                trace(w, 4, 0.24, 0.25, 0.26)
            elseif th.trim then
                trace(q, 6, th.trim[1], th.trim[2], th.trim[3], 1, dials)
            else
                trace(q, 4, 0, 0, 0, 0.45, dials)
            end
            for _, e in th.edges do
                trace(p, e[1], e[2], e[3], e[4], 1, dials)
            end
            if th.data then
                local c = if side < 0 then CYAN else ORANGE
                neon({ side * 560, -300, side * 660, -330 }, 12, c)
                neon({ side * 560, 352, side * 690, 330 }, 12, c)
            elseif th.neon then
                local a, b = if side < 0 then MAGENTA else CYAN, if side < 0 then CYAN else MAGENTA
                neon({ side * 470, -420, side * 760, -306 }, 8, CYAN)
                neon({ side * 1018, -205, side * 1046, -168, side * 1022, -50 }, 9, MAGENTA)
                neon({ side * 990, 108, side * 952, 296, side * 926, 316, side * 840, 342 }, 9, MAGENTA)
                neon({ side * 720, 378, side * 480, 450 }, 8, CYAN)
                -- circuit traces
                for _, t in { { 540, -330, 640, -290, 700, -290 }, { 560, 330, 640, 300, 700, 300 } } do
                    local z = {}
                    for i = 1, #t, 2 do
                        table.insert(z, side * t[i])
                        table.insert(z, t[i + 1])
                    end
                    trace(z, 3.5, b[1], b[2], b[3], 0.75)
                    disc(z[#z - 1], z[#z], 8, a[1], a[2], a[3], 0.9)
                end
            end
        end
    end

    if show_turbo then
        local tx, zero, first = WX, 180, 0
        if th.euro then
            tx, zero, first, shift = EX, 135, 10, EY
        end
        theme_dial(th, tx, 240, 218, 206, 178)
        for k = first, 35 do
            local v = -1 + k * 0.1
            local major = k % 5 == 0
            local r, g, b
            if v > 1.99 then
                r, g, b = RED[1], RED[2], RED[3]
            else
                r, g, b = th.tick(k / 70)
            end
            tick(tx, 0, zero + 90 * v, if major then 174 else 186, 200, if major then 7 else 3.5, r, g, b)
            if major then
                local a = math.rad(zero + 90 * v)
                local tr, tg, tb = th.text(k / 70)
                label(tx + math.cos(a) * 143, math.sin(a) * 143, if math.abs(v) < 0.01 then "0" else string.format("%.1f", v), 22, tr, tg, tb, 2)
            end
        end
        arc(tx, 0, 203, zero + 180, zero + 225, 7, RED[1], RED[2], RED[3])
        label(tx, if th.euro then 84 else -76, "TURBO", 19, 0.82, 0.84, 0.86, 2)
        label(tx, if th.euro then 120 else 74, "BAR", 16, 0.56, 0.59, 0.62, 0)
        shift = 0
    end

    if show_rpm then
        -- rev column
        local dx = if th.euro then -120 else 0
        back = true
        fill_poly({ 716 + dx, -178, 812 + dx, -178, 806 + dx, 228, 710 + dx, 228 }, 4, {}, 0.02, 0.022, 0.028)
        back = false
        for i = 0, 16 do
            local y = 215 - i * 23.75
            local r, g, b
            if i > 12 then
                r, g, b = RED[1], RED[2], RED[3]
            else
                r, g, b = th.tick(0.1)
            end
            line((if i % 2 == 0 then 822 else 830) + dx, y, 844 + dx, y, if i % 2 == 0 then 5 else 3, r, g, b)
            if i % 2 == 0 then
                label(874 + dx, y, tostring(i // 2), 23, 0.92, 0.93, 0.95, 2)
            end
        end
        if th.euro then
            label(538, 186, "RPM", 22, 0.92, 0.93, 0.95, 2)
            label(538, 218, "x1000", 16, 0.60, 0.63, 0.66, 0)
        else
            label(772, 258, "RPM x1000", 17, 0.62, 0.65, 0.69, 2)
        end
        if th.gear_box then
            local gb = th.gear_box
            local p = box(530, 148, 140, 134, 22)
            fill_poly(p, 4, {}, gb[1], gb[2], gb[3])
            if th.neon then
                neon(p, 5, MAGENTA)
            elseif th.streaks then
                trace(p, 8, 0.05, 0.05, 0.05)
                for i = 0, 3 do
                    line(538 + i * 14, 276, 566 + i * 34, 250 - i * 8, 5, 0.95, 0.45, 0.08, 0.8)
                end
            else
                trace(p, 3, 0.30, 0.31, 0.32)
            end
        end
        if th.streaks then
            for i = 0, 9 do
                local a = math.rad(-34 + i * 5.2)
                line(math.cos(a) * 530, math.sin(a) * 530, math.cos(a) * (590 + (i * 37) % 60), math.sin(a) * (590 + (i * 37) % 60),
                    4, 0.55, 0.56, 0.58, 0.35)
            end
        end
    end

    -- main dial
    theme_dial(th, 0, 508, 462, 440, 388)
    local function angle(v: number): number
        return 135 + 270 * v / MAX_KMH
    end
    if th.glow then
        for v = 0, 250, 10 do
            local r, g, b = th.tick((v + 5) / MAX_KMH)
            if th.glow_color then
                r, g, b = th.glow_color[1], th.glow_color[2], th.glow_color[3]
            end
            arc(0, 0, 420, angle(v), angle(v + 10), 40, r, g, b, th.glow)
            arc(0, 0, 436, angle(v), angle(v + 10), 5, r, g, b)
        end
    end
    if th.accent then
        ring(0, 0, 451, 6, th.accent[1], th.accent[2], th.accent[3])
        if show_turbo then
            shift = EY
            ring(EX, 0, 212, 4, th.accent[1], th.accent[2], th.accent[3])
            shift = 0
        end
    end
    if th.scale_arc then
        local c = th.scale_arc
        arc(0, 0, 437, angle(0), angle(220), 5, c[1], c[2], c[3])
    end
    if th.red_band then
        for v = 220, 255, 10 do
            arc(0, 0, 420, angle(v) + 0.8, angle(v + 10) - 0.8, 30, 0.80, 0.11, 0.10)
        end
    elseif th.streaks then
        back = true
        arc(0, 0, 420, angle(210), angle(260), 34, 0.62, 0.07, 0.06)
        back = false
    elseif not th.glow then
        arc(0, 0, 434, angle(228), angle(260), 9, 0.95, 0.30, 0.15)
    end
    for v = 0, 260, 5 do
        local major, mid = v % 20 == 0, v % 10 == 0
        local r, g, b = th.tick(v / MAX_KMH)
        tick(0, 0, angle(v), if major then 380 elseif mid then 402 else 414, 434, if major then 9 elseif mid then 5 else 3, r, g, b)
        if major then
            local a, rad = math.rad(angle(v)), if v < 100 then 338 else 322
            local tr, tg, tb = th.text(v / MAX_KMH)
            label(math.cos(a) * rad, math.sin(a) * rad, tostring(v), 38, tr, tg, tb, 2)
        end
    end
    if th.inner then
        local i1, i2 = th.inner[1], th.inner[2]
        for i = 0, 26 do
            local r, g, b = mix(i1, i2, (i - 14) / 6)
            if th.glow then
                arc(0, 0, 222, 135 + i * 10, 145 + i * 10, 18, r, g, b, 0.13)
            end
            arc(0, 0, 222, 135 + i * 10, 145 + i * 10, if th.glow then 5 else 4, r, g, b)
        end
    elseif th.inner_ticks then
        local c = th.inner_ticks
        for i = 0, 54 do
            tick(0, 0, 135 + i * 5, if i % 5 == 0 then 204 else 214, 232, 3.5, c[1], c[2], c[3])
        end
    end
    label(0, -258, "km/h", 21, 0.74, 0.77, 0.80, 0)
    if th.panel then
        local p = { -140, 216, 140, 216, 226, 316 }
        for d = 55, 125, 5 do
            table.insert(p, math.cos(math.rad(d)) * 386)
            table.insert(p, math.sin(math.rad(d)) * 386)
        end
        for _, v in { -226, 316, -140, 216 } do
            table.insert(p, v)
        end
        back = true
        fill_poly(p, 4, {}, th.panel[1], th.panel[2], th.panel[3])
        back = false
        trace(p, 4, 0.30, 0.33, 0.36)
        if th.euro and th.stacked then
            line(-120, 303, 120, 303, 3, 0.40, 0.42, 0.45)
        elseif th.euro then
            line(74, 240, 74, 320, 3, 0.40, 0.42, 0.45)
        end
    end
    if th.segments then
        for i = 0, 3 do -- reticle around the speed
            arc(0, 284, 104, 20 + i * 90, 70 + i * 90, 4, CYAN[1], CYAN[2], CYAN[3], 0.8)
            local a = math.rad(i * 90)
            line(math.cos(a) * 94, 284 + math.sin(a) * 94, math.cos(a) * 118, 284 + math.sin(a) * 118, 4, CYAN[1], CYAN[2], CYAN[3], 0.8)
        end
    end
end

local function dtext(x: number, y: number, text: string, cap: number, c: { number }, weight: number, align: number, a: number?)
    local px = cap / 0.526 * u
    vise.ui.draw_text_px(ox + x * u, oy + y * u - px * 0.548, text, px, c[1], c[2], c[3], (a or 1) * a_all, weight, align)
end

local BARS2 = 26
local function draw_theme(th: any, speed: number, revs: number, pressure: number, now: number)
    local kmh = tostring(math.min(999, math.floor(speed_kmh + 0.5)))
    if show_rpm then
        local value = math.clamp(revs / MAX_RPM, 0, 1)
        local blink = shift_light and revs >= RED_RPM and now % 0.16 < 0.08
        for i = 0, BARS2 - 1 do
            local t = (i + 0.5) / BARS2
            local y = 215 - t * 380
            local x = 724 + t * 6 + (if th.euro then -120 else 0)
            local lit = value * BARS2 > i + 0.25
            local r, g, b = th.bar(t)
            if blink then
                lit, r, g, b = true, 1, 0.15, 0.12
            end
            if lit and th.glow then
                line(x - 6, y, x + 84, y, 22, r, g, b, 0.16)
            end
            line(x, y, x + 76, y, 11, r, g, b, if lit then 1 else 0.16)
        end
        if th.euro then
            -- the gear is in the display, next to the speed
        elseif th.neon then
            digit(mode, 576, 174, 48, 82)
        else
            if th.glow then
                dtext(600, 219, mode, 82, CYAN, 2, 1, 0.22)
            end
            dtext(600, 216, mode, 74, th.gear, 2, 1)
        end
        if th.data then
            local rows = {
                { "RPM", tostring(math.floor(rpm / 10 + 0.5) * 10) },
                { "BAR", string.format("%.1f", pressure) },
                { "MAX", tostring(math.floor(top_kmh + 0.5)) },
            }
            for i, row in rows do
                dtext(530, -150 + i * 46, row[1], 20, CYAN, 0, 0, 0.8)
                dtext(684, -150 + i * 46, row[2], 20, WHITE, 2, 2)
            end
        end
    end
    if th.segments then
        for i = 1, #kmh do
            digit(string.sub(kmh, i, i), (i - 1 - #kmh / 2) * 50 + 9, 252, 32, 62)
        end
    elseif th.stacked then
        dtext(0, 260, kmh, 54, th.digits, 2, 1)
        dtext(0, 344, mode, 50, th.gear, 2, 1)
    elseif th.euro then
        dtext(-38, 278, kmh, 62, th.digits, 2, 1)
        dtext(-38, 344, "km/h", 20, { 0.70, 0.74, 0.78 }, 0, 1)
        dtext(122, 280, mode, 50, th.gear, 2, 1)
    elseif th.panel then
        if th.glow then
            dtext(0, 281, kmh, 74, CYAN, 2, 1, 0.20)
        end
        dtext(0, 278, kmh, 66, th.digits, 2, 1)
        dtext(0, 346, "km/h", 22, { 0.70, 0.74, 0.78 }, 0, 1)
    else
        dtext(0, 285, kmh, 60, th.digits, 2, 1)
    end
    if show_turbo then
        if th.euro then
            shift = EY
            needle(EX, 135 + 90 * math.clamp(pressure, 0, 2.5), 40, 176, 14)
            hub(EX, 0.47)
            shift = 0
        else
            needle(WX, 180 + 90 * math.clamp(pressure, -1, 2.5), 40, 176, 14)
            hub(WX, 0.47)
        end
    end
    needle(0, 135 + 270 * math.clamp(speed / MAX_KMH, 0, 1), 74, 384, 26)
    hub(0, 0.86)
end

-- ---------------------------------------------------------------------------
-- Plane and helicopter panels (themes 10 and up)
-- ---------------------------------------------------------------------------
local AIR_X = 560 -- distance of the two large dials from the centre
local GREEN, CREAM, AMBER = { 0.35, 1, 0.62 }, { 0.93, 0.87, 0.70 }, { 1, 0.72, 0.18 }

table.insert(THEMES, {
    name = T("Aircraft: modern cockpit", "Avion : cockpit moderne"),
    air = "glass",
    shape = { -1120, -150, -880, -345, 880, -345, 1120, -150, 1120, 318, 1088, 350, -1088, 350, -1120, 318, -1120, -150 },
    plate = { 0.125, 0.135, 0.15 },
    edges = { { 16, 0.05, 0.055, 0.06 }, { 5, 0.36, 0.38, 0.41 } },
    metal = { 0.23, 0.24, 0.26 },
    glass = { 0.035, 0.038, 0.045 },
    band = { 0.06, 0.065, 0.07 },
    ink = WHITE,
    dim = { 0.66, 0.70, 0.75 },
    hand = WHITE,
    value = { 0.45, 0.88, 1 },
    zones = true,
    sky = { 0.13, 0.42, 0.78 },
    ground = { 0.42, 0.28, 0.13 },
    plane = { 1, 0.85, 0.10 },
    side = { 0.04, 0.045, 0.052 },
})
table.insert(THEMES, {
    name = T("Aircraft: military fighter", "Avion : chasseur militaire"),
    air = "hud",
    shape = { -1120, -130, -965, -322, -430, -322, -370, -350, 370, -350, 430, -322, 965, -322, 1120, -130, 1120, 290,
        1080, 330, 410, 330, 360, 352, -360, 352, -410, 330, -1080, 330, -1120, 290, -1120, -130 },
    plate = { 0.115, 0.13, 0.13 },
    edges = { { 16, 0.045, 0.05, 0.05 }, { 5, 0.30, 0.33, 0.33 } },
    ink = GREEN,
    dim = { 0.24, 0.72, 0.45 },
    hand = GREEN,
    value = GREEN,
    plane = GREEN,
    side = { 0.02, 0.075, 0.055 },
})
table.insert(THEMES, {
    name = T("Aircraft: vintage warbird", "Avion : warbird vintage"),
    air = "round",
    shape = { -1120, -170, -900, -345, 900, -345, 1120, -170, 1120, 300, 1070, 350, -1070, 350, -1120, 300, -1120, -170 },
    plate = { 0.115, 0.105, 0.085 },
    edges = { { 18, 0.05, 0.045, 0.035 }, { 6, 0.36, 0.31, 0.22 } },
    metal = { 0.19, 0.175, 0.145 },
    glass = { 0.048, 0.044, 0.036 },
    band = { 0.075, 0.068, 0.055 },
    ink = CREAM,
    dim = { 0.70, 0.64, 0.50 },
    hand = CREAM,
    value = CREAM,
    zones = true,
    screws = true,
    sky = { 0.33, 0.55, 0.68 },
    ground = { 0.36, 0.22, 0.11 },
    plane = { 0.96, 0.66, 0.24 },
})
table.insert(THEMES, {
    name = T("Aircraft: sci-fi arcade", "Avion : arcade sci-fi"),
    air = "neon",
    shape = { -1120, -180, -965, -340, -420, -340, -370, -352, 370, -352, 420, -340, 965, -340, 1120, -180, 1120, 180,
        965, 340, 420, 340, 370, 352, -370, 352, -420, 340, -965, 340, -1120, 180, -1120, -180 },
    plate = { 0.03, 0.055, 0.10 },
    edges = { { 14, 0.02, 0.03, 0.06 }, { 5, 0.12, 0.34, 0.46 } },
    metal = { 0.07, 0.16, 0.23 },
    glass = { 0.018, 0.035, 0.07 },
    band = { 0.03, 0.07, 0.11 },
    ink = { 0.62, 0.95, 1 },
    dim = { 0.36, 0.72, 0.82 },
    hand = CYAN,
    value = { 0.80, 0.98, 1 },
    plane = ORANGE,
    neon_air = true,
})

local function speed_angle(kt: number): number
    return 120 + math.clamp(kt, 0, 400) * 0.75
end

local function mini_dial(th: any, cx: number, cy: number, title: string, marks: { string })
    shift = cy
    theme_dial(th, cx, 112, 98, 93, 89)
    for i = 0, 20 do
        local major = i % 5 == 0
        tick(cx, 0, 135 + i * 13.5, if major then 70 else 77, 86, if major then 5 else 3, th.ink[1], th.ink[2], th.ink[3])
    end
    for i, m in marks do
        local a = math.rad(135 + (i - 1) * 67.5)
        label(cx + math.cos(a) * 51, math.sin(a) * 51, m, 15, th.ink[1], th.ink[2], th.ink[3], 2)
    end
    label(cx, 66, title, 14, th.dim[1], th.dim[2], th.dim[3], 2)
    shift = 0
end

local function frame_rect(x: number, y: number, w: number, h: number): { number }
    return box(x, y, w, h, math.min(w, h) * 0.06)
end

local function build_air(th: any)
    local kind = th.air
    local dials: { any } = {}
    if kind ~= "hud" then
        table.insert(dials, { -AIR_X, 246, 0 })
        table.insert(dials, { AIR_X, 246, 0 })
    end
    if kind == "glass" then
        table.insert(dials, { -262, 262, -292, 262, rect = true })
        table.insert(dials, { -1088, -846, -112, 296, rect = true })
        table.insert(dials, { 846, 1088, -112, 296, rect = true })
    elseif kind == "hud" then
        table.insert(dials, { -822, 822, -292, 292, rect = true })
        table.insert(dials, { -1088, -850, -112, 284, rect = true })
        table.insert(dials, { 850, 1088, -112, 284, rect = true })
    elseif kind == "round" then
        table.insert(dials, { 0, 246, 0 })
        for _, sx in { -1, 1 } do
            table.insert(dials, { sx * 948, 111, -118 })
            table.insert(dials, { sx * 948, 111, 134 })
        end
    end
    back = true
    fill_poly(th.shape, 4, dials, th.plate[1], th.plate[2], th.plate[3])
    if th.side then -- side displays
        local e = if kind == "hud" then 850 else 846
        local b = if kind == "hud" then 284 else 296
        rect(-1088, -112, 1088 - e, b + 112, th.side[1], th.side[2], th.side[3])
        rect(e, -112, 1088 - e, b + 112, th.side[1], th.side[2], th.side[3])
    end
    if kind == "hud" then
        for i = 0, 17 do -- green glow in the middle
            local v = 1 - math.abs(i - 8.5) / 9
            rect(-822 + i * 1644 / 18, -292, 1644 / 18, 584, 0.012 + 0.012 * v, 0.055 + 0.10 * v, 0.042 + 0.065 * v)
        end
    end
    back = false
    for _, e in th.edges do
        trace(th.shape, e[1], e[2], e[3], e[4])
    end
    if th.side then
        local e = if kind == "hud" then 850 else 846
        local h = (if kind == "hud" then 284 else 296) + 112
        for _, x in { -1088, e } do
            trace(frame_rect(x, -112, 1088 - e, h), 5, 0.30, 0.32, 0.34)
        end
    end
    if kind == "hud" then
        trace(frame_rect(-822, -292, 1644, 584), 8, 0.05, 0.06, 0.06)
        trace(frame_rect(-822, -292, 1644, 584), 3, 0.30, 0.34, 0.34)
    end
    if th.screws or kind == "glass" then
        local s = if th.screws then { 0.45, 0.37, 0.24 } else { 0.30, 0.31, 0.33 }
        for _, x in { -790, -330, 330, 790 } do
            for _, y in { -222, 222 } do
                disc(x, y, 15, 0.03, 0.03, 0.03)
                disc(x, y, 12, s[1], s[2], s[3])
                line(x - 7, y - 5, x + 7, y + 5, 3, 0.06, 0.05, 0.04)
            end
        end
    end
    if th.neon_air then
        neon({ -1100, -172, -957, -322, -700, -322 }, 7, CYAN)
        neon({ -1100, 172, -957, 322, -700, 322 }, 7, CYAN)
        neon({ 1100, -172, 957, -322, 700, -322 }, 7, CYAN)
        neon({ 1100, 172, 957, 322, 700, 322 }, 7, CYAN)
        for _, y in { -322, 322 } do
            neon({ -640, y, -420, y }, 7, ORANGE)
            neon({ 640, y, 420, y }, 7, { 1, 0.35, 0.60 })
        end
        for _, s in { -1, 1 } do -- frame of the centre
            neon({ s * 205, -190, s * 262, -130, s * 262, 130, s * 205, 190 }, 6, if s < 0 then CYAN else ORANGE)
        end
        for i = -6, 6 do -- perspective grid
            line(i * 14, 70, i * 46, 236, 2, 0.20, 0.65, 0.80, 0.30)
        end
        for i = 0, 5 do
            local y = 78 + i * i * 6.3
            line(-90 - i * 38, y, 90 + i * 38, y, 2, 0.20, 0.65, 0.80, 0.30)
        end
    end

    if kind ~= "hud" then
        local k = th.ink
        theme_dial(th, -AIR_X, 246, 222, 212, 204)
        theme_dial(th, AIR_X, 246, 222, 212, 204)
        if th.zones then
            arc(-AIR_X, 0, 196, speed_angle(60), speed_angle(220), 9, 0.20, 0.72, 0.36)
            arc(-AIR_X, 0, 196, speed_angle(220), speed_angle(330), 9, 0.95, 0.70, 0.14)
            arc(-AIR_X, 0, 196, speed_angle(330), speed_angle(400), 9, 0.86, 0.16, 0.12)
        elseif th.neon_air then
            for i = 0, 19 do
                local r, g, b = mix({ 0.25, 1, 0.65 }, ORANGE, (i - 8) / 8)
                arc(-AIR_X, 0, 234, 120 + i * 15, 135 + i * 15, 20, r, g, b, 0.20)
                arc(-AIR_X, 0, 234, 120 + i * 15, 135 + i * 15, 7, r, g, b)
                r, g, b = mix(CYAN, MAGENTA, math.abs(((i * 18 + 9) % 360) / 180 - 1))
                arc(AIR_X, 0, 234, -90 + i * 18, -72 + i * 18, 20, r, g, b, 0.20)
                arc(AIR_X, 0, 234, -90 + i * 18, -72 + i * 18, 7, r, g, b)
            end
        end
        for v = 0, 400, 10 do
            local major = v % 50 == 0
            tick(-AIR_X, 0, speed_angle(v), if major then 172 else 184, 200, if major then 7 else 3, k[1], k[2], k[3])
            if major then
                local a = math.rad(speed_angle(v))
                label(-AIR_X + math.cos(a) * 143, math.sin(a) * 143, tostring(v), 24, k[1], k[2], k[3], 2)
            end
        end
        for i = 0, 49 do
            local major = i % 5 == 0
            tick(AIR_X, 0, -90 + i * 7.2, if major then 172 else 185, 200, if major then 7 else 3, k[1], k[2], k[3])
            if major then
                local a = math.rad(-90 + i * 7.2)
                label(AIR_X + math.cos(a) * 144, math.sin(a) * 144, tostring(i // 5), 32, k[1], k[2], k[3], 2)
            end
        end
        local d = th.dim
        label(-AIR_X, -78, if th.neon_air then T("AIRSPEED", "VITESSE") else T("KNOTS", "NŒUDS"), 18, d[1], d[2], d[3], 2)
        label(AIR_X, -78, "ALTITUDE", 18, d[1], d[2], d[3], 2)
        if not th.neon_air then
            for _, x in { -AIR_X, AIR_X } do
                back = true
                rect(x - 74, 54, 148, 44, 0.01, 0.012, 0.016, 1, 6)
                back = false
                trace(frame_rect(x - 74, 54, 148, 44), 2.5, d[1], d[2], d[3], 0.7)
            end
        end
    end

    if kind == "round" then
        mini_dial(th, -948, -118, T("ENGINE", "MOTEUR"), { "0", "25", "50", "75", "100" })
        mini_dial(th, -948, 134, T("HEALTH", "ÉTAT"), { "0", "25", "50", "75", "100" })
        mini_dial(th, 948, -118, "VARIO", { "-4", "-2", "0", "2", "4" })
        mini_dial(th, 948, 134, T("G FORCE", "FORCE G"), { "-2", "0", "2", "4", "6" })
    else
        local d = th.dim
        for _, row in { { -967, -76, T("ENGINE", "MOTEUR") }, { -967, 58, T("HEALTH", "ÉTAT") }, { -967, 184, T("GROUND ALT", "HAUTEUR SOL") }, { 967, -76, T("G FORCE", "FORCE G") }, { 967, 58, "VARIO" }, { 967, 184, T("GEAR", "TRAIN") } } do
            label(row[1], row[2], row[3], 17, d[1], d[2], d[3], 2)
        end
        for _, y in { -4, 130 } do
            rect(-1062, y, 190, 16, d[1], d[2], d[3], 0.20, 8)
        end
    end
end

-- Artificial horizon: centre, half width, half height, round or not, flight data.
local function attitude(th: any, cx: number, cy: number, hw: number, hh: number, round: boolean, f: any)
    local ui = vise.ui
    local a = math.rad(-f.roll)
    local tx, ty = math.cos(a), math.sin(a)
    local nx, ny = -ty, tx -- towards the ground side
    local reach = if round then hw else math.sqrt(hw * hw + hh * hh)
    local k = 5.4
    local horizon = math.clamp(f.pitch * k, -reach, reach)
    if not round then
        ui.push_clip_rect(ox + (cx - hw) * u, oy + (cy - hh) * u, hw * 2 * u, hh * 2 * u)
    end
    if th.sky then
        local fade = a_back / a_all
        for _, part in { { -reach, horizon, th.sky }, { horizon, reach, th.ground } } do
            local from, to, c = part[1], part[2], part[3]
            local n = math.ceil((to - from) / (if round then 9 else 22))
            for i = 0, n - 1 do
                local h = (to - from) / n
                local d = from + (i + 0.5) * h
                local w = if round then chord(reach, d) else reach
                local s = if c == th.sky then 0.78 + 0.35 * (d + reach) / (2 * reach) else 1.12 - 0.35 * (d + reach) / (2 * reach)
                line(cx + nx * d - tx * w, cy + ny * d - ty * w, cx + nx * d + tx * w, cy + ny * d + ty * w,
                    h + (if fade > 0.99 then 1.5 else 0), c[1] * s, c[2] * s, c[3] * s, fade)
            end
        end
    end
    local ink = if th.sky then WHITE else th.ink
    local limit = if round then hw * 0.74 else hh * 0.72
    if math.abs(f.pitch * k) < reach then
        local w = if round then chord(reach, horizon) else reach
        line(cx + nx * horizon - tx * w, cy + ny * horizon - ty * w, cx + nx * horizon + tx * w, cy + ny * horizon + ty * w, 4, ink[1], ink[2], ink[3])
    end
    for p = -90, 90, 5 do
        local d = (f.pitch - p) * k
        if p ~= 0 and math.abs(d) < limit then
            local w = if p % 10 == 0 then 58 else 26
            local px, py = cx + nx * d, cy + ny * d
            line(px - tx * w, py - ty * w, px + tx * w, py + ty * w, 3.5, ink[1], ink[2], ink[3], 0.9)
            if p % 10 == 0 then
                local t = tostring(math.abs(p))
                dtext(px - tx * (w + 24), py - ty * (w + 24), t, 17, ink, 2, 1)
                dtext(px + tx * (w + 24), py + ty * (w + 24), t, 17, ink, 2, 1)
            end
        end
    end
    -- roll scale
    local rr = if round then hw * 0.90 else hh * 0.84
    for _, r in { -60, -45, -30, -20, -10, 0, 10, 20, 30, 45, 60 } do
        local g = math.rad(-90 + r)
        local l = if r % 30 == 0 then 22 else 13
        line(cx + math.cos(g) * rr, cy + math.sin(g) * rr, cx + math.cos(g) * (rr - l), cy + math.sin(g) * (rr - l), 3.5, ink[1], ink[2], ink[3])
    end
    local g = math.rad(-90 - f.roll)
    local gx, gy = math.cos(g), math.sin(g)
    local q = th.plane
    for i = 0, 5 do
        local s = rr - 26 - i * 3.5
        line(cx + gx * s - gy * i * 2.2, cy + gy * s + gx * i * 2.2, cx + gx * s + gy * i * 2.2, cy + gy * s - gx * i * 2.2, 4, q[1], q[2], q[3])
    end
    if not round then
        ui.pop_clip_rect()
    end
    -- fixed aircraft symbol
    for _, s in { -1, 1 } do
        line(cx + s * 40, cy, cx + s * 112, cy, 8, q[1], q[2], q[3])
        line(cx + s * 40, cy, cx + s * 40, cy + 16, 8, q[1], q[2], q[3])
    end
    disc(cx, cy, 6, q[1], q[2], q[3])
end

-- Vertical tape (speed, altitude). side = 1: numbers right of the ticks.
local function tape(cx: number, half: number, value: number, per: number, small: number, big: number, side: number, c: { number }, cap: number)
    local v = math.ceil((value - half / per) / small) * small
    while v <= value + half / per do
        local y = (value - v) * per
        local major = math.abs(v % big) < 0.01
        line(cx, y, cx + side * (if major then 24 else 13), y, 3.5, c[1], c[2], c[3], 0.9)
        if major and math.abs(y) > 30 and v >= 0 then
            dtext(cx + side * 34, y, tostring(v), cap, c, 0, if side > 0 then 0 else 2, 0.9)
        end
        v += small
    end
    line(cx, -half, cx, half, 3, c[1], c[2], c[3], 0.8)
end

local CARDINAL = { [0] = "N", [90] = "E", [180] = "S", [270] = T("W", "O") }
local function compass(cy: number, half: number, hdg: number, c: { number }, cap: number)
    local h = math.ceil((hdg - half / 5.6) / 5) * 5
    while h <= hdg + half / 5.6 do
        local x = (h - hdg) * 5.6
        line(x, cy, x, cy + (if h % 10 == 0 then 16 else 9), 3, c[1], c[2], c[3], 0.9)
        local r = h % 360
        if r % 30 == 0 and math.abs(x) < half - 18 then
            dtext(x, cy + 34, CARDINAL[r] or string.format("%02d", r // 10), cap, c, 2, 1)
        end
        h += 5
    end
end

local function framed(x: number, y: number, w: number, text: string, cap: number, c: { number }, bg: { number })
    local h = cap * 1.9
    rect(x - w / 2, y - h / 2, w, h, bg[1], bg[2], bg[3], 0.92, 5)
    trace(frame_rect(x - w / 2, y - h / 2, w, h), 3, c[1], c[2], c[3])
    dtext(x, y, text, cap, c, 2, 1)
end

local function hand(cx: number, deg: number, from: number, to: number, w: number, c: { number })
    local ux, uy = math.cos(math.rad(deg)), math.sin(math.rad(deg))
    line(cx + ux * from, uy * from, cx + ux * to, uy * to, w + 5, 0, 0, 0, 0.35)
    for i = 0, 5 do
        local s, e = from + (to - from) * i / 6, from + (to - from) * (i + 1) / 6 + 1
        line(cx + ux * s, uy * s, cx + ux * e, uy * e, w * (1 - i * 0.12), c[1], c[2], c[3])
    end
end
local function cap_disc(cx: number, rad: number)
    disc(cx, 0, rad, 0.16, 0.165, 0.175)
    disc(cx, 0, rad * 0.72, 0.06, 0.063, 0.07)
end

local function digits(n: number): string
    local v = math.floor(math.abs(n) + 0.5)
    local s = if v >= 1000 then string.format("%d %03d", v // 1000, v % 1000) else tostring(v)
    return if n <= -0.5 then "-" .. s else s
end

local GEAR_TEXT = { [0] = T("DOWN", "SORTI"), [1] = "...", [2] = "...", [3] = "...", [4] = T("UP", "RENTRÉ") }

local function draw_air(th: any, f: any)
    local kind, ink, val, dim = th.air, th.ink, th.value, th.dim
    local kt, ft = digits(f.kt), digits(f.alt)
    local hdg = string.format("%03d°", math.floor(f.hdg + 0.5) % 360)
    local vs = (if f.vs >= 50 then "+" else "") .. digits(math.floor(f.vs / 50 + 0.5) * 50)
    local dark = { 0.01, 0.015, 0.02 }

    if kind == "glass" then
        attitude(th, 0, -15, 262, 277, false, f)
        for _, s in { -1, 1 } do -- speed and altitude strips
            rect(if s < 0 then -262 else 182, -292, 80, 554, 0, 0, 0, 0.42 * a_back / a_all)
        end
        vise.ui.push_clip_rect(ox - 262 * u, oy - 240 * u, 524 * u, 440 * u)
        tape(-186, 215, f.kt, 3.4, 10, 20, -1, WHITE, 15)
        tape(186, 215, f.alt, 0.42, 100, 200, 1, WHITE, 13)
        vise.ui.pop_clip_rect()
        framed(-222, 0, 78, kt, 20, WHITE, dark)
        framed(220, 0, 84, ft, 15, WHITE, dark)
        rect(-262, 200, 524, 62, 0, 0, 0, 0.55 * a_back / a_all)
        compass(206, 250, f.hdg, WHITE, 16)
        framed(0, 176, 84, hdg, 18, { 0.45, 1, 0.75 }, dark)
        trace(frame_rect(-262, -292, 524, 554), 12, 0.05, 0.055, 0.06)
        trace(frame_rect(-262, -292, 524, 554), 4, 0.33, 0.35, 0.38)
        for i = -2, 2 do
            rect(i * 74 - 24, 292, 48, 15, 0.20, 0.21, 0.23, 1, 5)
        end
    elseif kind == "round" then
        attitude(th, 0, 0, 206, 206, true, f)
        ring(0, 0, 238, 16, 0.05, 0.046, 0.038)
        ring(0, 0, 222, 18, th.metal[1], th.metal[2], th.metal[3])
        ring(0, 0, 209, 9, 0.05, 0.046, 0.038)
        framed(0, 268, 104, hdg, 20, ink, dark)
    elseif kind == "hud" then
        attitude(th, 0, -10, 330, 268, false, f)
        tape(-590, 200, f.kt, 3.2, 10, 50, -1, ink, 22)
        tape(420, 200, f.alt, 0.34, 100, 500, 1, ink, 22)
        framed(-660, 0, 118, kt, 28, ink, { 0.01, 0.07, 0.05 })
        framed(505, 0, 158, ft, 28, ink, { 0.01, 0.07, 0.05 })
        dtext(-640, -250, T("AIRSPEED  KT", "VITESSE  KT"), 19, dim, 2, 1)
        dtext(505, -250, "ALTITUDE  FT", 19, dim, 2, 1)
        -- vertical speed
        local vy = -math.clamp(f.vs / 4000, -1, 1) * 200
        line(690, -200, 690, 200, 3, dim[1], dim[2], dim[3], 0.8)
        for i = -4, 4 do
            line(690, i * 50, 690 + (if i % 2 == 0 then 20 else 11), i * 50, 3, dim[1], dim[2], dim[3], 0.9)
            if i % 2 == 0 then
                dtext(718, i * 50, (if i < 0 then "+" .. -i elseif i > 0 then "-" .. i else "0"), 17, dim, 0, 0)
            end
        end
        line(690, 0, 690, vy, 9, ink[1], ink[2], ink[3])
        for i = 0, 4 do
            line(686 - i * 5, vy - i * 2.6, 686 - i * 5, vy + i * 2.6 + 0.1, 5.5, ink[1], ink[2], ink[3])
        end
        framed(-420, 214, 110, string.format("%.1f G", f.g), 24, ink, { 0.01, 0.07, 0.05 })
        compass(222, 290, f.hdg, ink, 20)
        framed(0, 192, 104, hdg, 22, ink, { 0.01, 0.07, 0.05 })
    else
        attitude(th, 0, 0, 198, 180, false, f)
        compass(222, 190, f.hdg, CYAN, 19)
        framed(0, -300, 120, hdg, 25, { 0.80, 0.98, 1 }, { 0.02, 0.05, 0.09 })
        for _, s in { -1, 1 } do
            local c = if s < 0 then CYAN else ORANGE
            for i = 0, 5 do
                line(s * (290 - i * 5), -i * 2.4, s * (290 - i * 5), i * 2.4 + 0.1, 6, c[1], c[2], c[3])
            end
        end
    end

    if kind ~= "hud" then
        if th.neon_air then
            hand(-AIR_X, speed_angle(f.kt), 100, 196, 9, CYAN)
            hand(AIR_X, -90 + (f.alt % 1000) * 0.36, 100, 196, 9, MAGENTA)
            dtext(-AIR_X, 0, kt, 52, val, 2, 1)
            dtext(-AIR_X, 58, "KT", 22, dim, 0, 1)
            dtext(AIR_X, 0, ft, 42, val, 2, 1)
            dtext(AIR_X, 58, "FT", 22, dim, 0, 1)
        else
            dtext(-AIR_X, 76, kt .. " KT", 23, val, 2, 1)
            dtext(AIR_X, 76, ft .. " FT", 21, val, 2, 1)
            hand(-AIR_X, speed_angle(f.kt), -34, 186, 11, th.hand)
            cap_disc(-AIR_X, 24)
            hand(AIR_X, -90 + (f.alt % 10000) * 0.036, -26, 104, 19, th.hand)
            hand(AIR_X, -90 + (f.alt % 1000) * 0.36, -34, 182, 10, th.hand)
            cap_disc(AIR_X, 24)
        end
    end

    if kind == "round" then
        for _, m in { { -948, -118, f.eng }, { -948, 134, f.hp }, { 948, -118, (f.vs / 1000 + 4) / 8 }, { 948, 134, (f.g + 2) / 8 } } do
            shift = m[2]
            hand(m[1], 135 + 270 * math.clamp(m[3], 0, 1), -14, 80, 7, th.hand)
            cap_disc(m[1], 13)
            shift = 0
        end
    else
        for _, b in { { -4, f.eng, false }, { 130, f.hp, true } } do
            local v = math.clamp(b[2], 0, 1)
            local c = if b[3] and v < 0.3 then RED elseif b[3] and v < 0.6 then AMBER else val
            if v > 0.01 then
                rect(-1062, b[1], math.max(16, 190 * v), 16, c[1], c[2], c[3], 1, 8)
            end
            dtext(-967, b[1] - 24, string.format("%d %%", math.floor(v * 100 + 0.5)), 23, val, 2, 1)
        end
        dtext(-967, 228, if f.ground then digits(f.ground) .. " m" else "--", 27, val, 2, 1)
        dtext(967, -28, string.format("%.1f", f.g), 36, if math.abs(f.g) > 6 then RED else val, 2, 1)
        dtext(967, 104, vs, 30, val, 2, 1)
        dtext(967, 228, GEAR_TEXT[f.gear] or "--", 25, if f.gear == 0 then { 0.35, 1, 0.55 } else val, 2, 1)
    end
end

-- ---------------------------------------------------------------------------
-- Picture themes: rev counter, fuel, warning lights and turn signals
-- ---------------------------------------------------------------------------
table.insert(THEMES, { name = T("Modern", "Moderne FR"), photo = true })
table.insert(THEMES, { name = T("Green arc", "Arc vert"), photo = true, green = true })

local photo = {}
do
local FULL = { 1, 1, 1 } -- the picture's own colours
function photo.build(th: any)
    if th.green then
        table.insert(ops, { 5, -720, -640, "green_back", 1440, 1280, 1, 1, 1, 1, true })
        table.insert(ops, { 5, -720, -640, "green_marks", 1440, 1280, 1, 1, 1, 1, false })
        return
    end
    table.insert(ops, { 5, -720, -560, "modern_back", 1440, 1120, 1, 1, 1, 1, true })
    table.insert(ops, { 5, -720, -560, "modern_marks", 1440, 1120, 1, 1, 1, 1, false })
end
local function lamp(name: string, x: number, y: number, k: number, a: number)
    if a > 0.01 then
        pic(name, x - 80 * k, y - 80 * k, 160 * k, 160 * k, FULL, a * a_all)
    end
end
local function rev_angle(v: number): number
    return 156 + 228 * math.clamp(v / 9000, 0, 1)
end
local ICE, PALE, HOT = { 0.62, 0.90, 1 }, { 0.80, 0.88, 0.94 }, { 1, 0.42, 0.36 }
local function thousands(n: number): string
    local v = math.floor(n)
    return if v >= 1000 then string.format("%d %03d", v // 1000, v % 1000) else tostring(v)
end

function photo.draw(revs: number, pressure: number, now: number)
    if pic_state == -1 then -- pictures not drawn: plain dial, everything stays readable
        disc(0, 0, 505, 0.02, 0.045, 0.08, 0.95)
        ring(0, 0, 501, 7, 0.75, 0.88, 0.95)
        for i = 0, 9 do
            local d = math.rad(rev_angle(i * 1000))
            local c = if i >= 7 then HOT else WHITE
            line(math.cos(d) * 488, math.sin(d) * 488, math.cos(d) * 446, math.sin(d) * 446, 7, c[1], c[2], c[3])
            dtext(math.cos(d) * 398, math.sin(d) * 398, tostring(i), 40, c, 2, 1)
        end
    end
    local red = math.clamp((revs - 5600) / 900, 0, 1)
    pic("arc_left", -720, -560, 1440, 1120, FULL, (0.30 + 0.70 * math.clamp((pressure + 0.6) / 2, 0, 1)) * a_all)
    pic("arc_right", -720, -560, 1440, 1120, FULL, (0.15 + 0.85 * red) * a_all)

    -- turn signals: one rhythm for both sides
    local flash = if now % 0.72 < 0.38 then 1 else 0
    local both = ext.left and ext.right
    lamp("signal_left", -415, -468, 1, if ext.left then flash else 0)
    lamp("signal_right", 415, -468, 1, if ext.right then flash else 0)

    -- shift lights; all red and flashing in the red zone
    local lit = math.clamp((revs - 900) / (RED_RPM - 900), 0, 1) * 11
    local over = shift_light and revs >= RED_RPM
    for i = 0, 10 do
        if not (both and i >= 4 and i <= 6) then
            local d = math.rad(205 + 13 * i)
            local c = if over or i >= 9 then { 1, 0.16, 0.13 } elseif i >= 5 then { 1, 0.78, 0.16 } else { 0.30, 1, 0.38 }
            if (over and now % 0.16 < 0.08) or (not over and lit > i + 0.2) then
                pic("dot", math.cos(d) * 285 - 40, math.sin(d) * 285 - 40, 80, 80, c, a_all)
            end
        end
    end
    if both then
        rect(-86, -304, 172, 130, 0.02, 0.045, 0.08, 0.96, 20)
        lamp("hazard", 0, -232, 1.15, 0.35 + 0.65 * flash)
    end

    -- warning lights
    lamp("engine", -645, -35, 1, if ext.engine < 0.25 then 0.45 + 0.55 * flash elseif ext.engine < 0.6 then 1 else 0)
    lamp("tyre", -645, 75, 1, if ext.tyre then 1 else 0)
    lamp("handbrake", -645, 185, 1, if ext.brake then 1 else 0)
    lamp("low_beam", 645, -35, 1, if ext.head > 0 then 1 else 0)
    lamp("high_beam", 645, 75, 1, if ext.head > 1 then 1 else 0)
    lamp("body", 645, 185, 1, if ext.body < 0.45 then 1 else 0)

    -- speed and gear
    local kmh = tostring(math.min(999, math.floor(speed_kmh + 0.5)))
    dtext(0, -14, kmh, 128, ICE, 2, 1, 0.16)
    dtext(0, -18, kmh, 122, WHITE, 2, 1)
    dtext(0, 84, "km/h", 32, PALE, 0, 1)
    local gear = if mode == "N" and (ext.brake or not engine_on) then "P" else mode
    dtext(261, -10, gear, 84, WHITE, 2, 1)

    -- fuel
    local fuel = ext.fuel
    if fuel then
        local low = fuel < 0.12
        local c = if low then { 1, 0.24, 0.18 } else { 0.45, 0.86, 1 }
        local a = if low then 0.55 + 0.45 * flash else 1
        local n = math.ceil(20 * fuel)
        for pass = 1, 2 do
            local px, py
            for i = 0, n do
                local d = math.rad(130.6 - 81.2 * math.min(fuel, i / 20))
                local x, y = math.cos(d) * 346, math.sin(d) * 346 - 46
                if px then
                    line(px, py, x, y, if pass == 1 then 34 else 18, c[1], c[2], c[3], if pass == 1 then 0.16 * a else a)
                end
                px, py = x, y
            end
        end
        lamp("fuel", -292, 268, 1, if low then a else 0)
        dtext(0, 348, (if low then T("RESERVE - ", "RÉSERVE - ") else "") .. T("RANGE: ", "AUTONOMIE : ") .. thousands(fuel * odo.full) .. " km", 21, if low then HOT else PALE, 0, 1)
    else
        dtext(0, 348, T("FUEL: --", "ESSENCE : --"), 21, PALE, 0, 1, 0.6)
    end
    dtext(0, 450, thousands(odo.total) .. " km", 34, WHITE, 0, 1)

    -- glowing needle: blue, yellow, then red
    local t = math.clamp((revs - 3500) / 2600, 0, 1)
    local r, g, b = mix({ 0.45, 0.88, 1 }, WHITE, math.min(1, t * 2))
    if t > 0.5 then
        r, g, b = mix(WHITE, { 1, 0.78, 0.18 }, t * 2 - 1)
    end
    if revs >= RED_RPM then
        r, g, b = 1, 0.22, 0.16
    end
    local d = math.rad(rev_angle(revs))
    local cx, cy = math.cos(d), math.sin(d)
    for i = 0, 11 do -- fades and thins out towards the centre
        local p, q = 190 + 24.6 * i, 190 + 24.6 * (i + 1) + 0.5
        local k = (i + 1) / 12
        for h = 1, 3 do
            line(cx * p, cy * p, cx * q, cy * q, (4 + h * 8) * (0.4 + 0.6 * k), r, g, b, 0.13 * k)
        end
        line(cx * p, cy * p, cx * q, cy * q, 3 + 5 * k, r, g, b, k)
    end
    line(cx * 330, cy * 330, cx * 482, cy * 482, 4, 1, 1, 1, 0.9)
end

-- Arc drawn as segments, with a colour per position (0 to 1).
local function sweep(rad: number, d0: number, d1: number, part: number, n: number, w: number, a: number, tint: (number) -> (number, number, number))
    local count = math.ceil(n * part)
    for i = 0, count - 1 do
        local p, q = math.rad(d0 + (d1 - d0) * i / n), math.rad(d0 + (d1 - d0) * math.min(part, (i + 1.12) / n))
        local r, g, b = tint(i / n)
        line(math.cos(p) * rad, math.sin(p) * rad, math.cos(q) * rad, math.sin(q) * rad, w, r, g, b, a)
    end
end
local function green_tint(t: number): (number, number, number)
    local k = math.clamp((t * 8 - 6) / 1.1, 0, 1)
    return 0.25 + 0.75 * k, 1 - 0.80 * math.max(0, (k - 0.25) / 0.75), 0.50 - 0.35 * k
end
local function silver(_: number): (number, number, number)
    return 0.78, 0.82, 0.88
end

function photo.draw_green(revs: number, pressure: number, now: number)
    local base = oy
    oy += 70 * u -- dial centre
    local flash = if now % 0.72 < 0.38 then 1 else 0
    lamp("signal_left", -30, -620, 1.12, if ext.left then flash else 0)
    lamp("signal_right", 345, -620, 1.12, if ext.right then flash else 0)
    lamp("hazard", 157, -622, 1.2, if ext.left and ext.right then 0.35 + 0.65 * flash else 0)

    -- revs: the arc lights up to the value; outer arc = boost
    local part = math.clamp(revs / 8000, 0, 1)
    local over = shift_light and revs >= RED_RPM and now % 0.16 < 0.08
    for i, w in { 58, 40, 26 } do
        sweep(470 - (3 - i) * 7, 135, 315, part, 60, w, 0.05 + 0.03 * i, green_tint)
    end
    sweep(470, 135, 315, part, 60, 11, if over then 0.35 else 1, green_tint)
    sweep(520, 135, 315, math.clamp((pressure + 0.65) / 3, 0.02, 1), 60, 15, 0.95, silver)
    local d = math.rad(135 + 180 * part)
    line(math.cos(d) * 404, math.sin(d) * 404, math.cos(d) * 484, math.sin(d) * 484, 12, 1, 1, 1, 1)

    dtext(0, -62, tostring(math.min(999, math.floor(speed_kmh + 0.5))), 158, WHITE, 2, 1)
    dtext(0, 104, "km/h", 42, PALE, 0, 1)
    dtext(345, -27, if mode == "N" and (ext.brake or not engine_on) then "P" else mode, 104, WHITE, 2, 1)
    dtext(-524, 387, thousands(odo.total) .. " km", 38, WHITE, 0, 1)

    local fuel = ext.fuel
    if fuel then
        local low = fuel < 0.12
        sweep(390, 121, 41, fuel, 24, 24, if low then 0.45 + 0.55 * flash else 1, function(t: number): (number, number, number)
            if t < 0.24 then
                return 1, 0.30, 0.28
            end
            return 0.92, 0.94, 0.98
        end)
        if low then
            lamp("fuel", 54, 226, 1.15, 0.45 + 0.55 * flash)
        end
        dtext(56, 478, (if low then T("RESERVE: ", "RÉSERVE : ") else T("RANGE: ", "AUTONOMIE : ")) .. thousands(fuel * odo.full) .. " km", 32, if low then HOT else PALE, 0, 1)
    else
        dtext(56, 478, T("FUEL: --", "ESSENCE : --"), 32, PALE, 0, 1, 0.6)
    end

    -- warning lights: only the lit ones, on the right
    local row = 0
    for _, v in {
        { "low_beam", ext.head > 0 }, { "high_beam", ext.head > 1 }, { "handbrake", ext.brake }, { "engine", ext.engine < 0.6 },
        { "tyre", ext.tyre }, { "body", ext.body < 0.45 },
    } :: { { any } } do
        if v[2] then
            lamp(v[1], 520, -230 + row * 92, 1, 1)
            row += 1
        end
    end
    oy = base
end
end

local cache: { [string]: { any } } = {}
local cache_sig = ""
-- Records the static part of a theme (kept until something changes).
local function prepare(id: number, see_through: boolean)
    clear = id > 1 or see_through
    local sig = tostring(show_turbo) .. tostring(show_rpm)
    if sig ~= cache_sig then
        cache, cache_sig = {}, sig
    end
    local key = id .. tostring(clear)
    if cache[key] then
        ops = cache[key]
        return
    end
    ops = {}
    recording = true
    if THEMES[id].air then
        build_air(THEMES[id])
    elseif THEMES[id].photo then
        photo.build(THEMES[id])
    elseif id > 1 then
        build_theme(THEMES[id])
    else
        if show_turbo then
            build_turbo()
        end
        if show_rpm then
            build_rpm()
        end
        build_main()
    end
    recording = false
    cache[key] = ops
end

-- Widths left and right of the centre of the main dial.
local function extents(id: number): (number, number)
    if THEMES[id].air then
        return 1126, 1126
    end
    if THEMES[id].photo then
        return if THEMES[id].green then 665 else 720, if THEMES[id].green then 600 else 720
    end
    local euro = THEMES[id].euro
    return if show_turbo then (if euro then 938 elseif id > 1 then 1064 else 1070) else 512,
        if show_rpm then (if euro then 906 elseif id > 1 then 1064 else 778) else 512
end

local function half_height(id: number): number
    return if THEMES[id].air then 360 elseif THEMES[id].green then 640 elseif THEMES[id].photo then 560 else 512
end
local function draw_gauge(id: number, speed: number, revs: number, pressure: number, now: number)
    draw_static()
    if THEMES[id].air then
        draw_air(THEMES[id], flight)
        return
    end
    if THEMES[id].photo then
        (if THEMES[id].green then photo.draw_green else photo.draw)(revs, pressure, now)
        return
    end
    if id > 1 then
        draw_theme(THEMES[id], speed, revs, pressure, now)
        return
    end
    if show_rpm then
        local value = math.clamp(revs / MAX_RPM, 0, 1)
        rpm_bar(value, shift_light and revs >= RED_RPM and now % 0.16 < 0.08)
        needle(0, 24 - 46 * value, 606, 716, 11)
    end
    if show_turbo then
        needle(TX, 180 + 90 * math.clamp(pressure, -1, 2.5), 48, 196, 15)
        hub(TX, 0.56)
    end
    local text = string.format("%3d", math.min(999, math.floor(speed_kmh + 0.5)))
    for i = 1, 3 do
        digit(string.sub(text, i, i), -110 + (i - 1) * 64, 312, 40, 74)
    end
    digit(mode, 133, 293, 20, 34)
    needle(0, 135 + 270 * math.clamp(speed / MAX_KMH, 0, 1), 86, 379, 25)
    hub(0, 1)
end

local n_speed, n_rpm, n_boost = 0, 0, 0 -- smoothed needle values
local OPEN_TIME, CLOSE_TIME = 2.4, 1.15

-- Noise between 0 and 1, steady for a short moment.
local function noise(n: number, seed: number): number
    local v = math.sin(n * 12.9898 + seed * 78.233) * 43758.5453
    return v - math.floor(v)
end

local function ease(x: number): number
    local k = math.clamp(x, 0, 1)
    return 1 - (1 - k) ^ 3
end

-- Tinted, shifted copy of the picture (colour fringes).
local function ghost(dx: number, c: { number }, a: number)
    local ui = vise.ui
    for i, o in ipairs(ops) do
        if o[1] == 3 then
            local px = o[5] * u
            ui.draw_text_px(ox + (o[2] + dx) * u, oy + o[3] * u - px * 0.548, o[4], px, c[1], c[2], c[3], a, o[6], 1)
        elseif o[1] == 4 then
            local q = o[4] * u
            ui.draw_rect_outline(ox + (o[2] + dx) * u - q, oy + o[3] * u - q, q * 2, q * 2, c[1], c[2], c[3], a * 0.7, q, math.min(o[5], 10) * u)
        elseif o[1] == 5 and not o[11] then
            pic(o[4], o[2] + dx, o[3], o[5], o[6], c, a * 0.8)
        elseif o[1] == 1 and i % 3 == 0 then
            ui.draw_line(ox + (o[2] + dx) * u, oy + o[3] * u, ox + (o[4] + dx) * u, oy + o[5] * u, c[1], c[2], c[3], a, math.max(1, math.min(o[6], 8) * u))
        end
    end
end

-- Bright horizontal beam (a screen turning on or off).
local function beam(x: number, y: number, half: number, k: number, a: number)
    local ui = vise.ui
    for i = 4, 0, -1 do
        local h = math.max(1.5, (3 + i * i * 5) * k * u)
        local c = if i == 0 then WHITE else CYAN
        ui.draw_rect(x - half, y - h / 2, half * 2, h, c[1], c[2], c[3], a * (if i == 0 then 1 else 0.30 / i), h / 2)
    end
end

-- Disturbed picture: torn strips, colour ghosts, static, flicker.
-- rough: strength from 0 to 1; open: visible share of the height, from the centre.
local function broken(id: number, now: number, left: number, right: number, tall: number, rough: number, open: number, draw: () -> ())
    local ui = vise.ui
    local base, bx, by, bu = a_all, ox, oy, u
    local beat = math.floor(now * 15)
    local x0, w = bx - left * bu, (left + right) * bu
    local seen = tall * open -- visible half height, in units
    local burst = rough > 0.02 and noise(beat, 1) < 0.30 + 0.75 * rough
    local flick = 1
    if burst then
        flick = if noise(beat, 2) < 0.35 * rough then 0.18 else 1 - 0.40 * noise(beat, 3) * rough
    end
    a_all = base * flick
    a_back = a_all * op_back / 100
    if burst then
        local g = (26 + 70 * noise(beat, 11)) * rough
        ui.push_clip_rect(x0 - w * 0.2, by - seen * bu, w * 1.4, seen * 2 * bu)
        ghost(-g, CYAN, base * 0.55 * rough)
        ghost(g, { 1, 0.15, 0.40 }, base * 0.55 * rough)
        ui.pop_clip_rect()
        local y = -seen
        local shake = (noise(beat, 9) - 0.5) * 60 * rough * bu
        for i = 1, 6 do
            local h = if i == 6 then seen - y else math.min(seen - y, seen * 2 * (0.07 + 0.22 * noise(beat, 12 + i)))
            if h > 0 then
                local jump = if noise(beat, 30 + i) < 0.55 then (noise(beat, 20 + i) - 0.5) * 420 * rough else 0
                ox, oy = bx + jump * bu, by + shake
                cut_top, cut_bottom = y - shake / bu - 4, y + h - shake / bu + 4
                ui.push_clip_rect(x0 - w * 0.25, by + y * bu, w * 1.5, h * bu)
                draw()
                ui.pop_clip_rect()
                y += h
            end
        end
        cut_top, cut_bottom = -math.huge, math.huge
        ox, oy = bx, by
        for i = 1, 16 do -- static
            local len = w * (0.04 + 0.42 * noise(beat, 40 + i)) * (0.35 + rough)
            local c = if i % 3 == 0 then WHITE elseif i % 3 == 1 then CYAN else MAGENTA
            ui.draw_rect(x0 + (w - len) * noise(beat, 60 + i), by + (noise(beat, 80 + i) * 2 - 1) * seen * bu, len,
                math.max(1, tall * bu * (0.006 + 0.045 * noise(beat, 100 + i) ^ 2)), c[1], c[2], c[3], base * (0.20 + 0.65 * noise(beat, 120 + i)) * rough)
        end
    else
        local clip = open < 1
        if clip then
            ui.push_clip_rect(x0 - w * 0.1, by - seen * bu, w * 1.2, seen * 2 * bu)
        end
        draw()
        if clip then
            ui.pop_clip_rect()
        end
    end
    a_all = base
end

-- Start-up: a beam stretches, the screen opens, the picture fights the static, then settles.
local function draw_open(id: number, t: number, now: number, left: number, right: number, tall: number)
    local base = a_all
    local bx, by, bu = ox, oy, u
    local mid, half = bx + (right - left) / 2 * bu, (left + right) / 2 * bu
    if t < 0.13 then
        beam(mid, by, half * ease(t / 0.13), 0.6 + t * 8, base)
        return
    end
    local open = ease((t - 0.13) / 0.16)
    -- zoom with a slight overshoot
    local z = math.clamp((t - 0.13) / 0.36, 0, 1) - 1
    local scale = 0.62 + 0.38 * (1 + 2.7 * z ^ 3 + 1.7 * z ^ 2)
    u = bu * scale
    ox, oy = mid + (bx - mid) * scale, by
    local sweep = math.sin(math.clamp((t - 0.30) / 0.62, 0, 1) * math.pi) ^ 1.2
    local s_kmh, s_rpm, s_flight = speed_kmh, rpm, flight
    speed_kmh, rpm = math.max(speed_kmh, sweep * MAX_KMH), math.max(rpm, sweep * 6300)
    local f = table.clone(flight)
    f.kt, f.eng = math.max(f.kt, sweep * 400), math.max(f.eng, sweep)
    flight = f
    broken(id, now, left, right, tall * 1.02, math.clamp(1.15 - t * 1.45, 0, 1), open, function()
        draw_gauge(id, math.max(n_speed, sweep * MAX_KMH), math.max(n_rpm, sweep * 6300), math.max(n_boost, sweep * 2.3), now)
    end)
    speed_kmh, rpm, flight = s_kmh, s_rpm, s_flight
    if open < 0.98 then -- bright edges of the opening
        beam(mid, by - tall * open * u, half * 1.02, 0.8, base * (1 - open * 0.6))
        beam(mid, by + tall * open * u, half * 1.02, 0.8, base * (1 - open * 0.6))
    end
    local wave = (t - 0.20) / 0.34 -- shock wave
    if wave > 0 and wave < 1 then
        for i = 0, 2 do
            ring(0, 0, tall * (0.35 + 1.15 * ease(wave)) - i * 26, 12 - i * 3, CYAN[1], CYAN[2], CYAN[3], 0.75 * (1 - wave) ^ 1.5 / (i + 1))
        end
    end
    a_all = base
    ox, oy, u = bx, by, bu
end

-- Shut-down: the picture breaks up, closes to a line, then to a dot.
local function draw_close(id: number, t: number, now: number, left: number, right: number, tall: number)
    local base = a_all
    local bx, by, bu = ox, oy, u
    local mid, half = bx + (right - left) / 2 * bu, (left + right) / 2 * bu
    if t < 0.72 then
        local open = 1 - math.clamp((t - 0.40) / 0.32, 0, 1) ^ 2.2
        broken(id, now, left, right, tall, math.clamp(0.25 + t * 1.6, 0, 1), math.max(0.012, open), function()
            draw_gauge(id, n_speed, n_rpm, n_boost, now)
        end)
        if open < 0.98 then
            beam(mid, by - tall * open * bu, half * 1.02, 0.8, base * (1 - open))
            beam(mid, by + tall * open * bu, half * 1.02, 0.8, base * (1 - open))
        end
    else
        local k = (t - 0.72) / 0.28
        beam(mid, by, math.max(4 * bu, half * (1 - ease(k * 1.15))), 1.6 - k * 0.8, base * (1 - k ^ 4))
        if k > 0.5 then
            local d = (k - 0.5) * 2
            vise.ui.draw_rect(mid - 60 * bu * (1 - d), by - 60 * bu * (1 - d), 120 * bu * (1 - d), 120 * bu * (1 - d), 0.7, 0.97, 1, base * 0.35 * (1 - d), 60 * bu * (1 - d))
        end
    end
    a_all = base
    ox, oy, u = bx, by, bu
end

-- Picker: the selected theme in the middle, its neighbours on the sides.
local function draw_picker(sw: number, sh: number, now: number)
    local ui = vise.ui
    local c = COLORS[color]
    local mx, my = sw * (if pick_menu then 0.615 else 0.5), sh * 0.5
    local pw = math.min(sw * 0.74, sh * 1.32)
    local ph = pw * 0.41
    local x0, y0 = mx - pw / 2, my - ph / 2
    ui.draw_rect(x0, y0, pw, ph, 0.02, 0.023, 0.03, 0.88, ph * 0.04)
    ui.draw_rect_outline(x0, y0, pw, ph, c[1], c[2], c[3], 0.55, ph * 0.04, math.max(1, ph * 0.004))
    local cw, ch = pw * 0.50, ph * 0.66
    ui.draw_rect_outline(mx - cw / 2, my - ch * 0.52, cw, ch * 1.04, c[1], c[2], c[3], 1, ph * 0.03, math.max(2, ph * 0.008))

    -- demo values, so the needles move
    local s_kmh, s_rpm, s_boost, s_mode, s_top = speed_kmh, rpm, boost, mode, top_kmh
    local wave = 0.5 - 0.5 * math.cos(now * 1.1)
    speed_kmh, rpm, boost, mode, top_kmh = 30 + 190 * wave, 1200 + 5100 * wave, -0.4 + 2.3 * wave, "D", 220
    a_all, a_back = 1, 1
    local real, real_ext = flight, ext
    ext = { left = now % 6 < 4, right = now % 6 > 2, head = 1, brake = false, engine = 1, body = 1, tyre = false, fuel = 1 - wave * 0.95 }
    flight = { kt = 60 + 260 * wave, alt = 1500 + 6800 * wave, pitch = 14 * math.sin(now * 0.9), roll = 34 * math.sin(now * 0.7),
        hdg = (now * 14) % 360, vs = 2600 * math.sin(now * 1.1), g = 1 + 2.6 * wave, gear = if wave > 0.5 then 4 else 0,
        eng = 0.35 + 0.6 * wave, hp = 0.92, ground = 320 + 1900 * wave }
    for _, side in { -1, 1, 0 } do
        local id = pick_step(pick, side)
        local left, right = extents(id)
        local width = pw * (if side == 0 then 0.46 else 0.215)
        u = math.min(width / (left + right), ch * (if side == 0 then 0.94 else 0.5) / (2 * half_height(id)))
        ox = mx + side * pw * 0.372 + (left - right) / 2 * u
        oy = my
        prepare(id, false)
        draw_gauge(id, speed_kmh, rpm, boost, now)
        if side ~= 0 then
            ui.draw_text_px(mx + side * pw * 0.372, my + ph * 0.19, THEMES[id].name, ph * 0.042, 0.70, 0.73, 0.77, 1, 0, 1)
        end
    end
    speed_kmh, rpm, boost, mode, top_kmh = s_kmh, s_rpm, s_boost, s_mode, s_top
    flight, ext = real, real_ext

    ui.draw_text_px(mx, y0 + ph * 0.035, THEMES[pick].name, ph * 0.085, 1, 1, 1, 1, 2, 1)
    local list = if pick_air then PLANES else CARS
    local count = #list
    for i = 1, count do
        local on = list[i] == pick
        local d = ph * (if on then 0.026 else 0.016)
        local px = mx + (i - (count + 1) / 2) * ph * 0.05
        ui.draw_rect(px - d / 2, y0 + ph * 0.885 - d / 2, d, d, if on then c[1] else 0.5, if on then c[2] else 0.52, if on then c[3] else 0.55, 1, d / 2)
    end
    ui.draw_text_px(mx, y0 + ph * 0.92, if pick_menu
        then T("Left / Right: browse     Enter: apply     Back: cancel", "Gauche / Droite : défiler     Entrée : valider     Retour : annuler")
        else T("Delete or Left / Right: browse     Release Ctrl: apply     Backspace: cancel", "Suppr ou Gauche / Droite : défiler     Relâcher Ctrl : valider     Retour arrière : annuler"),
        ph * 0.044, 0.78, 0.80, 0.84, 1, 0, 1)
end

-- Panel with the placement sliders.
local function draw_sliders(sw: number, sh: number, gx: number, gy: number, gw: number, gh: number)
    local ui = vise.ui
    local c = COLORS[color]
    ui.draw_rect_outline(gx, gy, gw, gh, c[1], c[2], c[3], 0.7, sh * 0.01, math.max(1, sh * 0.0018))
    local pw, ph = sh * 0.62, sh * 0.27
    local mx = if adjust > 0 then sw * 0.615 else sw * 0.5
    local x0 = mx - pw / 2
    local y0 = if gy + gh / 2 > sh * 0.5 then sh * 0.08 else sh * 0.92 - ph -- on the other side of the screen from the dashboard
    ui.draw_rect(x0, y0, pw, ph, 0.02, 0.023, 0.03, 0.90, sh * 0.012)
    ui.draw_rect_outline(x0, y0, pw, ph, c[1], c[2], c[3], 0.55, sh * 0.012, math.max(1, sh * 0.0015))
    ui.draw_text_px(mx, y0 + ph * 0.05, T("Place the dashboard", "Placer le compteur"), ph * 0.125, 1, 1, 1, 1, 2, 1)
    local rows = {
        { T("Left", "Gauche"), T("Right", "Droite"), pos_x / 100, string.format("%d %%", math.floor(pos_x + 0.5)) },
        { T("Low", "Bas"), T("High", "Haut"), 1 - pos_y / 100, string.format("%d %%", math.floor(100.5 - pos_y)) },
        { T("Small", "Petit"), T("Large", "Grand"), (size - 40) / 210, string.format("%d %%", math.floor(size + 0.5)) },
    }
    local fs = ph * 0.088
    for i, row in rows do
        local on = adjust == i or adjust == 0
        local y = y0 + ph * (0.13 + i * 0.185)
        local bx, bw = x0 + pw * 0.20, pw * 0.52
        local shade = if on then 1 else 0.55
        if adjust == i then
            ui.draw_rect(x0 + pw * 0.02, y - ph * 0.075, pw * 0.96, ph * 0.15, c[1], c[2], c[3], 0.16, ph * 0.03)
        end
        ui.draw_text_px(bx - pw * 0.025, y - fs * 0.55, row[1], fs, shade, shade, shade, 1, 0, 2)
        ui.draw_text_px(bx + bw + pw * 0.025, y - fs * 0.55, row[2], fs, shade, shade, shade, 1, 0, 0)
        ui.draw_text_px(x0 + pw * 0.965, y - fs * 0.55, row[4], fs, shade, shade, shade, 1, 2, 2)
        local h = ph * 0.034
        ui.draw_rect(bx, y - h / 2, bw, h, 0.24, 0.26, 0.29, 1, h / 2)
        local w = math.max(h, bw * row[3])
        ui.draw_rect(bx, y - h / 2, w, h, c[1] * shade, c[2] * shade, c[3] * shade, 1, h / 2)
        local d = ph * (if adjust == i then 0.095 else 0.07)
        ui.draw_rect(bx + bw * row[3] - d / 2, y - d / 2, d, d, shade, shade, shade, 1, d / 2)
    end
    ui.draw_text_px(mx, y0 + ph * 0.86, if adjust == 0 then T("Ctrl + arrows: move     Ctrl + Page Up / Down: size", "Ctrl + flèches : déplacer     Ctrl + Page haut / bas : taille")
        elseif adjust < 3 then T("Left / Right: set     Enter: next slider     Back: cancel", "Gauche / Droite : régler     Entrée : jauge suivante     Retour : annuler")
        else T("Left / Right: set     Enter: done     Back: cancel", "Gauche / Droite : régler     Entrée : terminer     Retour : annuler"), ph * 0.074, 0.74, 0.77, 0.81, 1, 0, 1)
end

local last = vise.time.clock()

vise.ui.on_hud(function()
    local now = vise.time.clock()
    local dt = math.clamp(now - last, 0, 0.1)
    last = now
    local k = 1 - math.exp(-dt * 12) -- needle inertia
    n_speed += (speed_kmh - n_speed) * k
    n_rpm += (rpm - n_rpm) * k
    n_boost += (boost - n_boost) * k
    local placing = adjust > 0 or moving > 0
    -- on screen only while the engine runs (or while it is being placed)
    local want = placing or (shown and driving and engine_on)
    local open_time = if start_fx then OPEN_TIME else 0.5
    local close_time = if start_fx then CLOSE_TIME else 0.6
    if want and (phase == "off" or phase == "close" or replay) then
        phase, phase_at = if placing and not (driving and engine_on) then "on" else "open", now
    elseif not want and (phase == "on" or phase == "open") then
        phase, phase_at = "close", now
    end
    replay = false
    local halted = paused or now - tick_at > 0.25
    aim_fade = math.clamp(aim_fade + (if halted or (aiming and not placing) then dt / 0.12 else -dt / 0.25), 0, 1)
    local t = now - phase_at
    if phase == "open" and t >= open_time then
        phase = "on"
    elseif phase == "close" and t >= close_time then
        phase = "off"
    end
    visible = if phase == "off" then 0 else 1
    if pick == 0 and phase == "off" then
        return
    end
    local sw, sh = vise.ui.viewport_size()
    if sw <= 0 or sh <= 0 then
        return
    end
    if pick > 0 and not halted then
        draw_picker(sw, sh, now)
        return
    end

    if aim_fade >= 1 then
        return
    end

    local id = active_theme()
    local moving_fx = phase == "open" or phase == "close"
    prepare(id, op_back < 100 or op_all < 100 or moving_fx or aim_fade > 0)
    a_all = op_all / 100 * (1 - aim_fade)
    local left, right = extents(id)
    local tall = half_height(id)
    u = math.min(sh * BASE * size / 100 / 1024, sw / (left + right), sh / 1024)
    ox = left * u + (sw - (left + right) * u) * pos_x / 100
    oy = tall * u + (sh - 2 * tall * u) * pos_y / 100
    if moving_fx and start_fx then
        if phase == "open" then
            draw_open(id, t / open_time, now, left, right, tall)
        else
            draw_close(id, t / close_time, now, left, right, tall)
        end
    else
        if moving_fx then
            local k = math.clamp(t / (if phase == "open" then open_time else close_time), 0, 1)
            a_all *= if phase == "open" then k * k * (3 - 2 * k) else 1 - k * k * (3 - 2 * k)
        end
        a_back = a_all * op_back / 100
        if a_all > 0.005 then
            draw_gauge(id, n_speed, n_rpm, n_boost, now)
        end
    end
    if placing then
        draw_sliders(sw, sh, ox - left * u, oy - tall * u, (left + right) * u, 2 * tall * u)
    end
end)

-- ---------------------------------------------------------------------------
-- Options page in VISE Menu
-- ---------------------------------------------------------------------------
local bridge = MenuBridge.new()
local page = bridge:add_menu("dashboard_hud", T("Dashboard", "Compteur de vitesse"), T("Speed, revs, turbo and flight instruments.", "Turbo, vitesse et compte-tours."))

page:add_toggle("shown", T("Show the dashboard", "Afficher le compteur"), T("Shortcut: Ctrl + Home.", "Raccourci : Ctrl + Origine."), shown, function(on)
    shown = on
    changed()
end)
for _, kind in { { "theme_pick", T("Choose a theme (preview)", "Choisir un thème (aperçu)"), false }, { "air_pick", T("Choose an aircraft theme (preview)", "Choisir un thème d'avion (aperçu)"), true } } do
    page:add_action(kind[1] :: string, kind[2] :: string, T("Enter opens the previews, Left / Right to browse, Enter to apply.", "Entrée ouvre les aperçus, Gauche / Droite pour défiler, Entrée pour valider."), function()
        if pick > 0 and pick_menu and pick_air == kind[3] then
            pick_close(true)
        else
            pick_open(kind[3] :: boolean, true)
        end
    end)
end
page:add_toggle("air", T("Flight panel in planes and helicopters", "Tableau de bord en avion et hélico"), T("Replaces the car dashboard while you are in an aircraft.", "Remplace le compteur dès que tu montes dans un avion ou un hélico."), show_air, function(on)
    show_air = on
    changed()
end)
page:add_toggle("french", "Français", "Affiche le tableau de bord en français (au prochain chargement du script). French labels, from the next load.", french, function(on)
    vise.storage.set("french", on)
end)
page:add_toggle("start_fx", T("Start-up and shut-down effects", "Effets d'allumage et d'extinction"), T("Screen opening, static and needle sweep. Off: a plain fade.", "Ouverture, perturbation et balayage des aiguilles. Sans ça : simple fondu."), start_fx, function(on)
    start_fx = on
    replay = on and engine_on -- shows the effect right away
    changed()
end)
page:add_toggle("aim_hide", T("Hide while aiming or choosing a weapon", "Cacher en visant et au choix d'arme"), T("Fades out while the right mouse button is held or the weapon wheel is open, then comes back.", "S'efface avec le clic droit ou la roue des armes et vêtements, puis revient."), aim_hide, function(on)
    aim_hide = on
    changed()
end)
page:add_toggle("turbo", T("Turbo gauge", "Cadran turbo"), T("Boost simulated from revs and acceleration.", "Pression simulée selon le régime et l'accélération."), show_turbo, function(on)
    show_turbo = on
    changed()
end)
page:add_toggle("rpm", T("Rev counter", "Compte-tours"), T("Real engine rpm.", "Régime moteur réel."), show_rpm, function(on)
    show_rpm = on
    changed()
end)
page:add_toggle("shift", T("Flash in the red zone", "Clignote en zone rouge"), T("The rev bar flashes from 6,400 rpm.", "La barre clignote à partir de 6 400 tr/min."), shift_light, function(on)
    shift_light = on
    changed()
end)
page:add_action("bigger", T("Bigger (+10 %)", "Agrandir (+10 %)"), T("Shortcut: Ctrl + Page Up.", "Raccourci : Ctrl + Page haut."), function()
    size = math.min(250, size + 10)
    changed()
end)
page:add_action("smaller", T("Smaller (-10 %)", "Réduire (-10 %)"), T("Shortcut: Ctrl + Page Down.", "Raccourci : Ctrl + Page bas."), function()
    size = math.max(40, size - 10)
    changed()
end)
page:add_action("back_less", T("Background: more see-through", "Fond plus transparent"), T("Dial faces and housing, 0 to 100 %.", "Fond des cadrans et du boîtier, de 0 à 100 %."), function()
    op_back = math.max(0, op_back - 10)
    changed()
end)
page:add_action("back_more", T("Background: more solid", "Fond plus opaque"), T("Dial faces and housing, 0 to 100 %.", "Fond des cadrans et du boîtier, de 0 à 100 %."), function()
    op_back = math.min(100, op_back + 10)
    changed()
end)
page:add_action("all_less", T("Dashboard: more see-through", "Compteur plus transparent"), T("The whole dashboard, 20 to 100 %.", "Compteur entier, de 20 à 100 %."), function()
    op_all = math.max(20, op_all - 10)
    changed()
end)
page:add_action("all_more", T("Dashboard: more solid", "Compteur plus opaque"), T("The whole dashboard, 20 to 100 %.", "Compteur entier, de 20 à 100 %."), function()
    op_all = math.min(100, op_all + 10)
    changed()
end)
page:add_action("color", T("Next needle colour", "Couleur suivante"), T("Red, orange, blue, green, purple, white. Shortcut: Ctrl + End.", "Rouge, orange, bleu, vert, violet, blanc. Raccourci : Ctrl + Fin."), function()
    color = color % #COLORS + 1
    changed()
end)
page:add_action("adjust", T("Place the dashboard (sliders)", "Placer le compteur (jauges)"), T("Enter opens the left/right, low/high and size sliders. Left / Right to set them.", "Entrée ouvre les jauges gauche/droite, bas/haut et taille. Gauche / Droite pour régler."), function()
    if adjust == 0 then
        adjust_undo = { pos_x, pos_y, size }
        pick = 0
    end
    adjust, adjust_idle = (adjust + 1) % 4, 0
    if adjust == 0 then
        moving = 0
    end
end)
page:add_action("place", T("Next quick position", "Position rapide suivante"), T("Goes around the screen: corners, edges and middles.", "Fait le tour de l'écran : coins, bords et milieux."), function()
    local spots = { { 97, 94 }, { 50, 96 }, { 3, 94 }, { 3, 50 }, { 3, 4 }, { 50, 3 }, { 97, 4 }, { 97, 50 } }
    local best, near = 1, math.huge
    for i, s in spots do
        local d = (pos_x - s[1]) ^ 2 + (pos_y - s[2]) ^ 2
        if d < near then
            best, near = i, d
        end
    end
    local s = spots[if near < 1 then best % #spots + 1 else best]
    pos_x, pos_y, moving = s[1], s[2], 1.5
    changed()
end)
page:add_action("reset", T("Reset", "Réinitialiser"), T("Default size, opacity, position and colour.", "Remet la taille, l'opacité, la position et la couleur d'origine."), function()
    size, color = 100, 1
    pos_x, pos_y = if in_air then 50 else 97, if in_air then 97 else 94
    op_back, op_all = 100, 100
    changed()
end)

-- Shows the current values in the menu rows.
local shown_labels = ""
local function labels()
    local key = string.format("%d/%d/%d/%d", math.floor(op_back + 0.5), math.floor(op_all + 0.5), theme, air_theme)
    if key == shown_labels then
        return
    end
    shown_labels = key
    page:set_label("theme_pick", T("Choose a theme (preview): ", "Choisir un thème (aperçu) : ") .. THEMES[theme].name)
    page:set_label("air_pick", T("Choose an aircraft theme: ", "Choisir un thème d'avion : ") .. string.gsub(THEMES[air_theme].name, T("Aircraft: ", "Avion : "), ""))
    page:set_label("back_less", string.format(T("Background: more see-through (%d %%)", "Fond plus transparent (%d %%)"), op_back))
    page:set_label("back_more", string.format(T("Background: more solid (%d %%)", "Fond plus opaque (%d %%)"), op_back))
    page:set_label("all_less", string.format(T("Dashboard: more see-through (%d %%)", "Compteur plus transparent (%d %%)"), op_all))
    page:set_label("all_more", string.format(T("Dashboard: more solid (%d %%)", "Compteur plus opaque (%d %%)"), op_all))
    bridge:sync()
end
labels()
bridge:sync(true)

poll_menu = function()
    bridge:poll()
    labels()
end

vise.log("dashboard_hud: loaded")
