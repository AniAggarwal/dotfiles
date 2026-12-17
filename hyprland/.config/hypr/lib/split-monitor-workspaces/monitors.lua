--- monitors.lua
--- Monitor mapping: assigning workspace ranges to monitors and keeping
--- them in sync when monitors are added, removed, or config is reloaded.

local current_path = (...):match("(.-)[^%.]+$") or ""
local globals      = require(current_path .. "globals")
local helpers      = require(current_path .. "helpers")

local monitors     = {}

--- ============================================================
--- Single-monitor mapping
--- ============================================================

---@param monitor HL.Monitor
---@return boolean|nil
function monitors.map_monitor(monitor)
	if monitor.is_mirror then
		print("[split-monitor-workspaces] Skipping mirrored monitor " .. monitor.name)
		return
	end

	--- Assign an auto-priority if this monitor has no configured priority.
	if not globals.monitor_priorities[monitor.name] then
		---@type integer
		local max_prio = -1
		for _, p in pairs(globals.monitor_priorities) do
			if p.value > max_prio then max_prio = p.value end
		end
		globals.monitor_priorities[monitor.name] = { value = max_prio + 1, from_config = false }
	end

	---@type integer
	local base    = helpers.calc_base_index(monitor.name)
	---@type integer
	local max_ws  = helpers.get_monitor_max_ws(monitor.name)
	local start_i = base + 1
	local end_i   = base + max_ws

	print(string.format("[split-monitor-workspaces] Mapping workspaces %d-%d to monitor %s",
		start_i, end_i, monitor.name))

	local prev_ws = hl.get_active_workspace(monitor)
	-- Only keep showing a workspace from this monitor's own range; anything else is
	-- Hyprland's default or another output's workspace, which adopt_foreign_workspaces handles.
	local keep = globals.cfg.keep_focused and prev_ws and prev_ws.monitor and prev_ws.monitor.id == monitor.id
		and prev_ws.id and prev_ws.id >= start_i and prev_ws.id <= end_i

	globals.monitor_workspace_map[monitor.id] = {}
	-- Keep monitor assignment and local names even when empty workspaces can disappear.
	for i = start_i, end_i do
		hl.workspace_rule({ workspace = tostring(i), persistent = globals.cfg.enable_persistent_workspaces, monitor = monitor.name, default_name = tostring(i - base) })
	end
	for i = start_i, end_i do
		---@type string
		local ws_name = tostring(i)
		table.insert(globals.monitor_workspace_map[monitor.id], ws_name)

		---@type HL.Workspace|nil
		local ws = hl.get_workspace(ws_name)
		if ws ~= nil then
			--- workspace already exists on some other monitor; move it here
			hl.dispatch(hl.dsp.workspace.move({ workspace = ws_name, monitor = monitor.name }))
		elseif i == start_i and not keep then
			--- workspace doesn't exist, let's create it and make sure it's on the correct monitor.
			--- Without this, only the last mapped monitor ends up with the correct workspace on startup (see issue #121).
			hl.dispatch(hl.dsp.focus({ workspace = ws_name }))
			hl.dispatch(hl.dsp.workspace.move({ workspace = ws_name, monitor = monitor.name }))
		end
		ws = hl.get_workspace(ws_name)
		if ws and ws.name ~= tostring(i - base) then
			hl.dispatch(hl.dsp.workspace.rename({ workspace = ws_name, name = tostring(i - base) }))
		end
	end

	--- Switch to the first workspace unless the monitor already shows one of its own.
	---@type boolean
	local switched = not keep
	if switched then
		hl.dispatch(hl.dsp.focus({ workspace = tostring(start_i) }))
	end
	return switched
end

--- ============================================================
--- Adopting workspaces left behind by a missing output
---
--- Hyprland moves a disconnected output's workspaces to a remaining output. Move
--- their windows into the host's own free workspaces so every output only ever
--- shows its local 1..N. Windows stay put when the original output returns.
--- ============================================================

function monitors.adopt_foreign_workspaces()
	local owner = {}
	for _, owned in pairs(globals.monitor_workspace_map) do
		for _, name in ipairs(owned) do owner[name] = true end
	end
	local active_monitor = hl.get_active_monitor()
	for _, monitor in ipairs(hl.get_monitors()) do
		local own = globals.monitor_workspace_map[monitor.id]
		if not own then goto next_monitor end
		local foreign = {}
		for _, ws in ipairs(hl.get_workspaces()) do
			if ws.id and ws.id > 0 and ws.monitor and ws.monitor.id == monitor.id and not owner[ws.addressable_name] then
				foreign[#foreign + 1] = ws
			end
		end
		table.sort(foreign, function(a, b) return a.id < b.id end)
		local active = monitor.active_workspace and monitor.active_workspace.addressable_name
		local show = nil
		local taken = {}
		for _, ws in ipairs(foreign) do
			local windows = hl.get_workspace_windows(ws) or {}
			local target = nil
			if #windows > 0 then
				for _, name in ipairs(own) do
					local existing = hl.get_workspace(name)
					if not taken[name] and (not existing or existing.is_empty) then target = name; break end
				end
				if not target then goto next_workspace end
				taken[target] = true
				print(string.format("[split-monitor-workspaces] Adopting workspace %s on %s as %s",
					ws.addressable_name, monitor.name, target))
				for _, window in ipairs(windows) do
					hl.dispatch(hl.dsp.window.move({ workspace = target, window = window, follow = false }))
				end
			end
			if ws.addressable_name == active then show = target or own[1] end
			::next_workspace::
		end
		if show then
			if active_monitor and active_monitor.id == monitor.id then
				hl.dispatch(hl.dsp.focus({ workspace = show }))
			else
				monitor:set_workspace({ workspace = show })
			end
		end
		::next_monitor::
	end
end

--- ============================================================
--- Single-monitor unmapping
--- ============================================================

---@param monitor HL.Monitor
function monitors.unmap_monitor(monitor)
	--- Keep persistence rules when reconnect preservation is enabled. Hyprland
	--- moves the workspaces to a backup monitor on disconnect and restores them
	--- when the same monitor returns.
	if globals.cfg.enable_persistent_workspaces and not globals.cfg.restore_workspaces_on_monitor_reconnect then
		---@type string[]|nil
		local ws_list = globals.monitor_workspace_map[monitor.id]
		if ws_list then
			for _, ws_name in ipairs(ws_list) do
				hl.workspace_rule({ workspace = ws_name, persistent = false })
			end
		end
	end

	--- Keep auto-generated priorities reserved while the monitor is absent so
	--- other monitors do not move into its workspace range.
	---@type SMW.PriorityEntry|nil
	local prio = globals.monitor_priorities[monitor.name]
	if prio and not prio.from_config and not globals.cfg.restore_workspaces_on_monitor_reconnect then
		globals.monitor_priorities[monitor.name] = nil
	end

	---@type SMW.PriorityEntry|nil
	local ov = globals.monitor_max_ws_override[monitor.name]
	if ov and not ov.from_config then
		globals.monitor_max_ws_override[monitor.name] = nil
	end

	globals.monitor_workspace_map[monitor.id] = nil
	print("[split-monitor-workspaces] Unmapped monitor " .. monitor.name)
end

--- ============================================================
--- Full unmap
--- ============================================================

function monitors.unmap_all_monitors()
	for _, monitor in ipairs(hl.get_monitors()) do
		monitors.unmap_monitor(monitor)
	end
	--- clear any stale entries for monitors no longer in the list
	globals.monitor_workspace_map = {}
end

--- ============================================================
--- Full remap (called on config.reloaded)
--- ============================================================

function monitors.remap_all_monitors()
	print("[split-monitor-workspaces] Remapping all monitors")

	--- When keep_focused is enabled, snapshot what every monitor is currently
	--- showing *before* any workspace changes happen. We restore the correct
	--- state in a second pass after all remapping is done.
	---@type HL.Monitor[]
	local monitor_list = hl.get_monitors()

	---@class SMW.SavedMonitorState
	---@field monitor HL.Monitor
	---@field ws_name string
	---@field is_focused boolean

	---@type table<integer, SMW.SavedMonitorState>
	local saved_monitors = {}
	---@type integer|nil
	local focused_id = nil
	if globals.cfg.keep_focused then
		---@type HL.Monitor|nil
		local active = hl.get_active_monitor()
		if active then focused_id = active.id end
		for _, m in ipairs(monitor_list) do
			---@type HL.Workspace|nil
			local ws = hl.get_active_workspace(m)
			if ws then
				saved_monitors[m.id] = {
					monitor    = m,
					ws_name    = ws.addressable_name,
					is_focused = (m.id == focused_id),
				}
			end
		end
	end

	monitors.unmap_all_monitors()

	---@type boolean
	local any_switched = false
	for _, monitor in ipairs(monitor_list) do
		if monitors.map_monitor(monitor) then
			any_switched = true
		end
	end

	if globals.cfg.keep_focused and next(saved_monitors) ~= nil then
		--- Restore each monitor's visible workspace.  Non-focused monitors are
		--- restored first so that the final focus() call lands on the monitor
		--- that was originally focused, leaving the session exactly as the user
		--- had it before the reload.  Only restore workspaces still hosted here; migrated workspaces
		--- remain valid while their home output is absent.
		---@type SMW.SavedMonitorState|nil
		local restore_focused = nil
		for _, state in pairs(saved_monitors) do
            local ws = hl.get_workspace(state.ws_name)
            if ws and ws.monitor and ws.monitor.id == state.monitor.id then
				if state.is_focused then
					restore_focused = state
				else
					--- Only dispatch if the workspace isn't already visible on this monitor.
					--- Skipping avoids a cursor warp to the non-focused monitor.
					---@type HL.Workspace|nil
					local cur = hl.get_active_workspace(state.monitor)
					if not cur or cur.addressable_name ~= state.ws_name then
						hl.dispatch(hl.dsp.focus({ workspace = state.ws_name }))
					end
				end
			end
		end
		if restore_focused then
			--- Only dispatch if the workspace isn't already focused.
			--- Skipping avoids a cursor warp to the monitor centre on reload.
			---@type HL.Workspace|nil
			local cur = hl.get_active_workspace(restore_focused.monitor)
			local active = hl.get_active_monitor()
			if not cur or cur.addressable_name ~= restore_focused.ws_name or not active or active.id ~= restore_focused.monitor.id then
				hl.dispatch(hl.dsp.focus({ workspace = restore_focused.ws_name }))
			end
		end
	elseif any_switched then
		--- keep_focused is off (or no snapshot was taken): bring focus back to
		--- the primary monitor so the session always starts on the right screen.
		---@type HL.Monitor|nil
		local primary = helpers.get_primary_monitor()
		if primary then
			---@type string[]|nil
			local ws_list = globals.monitor_workspace_map[primary.id]
			if ws_list and #ws_list > 0 then
				hl.dispatch(hl.dsp.focus({ workspace = ws_list[1] }))
			end
		end
	end
end

return monitors
