-- Self-check with a fake game. Run from this folder:
--   sed '/^--INSERT/r auto_drive.luau' auto_drive_test.luau > run.luau && luau run.luau
local ticks, unload, draw = {}, nil, nil
local clock, keys, axis = 0, {}, 0
local g = { wp = true, x = 100, cine = false, seat = "ped", veh = "car", drives = 0, clears = 0, limit = 20, speed = 0, flags = 0, against = -1, blocked = 0, hints = 0, lights = 0, night = false }
local env = {
    require = function(name)
        if name == "ui_kit" then
            return {
                hud = function(f) draw = f end, tick = function() draw() end, text = function() end,
                hints = function(l) g.hints += 1; g.at_end = l[2][3]; return 100 end,
                look = { hints = { cap_top = 0, cap = 1 } }, draw = { cap_size = function() return 1 end },
            }
        end
        return {
            current_vehicle = function() return g.veh end,
            player_ped = function() return "ped" end,
            get_waypoint_coords = function() return g.wp, g.x, 0, 0 end,
            AUTO_DRIVE_MODE = 0, AUTO_DRIVE_FLAGS = 0x104083, AUTO_DRIVE_STOP_RANGE = 5, AUTO_DRIVE_STRAIGHT_DIST = 8,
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
            pad_axis = function() return axis end,
        },
        native = {
            available = function() return true end,
            call = function(name, _, ...)
                if name == "TASK::_TASK_VEHICLE_DRIVE_TO_COORD_2" then
                    local _, _, _, _, s, _, f = ...
                    g.drives += 1; g.speed = s; g.flags = f
                    return
                end
                if name == "PAD::DISABLE_CONTROL_ACTION" then g.blocked += 1; return end
                if name == "PLAYER::PLAYER_ID" then return 0 end
                if name == "PLAYER::GET_TIME_SINCE_PLAYER_DROVE_AGAINST_TRAFFIC" then return g.against end
                if name == "VEHICLE::_GET_HEADLIGHT_STATE" then return g.lights end
                if name == "TASK::CLEAR_PED_TASKS" then g.clears += 1; return end
                if name == "VEHICLE::GET_PED_IN_VEHICLE_SEAT" then return g.seat end
                if name == "CAMERA::IS_CINEMATIC_CAM_RENDERING" then return g.cine end
                if name == "VEHICLE::GET_VEHICLE_ESTIMATED_MAX_SPEED" then return 60 end
                if name == "VEHICLE::_GET_SEGMENT_SPEED_LIMIT_FOR_VEHICLE" then return g.limit end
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
local function hold(key, ms)
    keys[key] = true
    for _ = 1, ms / 100 do step(100) end
    keys[key] = nil
    step()
end
local function tap(key)
    keys[key] = true
    step()
    keys[key] = nil
    step()
end
local function expect(what, drives, clears)
    assert(g.drives == drives and g.clears == clears,
        `{what}: drives {g.drives}/{drives}, clears {g.clears}/{clears}`)
end

step(); g.wp = false; hold("B", 600); expect("no waypoint, no drive", 0, 0)
g.wp = true; hold("B", 300); expect("tap does nothing", 0, 0)
g.cine = true; hold("B", 600); expect("cinematic is left to the game", 0, 0)
g.cine = false; g.seat = "npc"; hold("B", 600); expect("passenger", 0, 0)
g.seat = "ped"; keys.RT = true; step(); hold("B", 600); expect("starts with gas held", 1, 0)
step(); expect("held gas changes nothing", 1, 0)
keys.RT = nil; tap("SPACE"); axis = 1; step(); axis = 0; expect("only B gives the car back", 1, 0)
assert(g.blocked > 0 and g.hints > 0, "pedals blocked, controls shown")
hold("B", 600); g.hints = 0; step(); expect("B gives it back", 1, 1); assert(g.hints == 0, "controls hidden")
hold("R", 600); expect("keyboard starts", 2, 1)
g.x = 500; step(); expect("moved waypoint", 3, 1)
g.wp = false; step(); expect("arrival", 3, 2)
g.wp = true; keys.B = true; step(5000); hold("B", 1000); expect("B that closes the map", 3, 2)
hold("B", 600); expect("works after the pause", 4, 2)
hold("B", 600); expect("hold stops", 4, 3)
hold("B", 3000); expect("long hold toggles once", 5, 3)
hold("B", 600); expect("stops again", 5, 4)
hold("B", 600); g.veh = nil; step(); expect("left the car", 6, 4)

local function settles(what, want)
    for _ = 1, 12 do step(100) end
    assert(math.abs(g.speed - want) < 0.01, `{what}: {g.speed}, not {want}`)
end
g.veh = "car"; hold("B", 600); settles("normal is the limit", 20)
g.limit = 30; settles("follows the road", 30)
g.limit = 0; settles("no limit keeps the last", 30)
tap("RT"); settles("fast is the car's top speed", 60)
assert(g.flags == 0x104083, "fast keeps the traffic rules")
g.against = 0; settles("fast ignores the lane check", 60); g.against = -1
tap("W"); settles("reckless is top speed", 60); assert(g.flags == 0xC0224, "reckless flags")
tap("RT"); settles("reckless is the last", 60); assert(g.at_end, "faster greyed out")
tap("LT"); assert(g.flags == 0x104083, "fast has the traffic rules back")
tap("LT"); tap("S"); tap("LT"); settles("slow is under the limit", 22.5)
local before = g.drives; settles("steady", 22.5); assert(g.drives == before, "no needless restarts")
g.against = 0; for _ = 1, 10 do step(100) end; settles("wrong side: slows down", 8)
g.against = 5000; for _ = 1, 3 do step(500) end; settles("back in lane", 22.5)
g.lights = 1; step(); assert(g.lights == 1, "day: lights left alone")
g.night = true; step(); assert(g.lights == 2, "night: lights on")
hold("B", 600); tap("RT"); hold("B", 600); settles("a pedal while off changes nothing", 22.5)
print("auto_drive: all checks passed")
