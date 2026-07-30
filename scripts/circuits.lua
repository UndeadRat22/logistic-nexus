-- Logistic Nexus
-- Main Frame circuit aggregation. Values intentionally count once per bay.

local C = require("scripts.constants")
local Util = require("scripts.util")

local M = {}

local function read_wire(workshop, connector_id)
  local values = {items = {}, product_limit = 0}
  if not (workshop and workshop.valid) then
    return values
  end

  local ok, signals = pcall(function()
    return workshop.get_signals(connector_id)
  end)
  if not ok then
    return values
  end

  for _, entry in pairs(signals or {}) do
    local signal = entry.signal
    local count = entry.count or 0
    if signal and signal.type == "virtual" and signal.name == "signal-P" then
      values.product_limit = count
    elseif signal and (signal.type == nil or signal.type == "item") and signal.name then
      values.items[Util.item_key(signal.name, signal.quality or "normal")] = count
    end
  end
  return values
end

function M.aggregate(controller)
  local aggregate = {priorities = {}, filters = {}, product_limit = 0}

  for _, unit_number in ipairs(controller.workshops or {}) do
    local data = storage.workshops[unit_number]
    local workshop = data and data.entity
    local red = read_wire(workshop, defines.wire_connector_id.circuit_red)
    local green = read_wire(workshop, defines.wire_connector_id.circuit_green)
    local keys = {}
    for key in pairs(red.items) do keys[key] = true end
    for key in pairs(green.items) do keys[key] = true end

    for key in pairs(keys) do
      local red_value = red.items[key] or 0
      local green_value = green.items[key] or 0
      if red_value < 0 or green_value < 0 then
        aggregate.filters[key] = true
      else
        local value = math.max(red_value, green_value)
        if value > 0 then
          aggregate.priorities[key] = (aggregate.priorities[key] or 0) + value
        end
      end
    end

    aggregate.product_limit = aggregate.product_limit
        + math.max(0, red.product_limit or 0, green.product_limit or 0)
  end

  aggregate.product_limit = math.min(C.MAX_CIRCUIT_PRODUCT_LIMIT, aggregate.product_limit)
  return aggregate
end

-- Parses the comma-separated "logistic-nexus-excluded-categories" startup
-- setting into a set of subgroup names. Blank or missing => empty set.
function M.parse_excluded_subgroups()
  local result = {}
  local setting = settings and settings.startup
      and settings.startup["logistic-nexus-excluded-categories"]
  if not setting or type(setting.value) ~= "string" or setting.value == "" then
    return result
  end
  for subgroup_name in string.gmatch(setting.value, "([^,]+)") do
    local trimmed = subgroup_name:match("^%s*(.-)%s*$")
    if trimmed ~= "" then result[trimmed] = true end
  end
  return result
end

-- Expands a set of subgroup names into a set of item names by scanning
-- prototypes.item. Returns item names keyed to true.
function M.items_in_excluded_subgroups(excluded_subgroups)
  local items = {}
  if not next(excluded_subgroups) then return items end
  local protos = prototypes and prototypes.item
  if not protos then return items end
  for _, proto in pairs(protos) do
    if proto.type == "item" and proto.subgroup then
      local subgroup_name = proto.subgroup.name or proto.subgroup
      if subgroup_name and excluded_subgroups[subgroup_name] then
        items[proto.name] = true
      end
    end
  end
  return items
end

function M.effective_controls(controller)
  local circuit = M.aggregate(controller)
  local controls = {
    priorities = controller.use_circuit_priorities and circuit.priorities or (controller.priorities or {}),
    filters = controller.use_circuit_filters and circuit.filters or (controller.filters or {}),
    product_limit = controller.use_circuit_product_limit
        and circuit.product_limit
        or (controller.product_limit or C.DEFAULT_PRODUCT_LIMIT)
  }
  if controls.product_limit <= 0 then
    controls.product_limit = C.DEFAULT_PRODUCT_LIMIT
  end
  controls.product_limit = math.max(1, math.min(C.MAX_CIRCUIT_PRODUCT_LIMIT, math.floor(controls.product_limit)))

  -- ponytail: rebuild excluded set each cycle; prototype/setting scan is
  -- cheap relative to a full logistic-network snapshot.
  local excluded_items = {}
  for name in pairs(M.items_in_excluded_subgroups(M.parse_excluded_subgroups())) do
    excluded_items[name] = true
  end
  for key in pairs(controls.filters) do
    local name = Util.split_item_key(key)
    if name then excluded_items[name] = true end
  end
  controls.excluded_items = excluded_items

  controls.circuit = circuit
  return controls
end

return M
