local helpers = require("spec.helpers")

helpers.install_globals()

-- Controllable network state, mutated per-test.
local network_state = {
  supply = {}, owner_counts = {}, delivery_counts = {},
  in_area = true, internal = {},
}

local network_stub = {
  supply_snapshot = function() return network_state.supply end,
  is_internal_owner = function(owner)
    return network_state.internal[owner] == true
  end,
  owner_counts = function() return network_state.owner_counts end,
  delivery_counts = function() return network_state.delivery_counts end,
  position_in_construction_area = function() return network_state.in_area end,
}

local Demand

describe("demand", function()
  before_each(function()
    helpers.install_globals()
    storage.logistic_nexus_v3 = { upgrades = {} }
    network_state.supply = {}
    network_state.owner_counts = {}
    network_state.delivery_counts = {}
    network_state.in_area = true
    network_state.internal = {}
    package.loaded["runtime.network"] = network_stub
    package.loaded["runtime.demand"] = nil
    Demand = require("runtime.demand")
  end)

  after_each(function()
    package.loaded["runtime.network"] = nil
    package.loaded["runtime.demand"] = nil
  end)

  describe("start", function()
    it("collects requester shortages and snapshots supply", function()
      network_state.supply = { ["iron-ore|normal"] = 10 }
      local frame = {
        key = "k",
        surface_index = 1,
        network = {
          valid = true,
          force = "player",
          requester_points = {
            { valid = true, enabled = true, owner = {},
              filters = { { name = "iron-plate", count = 5 } } }
          },
          cells = {}
        }
      }
      local controls = { priorities = {}, filters = {}, product_limit = 3 }

      local cycle = Demand.start(frame, controls, {})

      assert.are.equal("k", cycle.frame_key)
      assert.are.equal(1, cycle.surface_index)
      assert.are.equal(10, cycle.supply["iron-ore|normal"])
      assert.are.equal(5, cycle.requested["iron-plate|normal"])
      assert.are.equal(1, cycle.request_count)
      assert.are.equal("construction", cycle.stage)
      assert.are.equal(1, cycle.block_index)
    end)

    it("subtracts present and incoming from requester demand", function()
      network_state.owner_counts = { ["iron-plate|normal"] = 2 }
      network_state.delivery_counts = { ["iron-plate|normal"] = 1 }
      local frame = {
        key = "k", surface_index = 1,
        network = {
          valid = true, force = "player",
          requester_points = {
            { valid = true, owner = {},
              filters = { { name = "iron-plate", count = 5 } } }
          },
          cells = {}
        }
      }
      local cycle = Demand.start(frame, { priorities = {}, filters = {} }, {})
      -- 5 requested - 2 present - 1 incoming = 2 missing
      assert.are.equal(2, cycle.requested["iron-plate|normal"])
    end)

    it("skips internal owners", function()
      local internal_owner = { name = "logistic-nexus-requester" }
      network_state.internal[internal_owner] = true
      local frame = {
        key = "k", surface_index = 1,
        network = {
          valid = true, force = "player",
          requester_points = {
            { valid = true, owner = internal_owner,
              filters = { { name = "iron-plate", count = 5 } } }
          },
          cells = {}
        }
      }
      local cycle = Demand.start(frame, { priorities = {}, filters = {} }, {})
      assert.is_nil(cycle.requested["iron-plate|normal"])
      assert.are.equal(0, cycle.request_count)
    end)

    it("computes scan blocks from network cells", function()
      local frame = {
        key = "k", surface_index = 1,
        network = {
          valid = true, force = "player",
          requester_points = {},
          cells = {
            { valid = true, transmitting = true, construction_radius = 0,
              owner = { valid = true, position = { x = 0, y = 0 } } }
          }
        }
      }
      local cycle = Demand.start(frame, { priorities = {}, filters = {} }, {})
      assert.are.equal(1, #cycle.blocks)
    end)
  end)

  describe("step", function()
    local function make_cycle(blocks)
      return {
        stage = "construction",
        surface_index = 1,
        network = { valid = true, force = "player" },
        requested = {},
        request_count = 0,
        seen = {},
        blocks = blocks or { {{0, 0}, {128, 128}} },
        block_index = 1,
      }
    end

    it("scans item-request-proxy entities and adds their requests", function()
      local scanned_area
      game.surfaces[1] = {
        find_entities_filtered = function(opts)
          scanned_area = opts.area
          return {
            { valid = true, type = "item-request-proxy", unit_number = 1,
              position = { x = 0, y = 0 },
              item_requests = { { name = "iron-plate", count = 3, quality = "normal" } } }
          }
        end
      }
      local cycle = make_cycle()

      local done = Demand.step(cycle, 1)

      assert.is_true(done)
      assert.are.equal("complete", cycle.stage)
      assert.are.equal(3, cycle.requested["iron-plate|normal"])
      assert.are.same({{0, 0}, {128, 128}}, scanned_area)
    end)

    it("scans ghost entities via ghost_prototype items", function()
      game.surfaces[1] = {
        find_entities_filtered = function()
          return {
            { valid = true, type = "entity-ghost", unit_number = 2,
              position = { x = 5, y = 5 }, quality = "normal",
              is_registered_for_construction = function() return true end,
              ghost_prototype = { items_to_place_this = { { name = "iron-plate", count = 2 } } } }
          }
        end
      }
      local cycle = make_cycle()

      Demand.step(cycle, 1)

      assert.are.equal(2, cycle.requested["iron-plate|normal"])
    end)

    it("returns false when budget exhausted before blocks complete", function()
      local call_count = 0
      game.surfaces[1] = {
        find_entities_filtered = function()
          call_count = call_count + 1
          return {}
        end
      }
      local cycle = make_cycle({ {{0,0},{128,128}}, {{128,0},{256,128}} })

      local done = Demand.step(cycle, 1)

      assert.is_false(done)
      assert.are.equal("construction", cycle.stage)
      assert.are.equal(2, cycle.block_index)
    end)

    it("skips entities outside the construction area", function()
      network_state.in_area = false
      game.surfaces[1] = {
        find_entities_filtered = function()
          return {
            { valid = true, type = "item-request-proxy", unit_number = 1,
              position = { x = 999, y = 999 },
              item_requests = { { name = "iron-plate", count = 3, quality = "normal" } } }
          }
        end
      }
      local cycle = make_cycle()

      Demand.step(cycle, 1)

      assert.is_nil(cycle.requested["iron-plate|normal"])
    end)

    it("marks cycle failed when surface is missing", function()
      local cycle = make_cycle()
      cycle.surface_index = 99
      local done = Demand.step(cycle, 1)
      assert.is_true(done)
      assert.is_true(cycle.failed)
    end)
  end)

  describe("finalize", function()
    local function make_cycle(requested, supply, active_outputs, controls)
      return {
        requested = requested or {},
        supply = supply or {},
        active_outputs = active_outputs or {},
        controls = controls or { priorities = {}, filters = {} },
      }
    end

    it("computes missing from requested, supply, and active outputs", function()
      local cycle = make_cycle(
        { ["iron-plate|normal"] = 5 },
        { ["iron-plate|normal"] = 3 },
        { ["iron-plate|normal"] = 1 }
      )
      local shortages, supply = Demand.finalize(cycle)
      assert.are.equal(1, #shortages)
      local s = shortages[1]
      assert.are.equal("iron-plate|normal", s.key)
      assert.are.equal("iron-plate", s.name)
      assert.are.equal("normal", s.quality)
      assert.are.equal(5, s.target)
      assert.are.equal(3, s.contents)
      assert.are.equal(1, s.active)
      assert.are.equal(1, s.missing) -- 5 - 3 stock - 1 active
      assert.are.equal(0, supply["iron-plate|normal"])
    end)

    it("omits items fully covered by supply", function()
      local cycle = make_cycle(
        { ["iron-plate|normal"] = 5 },
        { ["iron-plate|normal"] = 5 }
      )
      local shortages = Demand.finalize(cycle)
      assert.are.equal(0, #shortages)
    end)

    it("sorts by mall_priority first", function()
      local cycle = make_cycle({
        ["logistic-nexus-workshop|normal"] = 1,
        ["iron-plate|normal"] = 1,
      })
      local shortages = Demand.finalize(cycle)
      assert.are.equal("logistic-nexus-workshop", shortages[1].name)
      assert.is_true(shortages[1].mall_priority)
      assert.are.equal("iron-plate", shortages[2].name)
      assert.is_false(shortages[2].mall_priority)
    end)

    it("sorts by manual_priority descending", function()
      local cycle = make_cycle(
        { ["a|normal"] = 1, ["b|normal"] = 1 },
        {}, {},
        { priorities = { ["b|normal"] = 5, ["a|normal"] = 1 }, filters = {} }
      )
      local shortages = Demand.finalize(cycle)
      assert.are.equal("b", shortages[1].name)
      assert.are.equal(5, shortages[1].manual_priority)
      assert.are.equal("a", shortages[2].name)
    end)

    it("sorts by missing descending when priority equal", function()
      local cycle = make_cycle({ ["a|normal"] = 2, ["b|normal"] = 5 })
      local shortages = Demand.finalize(cycle)
      assert.are.equal("b", shortages[1].name)
      assert.are.equal("a", shortages[2].name)
    end)

    it("sorts by name ascending when priority and missing equal", function()
      local cycle = make_cycle({
        ["c|normal"] = 1, ["a|normal"] = 1, ["b|normal"] = 1,
      })
      local shortages = Demand.finalize(cycle)
      assert.are.equal("a", shortages[1].name)
      assert.are.equal("b", shortages[2].name)
      assert.are.equal("c", shortages[3].name)
    end)

    it("sorts by quality ascending as final tiebreaker", function()
      local cycle = make_cycle({
        ["iron-plate|legendary"] = 1, ["iron-plate|normal"] = 1,
      })
      local shortages = Demand.finalize(cycle)
      -- Alphabetical: "legendary" < "normal"
      assert.are.equal("legendary", shortages[1].quality)
      assert.are.equal("normal", shortages[2].quality)
    end)

    it("records filtered flag from controls", function()
      local cycle = make_cycle(
        { ["iron-plate|normal"] = 1 },
        {}, {},
        { priorities = {}, filters = { ["iron-plate|normal"] = true } }
      )
      local shortages = Demand.finalize(cycle)
      assert.are.equal(1, #shortages)
      assert.is_true(shortages[1].filtered)
    end)
  end)
end)
