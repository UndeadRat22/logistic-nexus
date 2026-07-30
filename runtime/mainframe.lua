local C = require("scripts.constants")
local Util = require("scripts.util")
local Alerts = require("scripts.alerts")
local Circuits = require("scripts.circuits")
local Demand = require("runtime.demand")
local Plan = require("runtime.plan")
local Recipes = require("runtime.recipes")
local Storage = require("runtime.storage")
local Worker = require("runtime.worker")

local M = {}

local function has_open_gui(frame)
  for _, key in pairs(Storage.init().open_guis or {}) do
    if key == frame.key then return true end
  end
  return false
end

local function workers_for(frame)
  local root = Storage.init()
  local all, idle = {}, {}
  for _, unit_number in ipairs(frame.workshops or {}) do
    local worker = root.workers[unit_number]
    if worker and worker.entity and worker.entity.valid then
      all[#all + 1] = worker
      if Worker.is_idle(worker) then idle[#idle + 1] = worker end
    end
  end
  return all, idle
end

local function promised_outputs(workers)
  local promised = {}
  for _, worker in ipairs(workers) do
    local name, quality, amount = Worker.promised_output(worker)
    if name and amount and amount > 0 then
      local key = Util.item_key(name, quality)
      promised[key] = (promised[key] or 0) + amount
    end
  end
  return promised
end

local function active_allocations(workers)
  local allocations = {}
  for _, worker in ipairs(workers) do
    local name, quality = Worker.promised_output(worker)
    if name then
      local key = Util.item_key(name, quality)
      allocations[key] = (allocations[key] or 0) + 1
    end
  end
  return allocations
end

local function missing_materials(blocked)
  local result = {}
  local item = blocked and blocked.item
  if item and item.name and (item.amount or 0) > 0 then
    result[Util.item_key(item.name, item.quality)] = item.amount
  end
  return result
end

-- ponytail: guard every subscript; settings is nil in unit tests.
local function max_batches_setting()
  local setting = settings and settings.global
    and settings.global["logistic-nexus-max-batches-per-job"]
  if setting and setting.value then return setting.value end
  return C.MAX_BATCHES_DEFAULT
end

local function craftable_targets(frame, shortages, workshop)
  local force = game.forces[frame.force_index]
  local targets = {}
  for _, target in ipairs(shortages) do
    local recipe = Recipes.for_item(force, workshop, target.name)
    if recipe then
      target.missing_materials = {}
      target.remaining = target.missing
      targets[#targets + 1] = target
    end
  end
  return targets
end

local function dispatch_candidates(targets)
  local result = {}
  for _, target in ipairs(targets) do
    if not target.filtered then
      result[#result + 1] = target
    end
  end
  return result
end

local function selected_types(targets, allocations)
  local selected, count = {}, 0
  for _, target in ipairs(targets) do
    if (allocations[target.key] or 0) > 0 and not selected[target.key] then
      selected[target.key] = true
      count = count + 1
    end
  end
  return selected, count
end

local function assignment_order(targets, allocations, selected, selected_count, limit)
  local order = {}
  for index, target in ipairs(targets) do
    if selected[target.key] or selected_count < limit then
      order[#order + 1] = index
    end
  end
  table.sort(order, function(a, b)
    local a_count = allocations[targets[a].key] or 0
    local b_count = allocations[targets[b].key] or 0
    if a_count ~= b_count then return a_count < b_count end
    return a < b
  end)
  return order
end

local function assign_idle(frame, idle, targets, supply, allocations, limit, excluded, max_batches)
  if #idle == 0 or #targets == 0 then return 0 end
  local force = game.forces[frame.force_index]
  local assigned = 0
  local selected, selected_count = selected_types(targets, allocations)

  for _, worker in ipairs(idle) do
    local chosen, chosen_plan
    for _, index in ipairs(assignment_order(
      targets,
      allocations,
      selected,
      selected_count,
      limit
    )) do
      local target = targets[index]
      if target.remaining > 0 and not target.dispatch_blocked
          and not (worker.blocked_item == target.name
            and game.tick - (worker.blocked_tick or 0) < C.BLOCKED_ITEM_TTL) then
        local plan, blocked = Plan.ballpark_batch(
          worker.entity,
          force,
          target.name,
          target.quality,
          supply,
          max_batches,
          excluded
        )
        if plan then
          chosen, chosen_plan = target, plan
          break
        end
        target.missing_materials = missing_materials(blocked)
        target.dispatch_blocked = true
      end
    end

    local accepted = chosen and Worker.assign(worker, chosen, chosen_plan.batch_count)
    if accepted then
      supply = chosen_plan.supply_after
      chosen.remaining = math.max(0, chosen.remaining - chosen_plan.product_amount)
      chosen.active = (chosen.active or 0) + chosen_plan.product_amount
      allocations[chosen.key] = (allocations[chosen.key] or 0) + 1
      if not selected[chosen.key] then
        selected[chosen.key] = true
        selected_count = selected_count + 1
      end
      assigned = assigned + 1
    end
  end
  return assigned
end

local function finish_cycle(frame)
  local cycle = frame.cycle
  frame.cycle = nil
  if not cycle or cycle.failed then return end

  local shortages, supply = Demand.finalize(cycle)
  local all, idle = workers_for(frame)
  local exemplar_worker = idle[1] or all[1]
  local exemplar = exemplar_worker and exemplar_worker.entity
  if not exemplar then return end

  local targets = craftable_targets(frame, shortages, exemplar)
  local candidates = dispatch_candidates(targets)
  local assigned = assign_idle(
    frame,
    idle,
    candidates,
    supply,
    active_allocations(all),
    cycle.controls.product_limit,
    cycle.controls.excluded_items,
    max_batches_setting()
  )
  frame.last_analysis = {
    tick = game.tick,
    request_count = cycle.request_count,
    controls = cycle.controls,
    targets = targets,
    worker_count = #all,
    idle_count = #idle,
    assigned_count = assigned
  }
  for _, target in ipairs(targets) do
    if target.dispatch_blocked or next(target.missing_materials or {}) then
      local reason = next(target.missing_materials or {}) and "missing-material" or "blocked"
      Alerts.alert_blocked_item(frame, exemplar_worker, target.name, reason, game.tick)
    end
    target.dispatch_blocked = nil
  end
  frame.revision = (frame.revision or 0) + 1
end

function M.start_cycle(frame)
  if frame.cycle or not (frame.network and frame.network.valid) then return false end
  local all, idle = workers_for(frame)
  if #idle == 0 and not has_open_gui(frame) then return false end
  local controls = Circuits.effective_controls(frame)
  frame.cycle = Demand.start(frame, controls, promised_outputs(all))
  return true
end

function M.process_frame(frame)
  if frame.cycle then
    if Demand.step(frame.cycle, C.CONSTRUCTION_BLOCK_BUDGET) then finish_cycle(frame) end
    return
  end
  if game.tick < (frame.next_cycle_tick or 0) then return end
  frame.next_cycle_tick = game.tick + Storage.settings().mf_cycle_ticks
  M.start_cycle(frame)
end

function M.process_all()
  for _, frame in pairs(Storage.init().mainframes) do M.process_frame(frame) end
end

return M
