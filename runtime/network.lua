local Util = require("scripts.util")
local C = require("scripts.constants")

local M = {}

function M.requester_point(entity)
  if not (entity and entity.valid and entity.get_logistic_point) then return nil end
  local ok, point = pcall(function()
    return entity.get_logistic_point(defines.logistic_member_index.logistic_container)
  end)
  if not ok or not point then
    ok, point = pcall(function() return entity.get_logistic_point() end)
  end
  return ok and point and point.valid and point or nil
end

function M.for_worker(worker)
  local requester = worker and worker.companions and worker.companions.requester
  local point = M.requester_point(requester)
  if point and point.logistic_network and point.logistic_network.valid then
    return point.logistic_network
  end
  return nil
end

function M.key(network, surface_index)
  if not (network and network.valid) then return nil end
  return network.force.index .. "|" .. surface_index .. "|" .. network.network_id
end

function M.item_counts(inventory)
  local counts = {}
  if not (inventory and inventory.valid) then return counts end
  for _, item in pairs(inventory.get_contents() or {}) do
    Util.add_count(counts, item.name, item.count or 0, item.quality)
  end
  return counts
end

local function add_inventory_counts(counts, owner, index)
  local ok, inventory = pcall(function() return owner.get_inventory(index) end)
  if not (ok and inventory and inventory.valid) then return end
  for _, item in pairs(inventory.get_contents() or {}) do
    Util.add_count(counts, item.name, item.count or 0, item.quality)
  end
end

function M.owner_counts(owner)
  local counts = {}
  if not (owner and owner.valid) then return counts end
  if owner.type == "character" then
    add_inventory_counts(counts, owner, defines.inventory.character_main)
    add_inventory_counts(counts, owner, defines.inventory.character_guns)
    add_inventory_counts(counts, owner, defines.inventory.character_ammo)
    add_inventory_counts(counts, owner, defines.inventory.character_armor)
    return counts
  end
  return M.item_counts(M.owner_inventory(owner))
end

function M.owner_inventory(owner)
  if not (owner and owner.valid) then return nil end
  local index
  if owner.type == "character" then index = defines.inventory.character_main
  elseif owner.type == "spider-vehicle" then index = defines.inventory.spider_trunk
  elseif owner.type == "car" then index = defines.inventory.car_trunk
  elseif owner.type == "cargo-wagon" then index = defines.inventory.cargo_wagon
  elseif owner.type == "space-platform-hub" then index = defines.inventory.hub_main
  elseif owner.type == "cargo-landing-pad" then index = defines.inventory.cargo_landing_pad_main
  else index = defines.inventory.chest end
  local ok, inventory = pcall(function() return owner.get_inventory(index) end)
  return ok and inventory and inventory.valid and inventory or nil
end

function M.delivery_counts(point)
  local counts = {}
  for _, item in pairs(point and point.targeted_items_deliver or {}) do
    Util.add_count(counts, item.name, item.count or 0, item.quality)
  end
  return counts
end

function M.supply_snapshot(network)
  local counts = {}
  if not (network and network.valid) then return counts end

  local seen = {}
  local ok, contents = pcall(function() return network.get_contents() end)
  if not ok then return counts end

  for _, item in pairs(contents or {}) do
    local key = Util.item_key(item.name, item.quality)
    if not seen[key] then
      seen[key] = true
      local supply_ok, supply = pcall(function()
        return network.get_supply_counts(Util.item_id(item.name, item.quality))
      end)
      if supply_ok and supply then
        local amount = (supply.storage or 0)
            + (supply["passive-provider"] or 0)
            + (supply["active-provider"] or 0)
            + (supply.buffer or 0)
        if amount > 0 then counts[key] = amount end
      end
    end
  end
  return counts
end

function M.is_internal_owner(owner)
  return owner and owner.valid and owner.name == C.REQUESTER_NAME
end

function M.position_in_construction_area(network, position)
  if not (network and network.valid and position) then return false end
  for _, cell in pairs(network.cells or {}) do
    local owner = cell and cell.valid and cell.owner
    if owner and owner.valid and cell.transmitting then
      local dx = position.x - owner.position.x
      local dy = position.y - owner.position.y
      local radius = cell.construction_radius or 0
      if dx * dx + dy * dy <= radius * radius then return true end
    end
  end
  return false
end

return M
