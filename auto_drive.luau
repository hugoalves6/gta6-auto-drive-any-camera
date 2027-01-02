--!strict
-- Auto drive to the map waypoint in any camera.
-- Tap D-pad down (held, it is the game's own list), then A, turns it on and off.
-- On a keyboard: Down, then Enter.
-- While it drives, RT / LT (W / S) change speed: slow, normal, fast, reckless.
-- Only the same buttons give the car back.
-- Slow and normal keep to what police stop you for: limit, lights, headlights.

local UI = require("ui_kit")
local Vise = require("vise_helpers")

local DRIVE_CONTROLS = { "INPUT_VEH_ACCELERATE", "INPUT_VEH_BRAKE", "INPUT_VEH_HANDBRAKE", "INPUT_VEH_MOVE_LR" }
local TAP_S = 0.3 -- down for longer is a hold, for the game's list
local MENU_S = 2.0 -- A still counts this long after a tap
local PAUSE_GAP_S = 0.5
-- shortcut: the game's button list can't be read, so our rows sit above its three;
-- raise this if a longer list or another mod is in the way
local ROWS_UP = 3
local ROW_H = UI.look.u(50) -- the game's own row spacing, measured from screenshots
local LIMIT_HOLD_MS = 1000 -- at junctions the limit flickers between two roads
local SLOW_SHARE = 0.75 -- of the road's limit
local FAST_SPEED = 80 / 2.237 -- 80 mph, meant to outrun the tracker in stolen cars
local MODES = { "slow", "normal", "fast", "reckless" }
-- shortcut: GTA V's flag meanings (swerve round moving and stopped cars, off the road if need be, short cuts, change lanes, oncoming
-- lanes; no stopping for cars, people or lights), check them in game on this build
local RECKLESS_FLAGS = 0xC032C
local ROAD_FLAGS = 0x104083 -- the autopilot's own default
-- The game's autopilot works in stages. 3 follows the GPS route; it falls back to 2, a crawl,
-- after a missed turn, and is then asked for 3 again.
local ROUTE_STAGE = 3
local STAGE_CHECK_MS = 3000 -- each new request makes it start over, so not too often
local ARRIVING_M = 60 -- it parks on the road, some way from the waypoint
local PARKED_MS = 2000
local GPS_SLOT = 0 -- the player's waypoint
local OFF_ROUTE_M = 30 -- wide enough for big roads and overtaking
-- The autopilot keeps its first route, even after a missed turn. It only takes the GPS's
-- present one when its target moves by more than a metre.
local NUDGE_M = 1.5

local active_veh: string? = nil
local wx, wy, wz = 0.0, 0.0, 0.0
local route: { vector } = {} -- the GPS route when the autopilot last took one
local nudge = 0.0
local stage_ms = 0.0
local moving_ms = 0.0 -- when the car last moved, or was still on its way
local mode = 2
local driver_reckless = false
local road_limit = 13.0 -- m/s, until the game gives one; then the last one it gave
local speed = 0.0
local seen_limit, seen_ms = 0.0, 0.0
local faster_was, slower_was = false, false
local down_s = 0.0
local menu_s = 0.0
local accept_was = false
local can_start = false
local last_ms = vise.perf.now_ms()
local message = ""
local message_left = 0.0

local function say(text: string)
    message = text
    message_left = 2.5
    vise.log("auto_drive: " .. text)
end

-- The pedals change speed here, so the game must not act on them too.
local function block_driving()
    for _, name in DRIVE_CONTROLS do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, vise.joaat(name), false)
    end
end

-- How hard the AI drives: without this it creeps through bends and dirt even at top speed.
-- shortcut: the game's own values can't be read, so leaving reckless sets the middle ones.
local function set_driver(ped: string?, reckless: boolean)
    if not ped or reckless == driver_reckless then
        return
    end
    driver_reckless = reckless
    for name, value in {
        ["PED::SET_DRIVER_ABILITY"] = 1.0,
        ["PED::SET_DRIVER_AGGRESSIVENESS"] = if reckless then 1.0 else 0.5,
        ["PED::SET_DRIVER_RACING_MODIFIER"] = if reckless then 1.0 else 0.0,
    } do
        local ok, err = pcall(vise.native.call, name, "h,f32->", ped, value)
        if not ok then
            vise.log("auto_drive: " .. name .. " failed: " .. tostring(err))
        end
    end
end

local function stop(ped: string?, why: string)
    if active_veh then
        local cleared, problem = pcall(vise.native.call, "TASK::CLEAR_VEHICLE_TASKS", "h->", active_veh)
        if not cleared then
            vise.log("auto_drive: could not clear the autopilot: " .. tostring(problem))
        end
    end
    active_veh = nil
    set_driver(Vise.player_ped(), false)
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

local function lights_on_at_night(veh: string)
    local ok, state = pcall(vise.native.call, "VEHICLE::_GET_HEADLIGHT_STATE", "h->i32", veh)
    if ok and state == Vise.VEHICLE_LIGHTS.OFF and Vise.is_night_time() then
        Vise.set_vehicle_lights(veh, Vise.VEHICLE_LIGHTS.ON)
    end
end

-- m/s for the current mode; the game's driving AI slows down for curves itself.
local function wanted_speed(veh: string): number
    local ok, limit = pcall(vise.native.call, "VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE", "h,b->f32", veh, false)
    -- Junctions and off-road give no usable limit: keep the last one.
    if ok and type(limit) == "number" and limit >= 2 and limit <= 60 then
        local now = vise.perf.now_ms()
        if math.abs(limit - seen_limit) > 0.5 then
            seen_limit, seen_ms = limit, now
        end
        if not active_veh or now - seen_ms > LIMIT_HOLD_MS then
            road_limit = limit
        end
    end
    if MODES[mode] == "fast" then
        return FAST_SPEED
    end
    if MODES[mode] == "reckless" then
        local ok, top = pcall(vise.native.call, "VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED", "h->f32", veh)
        if ok and type(top) == "number" and top > 0 then
            return top
        end
    end
    return if MODES[mode] == "slow" then road_limit * SLOW_SHARE else road_limit
end

local function gps_route(): { vector }
    local points = {}
    local ok, count = pcall(vise.native.call, "PATH::_GET_POINTS_COUNT_OF_ROUTE_IN_GPS_SLOT", "i32->i32", GPS_SLOT)
    if not ok or type(count) ~= "number" then
        return points
    end
    local index, out = buffer.create(4), buffer.create(16)
    for i = 0, count - 1 do
        buffer.writei32(index, 0, i)
        local read, found = pcall(vise.native.call, "PATH::_GET_POINT_OF_ROUTE_IN_GPS_SLOT", "i32,buf,buf->b", GPS_SLOT, index, out)
        if not read or found ~= true then
            break
        end
        table.insert(points, vector.create(buffer.readf32(out, 0), buffer.readf32(out, 4), 0))
    end
    return points
end

local function left_route(veh: string): boolean
    if #route < 2 then
        route = gps_route() -- it was still being worked out
        return false
    end
    local ok, cx, cy = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", veh, true)
    if not ok then
        return false
    end
    local car = vector.create(cx, cy, 0)
    for i = 2, #route do
        local from, way = route[i - 1], route[i] - route[i - 1]
        local along = math.clamp(vector.dot(car - from, way) / math.max(0.01, vector.dot(way, way)), 0, 1)
        if vector.magnitude(from + way * along - car) < OFF_ROUTE_M then
            return false
        end
    end
    return true
end

-- new_route: take the route the GPS shows now, instead of keeping the one it has.
local function drive(veh: string, x: number, y: number, z: number, new_route: boolean): boolean
    wx, wy, wz = x, y, z
    if new_route then
        nudge = NUDGE_M - nudge
        route = gps_route()
    end
    set_driver(Vise.player_ped(), MODES[mode] == "reckless")
    speed = wanted_speed(veh)
    stage_ms = vise.perf.now_ms()
    local ok, err = pcall(vise.native.call, "TASK::_TASK_VEHICLE_AUTOPILOT_TO_COORD", "h,i32,v3,f32,i32->",
        veh, ROUTE_STAGE, x + nudge, y, z, speed, if MODES[mode] == "reckless" then RECKLESS_FLAGS else ROAD_FLAGS)
    if not ok then
        vise.log("auto_drive: the drive task failed: " .. tostring(err))
    end
    return ok
end

-- Off the route stage: arriving when the waypoint is near, lost when it is not.
local function off_route_stage(veh: string): (boolean, boolean)
    local ok, stage = pcall(vise.native.call, "TASK::_GET_CAR_AUTOPILOT_STATE", "h->i32", veh)
    local fine, cx, cy = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", veh, true)
    if not ok or not fine or stage == ROUTE_STAGE then
        return false, false
    end
    local near = math.sqrt((cx - wx) ^ 2 + (cy - wy) ^ 2) < ARRIVING_M
    return near, not near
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

    local down = vise.input.pad_is_down("DPAD_DOWN") or vise.input.is_down("DOWN")
    if down then
        down_s += elapsed
    elseif down_s > 0 then
        menu_s = if down_s < TAP_S then MENU_S else 0
        down_s = 0
    else
        menu_s = math.max(0, menu_s - elapsed)
    end
    local accept = vise.input.pad_is_down("A") or vise.input.is_down("ENTER")
    local toggled = (down or menu_s > 0) and accept and not accept_was
    accept_was = accept
    -- Only new presses count: gas is often still held when auto drive starts.
    local faster = vise.input.pad_is_down("RT") or vise.input.is_down("W")
    local slower = vise.input.pad_is_down("LT") or vise.input.is_down("S")
    local step = (if faster and not faster_was then 1 else 0) - (if slower and not slower_was then 1 else 0)
    faster_was, slower_was = faster, slower

    if elapsed > PAUSE_GAP_S then
        menu_s = 0 -- presses from before a pause do not count
        return
    end
    can_start = false
    if not active_veh and not down and menu_s <= 0 then
        return
    end

    local ped = Vise.player_ped()
    local veh = ped and driven_vehicle(ped)
    local has_waypoint, x, y, z = Vise.get_waypoint_coords()
    -- The cinematic camera has the game's own auto drive.
    can_start = not active_veh and veh ~= nil and has_waypoint and not in_cinematic()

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
                lights_on_at_night(active_veh)
            end
            -- Each new task makes the AI start over, so not while it waits at a junction.
            local ok, moving = pcall(vise.native.call, "ENTITY::GET_ENTITY_SPEED", "h->f32", active_veh)
            local new_speed = math.abs(wanted_speed(active_veh) - speed) > 0.5 and not (ok and moving < 3)
            local arriving, off_route = off_route_stage(active_veh)
            local check = now - stage_ms > STAGE_CHECK_MS and not arriving
            local missed = check and left_route(active_veh)
            local lost = check and off_route
            if missed then
                vise.log("auto_drive: off the route, taking the GPS's present one")
            end
            if not (arriving and ok and moving < 0.5) then
                moving_ms = now
            end
            if now - moving_ms > PARKED_MS then
                stop(ped, "arrived")
            elseif (mode_changed or moved or new_speed or lost or missed) and not drive(active_veh, x, y, z, moved or missed) then
                stop(ped, "the game refused the new route")
            end
        end
    elseif toggled and can_start then
        if drive(veh :: string, x, y, z, true) then
            active_veh = veh
            moving_ms = now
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

local function row_y(row: number): number
    return UI.look.hints.cap_top - (ROWS_UP + row) * ROW_H
end

-- One row as the game draws them: words, then two buttons, against the right edge.
local function two_buttons(row: number, words: string, first: { any }, second: { any })
    local left = UI.hints({ { second[1], "", second[2] } }, nil, row_y(row))
    UI.hints({ { first[1], words, first[2] } }, left + UI.look.u(10), row_y(row))
end

UI.hud(function()
    if down_s >= TAP_S then
        return -- the game shows its own list now
    end
    if active_veh then
        local H = UI.look.hints
        UI.text("AUTO DRIVE: " .. string.upper(MODES[mode]), UI.draw.width() - H.right, row_y(2),
            { size = UI.draw.cap_size(H.cap, "heavy"), face = "heavy", align = "right", capline = true })
        two_buttons(1, "Speed", { "btn_lt", mode == 1 }, { "btn_rt", mode == #MODES })
        two_buttons(0, "Stop", { "btn_dpad_down" }, { "accept" })
    elseif menu_s > 0 and can_start then
        UI.hints({ { "accept", "Auto drive" } }, nil, row_y(0))
    elseif message_left > 0 then
        UI.text(message, 40, 40, { size = 28, face = "heavy" })
    end
end)
vise.on_tick(UI.tick)
