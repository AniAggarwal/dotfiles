--- helpers.lua
--- Utility functions shared across the split-monitor-workspaces modules.

-- local globals = require("globals")

local current_path = (...):match("(.-)[^%.]+$") or ""
local globals      = require(current_path .. "globals")

local helpers = {}

--- ============================================================
--- Notification helper
--- ============================================================

--- Show a notification with the given message, prefixed by the plugin name.
--- Only shows notifications if cfg.enable_notifications is true.
---@param msg string
function helpers.notify(msg)
	if globals.cfg.enable_notifications then
		hl.notification.create({ text = "[split-monitor-workspaces] " .. msg, duration = 5000, icon = "info" })
	end
end

--- ============================================================
--- Direction parsing
--- ============================================================

--- Convert "next" / "prev" / "+N" / "-N" / "N" to a signed integer delta.
--- Returns 0 for unrecognised input.
---@param value string
---@return integer
function helpers.direction_to_delta(value)
	if value == "next" then return 1 end
	if value == "prev" then return -1 end
	---@type number|nil
	local n = tonumber(value)
	return (n and math.floor(n)) or 0
end

--- ============================================================
--- Monitor helpers
--- ============================================================

--- Return the effective workspace count for the named monitor,
--- respecting per-monitor overrides from the config.
---@param monitor_name string
---@return integer
function helpers.get_monitor_max_ws(monitor_name)
	---@type SMW.PriorityEntry|nil
	local ov = globals.monitor_max_ws_override[monitor_name]
	return ov and ov.value or globals.cfg.workspace_count or 10
end

--- Return the currently focused monitor, falling back to the monitor under the cursor.
---@return HL.Monitor|nil
function helpers.get_current_monitor()
	return hl.get_active_monitor() or hl.get_monitor_at_cursor()
end

local function monitor_key(monitor)
    local desc = monitor.description or ""
    return desc ~= "" and ("desc:" .. desc) or ("port:" .. monitor.name)
end

local function load_monitor_slots()
    local file = io.open(globals.monitor_state_path, "r")
    if not file then return end
    for line in file:lines() do
        local key, value = line:match("^([^\t]+)\t(%d+)$")
        local slot = tonumber(value)
        if key and slot and slot <= 1024 then globals.monitor_slots[key] = slot end
    end
    file:close()
end

local function save_monitor_slots()
    local temporary = globals.monitor_state_path .. ".tmp"
    local file, err = io.open(temporary, "w")
    if not file then
        print("[split-monitor-workspaces] Cannot save monitor slots: " .. tostring(err))
        return
    end
    local lines = {}
    for key, slot in pairs(globals.monitor_slots) do
        lines[#lines + 1] = key:gsub("[\t\r\n]", " ") .. "\t" .. slot .. "\n"
    end
    table.sort(lines)
    local written = file:write(table.concat(lines))
    local closed = file:close()
    if not written or not closed or not os.rename(temporary, globals.monitor_state_path) then
        os.remove(temporary)
        print("[split-monitor-workspaces] Cannot commit monitor slots")
    end
end

--- Return the primary monitor to focus on startup/remap.
--- Respects cfg.default_monitor; falls back to the monitor with the lowest ID.
--- May return nil when no monitors are connected (e.g. during suspend/wake).
---@return HL.Monitor|nil
function helpers.get_primary_monitor()
	---@type HL.Monitor[]
	local monitors = hl.get_monitors()
	if #monitors == 0 then
		error("[split-monitor-workspaces] No monitors detected?")
		return nil
	end
	---@type string
	local default_monitor = hl.get_config("cursor.default_monitor")
	if default_monitor ~= "" then
		for _, m in ipairs(monitors) do
			if m.name == default_monitor then return m end
		end
	end

	--- fallback when match fails: choose the monitor with the lowest ID
	---@type HL.Monitor
	local primary = monitors[1]
	for _, m in ipairs(monitors) do
		if m.id < primary.id then primary = m end
	end
	return primary
end

--- ============================================================
--- Priority / base-index calculation
--
--- The base index for a monitor is the sum of max_workspaces for
--- all monitors with a strictly lower priority value.
--- ============================================================

---@param monitor_name string
---@return integer
function helpers.calc_base_index(monitor_name)
	---@type SMW.PriorityEntry|nil
	local prio = globals.monitor_priorities[monitor_name]
	if not prio then return 0 end

	---@type integer
	local offset = prio.value * globals.cfg.workspace_count
	local adjusted = {}
	for name, p in pairs(globals.monitor_priorities) do
		if p.value < prio.value and not adjusted[p.value] then
			offset = offset + helpers.get_monitor_max_ws(name) - globals.cfg.workspace_count
			adjusted[p.value] = true
		end
	end
	return offset
end

--- ============================================================
--- Monitor identifier resolution
---
--- Accepts either a plain port name ("DP-2") or a description with
--- the "desc:" prefix ("desc:ViewSonic Corporation VX2758A-QHD").
--- Description matching is a prefix match, so make+model is enough
--- for the match to succeed and the trailing serial can be omitted.
--- ============================================================
---@param identifier string
---@return string|nil
function helpers.resolve_monitor_identifier(identifier)
    --- extract the part after "desc:" or nil if there's no prefix
	---@type string|nil
	local desc_prefix = identifier:match("^desc:(.*)$")

    --- plain port name, return as-is
	if not desc_prefix then
		return identifier
	end

    -- trim leading and trailing spaces just in case
    desc_prefix = desc_prefix:gsub("^%s+", ""):gsub("%s+$", "")
	if desc_prefix == "" then
		return nil
	end

    --- match the prefix against each monitor's description
	for _, monitor in ipairs(hl.get_monitors()) do
		---@type string
		local desc = monitor.description or ""
		if desc:sub(1, #desc_prefix) == desc_prefix then
			return monitor.name
		end
	end

    --- no monitor matches the description
	return nil
end

--- Registers priorities and workspace-count overrides for all currently available monitors
function helpers.load_config_for_all_monitors()
    load_monitor_slots()
    -- Reserve configured outputs even while unplugged, including across config reloads.
    for i, name in ipairs(globals.cfg.monitor_priority) do
        if not name:match("^desc:") then
            globals.monitor_priorities[name] = { value = i - 1, from_config = true }
        end
    end
    for _, monitor in ipairs(hl.get_monitors()) do
        helpers.load_config_for_monitor(monitor)
    end
end

--- Registers priorities and workspace-count overrides only for the passed monitor
---@param monitor HL.Monitor
function helpers.load_config_for_monitor(monitor)
    local key = monitor_key(monitor)
    local slot = globals.monitor_slots[key]
    if slot then globals.monitor_priorities[monitor.name] = { value = slot, from_config = false } end
    for i, name in ipairs(globals.cfg.monitor_priority) do
        if helpers.resolve_monitor_identifier(name) == monitor.name then
            globals.monitor_priorities[monitor.name] = { value = i - 1, from_config = true }
        end
    end
    for name, count in pairs(globals.cfg.max_workspaces) do
        if helpers.resolve_monitor_identifier(name) == monitor.name then
            globals.monitor_max_ws_override[monitor.name] = { value = count, from_config = true }
        end
    end
    if not globals.monitor_priorities[monitor.name] then
        local max_slot = #globals.cfg.monitor_priority - 1
        for _, value in pairs(globals.monitor_slots) do max_slot = math.max(max_slot, value) end
        for _, priority in pairs(globals.monitor_priorities) do max_slot = math.max(max_slot, priority.value) end
        globals.monitor_priorities[monitor.name] = { value = max_slot + 1, from_config = false }
    end
    globals.monitor_slots[key] = globals.monitor_priorities[monitor.name].value
    save_monitor_slots()
end

-- Include migrated workspaces after this output's own range without changing their IDs.
-- Hyprland remembers their home output and moves them back when it reconnects.
function helpers.get_monitor_workspaces(monitor, exclude)
    local own = globals.monitor_workspace_map[monitor.id]
    if not own then return nil end
    local result, included, borrowed = {}, {}, {}
    for _, name in ipairs(own) do
        result[#result + 1] = name
        included[name] = true
    end
    for _, ws in ipairs(hl.get_workspaces()) do
        if ws.id and ws.monitor and ws.monitor.id == monitor.id
            and ws.addressable_name ~= exclude and not included[ws.addressable_name] then
            borrowed[#borrowed + 1] = ws
        end
    end
    table.sort(borrowed, function(a, b) return a.id < b.id end)
    for _, ws in ipairs(borrowed) do result[#result + 1] = ws.addressable_name end
    return result
end

-- When displays merge, N/P should reach migrated windows without visiting unused slots.
-- Number keys still address the complete local range so new workspaces remain available.
function helpers.get_navigation_workspaces(monitor)
    local all = helpers.get_monitor_workspaces(monitor)
    local own = globals.monitor_workspace_map[monitor.id]
    if not all or not own or #all == #own then return all end
    local active = monitor.active_workspace
    local result = {}
    for _, name in ipairs(all) do
        local ws = hl.get_workspace(name)
        if ws and ws.monitor and ws.monitor.id == monitor.id
            and (not ws.is_empty or (active and active.addressable_name == name)) then
            result[#result + 1] = name
        end
    end
    local listed = {}
    for _, name in ipairs(result) do listed[name] = true end
    local function available(name)
        if listed[name] then return false end
        local ws = hl.get_workspace(name)
        if ws and not (ws.monitor and ws.monitor.id == monitor.id and ws.is_empty) then return false end
        for id, owned in pairs(globals.monitor_workspace_map) do
            if id ~= monitor.id then
                for _, selector in ipairs(owned) do
                    if selector == name then return false end
                end
            end
        end
        return true
    end
    -- Keep one blank after the last occupied migrated workspace, in its original range.
    -- If another output holds that slot, use this output's first free local workspace.
    local last = result[#result] and hl.get_workspace(result[#result])
    if last and not last.is_empty then
        local blank = last.id % globals.cfg.workspace_count ~= 0 and tostring(last.id + 1) or nil
        if not (blank and available(blank)) then
            blank = nil
            local has_blank = false
            for _, name in ipairs(result) do
                local ws = hl.get_workspace(name)
                if not ws or ws.is_empty then has_blank = true end
            end
            for _, name in ipairs(own) do
                if has_blank then break end
                if available(name) then blank = name; break end
            end
        end
        if blank then result[#result + 1] = blank end
    end
    return result
end

function helpers.refresh_workspace_labels(exclude)
    for _, monitor in ipairs(hl.get_monitors()) do
        for index, name in ipairs(helpers.get_monitor_workspaces(monitor, exclude) or {}) do
            local ws = hl.get_workspace(name)
            if ws and ws.name ~= tostring(index) then
                hl.dispatch(hl.dsp.workspace.rename({ workspace = name, name = tostring(index) }))
            end
        end
    end
end

--- ============================================================
--- Workspace name resolution
--
--- Given a monitor and a user-facing workspace string, returns the
--- absolute Hyprland workspace name assigned to that monitor.
--
--- Supported formats:
---   "empty"   -> first empty workspace on this monitor, or last if all occupied
---   "+N"/"-N" -> relative offset from the currently active workspace
---   "N"       -> 1-based index within the monitor's assigned range
---   other     -> treated as a named workspace and returned unchanged
--- ============================================================

---@param monitor HL.Monitor
---@param workspace string|integer
---@return string
function helpers.get_workspace_from_monitor(monitor, workspace)
	---@type string
	local workspace_str = tostring(workspace)

	---@type string[]|nil
	local ws_list = helpers.get_monitor_workspaces(monitor)
	if not ws_list or #ws_list == 0 then return workspace_str end

	if workspace_str == "empty" then
		for _, name in ipairs(ws_list) do
			---@type HL.Workspace|nil
			local ws = hl.get_workspace(name)
			if ws == nil or ws.is_empty then return name end
		end
		return ws_list[#ws_list]
	end

	---@type string
	local first_char = workspace_str:sub(1, 1)
	---@type integer|nil
	local idx

	if first_char == "+" or first_char == "-" then
		ws_list = helpers.get_navigation_workspaces(monitor)
		--- relative offset from the current workspace
		---@type integer
		local delta = helpers.direction_to_delta(workspace_str)
		if delta == 0 then return workspace_str end

		---@type string|nil
		local active_name = monitor.active_workspace and monitor.active_workspace.addressable_name
		---@type integer|nil
		local cur = nil
		for i, name in ipairs(ws_list) do
			if name == active_name then
				cur = i; break
			end
		end
		if not cur then return workspace_str end
		idx = cur + delta
	else
		---@type number|nil
		local n = tonumber(workspace_str)
		if not n then
			--- unrecognised -> treat as a named workspace passthrough
			return workspace_str
		end
		idx = math.floor(n) --- 1-based index into the monitor's workspace list
	end

	if idx < 1 then
		return globals.cfg.enable_wrapping and ws_list[#ws_list] or ws_list[1]
	elseif idx > #ws_list then
		return globals.cfg.enable_wrapping and ws_list[1] or ws_list[#ws_list]
	end
	return ws_list[idx]
end

return helpers
