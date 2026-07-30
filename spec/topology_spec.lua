local helpers = require("spec.helpers")

helpers.install_globals()

-- Load the real topology, network, and storage modules.
package.loaded["runtime.network"] = nil
package.loaded["runtime.storage"] = nil
package.loaded["runtime.topology"] = nil

local Util = require("scripts.util")
local C = require("scripts.constants")
local Storage = require("runtime.storage")
local Topology = require("runtime.topology")

local function make_network(network_id, force_index)
  return {
    valid = true,
    force = {index = force_index or 1},
    network_id = network_id or 1,
  }
end

local function make_worker(opts)
  opts = opts or {}
  local network = opts.network or make_network(opts.network_id, opts.force_index)
  local entity = {
    valid = opts.valid ~= false,
    unit_number = opts.unit_number or 1,
    force = {index = opts.force_index or 1},
    surface = {index = opts.surface_index or 1},
  }
  return {
    entity = entity,
    companions = {
      requester = {
        valid = opts.requester_valid ~= false,
        get_logistic_point = function()
          return {valid = true, logistic_network = network}
        end,
      },
    },
    mf_key = opts.mf_key,
    state = opts.state or "idle",
  }
end

local function net_key(network_id, force_index, surface_index)
  return (force_index or 1) .. "|" .. (surface_index or 1) .. "|" .. (network_id or 1)
end

describe("topology", function()
  before_each(function()
    helpers.install_globals()
    Storage.init()
  end)

  after_each(function()
    package.loaded["runtime.topology"] = nil
  end)

  describe("reconcile", function()
    it("groups workers on the same network into one frame", function()
      local root = Storage.init()
      local w1 = make_worker({unit_number = 10, network_id = 1})
      local w2 = make_worker({unit_number = 11, network_id = 1})
      root.workers[10] = w1
      root.workers[11] = w2

      local frames = Topology.reconcile()

      local key = net_key(1, 1, 1)
      local count = 0
      for _ in pairs(frames) do count = count + 1 end
      assert.are.equal(1, count)
      assert.is_not_nil(frames[key])
      assert.are.same({10, 11}, frames[key].workshops)
    end)

    it("separates workers on different networks", function()
      local root = Storage.init()
      root.workers[10] = make_worker({unit_number = 10, network_id = 1})
      root.workers[11] = make_worker({unit_number = 11, network_id = 2})

      local frames = Topology.reconcile()

      assert.is_not_nil(frames[net_key(1, 1, 1)])
      assert.is_not_nil(frames[net_key(2, 1, 1)])
    end)

    it("removes workers whose entity is invalid", function()
      local root = Storage.init()
      root.workers[10] = make_worker({unit_number = 10, valid = false})
      root.workers[11] = make_worker({unit_number = 11, network_id = 1})

      Topology.reconcile()

      assert.is_nil(root.workers[10])
      assert.is_not_nil(root.workers[11])
    end)

    it("assigns mf_key to each worker matching the frame key", function()
      local root = Storage.init()
      local w1 = make_worker({unit_number = 10, network_id = 7})
      root.workers[10] = w1

      Topology.reconcile()

      local expected = net_key(7, 1, 1)
      assert.are.equal(expected, w1.mf_key)
      assert.is_not_nil(root.mainframes[expected])
    end)

    it("clears mf_key when a worker has no network", function()
      local root = Storage.init()
      local w = make_worker({unit_number = 10, requester_valid = false, mf_key = "old"})
      root.workers[10] = w

      Topology.reconcile()

      assert.is_nil(w.mf_key)
      assert.is_nil(next(root.mainframes))
    end)

    it("preserves config from the parent frame", function()
      local root = Storage.init()
      local key = net_key(1, 1, 1)
      root.mainframes[key] = {
        key = key,
        workshops = {10},
        priorities = {["iron-plate|normal"] = 5},
        filters = {["copper-plate|normal"] = true},
        priority_slots = {[1] = "iron-plate|normal"},
        filter_slots = {[1] = "copper-plate|normal"},
        product_limit = 9,
        use_circuit_priorities = true,
        use_circuit_filters = true,
        use_circuit_product_limit = true,
        revision = 4,
      }
      local w = make_worker({unit_number = 10, network_id = 1, mf_key = key})
      root.workers[10] = w

      local frames = Topology.reconcile()

      local frame = frames[key]
      assert.are.equal(5, frame.priorities["iron-plate|normal"])
      assert.is_true(frame.filters["copper-plate|normal"])
      assert.are.equal("iron-plate|normal", frame.priority_slots[1])
      assert.are.equal("copper-plate|normal", frame.filter_slots[1])
      assert.are.equal(9, frame.product_limit)
      assert.is_true(frame.use_circuit_priorities)
      assert.is_true(frame.use_circuit_filters)
      assert.is_true(frame.use_circuit_product_limit)
      assert.are.equal(4, frame.revision)
    end)

    it("preserves cycle and last_analysis when the network key is unchanged", function()
      local root = Storage.init()
      local key = net_key(1, 1, 1)
      local analysis = {tick = 42, targets = {}}
      local cycle = {stage = "construction"}
      root.mainframes[key] = {
        key = key, workshops = {10},
        last_analysis = analysis, cycle = cycle,
        next_cycle_tick = 123,
      }
      root.workers[10] = make_worker({unit_number = 10, network_id = 1, mf_key = key})

      local frames = Topology.reconcile()

      assert.are.equal(analysis, frames[key].last_analysis)
      assert.are.equal(cycle, frames[key].cycle)
      assert.are.equal(123, frames[key].next_cycle_tick)
    end)

    it("drops cycle and last_analysis when the network key changes", function()
      local root = Storage.init()
      local old_key = "1|1|1"
      local new_key = net_key(2, 1, 1)
      root.mainframes[old_key] = {
        key = old_key, workshops = {10},
        last_analysis = {tick = 1}, cycle = {stage = "construction"},
        priorities = {["iron-plate|normal"] = 3},
      }
      root.workers[10] = make_worker({unit_number = 10, network_id = 2, mf_key = old_key})

      local frames = Topology.reconcile()

      local frame = frames[new_key]
      -- config is still inherited from the parent
      assert.are.equal(3, frame.priorities["iron-plate|normal"])
      -- but live runtime state is reset
      assert.is_nil(frame.last_analysis)
      assert.is_nil(frame.cycle)
    end)

    it("sets next_cycle_tick with a network-id-based offset when no parent tick", function()
      local root = Storage.init()
      game.tick = 0
      root.workers[10] = make_worker({unit_number = 10, network_id = 5})

      local frames = Topology.reconcile()

      local interval = root.settings.mf_cycle_ticks
      local offset = 5 % interval
      local expected = 0 + ((offset - 0) % interval)
      if expected <= 0 then expected = expected + interval end
      assert.are.equal(expected, frames[net_key(5, 1, 1)].next_cycle_tick)
      assert.is_true(frames[net_key(5, 1, 1)].next_cycle_tick > game.tick
        or frames[net_key(5, 1, 1)].next_cycle_tick == game.tick)
    end)

    it("stores the network on the frame and writes storage.controllers", function()
      local root = Storage.init()
      local network = make_network(3, 2)
      root.workers[10] = make_worker({unit_number = 10, network = network, force_index = 2})

      local frames = Topology.reconcile()

      local key = net_key(3, 2, 1)
      assert.are.equal(network, frames[key].network)
      assert.are.equal(frames, storage.controllers)
      assert.are.equal(frames, root.mainframes)
    end)

    it("sorts workshops by unit_number", function()
      local root = Storage.init()
      root.workers[30] = make_worker({unit_number = 30, network_id = 1})
      root.workers[10] = make_worker({unit_number = 10, network_id = 1})
      root.workers[20] = make_worker({unit_number = 20, network_id = 1})

      local frames = Topology.reconcile()

      assert.are.same({10, 20, 30}, frames[net_key(1, 1, 1)].workshops)
    end)

    it("records topology ticks on the root", function()
      local root = Storage.init()
      game.tick = 777
      root.workers[10] = make_worker({unit_number = 10, network_id = 1})

      Topology.reconcile()

      assert.are.equal(777, root.last_topology_tick)
      assert.are.equal(777 + root.settings.mf_cycle_ticks, root.next_topology_tick)
    end)

    it("falls back to legacy_surface_configs when no parent exists", function()
      local root = Storage.init()
      local key = net_key(1, 1, 1)
      root.legacy_surface_configs = root.legacy_surface_configs or {}
      root.legacy_surface_configs["1|1"] = {
        priorities = {["iron-plate|normal"] = 8},
        filters = {},
        priority_slots = {},
        filter_slots = {},
        product_limit = 2,
        use_circuit_priorities = false,
        use_circuit_filters = false,
        use_circuit_product_limit = false,
      }
      root.workers[10] = make_worker({unit_number = 10, network_id = 1})

      local frames = Topology.reconcile()

      assert.are.equal(8, frames[key].priorities["iron-plate|normal"])
      assert.are.equal(2, frames[key].product_limit)
    end)
  end)

  describe("mark_due", function()
    it("lowers next_cycle_tick to the current tick", function()
      local frame = {next_cycle_tick = 999}
      game.tick = 5
      Topology.mark_due(frame)
      assert.are.equal(5, frame.next_cycle_tick)
    end)

    it("clamps a nil next_cycle_tick to the current tick", function()
      local frame = {}
      game.tick = 13
      Topology.mark_due(frame)
      assert.are.equal(13, frame.next_cycle_tick)
    end)

    it("is a no-op for a nil frame", function()
      Topology.mark_due(nil)
    end)
  end)
end)
