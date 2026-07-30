local C = require("scripts.constants")
local Gui = require("scripts.gui")
local Mainframe = require("runtime.mainframe")
local Recipes = require("runtime.recipes")
local Registration = require("runtime.registration")
local Storage = require("runtime.storage")
local Topology = require("runtime.topology")
local Worker = require("runtime.worker")
local DebugCommands = require("scripts.debug_commands")

local M = {}

local function test_snapshot()
  local root = Storage.init()
  local result = {
    tick = game.tick,
    settings = root.settings,
    workers = {},
    frames = {}
  }
  for unit_number, worker in pairs(root.workers) do
    result.workers[unit_number] = {
      state = worker.state,
      mf_key = worker.mf_key,
      job_state = worker.job and worker.job.state,
      target = worker.job and worker.job.target,
      manifest = worker.job and worker.job.manifest,
      aborting = worker.job and worker.job.aborting,
      final_completed = worker.job and worker.job.final_completed,
      assigned_tick = worker.job and worker.job.assigned_tick,
      last_progress_tick = worker.job and worker.job.last_progress_tick,
      last_incoming = worker.job and worker.job.last_incoming,
      uncovered = worker.job and worker.job.uncovered,
      next_poll_tick = worker.next_poll_tick
    }
  end
  for key, frame in pairs(root.mainframes) do
    local requesters = {}
    for _, point in pairs(frame.network and frame.network.valid and frame.network.requester_points or {}) do
      requesters[#requesters + 1] = {
        owner = point.owner and point.owner.valid and point.owner.name,
        unit_number = point.owner and point.owner.valid and point.owner.unit_number,
        filters = point.filters
      }
    end
    result.frames[key] = {
      network_id = frame.network_id,
      next_cycle_tick = frame.next_cycle_tick,
      cycle_stage = frame.cycle and frame.cycle.stage,
      analysis = frame.last_analysis,
      requesters = requesters
    }
  end
  local force = game.forces.player
  local recipe = force and force.recipes["electronic-circuit"]
  local exemplar
  for _, worker in pairs(root.workers) do exemplar = worker.entity; break end
  local selected = exemplar and Recipes.for_item(force, exemplar, "electronic-circuit")
  result.recipe_probe = {
    enabled = recipe and recipe.enabled,
    hidden = recipe and recipe.hidden,
    category = recipe and recipe.category,
    has_crafting = recipe and recipe.has_category("crafting"),
    ingredients = recipe and Recipes.ingredients(recipe, 1, "normal"),
    products = recipe and Recipes.outputs(recipe, 1, "normal"),
    selected = selected and selected.name,
    categories = exemplar and exemplar.prototype.crafting_categories
  }
  return result
end

local function initialize(legacy)
  Storage.init()
  Registration.install_legacy_configs(legacy)
  Registration.sync_recipes()
  Registration.scan_existing(legacy and legacy.workers)
  Storage.reschedule_all_workers()
end

function M.on_init()
  initialize(nil)
end

function M.on_configuration_changed()
  local legacy = Registration.capture_legacy()
  initialize(legacy)
end

function M.on_built(event)
  local entity = event.entity
  if entity and entity.valid and C.WORKSHOP_NAMES[entity.name] then
    Registration.register(entity)
  end
  local Reservations = require("runtime.construction_reservations")
  Reservations.release_for_built_entity(entity)
end

function M.on_removed(event)
  local entity = event.entity
  if not entity then return end
  if C.WORKSHOP_NAMES[entity.name] then
    Registration.unregister(entity, event.buffer or event.loot)
  elseif C.COMPANION_NAMES[entity.name] then
    Registration.unregister_companion(entity, event.buffer or event.loot)
  end
  if entity.unit_number then Storage.init().upgrades[entity.unit_number] = nil end
end

function M.on_marked_for_upgrade(event)
  local entity = event.entity
  if entity and entity.valid and entity.unit_number then
    Storage.init().upgrades[entity.unit_number] = entity
  end
end

function M.on_cancelled_upgrade(event)
  local entity = event.entity
  if entity and entity.unit_number then Storage.init().upgrades[entity.unit_number] = nil end
end

function M.on_gui_opened(event)
  local entity = event.entity
  if not (entity and entity.valid and C.WORKSHOP_NAMES[entity.name]) then return end
  local player = game.get_player(event.player_index)
  local frame = Topology.for_entity(entity)
  if player and frame then
    frame.next_cycle_tick = game.tick
    player.opened = nil
    Gui.open_status_gui(player, frame)
  end
end

local function process_workers()
  local root = Storage.init()
  local interval = root.settings.factory_poll_ticks
  for _, unit_number in ipairs(Storage.take_due_workers(game.tick)) do
    local worker = root.workers[unit_number]
    if worker and worker.next_poll_tick == game.tick then
      Worker.poll(worker)
      Storage.schedule_worker(worker, game.tick + interval)
    end
  end
end

function M.on_tick()
  local root = Storage.init()
  process_workers()
  if game.tick >= (root.next_topology_tick or 0) then Topology.reconcile() end
  Mainframe.process_all()
  if game.tick % C.GUI_REFRESH_INTERVAL == 0 then Gui.refresh_open_guis() end
end

function M.on_research(event)
  Registration.sync_recipes(event.research and event.research.force or event.force)
  local root = Storage.init()
  root.next_topology_tick = math.min(root.next_topology_tick or game.tick, game.tick)
  for _, frame in pairs(root.mainframes) do frame.next_cycle_tick = game.tick end
end

function M.register_events()
  if script.active_mods["logistic-nexus-integration-tests"] then
    remote.add_interface("logistic-nexus-integration", {snapshot = test_snapshot})
  end
  DebugCommands.register_commands()
  script.on_init(M.on_init)
  script.on_configuration_changed(M.on_configuration_changed)
  script.on_event({
    defines.events.on_built_entity,
    defines.events.on_robot_built_entity,
    defines.events.script_raised_built,
    defines.events.script_raised_revive
  }, M.on_built)
  script.on_event({
    defines.events.on_player_mined_entity,
    defines.events.on_robot_mined_entity,
    defines.events.on_entity_died,
    defines.events.script_raised_destroy
  }, M.on_removed)
  if defines.events.on_marked_for_upgrade then
    script.on_event(defines.events.on_marked_for_upgrade, M.on_marked_for_upgrade)
  end
  if defines.events.on_cancelled_upgrade then
    script.on_event(defines.events.on_cancelled_upgrade, M.on_cancelled_upgrade)
  end
  script.on_event(defines.events.on_gui_opened, M.on_gui_opened)
  script.on_event(defines.events.on_gui_click, Gui.on_gui_click)
  script.on_event(defines.events.on_gui_elem_changed, Gui.on_gui_elem_changed)
  script.on_event(defines.events.on_gui_text_changed, Gui.on_gui_text_changed)
  script.on_event(defines.events.on_gui_checked_state_changed, Gui.on_gui_checked_state_changed)
  script.on_event(defines.events.on_gui_value_changed, Gui.on_gui_value_changed)
  script.on_event(defines.events.on_gui_confirmed, Gui.on_gui_confirmed)
  script.on_event(defines.events.on_gui_closed, function(event)
    local element = event.element
    if element and element.valid and element.name == Gui.FRAME_NAME then
      local player = game.get_player(event.player_index)
      if player then Gui.close_status_gui(player) end
    end
  end)
  script.on_event(defines.events.on_tick, M.on_tick)
  script.on_event(defines.events.on_research_finished, M.on_research)
  if defines.events.on_research_reversed then
    script.on_event(defines.events.on_research_reversed, M.on_research)
  end
  if defines.events.on_technology_effects_reset then
    script.on_event(defines.events.on_technology_effects_reset, M.on_research)
  end
end

return M
