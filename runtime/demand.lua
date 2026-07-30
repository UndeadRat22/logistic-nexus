local C = require("scripts.constants")
local Util = require("scripts.util")
local Network = require("runtime.network")
local Reservations = require("runtime.construction_reservations")

local M = {}

local function add(counts, name, amount, quality)
  Util.add_count(counts, name, amount, quality)
end

local function registered(entity, method)
  local ok, value = pcall(function() return entity[method]() end)
  return ok and value ~= false
end

local function owner_counts(point)
  return Network.owner_counts(point.owner)
end

local function collect_requesters(network, requested)
  local request_count = 0
  for _, point in pairs(network.requester_points or {}) do
    if point and point.valid and point.enabled ~= false
        and not Network.is_internal_owner(point.owner) then
      local filters = {}
      for _, filter in pairs(point.filters or {}) do
        local count = filter.count or filter.min or 0
        if (not filter.type or filter.type == "item") and filter.name and count > 0 then
          add(filters, filter.name, count, filter.quality)
          request_count = request_count + 1
        end
      end
      local present = owner_counts(point)
      local incoming = Network.delivery_counts(point)
      for key, target in pairs(filters) do
        local missing = target - (present[key] or 0) - (incoming[key] or 0)
        if missing > 0 then
          local name, quality = Util.split_item_key(key)
          add(requested, name, missing, quality)
        end
      end
    end
  end
  return request_count
end

local function scan_blocks(network)
  local blocks, seen = {}, {}
  for _, cell in pairs(network.cells or {}) do
    local owner = cell and cell.valid and cell.owner
    if owner and owner.valid and cell.transmitting then
      local radius = cell.construction_radius or 0
      local size = C.CONSTRUCTION_SCAN_BLOCK_SIZE
      local min_x = math.floor((owner.position.x - radius) / size)
      local max_x = math.floor((owner.position.x + radius) / size)
      local min_y = math.floor((owner.position.y - radius) / size)
      local max_y = math.floor((owner.position.y + radius) / size)
      for x = min_x, max_x do
        for y = min_y, max_y do
          local key = x .. "," .. y
          if not seen[key] then
            seen[key] = true
            blocks[#blocks + 1] = {{x * size, y * size}, {(x + 1) * size, (y + 1) * size}}
          end
        end
      end
    end
  end
  return blocks
end

local function entity_items(entity)
  local result = {}
  if entity.type == "item-request-proxy" then
    for _, item in pairs(entity.item_requests or {}) do
      result[#result + 1] = {name = item.name, count = item.count, quality = item.quality}
    end
    return result
  end
  if entity.type == "entity-ghost" or entity.type == "tile-ghost" then
    local prototype = entity.ghost_prototype
    for _, item in pairs(prototype and prototype.items_to_place_this or {}) do
      result[#result + 1] = {name = item.name, count = item.count, quality = entity.quality}
    end
  end
  return result
end

local function add_construction_entity(cycle, entity)
  if not (entity and entity.valid) then return end
  if entity.type ~= "item-request-proxy"
      and not registered(entity, "is_registered_for_construction") then return end
  if not Network.position_in_construction_area(cycle.network, entity.position) then return end
  local key = entity.unit_number or (entity.type .. "@" .. entity.position.x .. "," .. entity.position.y)
  if cycle.seen[key] then return end
  cycle.seen[key] = true
  local added = false
  for _, item in ipairs(entity_items(entity)) do
    if item.name and (item.count or 0) > 0 then
      add(cycle.requested, item.name, item.count, item.quality)
      added = true
    end
  end
  if added then cycle.request_count = cycle.request_count + 1 end
end

local function add_upgrades(cycle)
  for unit_number, entity in pairs(storage.logistic_nexus_v3.upgrades or {}) do
    if not (entity and entity.valid) then
      storage.logistic_nexus_v3.upgrades[unit_number] = nil
    elseif entity.force == cycle.network.force
        and entity.surface.index == cycle.surface_index
        and Network.position_in_construction_area(cycle.network, entity.position)
        and registered(entity, "is_registered_for_upgrade") then
      local ok, target, quality = pcall(function() return entity.get_upgrade_target() end)
      if ok and target then
        local added = false
        for _, item in pairs(target.items_to_place_this or {}) do
          add(cycle.requested, item.name, item.count or 1, quality)
          added = true
        end
        if added then cycle.request_count = cycle.request_count + 1 end
      end
    end
  end
end

function M.start(frame, controls, active_outputs)
  local cycle = {
    frame_key = frame.key,
    network = frame.network,
    surface_index = frame.surface_index,
    controls = controls,
    requested = {},
    supply = Network.supply_snapshot(frame.network),
    active_outputs = active_outputs or {},
    request_count = 0,
    seen = {},
    blocks = scan_blocks(frame.network),
    block_index = 1,
    stage = "construction"
  }
  cycle.request_count = collect_requesters(frame.network, cycle.requested)
  return cycle
end

function M.step(cycle, budget)
  if cycle.stage ~= "construction" then return true end
  local surface = game.surfaces[cycle.surface_index]
  if not (surface and cycle.network and cycle.network.valid) then
    cycle.failed = true
    return true
  end
  budget = budget or 1
  while budget > 0 and cycle.block_index <= #cycle.blocks do
    local area = cycle.blocks[cycle.block_index]
    for _, entity in pairs(surface.find_entities_filtered({
      area = area,
      force = cycle.network.force,
      type = C.CONSTRUCTION_REQUEST_TYPES
    })) do
      add_construction_entity(cycle, entity)
    end
    cycle.block_index = cycle.block_index + 1
    budget = budget - 1
  end
  if cycle.block_index > #cycle.blocks then
    add_upgrades(cycle)
    cycle.stage = "complete"
    return true
  end
  return false
end

function M.finalize(cycle)
  local shortages = {}
  for key, requested in pairs(cycle.requested) do
    local stock = math.min(requested, cycle.supply[key] or 0)
    cycle.supply[key] = math.max(0, (cycle.supply[key] or 0) - stock)
    local active = cycle.active_outputs[key] or 0
    local reserved = Reservations.get(cycle.frame_key, key)
    local missing = math.max(0, requested - stock - active - reserved)
    if missing > 0 then
      local name, quality = Util.split_item_key(key)
      shortages[#shortages + 1] = {
        key = key,
        name = name,
        quality = quality,
        target = requested,
        contents = stock,
        incoming = 0,
        missing = missing,
        active = active,
        manual_priority = cycle.controls.priorities[key] or 0,
        filtered = cycle.controls.filters[key] or false,
        mall_priority = C.WORKSHOP_NAMES[name] or false
      }
    end
  end
  table.sort(shortages, function(a, b)
    if a.mall_priority ~= b.mall_priority then return a.mall_priority end
    if a.manual_priority ~= b.manual_priority then return a.manual_priority > b.manual_priority end
    if a.missing ~= b.missing then return a.missing > b.missing end
    if a.name ~= b.name then return a.name < b.name end
    return a.quality < b.quality
  end)
  return shortages, cycle.supply
end

return M
