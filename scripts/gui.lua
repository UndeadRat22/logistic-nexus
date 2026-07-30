-- Logistic Nexus
-- Unified force/surface controller window.

local C = require("scripts.constants")
local Util = require("scripts.util")
local RuntimeStorage = require("runtime.storage")

local M = {}

M.FRAME_NAME = "logistic-nexus-control-frame"
M.CLOSE_BUTTON_NAME = "logistic-nexus-control-close"
M.EDITOR_FRAME_NAME = "logistic-nexus-signal-editor"
M.SETTINGS_FRAME_NAME = "logistic-nexus-timing-settings"
M.SETTINGS_BUTTON_NAME = "logistic-nexus-open-timing-settings"

local DEMAND_SCROLL_NAME = "logistic_nexus_demand_scroll"
local DEMAND_ROWS_NAME = "logistic_nexus_demand_rows"
local PRIORITY_GRID_NAME = "logistic_nexus_priorities_grid"
local FILTER_GRID_NAME = "logistic_nexus_filters_grid"

local DEMAND_WIDTH = 64
local STATUS_WIDTH = 110
local MATERIALS_WIDTH = 400
local CONTROL_COLUMNS = 15
local DEMAND_VISIBLE_ROWS = 10

local function find_named(parent, name)
  if not (parent and parent.valid) then return nil end
  if parent.name == name then return parent end
  for _, child in pairs(parent.children or {}) do
    local found = find_named(child, name)
    if found then return found end
  end
  return nil
end

local function gui_state(player_index)
  storage.logistic_nexus_gui_state = storage.logistic_nexus_gui_state or {}
  local state = storage.logistic_nexus_gui_state[player_index]
  if not state then
    state = {}
    storage.logistic_nexus_gui_state[player_index] = state
  end
  return state
end

local function split_key(key)
  if type(key) ~= "string" then return nil end
  local name, quality = Util.split_item_key(key)
  if not (prototypes.item[name] and prototypes.quality and prototypes.quality[quality]) then return nil end
  return name, quality
end

function M.sanitize_controller(controller)
  local priorities = {}
  for key, value in pairs(controller.priorities or {}) do
    if split_key(key) and type(value) == "number" and value > 0 then
      priorities[key] = math.floor(value)
    end
  end
  local filters = {}
  for key, value in pairs(controller.filters or {}) do
    if value and split_key(key) then filters[key] = true end
  end
  controller.priorities = priorities
  controller.filters = filters
  local function sanitize_slots(source, values)
    local slots, used = {}, {}
    for index, key in pairs(source or {}) do
      if type(index) == "number" and index >= 1 and index == math.floor(index)
          and values[key] ~= nil and not used[key] then
        slots[index] = key
        used[key] = true
      end
    end
    local keys = {}
    for key in pairs(values) do table.insert(keys, key) end
    table.sort(keys)
    local next_slot = 1
    for _, key in ipairs(keys) do
      if not used[key] then
        while slots[next_slot] do next_slot = next_slot + 1 end
        slots[next_slot] = key
        used[key] = true
      end
    end
    return slots
  end
  controller.priority_slots = sanitize_slots(controller.priority_slots, priorities)
  controller.filter_slots = sanitize_slots(controller.filter_slots, filters)
  controller.product_limit = math.max(
    1,
    math.min(C.MAX_CIRCUIT_PRODUCT_LIMIT, math.floor(controller.product_limit or C.DEFAULT_PRODUCT_LIMIT))
  )
end

local function title_bar(parent, title, close_name, icon, search_name, settings_name)
  local header = parent.add({type = "flow", direction = "horizontal", style = "frame_header_flow"})
  header.drag_target = parent
  if icon then
    header.add({type = "sprite-button", sprite = icon, style = "frame_action_button", ignored_by_interaction = true})
  end
  header.add({type = "label", caption = title, style = "frame_title"})
  local drag = header.add({type = "empty-widget", style = "draggable_space_header"})
  drag.style.height = 24
  drag.style.horizontally_stretchable = true
  drag.drag_target = parent
  if search_name then
    header.add({
      type = "sprite-button",
      name = search_name,
      sprite = "utility/search",
      style = "frame_action_button"
    })
  end
  if settings_name then
    header.add({
      type = "sprite-button",
      name = settings_name,
      sprite = "item/iron-gear-wheel",
      style = "frame_action_button",
      tooltip = {"logistic-nexus.timing-settings"}
    })
  end
  header.add({type = "sprite-button", name = close_name, sprite = "utility/close", style = "frame_action_button"})
  return header
end

local function item_tooltip(name, quality)
  if quality == "normal" then return {"item-name." .. name} end
  return {"", {"item-name." .. name}, " (", {"quality-name." .. quality}, ")"}
end

local function item_slot(parent, key, number, tags, enabled)
  local name, quality = split_key(key)
  if not name then return nil end
  return parent.add({
    type = "sprite-button",
    sprite = "item/" .. name,
    quality = quality,
    number = number,
    style = "slot_button",
    tooltip = item_tooltip(name, quality),
    tags = tags,
    enabled = enabled ~= false
  })
end

local function column(parent, width)
  local flow = parent.add({type = "flow", direction = "horizontal"})
  flow.style.width = width
  flow.style.height = 40
  flow.style.vertical_align = "center"
  return flow
end

local function divider(parent)
  local line = parent.add({type = "line", direction = "vertical"})
  line.style.vertically_stretchable = true
end

local function add_demand_header(parent)
  local frame = parent.add({type = "frame", direction = "horizontal", style = "subheader_frame"})
  frame.style.horizontally_stretchable = true
  local row = frame.add({type = "flow", direction = "horizontal"})
  row.style.horizontal_spacing = 8
  local demand = column(row, DEMAND_WIDTH)
  demand.style.height = 32
  demand.add({type = "label", caption = {"logistic-nexus.column-demand"}, style = "bold_label"})
  divider(row)
  local status = column(row, STATUS_WIDTH)
  status.style.height = 32
  status.add({type = "label", caption = {"logistic-nexus.column-status"}, style = "bold_label"})
  divider(row)
  local materials = column(row, MATERIALS_WIDTH)
  materials.style.height = 32
  materials.add({type = "label", caption = {"logistic-nexus.column-missing"}, style = "bold_label"})
end

local function material_list(target)
  local materials = {}
  for key, amount in pairs(target.missing_materials or {}) do
    if split_key(key) and amount > 0 then
      table.insert(materials, {key = key, amount = amount})
    end
  end
  table.sort(materials, function(a, b)
    if a.amount ~= b.amount then return a.amount > b.amount end
    return a.key < b.key
  end)
  return materials
end

local function target_status(target)
  if target.filtered then return "filtered" end
  if (target.active or 0) > 0 then return "active" end
  if next(target.missing_materials or {}) then return "missing-materials" end
  return "waiting"
end

local function visible_targets(controller)
  local analysis = controller.last_analysis or {}
  local limit = analysis.controls and analysis.controls.product_limit
      or controller.product_limit
      or C.DEFAULT_PRODUCT_LIMIT
  local primary, extra = 0, 3
  local result = {}

  for _, target in ipairs(analysis.targets or {}) do
    local blocked = next(target.missing_materials or {}) ~= nil
    local include = false
    if target.filtered or blocked then
      include = true
    elseif primary < limit then
      primary = primary + 1
      include = true
    elseif extra > 0 then
      extra = extra - 1
      include = true
    end
    if include then table.insert(result, target) end
  end
  return result
end

local function target_signature(target)
  local parts = {
    target.key,
    tostring(target.missing or 0),
    target_status(target),
    tostring(target.active or 0)
  }
  for _, material in ipairs(material_list(target)) do
    table.insert(parts, material.key .. "=" .. material.amount)
  end
  return table.concat(parts, ":")
end

local function demand_signature(controller)
  local parts = {}
  for _, target in ipairs(visible_targets(controller)) do
    table.insert(parts, target_signature(target))
  end
  return table.concat(parts, "|")
end

local function blank_item_slot(parent, name)
  return parent.add({type = "sprite-button", name = name, style = "slot_button", visible = false})
end

local function add_demand_row(parent, index)
  local row = parent.add({
    type = "flow",
    name = "logistic_nexus_demand_row_" .. index,
    direction = "horizontal"
  })
  row.style.height = 40
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 8
  local demand = column(row, DEMAND_WIDTH)
  demand.style.horizontal_align = "center"
  blank_item_slot(demand, "logistic_nexus_demand_item_" .. index)
  divider(row)
  local status = column(row, STATUS_WIDTH)
  status.add({
    type = "label",
    name = "logistic_nexus_demand_status_" .. index,
    caption = ""
  })
  divider(row)
  local missing = column(row, MATERIALS_WIDTH)
  for material_index = 1, 5 do
    blank_item_slot(missing, "logistic_nexus_material_" .. index .. "_" .. material_index)
  end
  missing.add({type = "label", name = "logistic_nexus_material_extra_" .. index, caption = "", visible = false})
  return row
end

local function update_item_slot(slot, key, number)
  local name, quality = split_key(key)
  if not name then slot.visible = false; return end
  slot.sprite = "item/" .. name
  slot.quality = quality
  slot.number = number
  slot.tooltip = item_tooltip(name, quality)
  slot.visible = true
end

local function update_demand_row(row, target, index)
  row.visible = true
  update_item_slot(find_named(row, "logistic_nexus_demand_item_" .. index), target.key, target.missing or 0)
  find_named(row, "logistic_nexus_demand_status_" .. index).caption = {
    "logistic-nexus.status-" .. target_status(target)
  }
  local materials = material_list(target)
  for material_index = 1, 5 do
    local slot = find_named(row, "logistic_nexus_material_" .. index .. "_" .. material_index)
    local material = materials[material_index]
    if material then update_item_slot(slot, material.key, material.amount)
    else slot.visible = false end
  end
  local extra = find_named(row, "logistic_nexus_material_extra_" .. index)
  extra.visible = #materials > 5
  extra.caption = #materials > 5 and "+" .. (#materials - 5) or ""
end

local function clear_demand_row(row, index)
  row.visible = true
  find_named(row, "logistic_nexus_demand_item_" .. index).visible = false
  find_named(row, "logistic_nexus_demand_status_" .. index).caption = ""
  for material_index = 1, 5 do
    find_named(row, "logistic_nexus_material_" .. index .. "_" .. material_index).visible = false
  end
  find_named(row, "logistic_nexus_material_extra_" .. index).visible = false
end

local function update_demand_rows(player, controller, force)
  local frame = player.gui.screen[M.FRAME_NAME]
  if not (frame and frame.valid) then return end
  local scroll = find_named(frame, DEMAND_SCROLL_NAME)
  local rows = scroll and find_named(scroll, DEMAND_ROWS_NAME)
  if not (scroll and rows) then return end

  local state = gui_state(player.index)
  local signature = demand_signature(controller)
  if not force and state.demand_signature == signature then return end
  state.demand_signature = signature
  local targets = visible_targets(controller)
  local required_rows = math.max(DEMAND_VISIBLE_ROWS, #targets)
  local row_count = #rows.children
  while row_count < required_rows do
    row_count = row_count + 1
    add_demand_row(rows, row_count)
  end
  for index, row in ipairs(rows.children) do
    if targets[index] then update_demand_row(row, targets[index], index)
    elseif index <= DEMAND_VISIBLE_ROWS then clear_demand_row(row, index)
    else row.visible = false end
  end
end

local function add_demand_panel(parent)
  local panel = parent.add({type = "frame", direction = "vertical", style = "inside_shallow_frame"})
  panel.style.horizontally_stretchable = true
  add_demand_header(panel)
  local body = panel.add({type = "frame", direction = "vertical", style = "slot_button_deep_frame"})
  body.style.horizontally_stretchable = true
  local scroll = body.add({type = "scroll-pane", name = DEMAND_SCROLL_NAME})
  scroll.style.horizontally_stretchable = true
  scroll.style.height = DEMAND_VISIBLE_ROWS * 40
  scroll.horizontal_scroll_policy = "never"
  scroll.vertical_scroll_policy = "auto-and-reserve-space"
  scroll.add({type = "flow", name = DEMAND_ROWS_NAME, direction = "vertical"})
end

local function sorted_keys(values)
  local keys = {}
  for key in pairs(values or {}) do
    if split_key(key) then table.insert(keys, key) end
  end
  table.sort(keys)
  return keys
end

local function slot_field(kind)
  return kind == "priorities" and "priority_slots" or "filter_slots"
end

local function control_slot_capacity(slots)
  local last = 0
  for index, key in pairs(slots or {}) do
    if key and type(index) == "number" and index > last then last = index end
  end
  local rows = math.max(1, math.ceil(last / CONTROL_COLUMNS))
  local capacity = rows * CONTROL_COLUMNS
  if slots and slots[capacity] then capacity = capacity + CONTROL_COLUMNS end
  return capacity
end

local function add_section_heading(parent, kind, circuit_state)
  local heading = parent.add({type = "flow", direction = "horizontal"})
  heading.style.horizontally_stretchable = true
  heading.style.vertical_align = "center"
  heading.add({type = "label", caption = {"logistic-nexus." .. kind .. "-heading"}, style = "caption_label"})
  local spacer = heading.add({type = "empty-widget"})
  spacer.style.horizontally_stretchable = true
  heading.add({
    type = "checkbox",
    name = "logistic_nexus_use_circuit_" .. kind,
    state = circuit_state,
    caption = {"logistic-nexus.use-circuit"}
  })
end

local function add_control_panel(parent, controller, kind, gui)
  local use_circuit_field = kind == "priorities"
      and "use_circuit_priorities"
      or "use_circuit_filters"
  local disabled = controller[use_circuit_field] or false
  add_section_heading(parent, kind, disabled)

  local frame = parent.add({type = "frame", direction = "vertical", style = "slot_button_deep_frame"})
  frame.style.horizontally_stretchable = true
  local grid = frame.add({
    type = "table",
    name = kind == "priorities" and PRIORITY_GRID_NAME or FILTER_GRID_NAME,
    column_count = CONTROL_COLUMNS,
    style = "filter_slot_table"
  })
  local values = controller[kind] or {}
  local slots = controller[slot_field(kind)] or {}
  for slot = 1, control_slot_capacity(slots) do
    local key = slots[slot]
    local tags = {
      logistic_nexus_action = "edit-control",
      logistic_nexus_kind = kind,
      logistic_nexus_key = key,
      logistic_nexus_slot = slot
    }
    local button
    if key then
      button = item_slot(
        grid,
        key,
        kind == "priorities" and values[key] or -1,
        tags,
        not disabled
      )
    else
      button = grid.add({
        type = "sprite-button",
        style = "slot_button",
        tags = tags,
        enabled = not disabled,
        tooltip = {"logistic-nexus.add-control"}
      })
    end
    if button and gui and gui.moving_control
        and gui.moving_control.kind == kind
        and gui.moving_control.slot == slot then
      button.toggled = true
    end
  end
end

local function add_product_limit(parent, controller)
  local flow = parent.add({type = "flow", direction = "horizontal"})
  flow.style.vertical_align = "center"
  flow.add({type = "label", caption = {"logistic-nexus.product-limit"}})
  local field = flow.add({
    type = "textfield",
    name = "logistic_nexus_product_limit",
    text = tostring(controller.product_limit),
    numeric = true,
    allow_decimal = false,
    allow_negative = false
  })
  field.style.width = 70
  field.enabled = not controller.use_circuit_product_limit
  flow.add({
    type = "checkbox",
    name = "logistic_nexus_use_circuit_product_limit",
    state = controller.use_circuit_product_limit or false,
    caption = {"logistic-nexus.use-circuit-p"}
  })
end

local function close_editor(player)
  local editor = player.gui.screen[M.EDITOR_FRAME_NAME]
  if editor and editor.valid then editor.destroy() end
  local state = gui_state(player.index)
  state.editor = nil
end

local function selectable_groups()
  local by_name = {}
  for _, item in pairs(prototypes.item) do
    if not item.hidden and item.group then by_name[item.group.name] = item.group end
  end
  local groups = {}
  for _, group in pairs(by_name) do table.insert(groups, group) end
  table.sort(groups, function(a, b)
    if a.order ~= b.order then return a.order < b.order end
    return a.name < b.name
  end)
  return groups
end

local function selectable_items(group_name, search)
  local items = {}
  search = string.lower(search or "")
  for _, item in pairs(prototypes.item) do
    if not item.hidden and item.group and item.group.name == group_name
        and (search == "" or string.find(string.lower(item.name), search, 1, true)) then
      table.insert(items, item)
    end
  end
  table.sort(items, function(a, b)
    local a_subgroup = a.subgroup and a.subgroup.order or ""
    local b_subgroup = b.subgroup and b.subgroup.order or ""
    if a_subgroup ~= b_subgroup then return a_subgroup < b_subgroup end
    if a.order ~= b.order then return a.order < b.order end
    return a.name < b.name
  end)
  return items
end

local function update_editor_item_grid(player)
  local state = gui_state(player.index).editor
  local editor = player.gui.screen[M.EDITOR_FRAME_NAME]
  local grid = editor and find_named(editor, "logistic_nexus_editor_item_grid")
  if not (state and grid) then return end
  grid.clear()
  local items = selectable_items(state.group, state.search)
  local used_slots = 0
  local previous_subgroup
  for _, item in ipairs(items) do
    local subgroup = item.subgroup and item.subgroup.name or ""
    if previous_subgroup and subgroup ~= previous_subgroup and used_slots % 10 ~= 0 then
      local blanks = 10 - (used_slots % 10)
      for _ = 1, blanks do
        grid.add({type = "sprite-button", style = "slot_button", enabled = false})
      end
      used_slots = used_slots + blanks
    end
    grid.add({
      type = "sprite-button",
      sprite = "item/" .. item.name,
      quality = state.quality,
      style = "slot_button",
      tooltip = item_tooltip(item.name, state.quality),
      toggled = state.name == item.name,
      tags = {logistic_nexus_action = "select-editor-item", logistic_nexus_item = item.name}
    })
    used_slots = used_slots + 1
    previous_subgroup = subgroup
  end
  local slot_count = math.max(80, math.ceil(used_slots / 10) * 10)
  for _ = used_slots + 1, slot_count do
    grid.add({type = "sprite-button", style = "slot_button", enabled = false})
  end
end

local function update_editor_quality_buttons(player)
  local state = gui_state(player.index).editor
  local editor = player.gui.screen[M.EDITOR_FRAME_NAME]
  local quality_table = editor and find_named(editor, "logistic_nexus_editor_quality_grid")
  if not (state and quality_table) then return end
  for _, button in pairs(quality_table.children) do
    local tags = button.tags
    button.toggled = tags and tags.logistic_nexus_quality == state.quality
  end
  update_editor_item_grid(player)
end

local function open_editor(player, controller, kind, key, slot)
  close_editor(player)
  local state = gui_state(player.index)
  local value = kind == "priorities" and (key and controller.priorities[key] or 1) or -1
  local name, quality = key and Util.split_item_key(key) or nil, "normal"
  if key then name, quality = Util.split_item_key(key) end
  local groups = selectable_groups()
  local selected_item = name and prototypes.item[name] or nil
  local group = selected_item and selected_item.group and selected_item.group.name
      or (groups[1] and groups[1].name)
  state.editor = {
    kind = kind,
    original_key = key,
    slot = slot,
    name = name,
    quality = quality,
    value = value,
    group = group,
    search = ""
  }

  local editor = player.gui.screen.add({type = "frame", name = M.EDITOR_FRAME_NAME, direction = "vertical"})
  editor.auto_center = true
  editor.style.width = 470
  title_bar(
    editor,
    {"logistic-nexus.select-signal"},
    "logistic_nexus_editor_close",
    nil,
    "logistic_nexus_editor_search_button"
  )
  local content = editor.add({type = "frame", direction = "vertical", style = "inside_shallow_frame"})
  content.style.horizontally_stretchable = true

  local group_frame = content.add({type = "frame", direction = "vertical", style = "slot_button_deep_frame"})
  group_frame.style.horizontally_stretchable = true
  local group_grid = group_frame.add({
    type = "table",
    name = "logistic_nexus_editor_group_grid",
    column_count = 6,
    style = "filter_slot_table"
  })
  for _, item_group in ipairs(groups) do
    group_grid.add({
      type = "sprite-button",
      sprite = "item-group/" .. item_group.name,
      style = "image_tab_slot",
      tooltip = item_group.localised_name,
      toggled = item_group.name == group,
      tags = {logistic_nexus_action = "select-editor-group", logistic_nexus_group = item_group.name}
    })
  end

  local search = content.add({
    type = "textfield",
    name = "logistic_nexus_editor_search",
    text = "",
    tooltip = {"gui.search"},
    visible = true
  })
  search.style.horizontally_stretchable = true

  local item_frame = content.add({type = "frame", direction = "vertical", style = "slot_button_deep_frame"})
  item_frame.style.horizontally_stretchable = true
  local item_scroll = item_frame.add({type = "scroll-pane"})
  item_scroll.style.horizontally_stretchable = true
  item_scroll.style.height = 400
  item_scroll.horizontal_scroll_policy = "never"
  item_scroll.vertical_scroll_policy = "auto-and-reserve-space"
  item_scroll.add({
    type = "table",
    name = "logistic_nexus_editor_item_grid",
    column_count = 10,
    style = "filter_slot_table"
  })

  local quality_frame = content.add({type = "frame", direction = "horizontal", style = "subheader_frame"})
  quality_frame.style.horizontally_stretchable = true
  local quality_grid = quality_frame.add({
    type = "table",
    name = "logistic_nexus_editor_quality_grid",
    column_count = 8,
    style = "filter_slot_table"
  })
  local qualities = {}
  for _, quality_prototype in pairs(prototypes.quality or {}) do
    if not quality_prototype.hidden then table.insert(qualities, quality_prototype) end
  end
  table.sort(qualities, function(a, b)
    if a.level ~= b.level then return a.level < b.level end
    return a.name < b.name
  end)
  for _, quality_prototype in ipairs(qualities) do
    local quality_button = quality_grid.add({
      type = "sprite-button",
      sprite = "quality/" .. quality_prototype.name,
      style = "compact_slot_sized_button",
      tooltip = quality_prototype.localised_name,
      toggled = quality_prototype.name == quality,
      tags = {logistic_nexus_action = "select-editor-quality", logistic_nexus_quality = quality_prototype.name}
    })
    quality_button.style.width = 28
    quality_button.style.height = 28
  end

  local value_frame = editor.add({type = "frame", direction = "horizontal", style = "inside_shallow_frame_with_padding"})
  value_frame.style.horizontally_stretchable = true
  local value_flow = value_frame.add({type = "flow", direction = "horizontal"})
  value_flow.style.horizontally_stretchable = true
  value_flow.style.vertical_align = "center"
  local slider = value_flow.add({
    type = "slider",
    name = "logistic_nexus_editor_slider",
    minimum_value = kind == "priorities" and 1 or -1,
    maximum_value = kind == "priorities" and 1000 or 0,
    value = kind == "priorities" and math.min(1000, math.max(1, value)) or -1,
    value_step = 1,
    discrete_slider = true,
    enabled = kind == "priorities"
  })
  slider.style.horizontally_stretchable = true
  local field = value_flow.add({
    type = "textfield",
    name = "logistic_nexus_editor_value",
    text = tostring(value),
    numeric = true,
    allow_decimal = false,
    allow_negative = kind == "filters"
  })
  field.style.width = 90
  field.enabled = kind == "priorities"
  local confirm = value_flow.add({
    type = "sprite-button",
    name = "logistic_nexus_editor_confirm",
    sprite = "utility/check_mark",
    style = "slot_sized_button_green"
  })
  confirm.style.width = 40
  confirm.style.height = 40
  update_editor_item_grid(player)
end

local function controller_for_player(player)
  local key = storage.open_guis and storage.open_guis[player.index]
  return key and storage.controllers and storage.controllers[key] or nil
end

local function mark_changed(controller)
  controller.revision = (controller.revision or 0) + 1
  controller.schedule_dirty = true
  controller.next_cycle_tick = game.tick
end

local function close_settings(player)
  local frame = player.gui.screen[M.SETTINGS_FRAME_NAME]
  if frame and frame.valid then frame.destroy() end
end

local function add_timing_row(parent, caption, field_name, ticks, default_ticks)
  local row = parent.add({type = "flow", direction = "horizontal"})
  row.style.horizontally_stretchable = true
  row.style.vertical_align = "center"
  row.add({type = "label", caption = caption}).style.width = 180
  local field = row.add({
    type = "textfield",
    name = field_name,
    text = tostring(ticks / 60),
    numeric = true,
    allow_decimal = true,
    allow_negative = false
  })
  field.style.width = 80
  local default = row.add({
    type = "label",
    caption = {"logistic-nexus.seconds-default", default_ticks / 60}
  })
  default.style.width = 190
end

local function open_settings(player)
  close_settings(player)
  local settings = RuntimeStorage.settings()
  local defaults = RuntimeStorage.default_settings()
  local frame = player.gui.screen.add({
    type = "frame",
    name = M.SETTINGS_FRAME_NAME,
    direction = "vertical"
  })
  frame.auto_center = true
  frame.style.width = 520
  title_bar(frame, {"logistic-nexus.timing-settings"}, "logistic_nexus_timing_close")
  local content = frame.add({
    type = "frame",
    direction = "vertical",
    style = "inside_shallow_frame_with_padding"
  })
  content.style.horizontally_stretchable = true
  add_timing_row(content, {"logistic-nexus.mf-cycle"}, "logistic_nexus_mf_cycle_seconds",
    settings.mf_cycle_ticks, defaults.mf_cycle_ticks)
  add_timing_row(content, {"logistic-nexus.factory-poll"}, "logistic_nexus_factory_poll_seconds",
    settings.factory_poll_ticks, defaults.factory_poll_ticks)
  add_timing_row(content, {"logistic-nexus.abort-timeout"}, "logistic_nexus_abort_timeout_seconds",
    settings.abort_timeout_ticks, defaults.abort_timeout_ticks)
  local actions = frame.add({type = "flow", direction = "horizontal"})
  actions.style.horizontal_align = "right"
  actions.style.horizontally_stretchable = true
  actions.add({
    type = "button",
    name = "logistic_nexus_timing_defaults",
    caption = {"logistic-nexus.restore-defaults"}
  })
  actions.add({
    type = "sprite-button",
    name = "logistic_nexus_timing_apply",
    sprite = "utility/check_mark",
    style = "slot_sized_button_green"
  })
end

local function timing_seconds(frame, name, fallback)
  local field = find_named(frame, name)
  local seconds = field and tonumber(field.text)
  if not seconds or seconds <= 0 then return fallback end
  return math.floor(seconds * 60 + 0.5)
end

local function apply_settings(player, use_defaults)
  local frame = player.gui.screen[M.SETTINGS_FRAME_NAME]
  if not (frame and frame.valid) then return end
  local defaults = RuntimeStorage.default_settings()
  RuntimeStorage.set_setting("mf_cycle_ticks", use_defaults and defaults.mf_cycle_ticks
    or timing_seconds(frame, "logistic_nexus_mf_cycle_seconds", defaults.mf_cycle_ticks))
  RuntimeStorage.set_setting("factory_poll_ticks", use_defaults and defaults.factory_poll_ticks
    or timing_seconds(frame, "logistic_nexus_factory_poll_seconds", defaults.factory_poll_ticks))
  RuntimeStorage.set_setting("abort_timeout_ticks", use_defaults and defaults.abort_timeout_ticks
    or timing_seconds(frame, "logistic_nexus_abort_timeout_seconds", defaults.abort_timeout_ticks))
  RuntimeStorage.reschedule_all_workers()
  local root = RuntimeStorage.root()
  root.next_topology_tick = game.tick
  for _, controller in pairs(root.mainframes) do controller.next_cycle_tick = game.tick end
  close_settings(player)
end

local function apply_editor(player)
  local controller = controller_for_player(player)
  local state = gui_state(player.index)
  local editor_state = state.editor
  if not (controller and editor_state and editor_state.name) then return false end
  local kind = editor_state.kind
  local key = Util.item_key(editor_state.name, editor_state.quality or "normal")
  local slots = controller[slot_field(kind)] or {}
  controller[slot_field(kind)] = slots
  local slot = editor_state.slot or 1
  local replaced_key = slots[slot]
  if replaced_key and replaced_key ~= key then controller[kind][replaced_key] = nil end
  for index, existing_key in pairs(slots) do
    if existing_key == key and index ~= slot then slots[index] = nil end
  end
  slots[slot] = key
  controller[kind][key] = kind == "priorities"
      and math.max(1, math.floor(editor_state.value or 1))
      or true
  mark_changed(controller)
  close_editor(player)
  M.open_status_gui(player, controller)
  return true
end

function M.close_status_gui(player)
  local frame = player.gui.screen[M.FRAME_NAME]
  if frame and frame.valid then
    frame.destroy()
  end
  close_editor(player)
  close_settings(player)
  if storage.open_guis then storage.open_guis[player.index] = nil end
end

function M.open_status_gui(player, controller)
  local state = gui_state(player.index)
  M.close_status_gui(player)
  if not controller then return nil end
  M.sanitize_controller(controller)
  storage.open_guis = storage.open_guis or {}
  storage.open_guis[player.index] = controller.key

  local frame = player.gui.screen.add({type = "frame", name = M.FRAME_NAME, direction = "vertical"})
  frame.auto_center = true
  frame.style.width = 620
  local surface = game.surfaces[controller.surface_index]
  local title = {"", "Logistic Nexus - ", surface and surface.name or "?", " - ", controller.network_id or "?"}
  title_bar(
    frame,
    title,
    M.CLOSE_BUTTON_NAME,
    "item/logistic-nexus-workshop",
    nil,
    M.SETTINGS_BUTTON_NAME
  )
  add_demand_panel(frame)
  add_control_panel(frame, controller, "priorities", state)
  add_control_panel(frame, controller, "filters", state)
  add_product_limit(frame, controller)
  state.demand_signature = nil
  update_demand_rows(player, controller, true)
  player.opened = frame
  return frame
end

function M.on_gui_click(event)
  local element = event.element
  if not (element and element.valid) then return false end
  local player = game.get_player(event.player_index)
  if not player then return false end

  if element.name == M.CLOSE_BUTTON_NAME then
    M.close_status_gui(player)
    return true
  elseif element.name == M.SETTINGS_BUTTON_NAME then
    open_settings(player)
    return true
  elseif element.name == "logistic_nexus_timing_close" then
    close_settings(player)
    return true
  elseif element.name == "logistic_nexus_timing_apply" then
    apply_settings(player, false)
    return true
  elseif element.name == "logistic_nexus_timing_defaults" then
    apply_settings(player, true)
    return true
  elseif element.name == "logistic_nexus_editor_close"
      or element.name == "logistic_nexus_editor_cancel" then
    close_editor(player)
    return true
  elseif element.name == "logistic_nexus_editor_confirm" then
    apply_editor(player)
    return true
  elseif element.name == "logistic_nexus_editor_search_button" then
    local editor = player.gui.screen[M.EDITOR_FRAME_NAME]
    local search = editor and find_named(editor, "logistic_nexus_editor_search")
    if search then
      search.focus()
    end
    return true
  end

  local tags = element.tags
  if tags and tags.logistic_nexus_action == "edit-control" then
    local controller = controller_for_player(player)
    if not controller then return true end
    local state = gui_state(player.index)
    local kind = tags.logistic_nexus_kind
    local slots = controller[slot_field(kind)] or {}
    controller[slot_field(kind)] = slots
    if event.button == defines.mouse_button_type.right and tags.logistic_nexus_key then
      controller[kind][tags.logistic_nexus_key] = nil
      slots[tags.logistic_nexus_slot] = nil
      state.moving_control = nil
      mark_changed(controller)
      M.open_status_gui(player, controller)
    elseif event.button == defines.mouse_button_type.left and state.moving_control
        and state.moving_control.kind == kind then
      local source = state.moving_control.slot
      local destination = tags.logistic_nexus_slot
      state.moving_control = nil
      if source == destination then
        open_editor(player, controller, kind, tags.logistic_nexus_key, destination)
      else
        slots[source], slots[destination] = slots[destination], slots[source]
        mark_changed(controller)
        M.open_status_gui(player, controller)
      end
    elseif event.button == defines.mouse_button_type.left and tags.logistic_nexus_key then
      state.moving_control = {kind = kind, slot = tags.logistic_nexus_slot}
      M.open_status_gui(player, controller)
    else
      state.moving_control = nil
      open_editor(player, controller, kind, tags.logistic_nexus_key, tags.logistic_nexus_slot)
    end
    return true
  elseif tags and tags.logistic_nexus_action == "select-editor-group" then
    local state = gui_state(player.index).editor
    if state then
      state.group = tags.logistic_nexus_group
      state.search = ""
      local editor = player.gui.screen[M.EDITOR_FRAME_NAME]
      local search = editor and find_named(editor, "logistic_nexus_editor_search")
      if search then search.text = "" end
      update_editor_item_grid(player)
      local group_grid = editor and find_named(editor, "logistic_nexus_editor_group_grid")
      if group_grid then
        for _, button in pairs(group_grid.children) do
          button.toggled = button.tags.logistic_nexus_group == state.group
        end
      end
    end
    return true
  elseif tags and tags.logistic_nexus_action == "select-editor-item" then
    local state = gui_state(player.index).editor
    if state then
      state.name = tags.logistic_nexus_item
      update_editor_item_grid(player)
    end
    return true
  elseif tags and tags.logistic_nexus_action == "select-editor-quality" then
    local state = gui_state(player.index).editor
    if state then
      state.quality = tags.logistic_nexus_quality
      update_editor_quality_buttons(player)
    end
    return true
  end
  return false
end

function M.on_gui_elem_changed(event)
  -- All signal selection is handled in the integrated selector.
end

function M.on_gui_text_changed(event)
  local element = event.element
  if not (element and element.valid) then return end
  local player = game.get_player(event.player_index)
  local controller = player and controller_for_player(player)
  if element.name == "logistic_nexus_product_limit" and controller then
    controller.product_limit = math.max(
      1,
      math.min(C.MAX_CIRCUIT_PRODUCT_LIMIT, math.floor(tonumber(element.text) or C.DEFAULT_PRODUCT_LIMIT))
    )
    mark_changed(controller)
  elseif element.name == "logistic_nexus_editor_value" then
    local state = gui_state(event.player_index)
    if state.editor and state.editor.kind == "priorities" then
      state.editor.value = math.max(1, math.floor(tonumber(element.text) or 1))
      local editor = player.gui.screen[M.EDITOR_FRAME_NAME]
      local slider = editor and find_named(editor, "logistic_nexus_editor_slider")
      if slider then slider.slider_value = math.min(1000, state.editor.value) end
    end
  elseif element.name == "logistic_nexus_editor_search" then
    local state = gui_state(event.player_index)
    if state.editor then
      state.editor.search = element.text
      update_editor_item_grid(player)
    end
  end
end

function M.on_gui_value_changed(event)
  local element = event.element
  if not (element and element.valid and element.name == "logistic_nexus_editor_slider") then return end
  local state = gui_state(event.player_index)
  if not state.editor then return end
  state.editor.value = math.max(1, math.floor(element.slider_value))
  local player = game.get_player(event.player_index)
  local editor = player and player.gui.screen[M.EDITOR_FRAME_NAME]
  local field = editor and find_named(editor, "logistic_nexus_editor_value")
  if field then field.text = tostring(state.editor.value) end
end

function M.on_gui_checked_state_changed(event)
  local element = event.element
  if not (element and element.valid) then return end
  local player = game.get_player(event.player_index)
  local controller = player and controller_for_player(player)
  if not controller then return end
  if element.name == "logistic_nexus_use_circuit_priorities" then
    controller.use_circuit_priorities = element.state
  elseif element.name == "logistic_nexus_use_circuit_filters" then
    controller.use_circuit_filters = element.state
  elseif element.name == "logistic_nexus_use_circuit_product_limit" then
    controller.use_circuit_product_limit = element.state
  else
    return
  end
  mark_changed(controller)
  M.open_status_gui(player, controller)
end

function M.on_gui_confirmed(event)
  local element = event.element
  if element and element.valid and element.name == "logistic_nexus_editor_value" then
    local player = game.get_player(event.player_index)
    if player then apply_editor(player) end
  end
end

function M.refresh_open_guis()
  if game.tick % C.GUI_REFRESH_INTERVAL ~= 0 then return end
  for player_index, key in pairs(storage.open_guis or {}) do
    local player = game.get_player(player_index)
    local frame = player and player.gui.screen[M.FRAME_NAME]
    local controller = storage.controllers and storage.controllers[key]
    if player and frame and frame.valid and controller then
      update_demand_rows(player, controller, false)
    else
      storage.open_guis[player_index] = nil
    end
  end
end

return M
