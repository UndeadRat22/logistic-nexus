local C = require("scripts.constants")
local Util = require("scripts.util")
local Companions = require("scripts.companions")
local Status = require("scripts.status")
local Recipes = require("runtime.recipes")
local Storage = require("runtime.storage")
local Topology = require("runtime.topology")
local Worker = require("runtime.worker")

local M = {}

local function inventory(entity, index)
  if not (entity and entity.valid) then return nil end
  local ok, result = pcall(function() return entity.get_inventory(index) end)
  return ok and result and result.valid and result or nil
end

local function destination_insert(destination, stack)
  if not (destination and destination.valid and stack and stack.count > 0) then return 0 end
  local ok, inserted = pcall(function() return destination.insert(stack) end)
  return ok and inserted or 0
end

local function drain(source, destination, surface, position)
  if not (source and source.valid) then return end
  for _, item in pairs(source.get_contents() or {}) do
    local stack = Util.stack_definition(item.name, item.count, item.quality)
    local removed = source.remove(stack)
    if removed > 0 then
      stack.count = removed
      local inserted = destination_insert(destination, stack)
      if inserted < removed and surface and position then
        stack.count = removed - inserted
        surface.spill_item_stack({
          position = position,
          stack = stack,
          enable_looted = true,
          allow_belts = false
        })
      end
    end
  end
end

local function has_legacy_work(legacy)
  if not legacy then return false end
  if legacy.assignment or legacy.current_recipe then return true end
  if next(legacy.pending_returns or {}) then return true end
  for _, companion in pairs(legacy.companions or {}) do
    local chest = inventory(companion, defines.inventory.chest)
    if chest and not chest.is_empty() then return true end
  end
  local entity = legacy.entity
  local input = inventory(entity, defines.inventory.crafter_input)
  local output = inventory(entity, defines.inventory.crafter_output)
  return (input and not input.is_empty()) or (output and not output.is_empty())
end

function M.register(entity, legacy)
  local root = Storage.init()
  if not (entity and entity.valid and C.WORKSHOP_NAMES[entity.name] and entity.unit_number) then
    return nil
  end
  local existing = root.workers[entity.unit_number]
  if existing then return existing end

  local companions = Companions.ensure_companions(entity) or {}
  local worker = {
    entity = entity,
    companions = companions,
    pending_returns = {},
    state = "idle"
  }
  Status.destroy_goal_sprite(legacy)
  root.workers[entity.unit_number] = worker
  if has_legacy_work(legacy) then
    for key, count in pairs(legacy.pending_returns or {}) do
      worker.pending_returns[key] = (worker.pending_returns[key] or 0) + count
    end
    Worker.force_purge(worker, legacy.assignment)
  else
    Status.destroy_goal_sprite(legacy)
    Status.set_idle_status(entity)
  end

  local interval = root.settings.factory_poll_ticks
  Storage.schedule_worker(worker, game.tick + 1 + (entity.unit_number % interval))
  root.next_topology_tick = math.min(root.next_topology_tick or game.tick, game.tick)
  return worker
end

function M.unregister(entity, destination)
  if not (entity and entity.unit_number) then return end
  local root = Storage.init()
  local worker = root.workers[entity.unit_number]
  if not worker then return end
  local surface = entity.valid and entity.surface or nil
  local position = entity.valid and entity.position or nil

  for key, count in pairs(worker.pending_returns or {}) do
    local name, quality = Util.split_item_key(key)
    local stack = Util.stack_definition(name, count, quality)
    local inserted = destination_insert(destination, stack)
    if inserted < count and surface and position then
      stack.count = count - inserted
      surface.spill_item_stack({position = position, stack = stack, enable_looted = true, allow_belts = false})
    end
  end
  for _, companion in pairs(worker.companions or {}) do
    drain(inventory(companion, defines.inventory.chest), destination, surface, position)
  end
  drain(inventory(entity, defines.inventory.crafter_input), destination, surface, position)
  drain(inventory(entity, defines.inventory.crafter_output), destination, surface, position)
  drain(inventory(entity, defines.inventory.assembling_machine_modules), destination, surface, position)

  Status.destroy_goal_sprite(worker)
  Companions.destroy_companions(worker)
  root.workers[entity.unit_number] = nil
  storage.status_keys[entity.unit_number] = nil
  root.next_topology_tick = math.min(root.next_topology_tick or game.tick, game.tick)
end

function M.unregister_companion(entity, destination)
  if not (entity and entity.unit_number) then return end
  local owner = storage.companion_owners[entity.unit_number]
  local worker = owner and Storage.init().workers[owner]
  if worker and worker.entity and worker.entity.valid then
    M.unregister(worker.entity, destination)
    worker.entity.destroy()
  end
end

function M.scan_existing(legacy_workers)
  for _, surface in pairs(game.surfaces) do
    for _, entity in pairs(surface.find_entities_filtered({name = C.WORKSHOP_NAME})) do
      M.register(entity, legacy_workers and legacy_workers[entity.unit_number])
    end
  end
  Companions.remove_unowned_companions()
  Topology.reconcile()
end

local function sync_force_barrelled(force)
  if not force then return end
  for name, recipe in pairs(force.recipes or {}) do
    if string.sub(name, 1, #C.BARRELLED_RECIPE_PREFIX) == C.BARRELLED_RECIPE_PREFIX then
      local source = force.recipes[string.sub(name, #C.BARRELLED_RECIPE_PREFIX + 1)]
      recipe.enabled = source and source.enabled or false
    end
  end
  Recipes.invalidate(force)
end

function M.sync_recipes(force)
  if force then sync_force_barrelled(force); return end
  for _, current in pairs(game.forces) do sync_force_barrelled(current) end
  Recipes.invalidate()
end

function M.capture_legacy()
  if storage.logistic_nexus_v3 then return nil end
  return {
    workers = storage.workshops,
    controllers = storage.controllers,
    upgrades = storage.upgrade_marked
  }
end

function M.install_legacy_configs(legacy)
  if not legacy then return end
  local root = Storage.init()
  root.legacy_surface_configs = {}
  for key, controller in pairs(legacy.controllers or {}) do
    root.legacy_surface_configs[key] = controller
  end
  for unit_number, entity in pairs(legacy.upgrades or {}) do
    if entity and entity.valid then root.upgrades[unit_number] = entity end
  end
end

return M
