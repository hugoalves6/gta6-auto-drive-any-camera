--!strict
-- Auto drive to the map waypoint in any camera, on the cinematic camera's own button.
-- Hold pad B, or its keys in bindings.ini (R, Backspace), to turn it on and off.
-- While it drives, RT / LT (W / S) change speed: slow, normal, fast, reckless.
-- As in the cinematic camera, only B gives the car back.
-- Slow and normal keep to what police stop you for: limit, lights, lane, headlights.

local UI = require("ui_kit")
local Vise = require("vise_helpers")

-- shortcut: B's keyboard keys copied from bindings.ini, change them here if you rebind B
local TOGGLE_KEYS = { "R", "BACKSPACE" }
local DRIVE_CONTROLS = { "INPUT_VEH_ACCELERATE", "INPUT_VEH_BRAKE", "INPUT_VEH_HANDBRAKE", "INPUT_VEH_MOVE_LR" }
local HOLD_S = 0.5
local PAUSE_GAP_S = 0.5
local SLOW_SHARE = 0.75 -- of the road's limit
local MODES = { "slow", "normal", "fast", "reckless" }
-- shortcut: GTA V's flag meanings (swerve round cars, short cuts, change lanes, oncoming
-- lanes; no stopping for cars, people or lights), check them in game on this build
local RECKLESS_FLAGS = 0xC0224
local WRONG_SIDE_S = 1.5 -- against the traffic this long: slow down (police act at 6 s)
local WRONG_SIDE_SPEED = 8.0 -- m/s, under the 9 m/s police need

local active_veh: string? = nil
local wx, wy, wz = 0.0, 0.0, 0.0
local mode = 2
local road_limit = 13.0 -- m/s, until the game gives one; then the last one it gave
local speed = 0.0
local speed_set_ms = 0.0
local against_s = 0.0
local faster_was, slower_was = false, false
local held_s = 0.0
local last_ms = vise.perf.now_ms()
local message = ""
local message_left = 0.0

local function say(text: string)
    message = text
    message_left = 2.5
    vise.log("auto_drive: " .. text)
end

local function toggle_down(): boolean
    for _, key in TOGGLE_KEYS do
        if vise.input.is_down(key) then
            return true
        end
    end
    return vise.input.pad_is_down("B")
end

-- The pedals change speed here, so the game must not act on them too.
local function block_driving()
    for _, name in DRIVE_CONTROLS do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, vise.joaat(name), false)
    end
end

local function stop(ped: string?, why: string)
    active_veh = nil
    if ped then
        local ok, err = pcall(vise.native.call, "TASK::CLEAR_PED_TASKS", "h,b->", ped, false)
        if not ok then
            vise.log("auto_drive: could not clear the drive task: " .. tostring(err))
        end
    end
    say("Auto drive off: " .. why)
end

local function driven_vehicle(ped: string): string?
    local veh = Vise.current_vehicle(ped)
    if not veh then
        return nil
    end
    local ok, driver = pcall(vise.native.call, "VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
    return if ok and driver == ped then veh else nil
end

local function lawful(): boolean
    return mode <= 2
end

-- Builds up while the game says you drive against the traffic, and drains after.
local function watch_lane(elapsed: number)
    local ok_id, id = pcall(vise.native.call, "PLAYER::PLAYER_ID", "->i32")
    if not ok_id then
        return
    end
    local ok, ms = pcall(vise.native.call, "PLAYER::GET_TIME_SINCE_PLAYER_DROVE_AGAINST_TRAFFIC", "i32->i32", id)
    local against = ok and type(ms) == "number" and ms >= 0 and ms < 600
    against_s = math.clamp(against_s + (if against then elapsed else -elapsed), 0, 3)
end

local function lights_on_at_night(veh: string)
    local ok, state = pcall(vise.native.call, "VEHICLE::_GET_HEADLIGHT_STATE", "h->i32", veh)
    if ok and state == Vise.VEHICLE_LIGHTS.OFF and Vise.is_night_time() then
        Vise.set_vehicle_lights(veh, Vise.VEHICLE_LIGHTS.ON)
    end
end

-- m/s for the current mode; the game's driving AI slows down for curves itself.
local function wanted_speed(veh: string): number
    if not lawful() then
        local ok, top = pcall(vise.native.call, "VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED", "h->f32", veh)
        if ok and type(top) == "number" and top > 0 then
            return top
        end
    end
    local ok, limit = pcall(vise.native.call, "VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE", "h,b->f32", veh, false)
    -- Junctions and off-road give no usable limit: keep the last one.
    if ok and type(limit) == "number" and limit >= 2 and limit <= 60 then
        road_limit = limit
    end
    local lawful_speed = if MODES[mode] == "slow" then road_limit * SLOW_SHARE else road_limit
    return if lawful() and against_s > WRONG_SIDE_S then math.min(lawful_speed, WRONG_SIDE_SPEED) else lawful_speed
end

local function drive(veh: string, x: number, y: number, z: number): boolean
    wx, wy, wz = x, y, z
    speed = wanted_speed(veh)
    speed_set_ms = vise.perf.now_ms()
    local ok, err = pcall(vise.native.call, "TASK::_TASK_VEHICLE_DRIVE_TO_COORD_2", "h,v3,f32,i32,i32,f32,f32->",
        veh, x, y, z, speed, Vise.AUTO_DRIVE_MODE,
        if MODES[mode] == "reckless" then RECKLESS_FLAGS else Vise.AUTO_DRIVE_FLAGS,
        Vise.AUTO_DRIVE_STOP_RANGE, Vise.AUTO_DRIVE_STRAIGHT_DIST)
    if not ok then
        vise.log("auto_drive: the drive task failed: " .. tostring(err))
    end
    return ok
end

local function in_cinematic(): boolean
    local ok, on = pcall(vise.native.call, "CAMERA::IS_CINEMATIC_CAM_RENDERING", "->b")
    return ok and on == true
end

vise.on_tick(function(_dt: number)
    -- Real time: a long gap between ticks means the game was paused, as on the map.
    local now = vise.perf.now_ms()
    local elapsed = (now - last_ms) / 1000
    last_ms = now
    message_left = math.max(0, message_left - elapsed)

    -- True once per hold, on the tick it reaches HOLD_S.
    local held_before = held_s
    held_s = if toggle_down() then held_s + elapsed else 0
    local toggled = held_before < HOLD_S and held_s >= HOLD_S
    -- Only new presses count: gas is often still held when auto drive starts.
    local faster = vise.input.pad_is_down("RT") or vise.input.is_down("W")
    local slower = vise.input.pad_is_down("LT") or vise.input.is_down("S")
    local step = (if faster and not faster_was then 1 else 0) - (if slower and not slower_was then 1 else 0)
    faster_was, slower_was = faster, slower

    if elapsed > PAUSE_GAP_S then
        held_s = math.huge -- the B that closes the map does not count until released
        return
    end
    if not active_veh and not toggled then
        return
    end

    local ped = Vise.player_ped()
    local veh = ped and driven_vehicle(ped)
    local has_waypoint, x, y, z = Vise.get_waypoint_coords()

    if active_veh then
        if not ped or veh ~= active_veh then
            stop(nil, "you left the driver's seat")
        elseif toggled then
            stop(ped, "button")
        elseif not has_waypoint then
            stop(ped, "waypoint reached or removed")
        else
            block_driving()
            local new_mode = math.clamp(mode + step, 1, #MODES)
            local mode_changed = new_mode ~= mode
            mode = new_mode
            local moved = math.abs(x - wx) + math.abs(y - wy) > 1
            if lawful() then
                watch_lane(elapsed)
                lights_on_at_night(active_veh)
            end
            -- Slow down at once, but speed up at most once a second: a limit may flicker.
            local change = wanted_speed(active_veh) - speed
            local new_speed = change < -0.5 or (change > 0.5 and now - speed_set_ms > 1000)
            if (mode_changed or moved or new_speed) and not drive(active_veh, x, y, z) then
                stop(ped, "the game refused the new route")
            end
        end
    elseif veh and has_waypoint and not in_cinematic() then
        -- In the cinematic camera the game's own auto drive answers this button.
        against_s = 0
        if drive(veh, x, y, z) then
            active_veh = veh
            say("Auto drive on: " .. MODES[mode])
        else
            say("Auto drive could not start")
        end
    end
end)

vise.on_unload(function()
    if active_veh and vise.native.available() then
        stop(Vise.player_ped(), "script reloaded")
    end
end)

UI.hud(function()
    if active_veh then
        local left = UI.hints({
            { "btn_lt", "Slower", mode == 1 },
            { "btn_rt", "Faster", mode == #MODES },
            { "back", "Hold to stop" },
        })
        UI.text("AUTO DRIVE: " .. string.upper(MODES[mode]), left, UI.look.hints.cap_top,
            { size = UI.draw.cap_size(UI.look.hints.cap, "heavy"), face = "heavy", align = "right", capline = true })
    elseif message_left > 0 then
        UI.text(message, 40, 40, { size = 28, face = "heavy" })
    end
end)
vise.on_tick(UI.tick)
