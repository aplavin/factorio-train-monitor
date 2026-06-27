-- Train Station History: control stage.
-- Samples every train stop's load on a timer, run-length-encodes each named station's state over
-- time into `storage`, and renders a compact two-band step-trace timeline per station on demand.

local util = require("util") -- for util.format_number (1.2k / 100k / 1.5M)

--------------------------------------------------------------------------------
-- Constants
--------------------------------------------------------------------------------

-- Sample states (stored as small ints in the RLE history).
local STATE = { ABSENT = 0, FULL = 1, BELOW = 2, NEUTRAL = 3 }

-- Time ranges selectable in the GUI, in ticks (60 ticks = 1 second).
local RANGES = {
  ["1m"]  = 60 * 60,
  ["10m"] = 60 * 60 * 10,
  ["1h"]  = 60 * 60 * 60,
  ["10h"] = 60 * 60 * 60 * 10,
}
local RANGE_ORDER = { "1m", "10m", "1h", "10h" }
local MAX_RANGE = RANGES["10h"] -- history older than this is pruned

-- trains_limit reads as ~uint32-max when no limit is configured on the stop.
local NO_LIMIT_THRESHOLD = 1000000000

-- GUI geometry. Two thin colored lines straddle the vertical middle of each row: the "full" line
-- sits ~1/10 of the row above center, the "below" line ~1/10 below.
local ROW_H = 24                         -- total timeline row height (px)
local BAR_T = 3                          -- thickness of each colored line (px)
local EDGE  = 8                          -- spacer above the top line and below the bottom line
local MID   = ROW_H - 2 * EDGE - 2 * BAR_T -- gap between the two lines (px)
local NAMECOL = 182                        -- fixed width of the station-name column (px)
local TBL_HSPACING = 12                    -- table column spacing; must match tsh_table in data.lua
local DEFAULT_BAR_PX = 600
local ICON_PX = 16                         -- size of inline icons (~ text height)
-- Factorio's GUI light-blue (style.lua "blue"); used for the train menu's distance text.
local BLUE = { r = 128 / 255, g = 206 / 255, b = 240 / 255 }
local GREY = { r = 0.7, g = 0.7, b = 0.7 } -- muted text for the stopped train's item count

local SEG_STYLE = {
  [STATE.FULL]    = "tsh_seg_full",
  [STATE.BELOW]   = "tsh_seg_below",
  [STATE.NEUTRAL] = "tsh_seg_neutral",
}

--------------------------------------------------------------------------------
-- Settings helpers
--------------------------------------------------------------------------------

local function setting_poll_interval()
  local s = settings.global["tsh-poll-interval"]
  return (s and s.value) or 60
end

local function setting_bar_px()
  local s = settings.global["tsh-bar-width"]
  return (s and s.value) or DEFAULT_BAR_PX
end

local function setting_default_range()
  local s = settings.global["tsh-default-range"]
  local v = s and s.value or "10m"
  if not RANGES[v] then v = "10m" end
  return v
end

--------------------------------------------------------------------------------
-- Sampling
--------------------------------------------------------------------------------

local function group_key(force_index, surface_index, name)
  return force_index .. "/" .. surface_index .. "/" .. name
end

-- Classify a single train stop entity into a STATE (FULL/BELOW/NEUTRAL).
-- `disabled` says whether this stop is currently circuit-disabled.
local function classify_stop(entity, disabled)
  local limit = entity.trains_limit
  local has_limit = limit ~= nil and limit < NO_LIMIT_THRESHOLD
  if disabled or not has_limit then
    return STATE.NEUTRAL, 0, (has_limit and limit or nil)
  end
  local count = entity.trains_count or 0
  if count >= limit then
    return STATE.FULL, count, limit
  end
  return STATE.BELOW, count, limit
end

-- Aggregate two per-stop states into a group state (priority: BELOW > FULL > NEUTRAL).
local function combine_state(a, b)
  if a == nil then return b end
  if a == STATE.BELOW or b == STATE.BELOW then return STATE.BELOW end
  if a == STATE.FULL or b == STATE.FULL then return STATE.FULL end
  return STATE.NEUTRAL
end

-- Append a state to a group's RLE history if it differs from the last recorded state.
local function rle_append(group, tick, state)
  local samples = group.samples
  local last = samples[#samples]
  if last == nil or last.s ~= state then
    samples[#samples + 1] = { t = tick, s = state }
  end
end

-- Drop samples older than the 10h window (keeping the one active at the cutoff), and drop groups
-- that are fully aged-out gaps.
local function prune_group(key, group, now)
  local cutoff = now - MAX_RANGE
  local samples = group.samples
  -- Index of the last sample at or before the cutoff (the state active at the window's left edge).
  local keep_from = 1
  for i = 1, #samples do
    if samples[i].t <= cutoff then keep_from = i else break end
  end
  if keep_from > 1 then
    local kept = {}
    for i = keep_from, #samples do kept[#kept + 1] = samples[i] end
    group.samples = kept
    samples = kept
  end
  -- If the only remaining state is an ABSENT gap that started before the window, the group is dead.
  if not group.present and #samples >= 1 then
    local last = samples[#samples]
    if last.s == STATE.ABSENT and last.t <= cutoff then
      storage.history[key] = nil
    end
  end
end

local function on_poll()
  local now = game.tick
  local history = storage.history

  -- 1. Enumerate every train stop and the set of currently-disabled ones.
  local stops = game.train_manager.get_train_stops {}
  local disabled_set = {}
  for _, e in pairs(game.train_manager.get_train_stops { is_disabled = true }) do
    if e.valid then disabled_set[e.unit_number] = true end
  end

  -- 2. Aggregate present stops by (force, surface, name).
  local present = {}
  for _, e in pairs(stops) do
    if e.valid then
      local name = e.backer_name
      if name and name ~= "" then
        local key = group_key(e.force.index, e.surface.index, name)
        local agg = present[key]
        if not agg then
          agg = {
            state = nil, nstops = 0, count = 0, limit = 0, n_unlimited = 0, n_disabled = 0,
            force_index = e.force.index, surface_index = e.surface.index, name = name,
          }
          present[key] = agg
        end
        local disabled = disabled_set[e.unit_number] == true
        local st, count, limit = classify_stop(e, disabled)
        agg.state = combine_state(agg.state, st)
        agg.nstops = agg.nstops + 1
        agg.count = agg.count + (count or 0)
        if disabled then agg.n_disabled = agg.n_disabled + 1 end
        if limit == nil then
          agg.n_unlimited = agg.n_unlimited + 1
        else
          agg.limit = agg.limit + limit
        end
      end
    end
  end

  -- 3. Record present groups (create/update + RLE-append), mark presence.
  for key, agg in pairs(present) do
    local group = history[key]
    if not group then
      group = { name = agg.name, surface_index = agg.surface_index, force_index = agg.force_index, samples = {} }
      history[key] = group
    end
    group.name = agg.name
    group.surface_index = agg.surface_index
    group.force_index = agg.force_index
    group.nstops, group.count, group.limit = agg.nstops, agg.count, agg.limit
    group.n_unlimited, group.n_disabled = agg.n_unlimited, agg.n_disabled
    group.present = true
    rle_append(group, now, agg.state)
  end

  -- 4. Groups absent this poll: record an ABSENT gap (once), then prune.
  for key, group in pairs(history) do
    if not present[key] then
      group.present = false
      rle_append(group, now, STATE.ABSENT)
    end
    prune_group(key, group, now)
  end

  -- 5. Refresh any open windows.
  for player_index in pairs(storage.open) do
    local player = game.get_player(player_index)
    if player and player.gui.screen.tsh_window then
      pcall(refresh_rows, player) -- refresh_rows is a forward reference; defined below
    else
      storage.open[player_index] = nil
    end
  end
end

--------------------------------------------------------------------------------
-- Timeline geometry: convert RLE samples into clipped, pixel-sized segments
--------------------------------------------------------------------------------

-- Returns an array of {state, t0, t1} runs covering [win_start, now], clipped to the window.
local function build_segments(samples, win_start, now)
  local segs = {}
  local n = samples and #samples or 0
  if n == 0 then
    segs[1] = { state = STATE.ABSENT, t0 = win_start, t1 = now }
    return segs
  end
  local cur_state = STATE.ABSENT -- state before the first recorded sample is "no data"
  local cursor = win_start
  for i = 1, n do
    local s = samples[i]
    if s.t <= win_start then
      cur_state = s.s
    else
      local segend = math.min(s.t, now)
      if segend > cursor then
        segs[#segs + 1] = { state = cur_state, t0 = cursor, t1 = segend }
        cursor = segend
      end
      cur_state = s.s
      if cursor >= now then break end
    end
  end
  if cursor < now then
    segs[#segs + 1] = { state = cur_state, t0 = cursor, t1 = now }
  end
  return segs
end

--------------------------------------------------------------------------------
-- GUI
--------------------------------------------------------------------------------

local function add_cell(band, state, which_band, w)
  -- which_band: "top" or "bottom". Returns nothing; adds a colored block or invisible filler.
  local style_name
  if state == STATE.FULL and which_band == "top" then
    style_name = SEG_STYLE[STATE.FULL]
  elseif state == STATE.BELOW and which_band == "bottom" then
    style_name = SEG_STYLE[STATE.BELOW]
  elseif state == STATE.NEUTRAL then
    style_name = SEG_STYLE[STATE.NEUTRAL] -- full height: drawn in both bands
  end
  local e
  if style_name then
    e = band.add { type = "empty-widget", style = style_name }
  else
    e = band.add { type = "empty-widget" } -- invisible filler -> shows panel background (gap)
  end
  e.style.width = w
  e.style.height = BAR_T
  e.ignored_by_interaction = true
end

-- Build the two-line step-trace bar into `parent`: a top line (full, slightly above center) and a
-- bottom line (below limit, slightly below center), separated by a thin gap, with spacers above and
-- below so the pair is centered vertically in the row.
local function build_bar(parent, samples, now, range_ticks, bar_px)
  local container = parent.add { type = "flow", direction = "vertical" }
  container.style.vertical_spacing = 0
  container.style.horizontal_align = "left"
  local function spacer(h)
    local s = container.add { type = "empty-widget" }
    s.style.width = bar_px
    s.style.height = h
    s.ignored_by_interaction = true
  end
  spacer(EDGE)
  local top = container.add { type = "flow", direction = "horizontal" }
  top.style.horizontal_spacing = 0
  spacer(MID)
  local bottom = container.add { type = "flow", direction = "horizontal" }
  bottom.style.horizontal_spacing = 0
  spacer(EDGE)

  local win_start = now - range_ticks
  local function px(t)
    local v = (t - win_start) / range_ticks * bar_px
    if v < 0 then v = 0 elseif v > bar_px then v = bar_px end
    return math.floor(v + 0.5)
  end

  local segs = build_segments(samples, win_start, now)
  for _, seg in ipairs(segs) do
    local w = px(seg.t1) - px(seg.t0)
    if w > 0 then
      add_cell(top, seg.state, "top", w)
      add_cell(bottom, seg.state, "bottom", w)
    end
  end
end

local function surface_name(index)
  local s = game.surfaces[index]
  return (s and s.valid and s.name) or ("surface " .. index)
end

local function station_summary(group)
  local parts = {}
  parts[#parts + 1] = group.count .. "/" .. group.limit .. " trains"
  if group.n_unlimited > 0 then parts[#parts + 1] = group.n_unlimited .. " unlimited" end
  if group.n_disabled > 0 then parts[#parts + 1] = group.n_disabled .. " disabled" end
  return table.concat(parts, ", ")
end

-- Persistent per-player UI state (range + collapsed surfaces); survives closing the window and
-- save/load. Created lazily with sensible defaults.
local function get_ui(player_index)
  storage.ui = storage.ui or {}
  local ui = storage.ui[player_index]
  if not ui then
    ui = { range = setting_default_range(), collapsed = {} }
    storage.ui[player_index] = ui
  end
  ui.collapsed = ui.collapsed or {}
  -- expanded holds at most ONE station key (accordion); migrate away from any older set form.
  if type(ui.expanded) == "table" then ui.expanded = nil end
  if not RANGES[ui.range] then ui.range = setting_default_range() end
  return ui
end

local STATE_COLOR = {
  [STATE.FULL]    = { r = 0.45, g = 0.85, b = 0.45 },
  [STATE.BELOW]   = { r = 0.95, g = 0.45, b = 0.40 },
  [STATE.NEUTRAL] = { r = 0.75, g = 0.75, b = 0.75 },
}

-- Fixed color of the per-product progress bars.
local BAR_COLOR = { r = 0.45, g = 0.62, b = 0.90 }

-- Straight-line distance (tiles) from a train's nearest end to a stop.
local function train_distance(train, stop)
  local sp = stop.position
  local function d(c)
    if not (c and c.valid) then return math.huge end
    local dx, dy = c.position.x - sp.x, c.position.y - sp.y
    return math.sqrt(dx * dx + dy * dy)
  end
  return math.min(d(train.front_stock), d(train.back_stock))
end

-- A clickable icon button (opens the train when clicked) sized to ~ text height.
local function add_train_icon(parent, sprite, tooltip, train_id)
  local b = parent.add {
    type = "sprite-button",
    sprite = helpers.is_valid_sprite_path(sprite) and sprite or nil,
    tooltip = tooltip,
    tags = { tsh_open_train = train_id },
  }
  b.style.size = 24
  b.style.padding = 0
  return b
end

-- One product: clickable icon + short fixed-color bar of amount/capacity (numbers in the tooltip).
-- When show_numbers is set, the amount/capacity is also printed after the bar.
local function add_product(parent, sprite, label, amount, capacity, train_id, show_numbers)
  local f = parent.add { type = "flow", direction = "horizontal" }
  f.style.vertical_align = "center"
  f.style.horizontal_spacing = 2
  local amt_s = util.format_number(amount, true)
  local cap_s = capacity and util.format_number(capacity, true) or "?"
  local tip = label .. ":  " .. amt_s .. " / " .. cap_s
  add_train_icon(f, sprite, tip, train_id)
  local pb = f.add { type = "progressbar" }
  pb.value = (capacity and capacity > 0) and math.min(1, amount / capacity) or 0
  pb.style.width = 48
  pb.style.color = BAR_COLOR
  pb.tooltip = tip
  if show_numbers then
    local nl = f.add { type = "label", caption = amt_s .. "/" .. cap_s }
    nl.style.font_color = GREY
  end
end

-- A single train on one line: product icon(s)+bar(s). For en-route trains the distance is shown
-- inline; for the stopped train (show_numbers) the exact amount/capacity is shown after each bar.
local function build_train_widget(parent, train, stop, show_distance, show_numbers)
  local w = parent.add { type = "flow", direction = "horizontal" }
  w.style.vertical_align = "center"
  w.style.horizontal_spacing = 4

  local total_slots = 0
  for _, cw in pairs(train.cargo_wagons) do
    total_slots = total_slots + (cw.prototype.get_inventory_size(defines.inventory.cargo_wagon) or 0)
  end
  local total_fluid = 0
  for _, fw in pairs(train.fluid_wagons) do
    total_fluid = total_fluid + (fw.prototype.fluid_capacity or 0)
  end

  local any = false
  for _, it in pairs(train.get_contents()) do
    any = true
    local proto = prototypes.item[it.name]
    add_product(w, "item/" .. it.name, it.name, it.count, total_slots * ((proto and proto.stack_size) or 1), train.id, show_numbers)
  end
  for name, amt in pairs(train.get_fluid_contents()) do
    any = true
    add_product(w, "fluid/" .. name, name, math.floor(amt), total_fluid, train.id, show_numbers)
  end
  if not any then
    add_train_icon(w, "item/locomotive", { "tsh.empty-train" }, train.id)
  end

  if show_distance then
    local d = w.add { type = "label", caption = "[" .. math.floor(train_distance(train, stop)) .. "m]" }
    d.style.font_color = BLUE
  end
end

-- Clickable stop "chip" (count/limit, colored by state) that opens that stop's native window.
local function add_stop_button(parent, group, st)
  local limit = st.trains_limit
  local has_limit = limit ~= nil and limit < NO_LIMIT_THRESHOLD
  local disabled = st.status == defines.entity_status.disabled_by_control_behavior
  local state = (disabled or not has_limit) and STATE.NEUTRAL
      or (st.trains_count >= limit) and STATE.FULL or STATE.BELOW
  local pos = "(" .. math.floor(st.position.x) .. ", " .. math.floor(st.position.y) .. ") on "
      .. surface_name(group.surface_index) .. (disabled and "  [disabled]" or "")
  local chip = parent.add {
    type = "button",
    style = "tsh_chip",
    caption = st.trains_count .. " / " .. (has_limit and limit or "∞"),
    tooltip = pos,
    tags = { tsh_open = true, unit = st.unit_number, surface = group.surface_index, name = group.name },
  }
  chip.style.font_color = STATE_COLOR[state]
end

-- First non-empty product (item or fluid) carried by a train, or nil.
local function first_product(train)
  for _, it in pairs(train.get_contents()) do return it.name end
  for name in pairs(train.get_fluid_contents()) do return name end
  return nil
end

-- A stop's sort key: the product of its stopped train, else of its nearest en-route train.
local function stop_product_key(stopped, enroute)
  if stopped then
    local p = first_product(stopped)
    if p then return p end
  end
  for _, t in ipairs(enroute) do
    local p = first_product(t)
    if p then return p end
  end
  return nil
end

-- Expanded detail: one horizontally-scrolling line per physical stop, of the form
--   [count/limit button]  [station-icon][stopped train]  <-  [en-route trains, nearest first]
-- Lines are sorted by their train product (stops with no product last).
local function add_detail_row(tbl, group, player, bar_px)
  tbl.add { type = "empty-widget" } -- col 1 spacer (keeps the detail under the timeline column)
  local cell = tbl.add { type = "flow", direction = "vertical" }
  cell.style.left_margin = 4
  cell.style.bottom_margin = 4
  cell.style.vertical_spacing = 2

  local stops = game.train_manager.get_train_stops {
    station_name = group.name, surface = group.surface_index, force = player.force,
  }
  if #stops == 0 then
    cell.add { type = "label", caption = { "tsh.no-current-stops" }, style = "caption_label" }
    return
  end
  -- Resolve each stop's trains first, so the lines can be sorted by product.
  -- get_train_stop_trains() lists every train that merely has this stop (by name) in its schedule,
  -- including trains not heading here and the same train for every same-named stop. Filter to
  -- trains whose CURRENT destination is *this specific* stop.
  local rows = {}
  for _, st in ipairs(stops) do
    if st.valid then
      local stopped = st.get_stopped_train()
      local enroute = {}
      for _, t in pairs(st.get_train_stop_trains()) do
        if t.valid and (not stopped or t.id ~= stopped.id) then
          local dest = t.path_end_stop
          if dest and dest.valid and dest.unit_number == st.unit_number then
            enroute[#enroute + 1] = t
          end
        end
      end
      table.sort(enroute, function(a, b) return train_distance(a, st) < train_distance(b, st) end)
      rows[#rows + 1] = { st = st, stopped = stopped, enroute = enroute, key = stop_product_key(stopped, enroute) }
    end
  end

  -- Sort lines by first train product; stops with no product go last; stable tiebreak by position.
  table.sort(rows, function(a, b)
    if a.key ~= b.key then
      if a.key == nil then return false end
      if b.key == nil then return true end
      return a.key < b.key
    end
    if a.st.position.x ~= b.st.position.x then return a.st.position.x < b.st.position.x end
    return a.st.position.y < b.st.position.y
  end)

  for _, row in ipairs(rows) do
    local st, stopped, enroute = row.st, row.stopped, row.enroute
    -- Each stop's trains live on one line that scrolls horizontally if it gets too long.
    local scroll = cell.add { type = "scroll-pane", horizontal_scroll_policy = "auto", vertical_scroll_policy = "never" }
    scroll.style.width = bar_px
    scroll.style.padding = 0
    local line = scroll.add { type = "flow", direction = "horizontal" }
    line.style.vertical_align = "center"
    line.style.horizontal_spacing = 6

    add_stop_button(line, group, st)

    if stopped then
      local si = line.add { type = "sprite", sprite = "item/train-stop" }
      si.style.size = ICON_PX
      si.style.stretch_image_to_widget_size = true -- 64px source -> scaled to text size
      build_train_widget(line, stopped, st, false, true) -- stopped: show amount/capacity numbers
    end
    if stopped and #enroute > 0 then
      local ar = line.add { type = "sprite", sprite = "utility/left_arrow" }
      ar.style.size = ICON_PX
      ar.style.stretch_image_to_widget_size = true
    end
    for i, t in ipairs(enroute) do
      if i > 1 then line.add { type = "line", direction = "vertical" } end
      build_train_widget(line, t, st, true, false) -- en-route: show distance, no numbers
    end
    if not stopped and #enroute == 0 then
      line.add { type = "label", caption = { "tsh.no-trains" }, style = "caption_label" }
    end
  end
end

-- Total "available train spots" string for a group: sum of finite limits, with ∞ for unlimited stops.
local function limit_str(group)
  if group.n_unlimited > 0 then
    return (group.limit > 0) and (group.limit .. "+∞") or "∞"
  end
  return tostring(group.limit)
end

-- One station row. Column 1: a clickable name (expands), the stop count [N] in blue, and the
-- trains-going / available-spots count right-aligned. Column 2: the timeline. Expands inline.
local function add_station_row(tbl, group, player, ui, now, range_ticks, bar_px)
  local key = group_key(group.force_index, group.surface_index, group.name)
  local expanded = (ui.expanded == key)

  local cell = tbl.add { type = "flow", direction = "horizontal" }
  cell.style.width = NAMECOL
  cell.style.vertical_align = "center"
  cell.style.horizontal_spacing = 4
  local nb = cell.add {
    type = "button",
    style = "list_box_item", -- native selectable-row look: highlights on hover
    caption = group.name,
    toggled = expanded,
    tags = { tsh_station = key },
  }
  nb.style.maximal_width = NAMECOL - 88
  nb.style.height = ROW_H
  local ns = cell.add { type = "label", caption = "[" .. group.nstops .. "]" }
  ns.style.font_color = BLUE
  cell.add { type = "empty-widget" }.style.horizontally_stretchable = true
  cell.add { type = "label", caption = group.count .. "/" .. limit_str(group) }

  build_bar(tbl, group.samples, now, range_ticks, bar_px)
  if expanded then
    add_detail_row(tbl, group, player, bar_px)
  end
end

-- (Re)populate the list for a player based on their persisted range, grouped into collapsible
-- per-surface sections (headers shown only when more than one surface has stations).
function refresh_rows(player)
  local window = player.gui.screen.tsh_window
  if not window then return end
  local scroll = window.body.scroll
  local ui = get_ui(player.index)
  local range = ui.range
  local range_ticks = RANGES[range]
  local bar_px = setting_bar_px()
  local now = game.tick

  -- Update range-button toggled states.
  local rangebar = window.titlebar.tsh_ranges
  for _, r in ipairs(RANGE_ORDER) do
    local b = rangebar["tsh_range_" .. r]
    if b then b.toggled = (r == range) end
  end

  scroll.clear()
  scroll.style.maximal_height = math.max(
    150,
    math.floor((player.display_resolution.height / player.display_scale) - 220)
  )

  -- Group this force's stations by surface.
  local by_surface = {}
  for _, group in pairs(storage.history) do
    if group.force_index == player.force.index then
      local list = by_surface[group.surface_index]
      if not list then list = {}; by_surface[group.surface_index] = list end
      list[#list + 1] = group
    end
  end
  local surfaces = {}
  for si in pairs(by_surface) do surfaces[#surfaces + 1] = si end
  table.sort(surfaces)

  if #surfaces == 0 then
    scroll.add { type = "label", caption = { "tsh.no-stations" } }
    return
  end

  local content = scroll.add { type = "flow", direction = "vertical", name = "content" }
  content.style.vertical_spacing = 4

  -- Global time axis, padded to line up with the timeline column.
  local axis = content.add { type = "flow", direction = "horizontal" }
  axis.add { type = "empty-widget" }.style.width = NAMECOL + TBL_HSPACING
  local axis_bar = axis.add { type = "flow", direction = "horizontal" }
  axis_bar.style.width = bar_px
  axis_bar.add { type = "label", caption = { "tsh.ago", range }, style = "caption_label" }
  axis_bar.add { type = "empty-widget" }.style.horizontally_stretchable = true
  axis_bar.add { type = "label", caption = { "tsh.now" }, style = "caption_label" }

  local multi = #surfaces > 1
  for _, si in ipairs(surfaces) do
    local groups = by_surface[si]
    table.sort(groups, function(a, b) return a.name < b.name end)
    local collapsed = multi and (ui.collapsed[si] == true)

    if multi then
      local header = content.add { type = "flow", direction = "horizontal" }
      header.style.vertical_align = "center"
      header.style.top_margin = 6
      header.add {
        type = "sprite-button",
        name = "tsh_collapse_" .. si,
        style = "frame_action_button",
        sprite = collapsed and "utility/expand" or "utility/collapse",
        tags = { tsh_collapse = si },
      }
      header.add {
        type = "label",
        caption = surface_name(si) .. "  (" .. #groups .. ")",
        style = "caption_label",
      }
    end

    local tbl = content.add { type = "table", name = "tbl_" .. si, column_count = 2, style = "tsh_table" }
    tbl.draw_vertical_lines = true
    tbl.visible = not collapsed
    for _, group in ipairs(groups) do
      add_station_row(tbl, group, player, ui, now, range_ticks, bar_px)
    end
  end
end

local function add_legend_entry(parent, style_name, caption)
  local sw = parent.add { type = "empty-widget", style = style_name }
  sw.style.width = 16
  sw.style.height = 16
  parent.add { type = "label", caption = caption }
end

local function build_window(player)
  if player.gui.screen.tsh_window then return end
  local range = get_ui(player.index).range

  local window = player.gui.screen.add { type = "frame", name = "tsh_window", direction = "vertical" }
  window.auto_center = true

  -- Titlebar: title | drag space | range buttons | close
  local titlebar = window.add { type = "flow", name = "titlebar", direction = "horizontal" }
  titlebar.style.horizontal_spacing = 8
  local title = titlebar.add { type = "label", caption = { "tsh.title" }, style = "frame_title" }
  title.drag_target = window
  local drag = titlebar.add { type = "empty-widget", style = "draggable_space_header" }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  drag.style.right_margin = 4
  drag.drag_target = window

  local ranges = titlebar.add { type = "flow", name = "tsh_ranges", direction = "horizontal" }
  ranges.style.horizontal_spacing = 0
  for _, r in ipairs(RANGE_ORDER) do
    ranges.add {
      type = "button",
      name = "tsh_range_" .. r,
      caption = { "tsh.range-" .. r },
      style = "tool_button",
      tags = { tsh_range = r },
      toggled = (r == range),
    }
  end

  titlebar.add {
    type = "sprite-button", name = "tsh_close", style = "frame_action_button",
    sprite = "utility/close", hovered_sprite = "utility/close", clicked_sprite = "utility/close",
    tooltip = { "tsh.close" },
  }

  -- Legend
  local legend = window.add { type = "flow", direction = "horizontal" }
  legend.style.horizontal_spacing = 6
  legend.style.top_margin = 4
  legend.style.vertical_align = "center"
  add_legend_entry(legend, "tsh_seg_full", { "tsh.legend-full" })
  add_legend_entry(legend, "tsh_seg_below", { "tsh.legend-below" })
  add_legend_entry(legend, "tsh_seg_neutral", { "tsh.legend-neutral" })

  -- Body: recessed deep frame holding a scroll-pane (auto vertical scroll once rows overflow).
  local body = window.add { type = "frame", name = "body", style = "inside_deep_frame", direction = "vertical" }
  body.style.top_margin = 4
  local scroll = body.add {
    type = "scroll-pane", name = "scroll",
    horizontal_scroll_policy = "never", vertical_scroll_policy = "auto",
  }
  scroll.style.padding = 8

  storage.open[player.index] = true
  player.set_shortcut_toggled("tsh-toggle-shortcut", true)
  refresh_rows(player)
end

local function close_window(player)
  local window = player.gui.screen.tsh_window
  if window then window.destroy() end
  storage.open[player.index] = nil -- ui state (range/collapsed) intentionally persists
  player.set_shortcut_toggled("tsh-toggle-shortcut", false)
end

local function toggle_window(player)
  if player.gui.screen.tsh_window then
    close_window(player)
  else
    build_window(player)
  end
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

local function ensure_storage()
  storage.history = storage.history or {}
  storage.open = storage.open or {}
  storage.ui = storage.ui or {}
end

script.on_init(function()
  storage.history = {}
  storage.open = {}
  storage.ui = {}
end)

script.on_configuration_changed(function()
  ensure_storage()
end)

script.on_event(defines.events.on_lua_shortcut, function(event)
  if event.prototype_name == "tsh-toggle-shortcut" then
    local player = game.get_player(event.player_index)
    if player then toggle_window(player) end
  end
end)

script.on_event("tsh-toggle", function(event)
  local player = game.get_player(event.player_index)
  if player then toggle_window(player) end
end)

script.on_event(defines.events.on_gui_click, function(event)
  local element = event.element
  if not (element and element.valid) then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  local tags = element.tags
  if element.name == "tsh_close" then
    close_window(player)
  elseif tags and tags.tsh_range then
    get_ui(player.index).range = tags.tsh_range
    refresh_rows(player)
  elseif tags and tags.tsh_collapse ~= nil then
    local ui = get_ui(player.index)
    local si = tags.tsh_collapse
    ui.collapsed[si] = (not ui.collapsed[si]) or nil -- toggle true <-> nil
    refresh_rows(player)
  elseif tags and tags.tsh_station then
    local ui = get_ui(player.index)
    -- accordion: clicking the open station closes it; clicking another switches to it
    if ui.expanded == tags.tsh_station then ui.expanded = nil else ui.expanded = tags.tsh_station end
    refresh_rows(player)
  elseif tags and tags.tsh_open then
    local stops = game.train_manager.get_train_stops {
      station_name = tags.name, surface = tags.surface, force = player.force,
    }
    for _, st in pairs(stops) do
      if st.valid and st.unit_number == tags.unit then
        player.opened = st
        break
      end
    end
  elseif tags and tags.tsh_open_train then
    local t = game.train_manager.get_train_by_id(tags.tsh_open_train)
    if t and t.valid then
      local loco = t.locomotives.front_movers[1] or t.locomotives.back_movers[1] or t.front_stock
      if loco and loco.valid then player.opened = loco end
    end
  end
end)

script.on_event(defines.events.on_player_left_game, function(event)
  storage.open[event.player_index] = nil
end)

-- Remote interface: lets other mods / the console open the window for a player, force an immediate
-- sample, and dump the recorded history (the latter two are mainly for automated tests).
remote.add_interface("train-station-history", {
  open = function(player_index)
    local p = game.get_player(player_index); if p then build_window(p) end
  end,
  close = function(player_index)
    local p = game.get_player(player_index); if p then close_window(p) end
  end,
  toggle = function(player_index)
    local p = game.get_player(player_index); if p then toggle_window(p) end
  end,
  poll_now = function() on_poll() end,
  -- Set the timeline range for a player and refresh the open window. `key` is one of RANGES
  -- (e.g. "1m"/"10m"/"1h"/"10h"); invalid keys are ignored.
  set_range = function(player_index, key)
    if not RANGES[key] then return false end
    local p = game.get_player(player_index); if not p then return false end
    get_ui(player_index).range = key
    if p.gui.screen.tsh_window then refresh_rows(p) end
    return true
  end,
  -- Expand (accordion) the station with the given name for a player, or collapse all if name is nil.
  -- Resolves the name to the busiest matching group on the player's force; returns true if found.
  expand = function(player_index, name)
    local p = game.get_player(player_index); if not p then return false end
    local ui = get_ui(player_index)
    if name == nil then
      ui.expanded = nil
    else
      local best_key, best_count
      for k, g in pairs(storage.history) do
        if g.name == name and g.force_index == p.force.index
           and (best_count == nil or (g.count or 0) > best_count) then
          best_key, best_count = k, (g.count or 0)
        end
      end
      if not best_key then return false end
      ui.expanded = best_key
    end
    if p.gui.screen.tsh_window then refresh_rows(p) end
    return true
  end,
  dump = function(force_index)
    local out = {}
    for k, g in pairs(storage.history) do
      if force_index == nil or g.force_index == force_index then
        out[k] = {
          name = g.name, surface_index = g.surface_index, present = g.present,
          count = g.count, limit = g.limit, nstops = g.nstops,
          n_unlimited = g.n_unlimited, n_disabled = g.n_disabled, samples = g.samples,
        }
      end
    end
    return out
  end,
})

script.on_event(defines.events.on_runtime_mod_setting_changed, function(event)
  if event.setting and event.setting:find("^tsh%-") then
    register_polling() -- forward reference, defined at chunk load below
    for player_index in pairs(storage.open) do
      local player = game.get_player(player_index)
      if player and player.gui.screen.tsh_window then
        -- Rebuild fully so a changed bar width / range takes effect cleanly.
        close_window(player)
        build_window(player)
      end
    end
  end
end)

--------------------------------------------------------------------------------
-- Polling registration (runs every session at chunk load; re-run on settings change)
--------------------------------------------------------------------------------

function register_polling()
  script.on_nth_tick(nil)
  script.on_nth_tick(setting_poll_interval(), on_poll)
end

register_polling()
