local C = require("scripts.constants")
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

  Worker.flush_inventories(worker, destination, surface, position)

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
