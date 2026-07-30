local C = require("scripts.constants")
local Util = require("scripts.util")
local Storage = require("runtime.storage")
local Network = require("runtime.network")

local M = {}

local CONFIG_FIELDS = {
  "priorities", "filters", "priority_slots", "filter_slots",
  "product_limit", "use_circuit_priorities", "use_circuit_filters",
  "use_circuit_product_limit"
}

local function copy_table(source)
  local result = {}
  for key, value in pairs(source or {}) do result[key] = value end
  return result
end

local function apply_config(target, source)
  target.priorities = copy_table(source and source.priorities)
  target.filters = copy_table(source and source.filters)
  target.priority_slots = copy_table(source and source.priority_slots)
  target.filter_slots = copy_table(source and source.filter_slots)
  target.product_limit = source and source.product_limit or C.DEFAULT_PRODUCT_LIMIT
  target.use_circuit_priorities = source and source.use_circuit_priorities or false
  target.use_circuit_filters = source and source.use_circuit_filters or false
  target.use_circuit_product_limit = source and source.use_circuit_product_limit or false
end

local function parent_size(parent)
  return parent and #(parent.workshops or {}) or 0
end

local function choose_parent(group, old_frames)
  local candidates = {}
  for _, worker in ipairs(group.workers) do
    if worker.mf_key and old_frames[worker.mf_key] then
      candidates[worker.mf_key] = old_frames[worker.mf_key]
    end
  end
  local best_key, best
  for key, candidate in pairs(candidates) do
    if not best
        or parent_size(candidate) > parent_size(best)
        or (parent_size(candidate) == parent_size(best)
          and (candidate.network_id or math.huge) < (best.network_id or math.huge)) then
      best_key, best = key, candidate
    end
  end
  return best_key, best
end

local function default_frame(group)
  local frame = {
    key = group.key,
    force_index = group.force_index,
    surface_index = group.surface_index,
    network_id = group.network.network_id,
    workshops = {},
    next_cycle_tick = 0,
    revision = 0
  }
  apply_config(frame, nil)
  return frame
end

function M.reconcile()
  local root = Storage.init()
  local old_frames = root.mainframes
  local groups = {}

  for unit_number, worker in pairs(root.workers) do
    local entity = worker.entity
    if not (entity and entity.valid) then
      root.workers[unit_number] = nil
    else
      local network = Network.for_worker(worker)
      if network then
        local key = Network.key(network, entity.surface.index)
        local group = groups[key]
        if not group then
          group = {
            key = key,
            network = network,
            force_index = entity.force.index,
            surface_index = entity.surface.index,
            workers = {}
          }
          groups[key] = group
        end
        group.workers[#group.workers + 1] = worker
      else
        worker.mf_key = nil
      end
    end
  end

  local new_frames = {}
  local interval = root.settings.mf_cycle_ticks
  for key, group in pairs(groups) do
    table.sort(group.workers, function(a, b)
      return a.entity.unit_number < b.entity.unit_number
    end)
    local parent_key, parent = choose_parent(group, old_frames)
    local frame = default_frame(group)
    apply_config(frame, parent or root.legacy_surface_configs
      and root.legacy_surface_configs[group.force_index .. "|" .. group.surface_index])
    frame.revision = parent and (parent.revision or 0) or 0
    frame.last_analysis = parent_key == key and parent and parent.last_analysis or nil
    frame.cycle = parent_key == key and parent and parent.cycle or nil
    frame.next_cycle_tick = parent_key == key and parent and parent.next_cycle_tick or 0
    frame.network = group.network
    for _, worker in ipairs(group.workers) do
      frame.workshops[#frame.workshops + 1] = worker.entity.unit_number
      worker.mf_key = key
    end
    if not frame.next_cycle_tick or frame.next_cycle_tick <= 0 then
      local offset = math.abs(group.network.network_id or 0) % interval
      frame.next_cycle_tick = game.tick + ((offset - game.tick % interval) % interval)
      if frame.next_cycle_tick <= game.tick then frame.next_cycle_tick = frame.next_cycle_tick + interval end
    end
    new_frames[key] = frame
  end

  root.mainframes = new_frames
  storage.controllers = new_frames
  root.last_topology_tick = game.tick
  root.next_topology_tick = game.tick + interval
  return new_frames
end

function M.for_entity(entity)
  if not (entity and entity.valid and entity.unit_number) then return nil end
  local root = Storage.init()
  local worker = root.workers[entity.unit_number]
  local frame = worker and worker.mf_key and root.mainframes[worker.mf_key]
  if frame then return frame end
  M.reconcile()
  worker = root.workers[entity.unit_number]
  return worker and worker.mf_key and root.mainframes[worker.mf_key] or nil
end

function M.mark_due(frame)
  if frame then frame.next_cycle_tick = math.min(frame.next_cycle_tick or game.tick, game.tick) end
end

return M
