-- Logistic Nexus
-- Workshop circuit control signal reading.

local C = require("scripts.constants")

local M = {}

------------------------------------------------------------
-- EXCLUDED SUBGROUPS (startup setting)
------------------------------------------------------------

-- Parses the 'logistic-nexus-excluded-categories' startup setting into a
-- set of subgroup names. Returns an empty table if the setting is blank
-- or unavailable.
local function parse_excluded_subgroups()
  local result = {}
  local setting = settings
      and settings.startup
      and settings.startup["logistic-nexus-excluded-categories"]
  if not setting or type(setting.value) ~= "string" or setting.value == "" then
    return result
  end

  for subgroup_name in string.gmatch(setting.value, "([^,]+)") do
    -- trim whitespace
    local trimmed = subgroup_name:match("^%s*(.-)%s*$")
    if trimmed ~= "" then
      result[trimmed] = true
    end
  end

  return result
end

-- Expands excluded subgroup names into a set of item names. Iterates all
-- item prototypes and marks those whose subgroup matches.
local function items_in_excluded_subgroups(excluded_subgroups)
  local items = {}
  if not next(excluded_subgroups) then
    return items
  end

  local protos = prototypes and prototypes.item
  if not protos then
    return items
  end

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

------------------------------------------------------------
-- CIRCUIT CONTROLS
------------------------------------------------------------

function M.read_workshop_circuit_controls(workshop)
  local controls = {
    excluded_items = {},
    product_limit = C.DEFAULT_PRODUCT_LIMIT
  }

  -- Expand excluded subgroups from the startup setting into individual
  -- item names. Factorio 2.0 circuit networks cannot carry subgroup
  -- signals, so this is the only way to block by subgroup.
  local excluded_subgroups = parse_excluded_subgroups()
  local subgroup_items = items_in_excluded_subgroups(excluded_subgroups)
  for name in pairs(subgroup_items) do
    controls.excluded_items[name] = true
  end

  if not (workshop and workshop.valid) then
    return controls
  end

  local ok, signals = pcall(function()
    return workshop.get_signals(
      defines.wire_connector_id.circuit_red,
      defines.wire_connector_id.circuit_green
    )
  end)

  if not ok then
    return controls
  end

  for _, entry in pairs(signals or {}) do
    local signal = entry.signal
    local count = entry.count or 0

    if signal and count > 0 then
      if signal.type == "virtual" and signal.name == "signal-P" then
        controls.product_limit = math.max(
          1,
          math.min(C.MAX_CIRCUIT_PRODUCT_LIMIT, math.floor(count))
        )
      elseif (signal.type == nil or signal.type == "item") and signal.name then
        controls.excluded_items[signal.name] = true
      end
    end
  end

  return controls
end

return M
