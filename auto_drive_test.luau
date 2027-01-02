-- Self-check with a fake game. Run from this folder:
--   sed '/^--INSERT/r auto_drive.luau' auto_drive_test.luau > run.luau && luau run.luau
local ticks, unload, draw = {}, nil, nil
local clock, keys = 0, {}
local g = { wp = true, x = 100, cine = false, seat = "ped", veh = "car", drives = 0, clears = 0, limit = 20, speed = 0, flags = 0, blocked = 0, hints = 0, lights = 0, night = false, car = { 0, 0 }, route = {} }
local env = {
    require = function(name)
        if name == "ui_kit" then
            return {
                hud = function(f) draw = f end, tick = function() draw() end, text = function() end,
                hints = function(l, _, y)
                    g.hints += 1
                    g.offer = l[1][2] == "Auto drive"
                    if l[1][1] == "btn_rt" then g.at_end = l[1][3] end
                    assert(y <= 1002 - 3 * 50, "clear of the game's three rows")
                    return 100
                end,
                look = { u = function(v) return v end, hints = { cap_top = 1002, cap = 1, right = 32 } },
                draw = { cap_size = function() return 1 end, width = function() return 1920 end },
            }
        end
        return {
            current_vehicle = function() return g.veh end,
            player_ped = function() return "ped" end,
            get_waypoint_coords = function() return g.wp, g.x, g.y or 0, 0 end,
            AUTO_DRIVE_MODE = 0, AUTO_DRIVE_STOP_RANGE = 5, AUTO_DRIVE_STRAIGHT_DIST = 8,
            VEHICLE_LIGHTS = { OFF = 1, ON = 2 },
            is_night_time = function() return g.night end,
            set_vehicle_lights = function(_, m) g.lights = m; return true end,
        }
    end,
    vise = {
        log = function() end,
        joaat = function(n) return n end,
        perf = { now_ms = function() return clock end },
        input = {
            pad_is_down = function(k) return keys[k] == true end,
            is_down = function(k) return keys[k] == true end,
        },
        native = {
            available = function() return true end,
            call = function(name, _, ...)
                if name == "TASK::_TASK_VEHICLE_AUTOPILOT_TO_COORD" then
                    local _, stage, x, _, _, s, f = ...
                    assert(stage == 3); g.drives += 1; g.speed = s; g.flags = f; g.tx = x; g.stage = 3
                    return
                end
                if name == "TASK::_GET_CAR_AUTOPILOT_STATE" then return g.stage end
                if name == "TASK::CLEAR_VEHICLE_TASKS" then return end
                if name == "PAD::DISABLE_CONTROL_ACTION" then g.blocked += 1; return end
                if name == "VEHICLE::_GET_HEADLIGHT_STATE" then return g.lights end
                if name == "TASK::CLEAR_PED_TASKS" then g.clears += 1; return end
                if name == "VEHICLE::GET_PED_IN_VEHICLE_SEAT" then return g.seat end
                if name == "CAMERA::IS_CINEMATIC_CAM_RENDERING" then return g.cine end
                if name == "VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED" then return 60 end
                if name == "VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE" then return g.limit end
                if string.find(name, "PED::SET_DRIVER_") then local _, v = ...; g[name] = v; return end
                if name == "ENTITY::GET_ENTITY_SPEED" then return g.v or 20 end
                if name == "ENTITY::GET_ENTITY_COORDS" then return g.car[1], g.car[2], 0 end
                if name == "PATH::_GET_POINTS_COUNT_OF_ROUTE_IN_GPS_SLOT" then return #g.route end
                if name == "PATH::_GET_POINT_OF_ROUTE_IN_GPS_SLOT" then
                    local _, index, out = ...
                    local p = g.route[buffer.readi32(index, 0) + 1]
                    buffer.writef32(out, 0, p[1]); buffer.writef32(out, 4, p[2])
                    return true
                end
                error("unexpected native " .. name)
            end,
        },
        on_tick = function(f) table.insert(ticks, f) end,
        on_unload = function(f) unload = f end,
        ui = { on_hud = function() end, draw_text = function() end },
    },
}
for k, v in env do getfenv()[k] = v end
--INSERT auto_drive.luau

local function step(ms)
    clock += ms or 16
    for _, f in ticks do f(0.016) end
end
local function tap(key)
    keys[key] = true
    step()
    keys[key] = nil
    step()
end
local function toggle(menu, accept)
    tap(menu or "DPAD_DOWN")
    tap(accept or "A")
    step(499); step(499); step(499); step(499); step(499) -- the menu closes
end
local function expect(what, drives, clears)
    assert(g.drives == drives and g.clears == clears,
        `{what}: drives {g.drives}/{drives}, clears {g.clears}/{clears}`)
end

step(); g.wp = false; toggle(); expect("no waypoint, no drive", 0, 0)
g.wp = true; tap("A"); expect("A alone does nothing", 0, 0)
tap("DPAD_DOWN"); assert(g.offer, "auto drive offered in the menu"); expect("down alone does nothing", 0, 0)
for _ = 1, 5 do step(499) end; g.hints = 0; step(); assert(g.hints == 0, "offer gone with the menu")
tap("A"); expect("A too late", 0, 0)
keys.DPAD_DOWN = true; for _ = 1, 5 do step(100) end
g.hints = 0; step(); keys.DPAD_DOWN = nil; step(); assert(g.hints == 0, "holding down shows only the game's list")
tap("A"); expect("A after a hold", 0, 0)
g.cine = true; toggle(); expect("cinematic is left to the game", 0, 0)
g.cine = false; g.seat = "npc"; toggle(); expect("passenger", 0, 0)
g.seat = "ped"; keys.RT = true; step(); toggle(); expect("starts with gas held", 1, 0)
step(); expect("held gas changes nothing", 1, 0)
keys.RT = nil; tap("SPACE"); tap("B"); tap("A"); expect("nothing else gives the car back", 1, 0)
assert(g.blocked > 0 and g.hints > 0, "pedals blocked, controls shown")
keys.DPAD_DOWN = true; for _ = 1, 5 do step(100) end; g.hints = 0; step(); assert(g.hints == 0, "hidden while down is held")
keys.DPAD_DOWN = nil; step(); assert(g.hints > 0, "back after")
toggle(); g.hints = 0; step(); expect("down + A gives it back", 1, 1); assert(g.hints == 0, "controls hidden")
toggle("DOWN", "ENTER"); expect("keyboard starts", 2, 1)
g.x = 500; step(); expect("moved waypoint", 3, 1)
g.wp = false; step(); expect("arrival", 3, 2)
g.wp = true; tap("DPAD_DOWN"); keys.A = true; step(5000); step(); keys.A = nil; step(); expect("A from before a pause", 3, 2)
keys.DPAD_DOWN = true; for _ = 1, 40 do step(100) end; tap("A"); keys.DPAD_DOWN = nil; expect("A while down is held", 4, 2)
for _ = 1, 5 do step(499) end; tap("DPAD_DOWN"); keys.A = true; for _ = 1, 10 do step(100) end; keys.A = nil; step()
expect("a long A toggles once", 4, 3)
for _ = 1, 5 do step(499) end; toggle(); g.veh = nil; step(); expect("left the car", 5, 3)

local function settles(what, want)
    for _ = 1, 12 do step(100) end
    assert(math.abs(g.speed - want) < 0.01, `{what}: {g.speed}, not {want}`)
end
g.veh = "car"; toggle(); settles("normal is the limit", 20)
g.limit = 30; settles("follows the road", 30)
g.limit = 0; settles("no limit keeps the last", 30)
tap("RT"); settles("fast is 80 mph", 35.763)
assert(g.flags == 0x104083, "fast keeps the traffic rules")
tap("W"); settles("reckless is top speed", 60); assert(g.flags == 0xC032C, "reckless flags")
tap("RT"); settles("reckless is the last", 60); assert(g.at_end, "faster greyed out")
assert(g["PED::SET_DRIVER_AGGRESSIVENESS"] == 1 and g["PED::SET_DRIVER_RACING_MODIFIER"] == 1, "reckless drives hard")
tap("LT"); assert(g.flags == 0x104083, "fast has the traffic rules back")
assert(g["PED::SET_DRIVER_AGGRESSIVENESS"] == 0.5 and g["PED::SET_DRIVER_RACING_MODIFIER"] == 0, "only reckless")
tap("LT"); tap("S"); tap("LT"); settles("slow is under the limit", 22.5)
local before = g.drives; settles("steady", 22.5); assert(g.drives == before, "no needless restarts")
for i = 1, 40 do g.limit = if i % 2 == 0 then 30 else 7; step(300) end
assert(g.drives == before, "a flickering limit does not restart the task")
g.v = 0; g.limit = 7; for _ = 1, 20 do step(100) end; assert(g.drives == before, "nor does a new one while it waits")
g.v = 20; settles("the new limit once it moves", 5.25); g.limit = 30; settles("and back", 22.5)
g.lights = 1; step(); assert(g.lights == 1, "day: lights left alone")
g.night = true; step(); assert(g.lights == 2, "night: lights on")
toggle(); tap("RT"); toggle(); settles("a pedal while off changes nothing", 22.5)

g.x = 1000; step(400); before = g.drives; for _ = 1, 20 do step(400) end; assert(g.drives == before and math.abs(g.tx - 1000) < 2, "left alone on the route")
local same = g.tx
g.stage = 2; step(400); assert(g.drives == before + 1, "lost the route: asked again")
assert(g.tx == same, "a moved target would start the autopilot over")
g.stage = 2; step(400); step(400); assert(g.drives == before + 1, "but not at once")
for _ = 1, 7 do step(400) end; assert(g.drives == before + 2, "again after a while")
g.car = { 960, 0 }; g.stage = 2; for _ = 1, 20 do step(400) end; assert(g.drives == before + 2, "arriving is left to the game")
local cleared = g.clears
g.v = 0; g.stage = 3; for _ = 1, 10 do step(400) end; assert(g.clears == cleared, "a red light near the end is no arrival")
g.car = { 0, 0 }; g.stage = 2; for _ = 1, 10 do step(400); g.stage = 2 end; assert(g.clears == cleared, "nor is a stop far away")
g.car = { 960, 0 }; g.stage = 2; for _ = 1, 4 do step(400) end; assert(g.clears == cleared, "not yet")
for _ = 1, 3 do step(400) end; assert(g.clears == cleared + 1, "parked: auto drive off")
for _ = 1, 10 do step(400) end; assert(g.clears == cleared + 1, "once"); g.v = 20; g.car = { 0, 0 }; toggle(); step()
tap("RT"); tap("RT"); tap("RT"); toggle(); assert(g["PED::SET_DRIVER_AGGRESSIVENESS"] == 0.5, "calm again when it stops")

-- A missed turn: the route goes north and then east, the car goes on north.
local function wait() for _ = 1, 10 do step(400) end end
g.x = 900; g.y = 100; g.route = { { 0, 0 }, { 0, 100 }, { 900, 100 } }; g.car = { 0, 0 }; toggle()
before = g.drives; local aim = g.tx
g.car = { 20, 60 }; wait(); g.car = { 400, 110 }; wait(); assert(g.drives == before, "left alone between far points")
tap("LT"); assert(g.drives == before + 1 and g.tx == aim, "a new speed keeps the route")
before = g.drives; g.car = { 0, 160 }; g.route = { { 0, 160 }, { 0, 300 }, { 900, 300 }, { 900, 100 } }; wait()
assert(g.drives == before + 1 and math.abs(g.tx - aim) > 1, "missed turn: the GPS's new route")
aim = g.tx; g.car = { 0, 250 }; wait(); assert(g.drives == before + 1, "and it keeps to that one")
g.car = { 0, 400 }; step(400); assert(g.drives == before + 2 and math.abs(g.tx - aim) > 1, "missed again")
toggle(); aim = g.tx; toggle(); assert(math.abs(g.tx - aim) > 1, "switched on: the GPS's route of now"); toggle()
g.route = {}; toggle(); before = g.drives; wait(); assert(g.drives == before, "no GPS route yet"); toggle()
print("auto_drive: all checks passed")
