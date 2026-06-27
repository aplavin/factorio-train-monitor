-- Train Station History: data stage.
-- Defines the tinted timeline-segment styles, the toggle keybind, and the toolbar shortcut.

local styles = data.raw["gui-style"].default

-- A solid colored rectangle is produced by a 9-slice "composition" over a 1px white PNG, tinted.
-- (Same proven technique as factoryplanner's fp_frame_semitransparent.) empty_widget_style has no
-- default border/padding, so the result is a clean filled block whose size we set at runtime.
local function segment_style(tint)
  return {
    type = "empty_widget_style",
    graphical_set = {
      base = {
        type = "composition",
        filename = "__train-station-history__/graphics/white-pixel.png",
        corner_size = 1,
        position = { 0, 0 },
        tint = tint,
      },
    },
  }
end

styles["tsh_seg_full"]    = segment_style { r = 0.30, g = 0.70, b = 0.30, a = 1 } -- green: at limit (full)
styles["tsh_seg_below"]   = segment_style { r = 0.85, g = 0.25, b = 0.20, a = 1 } -- red:   below limit
styles["tsh_seg_neutral"] = segment_style { r = 0.45, g = 0.45, b = 0.45, a = 1 } -- grey:  no limit / disabled

-- A faint baseline drawn behind the bands, so an all-gap (no-data) row is still visibly a row.
styles["tsh_bar_background"] = {
  type = "empty_widget_style",
  graphical_set = {
    base = {
      type = "composition",
      filename = "__train-station-history__/graphics/white-pixel.png",
      corner_size = 1,
      position = { 0, 0 },
      tint = { r = 0.12, g = 0.12, b = 0.12, a = 1 },
    },
  },
}

-- Compact label style for the station-name column.
styles["tsh_station_label"] = {
  type = "label_style",
  parent = "label",
  single_line = true,
  font = "default-semibold",
}

-- The list table: zebra-striped rows (native gui-new.png stripe) with no vertical gaps so the
-- stripes are contiguous. horizontal_spacing here must match TBL_HSPACING in control.lua (used to
-- align the global time axis with the timeline column).
styles["tsh_table"] = {
  type = "table_style",
  parent = "table",
  horizontal_spacing = 12,
  vertical_spacing = 0,
  odd_row_graphical_set = {
    filename = "__core__/graphics/gui-new.png",
    position = { 472, 25 },
    size = 1,
  },
}

-- Compact button for the per-stop "chips" shown when a station row is expanded.
styles["tsh_chip"] = {
  type = "button_style",
  parent = "button",
  minimal_width = 0,
  height = 22,
  top_padding = 0,
  bottom_padding = 0,
  left_padding = 6,
  right_padding = 6,
}

data:extend {
  {
    type = "custom-input",
    name = "tsh-toggle",
    key_sequence = "CONTROL + T",
    action = "lua",
  },
  {
    type = "shortcut",
    name = "tsh-toggle-shortcut",
    order = "z[train-station-history]",
    action = "lua",
    associated_control_input = "tsh-toggle",
    toggleable = true,
    icon = "__train-station-history__/graphics/shortcut-x32.png",
    icon_size = 32,
    small_icon = "__train-station-history__/graphics/shortcut-x24.png",
    small_icon_size = 24,
  },
}
