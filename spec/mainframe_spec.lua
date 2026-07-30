local helpers = require("spec.helpers")

helpers.install_globals()

-- Per-test mutable stubs with call counters. mainframe requires its
-- dependencies at load time, so each stub is installed into package.loaded
-- before runtime.mainframe is (re)loaded.
local demand_calls, plan_calls, worker_calls, alerts_calls, circuits_calls
local storage_root
local Demand_stub, Plan_stub, Worker_stub, Alerts_stub, Circuits_stub
local Recipes_stub, Storage_stub

local function reset_counters()
  demand_calls = { start = 0, step = 0, finalize = 0 }
  plan_calls = { ballpark_batch = 0 }
  worker_calls = { is_idle = 0, promised_output = 0, assign = 0 }
  alerts_calls = { alert_blocked_item = 0 }
  circuits_calls = { effective_controls = 0 }
end

local function install_stubs()
  storage_root = {
    workers = {}, mainframes = {}, open_guis = {},
    settings = { mf_cycle_ticks = 600 },
  }
  Storage_stub = {
    init = function() return storage_root end,
    settings = function() return storage_root.settings end,
  }
  Circuits_stub = {
    effective_controls = function(frame)
      circuits_calls.effective_controls = circuits_calls.effective_controls + 1
      return {
        priorities = {}, filters = {}, product_limit = 3,
        excluded_items = {},
      }
    end,
  }
  Demand_stub = {
    start = function(frame, controls, promised)
      demand_calls.start = demand_calls.start + 1
      return {
        frame_key = frame.key,
        surface_index = frame.surface_index,
        controls = controls,
        failed = false,
        request_count = 0,
      }
    end,
    step = function(cycle, budget)
      demand_calls.step = demand_calls.step + 1
      return cycle._step_done
    end,
    finalize = function(cycle)
      demand_calls.finalize = demand_calls.finalize + 1
      return cycle._shortages or {}, cycle._supply or {}
    end,
  }
  Plan_stub = {
    ballpark_batch = function(entity, force, name, quality, supply, max_batches, excluded)
      plan_calls.ballpark_batch = plan_calls.ballpark_batch + 1
      if entity._plan_fail then
        return nil, { item = { name = "iron-ore", quality = "normal", amount = 1 } }
      end
      return { batch_count = 1, product_amount = 2, supply_after = supply }
    end,
  }
  Recipes_stub = {
    for_item = function(force, workshop, name)
      if name == "uncraftable" then return nil end
      return { name = name }, 1
    end,
  }
  Worker_stub = {
    is_idle = function(worker)
      worker_calls.is_idle = worker_calls.is_idle + 1
      return worker._idle == true
    end,
    promised_output = function(worker)
      worker_calls.promised_output = worker_calls.promised_output + 1
      return nil
    end,
    assign = function(worker, target, batch_count)
      worker_calls.assign = worker_calls.assign + 1
      return worker._accept ~= false
    end,
  }
  Alerts_stub = {
    alert_blocked_item = function()
      alerts_calls.alert_blocked_item = alerts_calls.alert_blocked_item + 1
    end,
  }

  package.loaded["runtime.storage"] = Storage_stub
  package.loaded["scripts.circuits"] = Circuits_stub
  package.loaded["runtime.demand"] = Demand_stub
  package.loaded["runtime.plan"] = Plan_stub
  package.loaded["runtime.recipes"] = Recipes_stub
  package.loaded["runtime.worker"] = Worker_stub
  package.loaded["scripts.alerts"] = Alerts_stub
  package.loaded["runtime.mainframe"] = nil
end

local Mainframe

local function make_worker(opts)
  opts = opts or {}
  return {
    entity = { valid = opts.valid ~= false, _plan_fail = opts.plan_fail },
    _idle = opts.idle,
    _accept = opts.accept,
    blocked_item = opts.blocked_item,
    blocked_tick = opts.blocked_tick,
  }
end

local function make_frame(opts)
  opts = opts or {}
  return {
    key = opts.key or "k",
    force_index = opts.force_index or 1,
    surface_index = opts.surface_index or 1,
    network = opts.network or { valid = true },
    workshops = opts.workshops or {},
    next_cycle_tick = opts.next_cycle_tick or 0,
    revision = opts.revision or 0,
  }
end

describe("mainframe", function()
  before_each(function()
    helpers.install_globals()
    reset_counters()
    install_stubs()
    game.forces = { [1] = { index = 1, recipes = {} } }
    game.tick = 100
    Mainframe = require("runtime.mainframe")
  end)

  after_each(function()
    package.loaded["runtime.mainframe"] = nil
  end)

  describe("start_cycle", function()
    it("returns false when a cycle is already running", function()
      local frame = make_frame()
      frame.cycle = { stage = "construction" }

      assert.is_false(Mainframe.start_cycle(frame))
      assert.are.equal(0, demand_calls.start)
    end)

    it("returns false when the network is invalid", function()
      local frame = make_frame({ network = { valid = false } })

      assert.is_false(Mainframe.start_cycle(frame))
      assert.are.equal(0, demand_calls.start)
    end)

    it("returns false when there are no idle workers and no open GUI", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = false })

      assert.is_false(Mainframe.start_cycle(frame))
      assert.are.equal(0, demand_calls.start)
    end)

    it("returns true and creates a cycle when idle workers exist", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true })

      local ok = Mainframe.start_cycle(frame)

      assert.is_true(ok)
      assert.is_not_nil(frame.cycle)
      assert.are.equal(1, demand_calls.start)
      assert.are.equal("k", frame.cycle.frame_key)
      assert.are.equal(1, circuits_calls.effective_controls)
    end)

    it("starts a cycle when no idle workers but a GUI is open for the frame", function()
      local frame = make_frame({ key = "open-key", workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = false })
      storage_root.open_guis = { ["player-1"] = "open-key" }

      local ok = Mainframe.start_cycle(frame)

      assert.is_true(ok)
      assert.is_not_nil(frame.cycle)
      assert.are.equal(1, demand_calls.start)
    end)

    it("does not start when the open GUI is for a different frame", function()
      local frame = make_frame({ key = "this-key", workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = false })
      storage_root.open_guis = { ["player-1"] = "other-key" }

      assert.is_false(Mainframe.start_cycle(frame))
      assert.are.equal(0, demand_calls.start)
    end)

    it("invokes Demand.start once with the frame", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true })
      Mainframe.start_cycle(frame)
      assert.are.equal(1, demand_calls.start)
    end)
  end)

  describe("process_frame", function()
    it("runs a cycle step when a cycle exists and step returns false", function()
      local frame = make_frame()
      frame.cycle = { _step_done = false }

      Mainframe.process_frame(frame)

      assert.are.equal(1, demand_calls.step)
      assert.is_not_nil(frame.cycle)
      assert.are.equal(0, demand_calls.finalize)
    end)

    it("finishes the cycle when step returns true", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true })
      frame.cycle = {
        _step_done = true, _shortages = {}, _supply = {},
        controls = { product_limit = 3, excluded_items = {} },
      }

      Mainframe.process_frame(frame)

      assert.are.equal(1, demand_calls.step)
      assert.are.equal(1, demand_calls.finalize)
      assert.is_nil(frame.cycle)
    end)

    it("starts a new cycle when due and no cycle is running", function()
      local frame = make_frame({ next_cycle_tick = 0, workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true })

      Mainframe.process_frame(frame)

      assert.are.equal(1, demand_calls.start)
      assert.is_not_nil(frame.cycle)
      assert.are.equal(game.tick + 600, frame.next_cycle_tick)
    end)

    it("does not start a cycle before it is due", function()
      local frame = make_frame({ next_cycle_tick = 500, workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true })
      game.tick = 100

      Mainframe.process_frame(frame)

      assert.are.equal(0, demand_calls.start)
      assert.is_nil(frame.cycle)
      assert.are.equal(500, frame.next_cycle_tick)
    end)

    it("does not advance next_cycle_tick when stepping an existing cycle", function()
      local frame = make_frame({ next_cycle_tick = 999, workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true })
      frame.cycle = { _step_done = false }

      Mainframe.process_frame(frame)

      assert.are.equal(999, frame.next_cycle_tick)
      assert.are.equal(0, demand_calls.start)
    end)
  end)

  describe("finish_cycle (via process_frame)", function()
    it("dispatches idle workers to craftable targets", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true, accept = true })
      frame.cycle = {
        _step_done = true,
        _shortages = {
          { key = "iron-plate|normal", name = "iron-plate", quality = "normal", missing = 5 },
        },
        _supply = {},
        controls = { product_limit = 3, excluded_items = {} },
      }

      Mainframe.process_frame(frame)

      assert.are.equal(1, plan_calls.ballpark_batch)
      assert.are.equal(1, worker_calls.assign)
      assert.is_nil(frame.cycle)
      assert.are.equal(1, frame.revision)
      assert.is_not_nil(frame.last_analysis)
      assert.are.equal(1, frame.last_analysis.assigned_count)
      assert.are.equal(1, frame.last_analysis.idle_count)
    end)

    it("does not assign when the worker is blocked on the target item", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({
        idle = true, accept = true,
        blocked_item = "iron-plate", blocked_tick = game.tick,
      })
      frame.cycle = {
        _step_done = true,
        _shortages = {
          { key = "iron-plate|normal", name = "iron-plate", quality = "normal", missing = 5 },
        },
        _supply = {},
        controls = { product_limit = 3, excluded_items = {} },
      }

      Mainframe.process_frame(frame)

      assert.are.equal(0, plan_calls.ballpark_batch)
      assert.are.equal(0, worker_calls.assign)
    end)

    it("alerts when a target has no feasible plan", function()
      local frame = make_frame({ workshops = { 1 } })
      storage_root.workers[1] = make_worker({ idle = true, accept = true, plan_fail = true })
      frame.cycle = {
        _step_done = true,
        _shortages = {
          { key = "iron-plate|normal", name = "iron-plate", quality = "normal", missing = 5 },
        },
        _supply = {},
        controls = { product_limit = 3, excluded_items = {} },
      }

      Mainframe.process_frame(frame)

      assert.are.equal(1, plan_calls.ballpark_batch)
      assert.are.equal(0, worker_calls.assign)
      assert.are.equal(1, alerts_calls.alert_blocked_item)
    end)

    it("does nothing when the cycle failed", function()
      local frame = make_frame({ workshops = { 1 }, revision = 2 })
      storage_root.workers[1] = make_worker({ idle = true })
      frame.cycle = { _step_done = true, failed = true, controls = {} }

      Mainframe.process_frame(frame)

      assert.are.equal(0, demand_calls.finalize)
      assert.are.equal(2, frame.revision)
    end)

    it("records request_count and worker counts in last_analysis", function()
      local frame = make_frame({ workshops = { 1, 2 } })
      storage_root.workers[1] = make_worker({ idle = true, accept = true })
      storage_root.workers[2] = make_worker({ idle = false })
      frame.cycle = {
        _step_done = true,
        request_count = 7,
        _shortages = {},
        _supply = {},
        controls = { product_limit = 3, excluded_items = {} },
      }

      Mainframe.process_frame(frame)

      assert.are.equal(7, frame.last_analysis.request_count)
      assert.are.equal(2, frame.last_analysis.worker_count)
      assert.are.equal(1, frame.last_analysis.idle_count)
    end)
  end)

  describe("process_all", function()
    it("processes every mainframe in storage", function()
      local frame_a = make_frame({ key = "a" })
      local frame_b = make_frame({ key = "b" })
      frame_a.cycle = { _step_done = false }
      frame_b.cycle = { _step_done = false }
      storage_root.mainframes = { a = frame_a, b = frame_b }

      Mainframe.process_all()

      assert.are.equal(2, demand_calls.step)
    end)

    it("starts cycles for due frames without one", function()
      local frame_a = make_frame({ key = "a", next_cycle_tick = 0, workshops = { 1 } })
      local frame_b = make_frame({ key = "b", next_cycle_tick = 0, workshops = { 2 } })
      storage_root.workers[1] = make_worker({ idle = true })
      storage_root.workers[2] = make_worker({ idle = true })
      storage_root.mainframes = { a = frame_a, b = frame_b }

      Mainframe.process_all()

      assert.are.equal(2, demand_calls.start)
      assert.is_not_nil(frame_a.cycle)
      assert.is_not_nil(frame_b.cycle)
    end)

    it("is a no-op when storage has no mainframes", function()
      storage_root.mainframes = {}
      Mainframe.process_all()
      assert.are.equal(0, demand_calls.step)
      assert.are.equal(0, demand_calls.start)
    end)
  end)
end)
