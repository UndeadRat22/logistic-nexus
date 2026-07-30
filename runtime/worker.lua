local C = require("scripts.constants")
local Util = require("scripts.util")
local Status = require("scripts.status")
local Companions = require("scripts.companions")
local Storage = require("runtime.storage")
local Network = require("runtime.network")
local Recipes = require("runtime.recipes")

local M = {}

-- Valid worker.job.state transitions. begin_abort() bypasses this table
-- (purging is always reachable). adapting also reaches awaiting_delivery
-- when coverage completes mid-adaptation.
local VALID_TRANSITIONS = {
  planning = {dispatch_wait = true},
  dispatch_wait = {awaiting_delivery = true, adapting = true},
  awaiting_delivery = {adapting = true, crafting = true},
  adapting = {planning = true, awaiting_delivery = true},
  crafting = {crafting = true, purging = true},
  purging = {},
}

local function transition_state(job, new_state)
  local allowed = VALID_TRANSITIONS[job.state]
  if not (allowed and allowed[new_state]) then
    error(("invalid worker state transition: %s -> %s"):format(
      tostring(job.state), tostring(new_state)), 2)
  end
  job.state = new_state
end

M.VALID_TRANSITIONS = VALID_TRANSITIONS
M.transition_state = transition_state

-- ponytail: guard every subscript; settings is nil in unit tests.
local function dbg(worker, msg)
  if not (settings and settings.global
      and settings.global["logistic-nexus-debug-logging"]
      and settings.global["logistic-nexus-debug-logging"].value) then return end
  local job = worker and worker.job
  log(string.format("[LN-DBG] tick=%d state=%s target=%s craft=%.3f finished=%d %s",
    game.tick,
    tostring(job and job.state),
    tostring(job and job.target),
    (worker.entity and worker.entity.crafting_progress) or 0,
    (worker.entity and worker.entity.products_finished) or 0,
    msg or ""))
end
M.dbg = dbg

local function inventory(worker, index)
  local entity = worker and worker.entity
  if not (entity and entity.valid) then return nil end
  local ok, value = pcall(function() return entity.get_inventory(index) end)
  return ok and value and value.valid and value or nil
end

local function requester_inventory(worker)
  local requester = worker.companions and worker.companions.requester
  return requester and requester.valid and requester.get_inventory(defines.inventory.chest) or nil
end

local function provider(worker)
  local value = worker.companions and worker.companions.provider
  return value and value.valid and value or nil
end

local function chest_inventory(entity)
  if not (entity and entity.valid) then return nil end
  local ok, value = pcall(function() return entity.get_inventory(defines.inventory.chest) end)
  return ok and value and value.valid and value or nil
end

local function destination_insert(destination, stack)
  if not (destination and destination.valid and stack and stack.count > 0) then return 0 end
  local ok, inserted = pcall(function() return destination.insert(stack) end)
  return ok and inserted or 0
end

-- Moves every stack from `source` into `destination`; anything that does
-- not fit is spilled on the ground so no items are lost when a worker is
-- torn down. Distinct from transfer_all, which returns overflow to source.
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

local function transfer_all(source, destination)
  if not (source and source.valid) or source.is_empty() then return true end
  if not (destination and destination.valid) then return false end
  local complete = true
  for _, item in pairs(source.get_contents() or {}) do
    local stack = Util.stack_definition(item.name, item.count, item.quality)
    local removed = source.remove(stack)
    if removed > 0 then
      stack.count = removed
      local inserted = destination.insert(stack)
      if inserted < removed then
        stack.count = removed - inserted
        source.insert(stack)
        complete = false
      end
    end
  end
  return complete and source.is_empty()
end

local function add_counts(target, source)
  for key, amount in pairs(source or {}) do target[key] = (target[key] or 0) + amount end
end

local function set_recipe(worker, frame)
  local entity = worker.entity
  local recipe = frame and entity.force.recipes[frame.recipe_name]
  local ok, result = pcall(function()
    return entity.set_recipe(recipe and recipe.name or nil, recipe and frame.quality or nil)
  end)
  return ok and result ~= false
end

local function load_ingredients(worker, remaining)
  local source = requester_inventory(worker)
  if not source then return false end
  for key, amount in pairs(remaining or {}) do
    local name, quality = Util.split_item_key(key)
    local available = math.min(amount, source.get_item_count(Util.item_id(name, quality)))
    if available > 0 then
      local stack = Util.stack_definition(name, available, quality)
      local removed = source.remove(stack)
      if removed > 0 then
        stack.count = removed
        local inserted = worker.entity.insert(stack)
        if inserted < removed then
          stack.count = removed - inserted
          source.insert(stack)
        end
        remaining[key] = amount - inserted
        if remaining[key] <= 0 then remaining[key] = nil end
      end
    end
  end
  return true
end

local function chest_counts(worker)
  return Network.item_counts(requester_inventory(worker))
end

local function incoming_counts(worker)
  local requester = worker.companions and worker.companions.requester
  return Network.delivery_counts(Network.requester_point(requester))
end

local function coverage(worker)
  local present, incoming = chest_counts(worker), incoming_counts(worker)
  local uncovered, incoming_total, covered_total = {}, 0, 0
  for key, needed in pairs(worker.job.manifest or {}) do
    local present_count = present[key] or 0
    local incoming_count = incoming[key] or 0
    local covered = math.min(needed, present_count + incoming_count)
    covered_total = covered_total + covered
    incoming_total = incoming_total + math.min(needed, incoming_count)
    local missing = needed - covered
    if missing > 0 then uncovered[key] = missing end
  end
  return present, incoming, uncovered, covered_total, incoming_total
end

local function exact_manifest(worker)
  local present = chest_counts(worker)
  for key, needed in pairs(worker.job.manifest or {}) do
    if (present[key] or 0) ~= needed then return false end
    present[key] = nil
  end
  for _, amount in pairs(present) do if amount > 0 then return false end end
  return true
end

local function manifest_list(manifest)
  return Util.counts_to_ingredients(manifest)
end

local function root_frame(worker, target, quality, craft_count)
  craft_count = craft_count or 1
  local recipe, product_amount = Recipes.for_item(worker.entity.force, worker.entity, target)
  if not (recipe and product_amount) then return nil end
  local ingredients = Recipes.ingredients(recipe, craft_count, quality)
  local outputs = Recipes.outputs(recipe, craft_count, quality)
  if not (ingredients and outputs) then return nil end
  return {
    item = target,
    quality = quality,
    recipe_name = recipe.name,
    crafts = craft_count,
    ingredients = ingredients,
    outputs = outputs,
    product_amount = product_amount * craft_count,
    final = true
  }
end

function M.assign(worker, target, batch_count)
  if not M.is_idle(worker) then return false end
  local frame = root_frame(worker, target.name, target.quality, batch_count)
  if not frame then return false end
  worker.job = {
    target = target.name,
    quality = target.quality or "normal",
    product_amount = frame.product_amount,
    batch_count = batch_count or 1,
    stack = {frame},
    manifest = {},
    pending_frame = frame,
    state = "planning",
    assigned_tick = game.tick,
    last_progress_tick = game.tick,
    last_incoming = 0,
    last_covered = 0,
    construction = target.construction or false
  }
  worker.state = "busy"
  Status.set_goal_sprite(worker, worker.job.target, frame.recipe_name, worker.job.quality)
  Status.set_finishing_status(worker.entity, worker.job.target)
  return true
end

function M.is_idle(worker)
  return worker and worker.state == "idle" and not worker.job
end

function M.promised_output(worker)
  local job = worker and worker.job
  if not job or job.aborting then return nil end
  return job.target, job.quality, job.product_amount or 1
end

local function begin_abort(worker, blocked_item)
  dbg(worker, "begin_abort" .. (blocked_item and (" blocked=" .. blocked_item) or ""))
  worker.job.aborting = true
  worker.job.state = "purging"
  if blocked_item then
    worker.blocked_item = blocked_item
    worker.blocked_tick = game.tick
  end
  local requester = worker.companions and worker.companions.requester
  if requester and requester.valid then Companions.freeze_requester_batch(requester) end
  Status.set_blocked_status(worker.entity)
end

local function process_planning(worker)
  local job = worker.job
  dbg(worker, "process_planning")
  if job.pending_frame then
    add_counts(job.manifest, job.pending_frame.ingredients)
    job.pending_frame = nil
  end
  local requester = worker.companions and worker.companions.requester
  if not Companions.set_requester_requests(requester, manifest_list(job.manifest)) then
    begin_abort(worker)
    return
  end
  transition_state(job, "dispatch_wait")
  Status.set_finishing_status(worker.entity, job.target)
end

local function update_progress(job, covered_total, incoming_total)
  if covered_total > (job.last_covered or 0)
      or incoming_total > (job.last_incoming or 0) then
    job.last_progress_tick = game.tick
  end
  job.last_covered = covered_total
  job.last_incoming = incoming_total
end

local function process_verifying(worker)
  local job = worker.job
  local _, _, uncovered, covered_total, incoming_total = coverage(worker)
  update_progress(job, covered_total, incoming_total)
  if next(uncovered) then
    job.uncovered = uncovered
    transition_state(job, "adapting")
  else
    job.uncovered = nil
    transition_state(job, "awaiting_delivery")
  end
end

local function process_adapting(worker)
  local job = worker.job
  local _, _, uncovered, covered_total, incoming_total = coverage(worker)
  update_progress(job, covered_total, incoming_total)
  if not next(uncovered) then
    job.uncovered = nil
    transition_state(job, "awaiting_delivery")
    return
  end
  job.uncovered = uncovered
  if game.tick - (job.last_progress_tick or game.tick)
      >= Storage.settings().abort_timeout_ticks then
    begin_abort(worker)
    return
  end
  local keys = {}
  for key in pairs(uncovered) do keys[#keys + 1] = key end
  table.sort(keys)
  local key = keys[1]
  if not key then transition_state(job, "planning"); return end
  local missing = job.uncovered[key]
  local name, quality = Util.split_item_key(key)
  for _, frame in ipairs(job.stack) do
    if frame.item == name and frame.quality == quality then begin_abort(worker); return end
  end
  local recipe, product_amount = Recipes.for_item(worker.entity.force, worker.entity, name)
  if not (recipe and product_amount) then return end
  local crafts = math.ceil(missing / product_amount)
  local ingredients = Recipes.ingredients(recipe, crafts, quality)
  local outputs = Recipes.outputs(recipe, crafts, quality)
  if not (ingredients and outputs) then begin_abort(worker); return end
  job.manifest[key] = math.max(0, (job.manifest[key] or 0) - missing)
  if job.manifest[key] == 0 then job.manifest[key] = nil end
  local frame = {
    item = name,
    quality = quality,
    recipe_name = recipe.name,
    crafts = crafts,
    ingredients = ingredients,
    outputs = outputs,
    needed = missing
  }
  job.stack[#job.stack + 1] = frame
  job.pending_frame = frame
  job.uncovered = nil
  transition_state(job, "planning")
end

local function process_awaiting(worker)
  local job = worker.job
  local _, _, uncovered, covered_total, incoming_total = coverage(worker)
  update_progress(job, covered_total, incoming_total)
  if next(uncovered) then
    job.uncovered = uncovered
    transition_state(job, "adapting")
    return
  end
  if exact_manifest(worker) then
    local requester = worker.companions and worker.companions.requester
    Companions.freeze_requester_batch(requester)
    transition_state(job, "crafting")
    job.current_frame = nil
  end
end

local function process_crafting(worker)
  local job = worker.job
  dbg(worker, "process_crafting")
  local frame = job.current_frame
  if not frame then
    frame = job.stack[#job.stack]
    if not frame then transition_state(job, "purging"); return end
    if not set_recipe(worker, frame) then
      begin_abort(worker)
      return
    end
    job.current_frame = frame
    frame.load_remaining = Util.copy_counts(frame.ingredients)
    job.finished_target = (worker.entity.products_finished or 0) + (frame.crafts or 1)
    job.step_stall_tick = nil
    job.last_step_check = worker.entity.products_finished or 0
  end
  if #job.stack > 1
      and not transfer_all(worker.entity.get_output_inventory(), requester_inventory(worker)) then return end
  if not load_ingredients(worker, frame.load_remaining) then begin_abort(worker); return end
  if (worker.entity.products_finished or 0) < (job.finished_target or math.huge) then
    local progress = worker.entity.crafting_progress or 0
    local finished = worker.entity.products_finished or 0
    if progress > 0 then
      job.step_stall_tick = nil
    elseif job.last_step_check ~= finished then
      job.step_stall_tick = game.tick
    elseif not job.step_stall_tick then
      job.step_stall_tick = game.tick
    elseif game.tick - job.step_stall_tick >= C.CRAFTING_STALL_TICKS then
      begin_abort(worker, job.target)
      return
    end
    job.last_step_check = finished
    Status.set_working_status(worker.entity, job.target, #job.stack)
    return
  end
  local output = worker.entity.get_output_inventory()
  if #job.stack > 1 then
    if not transfer_all(output, requester_inventory(worker)) then return end
    table.remove(job.stack)
    job.current_frame = nil
    set_recipe(worker, nil)
  else
    job.final_completed = true
    transition_state(job, "purging")
  end
end

local function process_purging(worker)
  dbg(worker, "process_purging")
  local target = provider(worker)
  if not target then Status.set_blocked_status(worker.entity); return end
  local complete = true
  complete = transfer_all(requester_inventory(worker), target) and complete
  complete = transfer_all(inventory(worker, defines.inventory.crafter_input), target) and complete
  complete = transfer_all(worker.entity.get_output_inventory(), target) and complete
  for key, count in pairs(worker.pending_returns or {}) do
    if count > 0 then
      local name, quality = Util.split_item_key(key)
      local inserted = target.insert(Util.stack_definition(name, count, quality))
      worker.pending_returns[key] = count - inserted
      if worker.pending_returns[key] <= 0 then worker.pending_returns[key] = nil else complete = false end
    end
  end
  if complete then
    set_recipe(worker, nil)
    worker.job = nil
    worker.state = "idle"
    Status.destroy_goal_sprite(worker)
    Status.set_idle_status(worker.entity)
    local root = Storage.init()
    local frame = worker.mf_key and root.mainframes[worker.mf_key]
    if frame then frame.next_cycle_tick = game.tick end
  else
    Status.set_finishing_status(worker.entity, worker.job and worker.job.target)
  end
end

function M.poll(worker)
  if not (worker and worker.entity and worker.entity.valid) then return "invalid" end
  local companions = worker.companions
  if not (companions and companions.requester and companions.requester.valid
      and companions.provider and companions.provider.valid) then
    worker.companions = Companions.ensure_companions(worker.entity) or companions
  end
  if not (worker.companions and worker.companions.requester and worker.companions.requester.valid
      and worker.companions.provider and worker.companions.provider.valid) then
    Status.set_blocked_status(worker.entity)
    return "blocked"
  end
  if not worker.job then
    worker.state = "idle"
    if Network.for_worker(worker) then Status.set_idle_status(worker.entity)
    else Status.set_no_network_status(worker.entity) end
    return "idle"
  end
  worker.state = "busy"
  local state = worker.job.state
  if state == "planning" then process_planning(worker)
  elseif state == "dispatch_wait" then process_verifying(worker)
  elseif state == "awaiting_delivery" then process_awaiting(worker)
  elseif state == "adapting" then process_adapting(worker)
  elseif state == "crafting" then process_crafting(worker)
  elseif state == "purging" then process_purging(worker)
  else begin_abort(worker) end
  return worker.job and "busy" or "idle"
end

function M.force_purge(worker, legacy_assignment)
  worker.pending_returns = worker.pending_returns or {}
  for key, count in pairs(legacy_assignment and legacy_assignment.internal_inventory or {}) do
    worker.pending_returns[key] = (worker.pending_returns[key] or 0) + count
  end
  worker.job = {
    target = legacy_assignment and legacy_assignment.item,
    quality = legacy_assignment and legacy_assignment.quality or "normal",
    state = "purging",
    aborting = true,
    stack = {},
    manifest = {}
  }
  worker.state = "busy"
end

-- Flush every worker-held inventory to `destination` (the loot buffer for a
-- mined workshop), spilling overflow on the ground. Called by
-- Registration.unregister before companions are destroyed so no items are
-- lost. Clears the job so intermediate outputs are not stranded.
function M.flush_inventories(worker, destination, surface, position)
  if not worker then return end
  for key, count in pairs(worker.pending_returns or {}) do
    local name, quality = Util.split_item_key(key)
    local stack = Util.stack_definition(name, count, quality)
    local inserted = destination_insert(destination, stack)
    if inserted < count and surface and position then
      stack.count = count - inserted
      surface.spill_item_stack({
        position = position,
        stack = stack,
        enable_looted = true,
        allow_belts = false
      })
    end
  end
  worker.pending_returns = {}
  for _, companion in pairs(worker.companions or {}) do
    drain(chest_inventory(companion), destination, surface, position)
  end
  drain(inventory(worker, defines.inventory.crafter_input), destination, surface, position)
  drain(inventory(worker, defines.inventory.crafter_output), destination, surface, position)
  drain(inventory(worker, defines.inventory.assembling_machine_modules), destination, surface, position)
  worker.job = nil
end

return M
