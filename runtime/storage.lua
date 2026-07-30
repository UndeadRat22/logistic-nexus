local C = require("scripts.constants")

local M = {}

local function default_settings()
  return {
    mf_cycle_ticks = C.DEFAULT_MF_CYCLE_TICKS,
    factory_poll_ticks = C.DEFAULT_FACTORY_POLL_TICKS,
    abort_timeout_ticks = C.DEFAULT_ABORT_TIMEOUT_TICKS
  }
end

local function clamp_setting(value, fallback)
  value = tonumber(value) or fallback
  return math.max(C.MIN_INTERVAL_TICKS, math.min(C.MAX_INTERVAL_TICKS, math.floor(value)))
end

function M.init()
  storage.logistic_nexus_v3 = storage.logistic_nexus_v3 or {}
  local root = storage.logistic_nexus_v3
  root.schema = C.RUNTIME_SCHEMA
  root.settings = root.settings or default_settings()
  root.settings.mf_cycle_ticks = clamp_setting(
    root.settings.mf_cycle_ticks,
    C.DEFAULT_MF_CYCLE_TICKS
  )
  root.settings.factory_poll_ticks = clamp_setting(
    root.settings.factory_poll_ticks,
    C.DEFAULT_FACTORY_POLL_TICKS
  )
  root.settings.abort_timeout_ticks = clamp_setting(
    root.settings.abort_timeout_ticks,
    C.DEFAULT_ABORT_TIMEOUT_TICKS
  )
  root.workers = root.workers or {}
  root.mainframes = root.mainframes or {}
  root.worker_due = root.worker_due or {}
  root.upgrades = root.upgrades or {}
  root.construction_reservations = root.construction_reservations or {}
  root.open_guis = root.open_guis or {}
  root.last_topology_tick = root.last_topology_tick or -1
  root.next_topology_tick = root.next_topology_tick or 0

  storage.workshops = root.workers
  storage.controllers = root.mainframes
  storage.companion_owners = storage.companion_owners or {}
  storage.status_keys = storage.status_keys or {}
  storage.recipe_indexes = storage.recipe_indexes or {}
  storage.open_guis = root.open_guis
  return root
end

function M.root()
  return M.init()
end

function M.settings()
  return M.init().settings
end

function M.set_setting(name, ticks)
  local settings = M.settings()
  local defaults = default_settings()
  if defaults[name] == nil then return false end
  settings[name] = clamp_setting(ticks, defaults[name])
  return true
end

function M.default_settings()
  return default_settings()
end

function M.schedule_worker(worker, due_tick)
  if not (worker and worker.entity and worker.entity.valid and worker.entity.unit_number) then
    return
  end
  worker.next_poll_tick = math.max(game.tick + 1, math.floor(due_tick or game.tick + 1))
  local root = M.init()
  local bucket = root.worker_due[worker.next_poll_tick]
  if not bucket then
    bucket = {}
    root.worker_due[worker.next_poll_tick] = bucket
  end
  bucket[#bucket + 1] = worker.entity.unit_number
end

function M.take_due_workers(tick)
  local root = M.init()
  local bucket = root.worker_due[tick] or {}
  root.worker_due[tick] = nil
  return bucket
end

function M.reschedule_all_workers()
  local root = M.init()
  root.worker_due = {}
  local interval = root.settings.factory_poll_ticks
  for unit_number, worker in pairs(root.workers) do
    if worker.entity and worker.entity.valid then
      local offset = unit_number % interval
      local due = game.tick + ((offset - (game.tick % interval)) % interval)
      M.schedule_worker(worker, due <= game.tick and due + interval or due)
    end
  end
end

return M
