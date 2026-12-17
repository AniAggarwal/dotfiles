Vendored from https://github.com/zjeffer/split-monitor-workspaces
Commit: 78e3cf811aa7d3e0e359d2f5496418cb6508ba9e

Local changes for Hyprland 0.57:
- Use workspace.addressable_name for selectors; workspace.name is a display label.
- Set default_name and rename existing workspaces to their monitor-local index.
- Keep monitor and name rules with persistence disabled, so empty workspaces can disappear.

- Include migrated workspaces in the surviving output's navigation and relabel them uniquely.
- Reserve configured output ranges while unplugged and preserve migrated views on reload.

Keep these changes when updating. The Lua files and upstream license are included.

- Preserve a migrated view when a newly connected monitor has no existing local workspace 1.
- Skip unused local slots in relative navigation when migrated workspaces are present.
- Save physical-monitor slots in ~/.local/state/hyprland/workspace-monitor-slots.tsv so connector changes and reloads keep the same ranges.

- Keep one reusable trailing blank when navigating migrated workspaces; filling it unlocks the next blank.

- Adopt workspaces left behind by a missing output: their windows move into the host output's free
  local workspaces (on hotplug, again 250 ms later, and on reload), so every output only shows its own
  1..N. Windows do not move back when the original output returns. A monitor never keeps Hyprland's
  default workspace from another output's range. Migrated workspaces stay visible only when the host
  has no free local slot.
