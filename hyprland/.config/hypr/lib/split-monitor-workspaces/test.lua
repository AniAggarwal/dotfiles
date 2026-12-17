-- Run from the Hyprland config directory: lua lib/split-monitor-workspaces/test.lua
local prefix = "lib.split-monitor-workspaces."
local monitors = {{ id = 0, name = "eDP-1" }, { id = 1, name = "DP-2" }}
local workspaces, events, calls, rules = {}, {}, {}, {}
for i = 1, 20 do
    local monitor = monitors[i <= 10 and 1 or 2]
    workspaces[tostring(i)] = { id = i, addressable_name = tostring(i), name = tostring(i), monitor = monitor }
end
monitors[1].active_workspace = workspaces["1"]
monitors[2].active_workspace = workspaces["12"]
local focused = monitors[2]
local function action(kind)
    return function(args) return { kind = kind, args = args } end
end
local function ws_windows(ws)
    if ws.windows == nil then ws.windows = ws.is_empty and {} or { { title = "w" .. ws.addressable_name } } end
    return ws.windows
end
local function monitor_set_workspace(m, args)
    local name = type(args) == "table" and args.workspace or args
    local ws = workspaces[name]
    if not ws then
        ws = { id = tonumber(name), addressable_name = name, name = name, monitor = m, is_empty = true }
        workspaces[name] = ws
    end
    m.active_workspace = ws
end
hl = {
    plugin = {},
    timer = function(fn) fn() end,
    get_workspace_windows = function(ws) return ws_windows(ws) end,
    on = function(event, fn) events[event] = fn end,
    get_monitors = function()
        for _, m in ipairs(monitors) do m.set_workspace = monitor_set_workspace end
        return monitors
    end,
    get_workspaces = function()
        local result = {}
        for _, ws in pairs(workspaces) do result[#result + 1] = ws end
        return result
    end,
    get_active_monitor = function() return focused end,
    get_active_workspace = function(m) return m.active_workspace end,
    get_workspace = function(name) return workspaces[name] end,
    workspace_rule = function(rule) rules[rule.workspace] = rule end,
    dsp = { focus = action("focus"), workspace = { move = action("move_workspace"), rename = action("rename") }, window = { move = action("move_window") } },
    dispatch = function(d)
        calls[#calls + 1] = d
        local ws = workspaces[d.args.workspace]
        if not ws and (d.kind == "focus" or (d.kind == "move_window" and d.args.window)) then
            local rule = rules[d.args.workspace]
            local target = focused
            for _, m in ipairs(monitors) do
                if rule and rule.monitor == m.name then target = m end
            end
            ws = { id = tonumber(d.args.workspace), addressable_name = d.args.workspace,
                name = rule and rule.default_name or d.args.workspace, monitor = target, is_empty = true }
            workspaces[d.args.workspace] = ws
        end
        assert(ws, "Unknown workspace selector")
        if d.kind == "move_window" and d.args.window and ws.is_empty then
            ws.windows = {}
        end
        if d.kind == "focus" then
            focused = ws.monitor
            focused.active_workspace = ws
        elseif d.kind == "rename" then
            ws.name = d.args.name
        elseif d.kind == "move_window" and d.args.window then
            for _, src in pairs(workspaces) do
                local list = ws_windows(src)
                for i, w in ipairs(list) do
                    if w == d.args.window then table.remove(list, i); src.is_empty = #list == 0; break end
                end
            end
            table.insert(ws_windows(ws), d.args.window)
            ws.is_empty = false
        elseif d.kind == "move_workspace" then
            for _, m in ipairs(monitors) do
                if m.name == d.args.monitor then ws.monitor = m end
            end
        end
    end,
}
local globals = require(prefix .. "globals")
globals.monitor_state_path = os.tmpname()
os.remove(globals.monitor_state_path)
local smw = require(prefix .. "split-monitor-workspaces")
smw.setup({ workspace_count = 10, monitor_priority = { "eDP-1", "DP-2" }, restore_workspaces_on_monitor_reconnect = true, enable_wrapping = false, enable_persistent_workspaces = false })
events["config.reloaded"]()
assert(rules["12"].persistent == false and rules["12"].monitor == "DP-2" and rules["12"].default_name == "2")
assert(workspaces["12"].name == "2")
assert(focused == monitors[2] and focused.active_workspace.id == 12)
local laptop_ws = monitors[1].active_workspace
smw.workspace("1")()
assert(focused == monitors[2] and focused.active_workspace.id == 11)
smw.workspace("-1")()
assert(focused == monitors[2] and focused.active_workspace.id == 11)
smw.workspace("+1")()
assert(focused == monitors[2] and focused.active_workspace.id == 12)
smw.cycle_workspaces("prev")()
assert(focused == monitors[2] and focused.active_workspace.id == 11)
smw.cycle_workspaces("prev")()
assert(focused == monitors[2] and focused.active_workspace.id == 11)
smw.workspace("10")()
smw.workspace("+1")()
assert(focused == monitors[2] and focused.active_workspace.id == 20)
smw.cycle_workspaces("next")()
assert(focused == monitors[2] and focused.active_workspace.id == 20)
smw.move_to_workspace("+1")()
assert(calls[#calls].kind == "move_window" and calls[#calls].args.workspace == "20")
smw.move_to_workspace("2")()
assert(calls[#calls].args.workspace == "12")
assert(monitors[1].active_workspace == laptop_ws)
events["config.reloaded"]()
assert(focused == monitors[2] and focused.active_workspace.id == 20)
events["monitor.removed"](monitors[2])
events["monitor.added"](monitors[2])
smw.workspace("2")()
assert(focused == monitors[2] and focused.active_workspace.id == 12)
focused = monitors[1]
smw.workspace("-1")()
assert(focused == monitors[1] and focused.active_workspace.id == 1)
smw.workspace("+1")()
assert(focused == monitors[1] and focused.active_workspace.id == 2)
smw.workspace("10")()
smw.workspace("+1")()
assert(focused == monitors[1] and focused.active_workspace.id == 10)
assert(monitors[2].active_workspace.id == 12)
local helpers = require(prefix .. "helpers")
local globals = require(prefix .. "globals")
local laptop, external = monitors[1], monitors[2]
-- Native Hyprland moves whole workspaces to the remaining output before removed fires.
monitors = { laptop }
for id = 11,20 do workspaces[tostring(id)].monitor = laptop end
focused, laptop.active_workspace = laptop, workspaces["1"]
events["monitor.removed"](external)
assert(#helpers.get_monitor_workspaces(laptop) == 20)
assert(workspaces["12"].name == "12")
smw.workspace("10")()
smw.workspace("+1")()
assert(focused == laptop and laptop.active_workspace.id == 11)
smw.cycle_workspaces("prev")()
assert(laptop.active_workspace.id == 10)
smw.workspace("20")()
smw.workspace("+1")()
assert(laptop.active_workspace.id == 20)
-- Simulate fresh Lua state losing auto-priorities on reload while a borrowed workspace is visible.
globals.monitor_priorities = {}
events["config.reloaded"]()
assert(globals.monitor_priorities["DP-2"].value == 1)
assert(laptop.active_workspace.id == 20 and focused == laptop)
assert(#helpers.get_monitor_workspaces(laptop) == 20)
-- Reconnect can use a different runtime monitor ID; the connector and workspace IDs stay stable.
external = { id = 7, name = "DP-2", active_workspace = workspaces["12"] }
monitors = { laptop, external }
for id = 11,20 do workspaces[tostring(id)].monitor = external end
laptop.active_workspace = workspaces["1"]
events["monitor.added"](external)
assert(#helpers.get_monitor_workspaces(laptop) == 10)
assert(#helpers.get_monitor_workspaces(external) == 10)
assert(workspaces["12"].monitor == external and workspaces["12"].name == "2")
-- The inverse case: close the laptop lid, use its workspaces on the external, reload, reopen.
monitors = { external }
for id = 1,10 do workspaces[tostring(id)].monitor = external end
focused, external.active_workspace = external, workspaces["1"]
events["monitor.removed"](laptop)
events["config.reloaded"]()
assert(external.active_workspace.id == 1 and workspaces["1"].name == "11")
assert(helpers.get_monitor_workspaces(external)[1] == "11")
monitors = { laptop, external }
for id = 1,10 do workspaces[tostring(id)].monitor = laptop end
external.active_workspace = workspaces["12"]
events["monitor.added"](laptop)
assert(workspaces["1"].name == "1" and workspaces["12"].name == "2")
assert(#helpers.get_monitor_workspaces(external) == 10)
-- A removed borrowed workspace must not leave duplicate labels behind.
monitors = { laptop }
workspaces["12"].monitor = laptop
workspaces["14"].monitor = laptop
helpers.refresh_workspace_labels()
assert(workspaces["12"].name == "11" and workspaces["14"].name == "12")
events["workspace.removed"](workspaces["12"])
workspaces["12"] = nil
assert(workspaces["14"].name == "11")
print("PASS: local navigation and boundaries; merged workspaces; reload while disconnected; reconnect with changed monitor ID; lid close/reopen; removal relabeling")

-- Real-world regression (2026-11-07): laptop closed, connectors changed, and Hyprland moved the
-- laptop's workspaces 1-2 (with windows) onto the top external. The top output adopts them as
-- its own local 1-2 instead of showing them as 11-12 behind ten unused slots.
local top = { id = 1, name = "DP-7", description = "LG 4K serial-top" }
local bottom = { id = 2, name = "DP-8", description = "LG ULTRAWIDE serial-bottom" }
monitors = { top, bottom }
workspaces = {
    ["1"] = { id = 1, addressable_name = "1", name = "11", monitor = top, is_empty = false },
    ["2"] = { id = 2, addressable_name = "2", name = "12", monitor = top, is_empty = false },
    ["41"] = { id = 41, addressable_name = "41", name = "1", monitor = bottom, is_empty = false },
}
local window_one, window_two = ws_windows(workspaces["1"])[1], ws_windows(workspaces["2"])[1]
top.active_workspace = workspaces["1"]
bottom.active_workspace = workspaces["41"]
focused = bottom
globals.monitor_workspace_map = {}
globals.monitor_slots = {}
globals.monitor_priorities = {
    ["eDP-1"] = { value = 0, from_config = true },
    ["DP-2"] = { value = 1, from_config = true },
    ["DP-6"] = { value = 2, from_config = false },
}
events["monitor.added"](top)
events["monitor.added"](bottom)
assert(ws_windows(workspaces["31"])[1] == window_one and ws_windows(workspaces["32"])[1] == window_two)
assert(workspaces["1"].is_empty and workspaces["2"].is_empty, "Migrated workspaces must be emptied")
assert(top.active_workspace.id == 31 and bottom.active_workspace.id == 41)
-- Hyprland destroys the emptied, non-persistent workspaces.
workspaces["1"], workspaces["2"] = nil, nil
helpers.refresh_workspace_labels()
assert(workspaces["31"].name == "1" and workspaces["32"].name == "2")
focused = top
smw.workspace("+1")()
assert(top.active_workspace.id == 32)
smw.workspace("+1")()
assert(top.active_workspace.id == 33, "N continues into the local range")
smw.workspace("-1")()
smw.workspace("-1")()
smw.workspace("-1")()
assert(top.active_workspace.id == 31)
smw.workspace("2")()
assert(top.active_workspace.id == 32, "Number keys match the displayed labels")
assert(bottom.active_workspace.id == 41)
print("PASS: migrated workspaces are adopted into the host output's local range; N/P and number keys match labels")

-- Reload and changing connector names must preserve physical slots without renumbering views.
focused = bottom
globals.monitor_priorities = {}
globals.monitor_slots = {}
events["config.reloaded"]()
assert(helpers.get_monitor_workspaces(top)[1] == "31")
assert(helpers.get_monitor_workspaces(bottom)[1] == "41")
assert(bottom.active_workspace.id == 41)
top.name = "DP-11"
bottom.name = "DP-12"
globals.monitor_priorities = {}
globals.monitor_slots = {}
events["config.reloaded"]()
assert(helpers.get_monitor_workspaces(top)[1] == "31")
assert(helpers.get_monitor_workspaces(bottom)[1] == "41")
assert(bottom.active_workspace.id == 41)
-- Slot data is local input: ignore malformed and unreasonable entries.
local file = assert(io.open(globals.monitor_state_path, "a"))
file:write("invalid\nport:bad\t9999999999\n")
file:close()
events["config.reloaded"]()
assert(not globals.monitor_slots["port:bad"])
os.remove(globals.monitor_state_path)
print("PASS: saved physical slots survive reload and connector changes; malformed slot records ignored")

-- Real-world regression (2026-11-06): Hyprland restarted with the laptop disabled and put
-- workspace 1 on the top external and workspace 2 on the bottom one.
top = { id = 1, name = "DP-6", description = "LG 4K serial-top" }
bottom = { id = 2, name = "DP-7", description = "LG ULTRAWIDE serial-bottom" }
monitors = { top, bottom }
local function reset(empty)
    workspaces = {
        ["1"] = { id = 1, addressable_name = "1", name = "1", monitor = top, is_empty = empty },
        ["2"] = { id = 2, addressable_name = "2", name = "2", monitor = bottom, is_empty = empty },
    }
    top.active_workspace = workspaces["1"]
    bottom.active_workspace = workspaces["2"]
    focused = bottom
    globals.monitor_workspace_map = {}
    globals.monitor_slots = {}
    globals.monitor_priorities = {
        ["eDP-1"] = { value = 0, from_config = true },
        ["DP-6"] = { value = 3, from_config = false },
        ["DP-7"] = { value = 4, from_config = false },
    }
end
-- At startup the default workspaces are still empty: switch straight to the local ranges.
reset(true)
events["monitor.added"](top)
events["monitor.added"](bottom)
assert(top.active_workspace.id == 31 and bottom.active_workspace.id == 41)
-- Windows already opened there (the live state when this was found): a reload adopts them.
reset(false)
local top_window, bottom_window = ws_windows(workspaces["1"])[1], ws_windows(workspaces["2"])[1]
globals.monitor_priorities["DP-6"].from_config = true
globals.monitor_priorities["DP-7"].from_config = true
globals.monitor_slots = { ["desc:LG 4K serial-top"] = 3, ["desc:LG ULTRAWIDE serial-bottom"] = 4 }
events["config.reloaded"]()
assert(ws_windows(workspaces["31"])[1] == top_window and top.active_workspace.id == 31)
assert(ws_windows(workspaces["41"])[1] == bottom_window and bottom.active_workspace.id == 41)
assert(workspaces["1"].is_empty and workspaces["2"].is_empty)
print("PASS: default workspaces from another range are replaced at startup and adopted on reload")
