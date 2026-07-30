local helpers = require("spec.helpers")

helpers.install_globals()

local C = require("scripts.constants")
local Util = require("scripts.util")
local Circuits = require("scripts.circuits")

local function signal(name, count, quality)
  return {signal = {type = "item", name = name, quality = quality or "normal"}, count = count}
end

local function product_signal(count)
  return {signal = {type = "virtual", name = "signal-P"}, count = count}
end

-- A workshop entity whose get_signals returns per-connector tables.
local function make_workshop(red, green)
  local signals = {
    [defines.wire_connector_id.circuit_red] = red or {},
    [defines.wire_connector_id.circuit_green] = green or {},
  }
  return {
    valid = true,
    get_signals = function(connector_id) return signals[connector_id] end,
    _signals = signals,
  }
end

-- Registers workshops under storage.workshops keyed by unit_number, matching
-- the flat alias the runtime maintains.
local function stage(workshops)
  storage.workshops = {}
  local unit_numbers = {}
  for _, workshop in ipairs(workshops) do
    local un = workshop.unit_number or (#storage.workshops + 1)
    workshop.unit_number = un
    storage.workshops[un] = {entity = workshop}
    unit_numbers[#unit_numbers + 1] = un
  end
  return unit_numbers
end

describe("circuits", function()
  describe("aggregate", function()
    it("reads positive item values as priorities", function()
      local un = stage({make_workshop({signal("iron-plate", 5)})})
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.are.equal(5, agg.priorities[Util.item_key("iron-plate", "normal")])
      assert.is_nil(next(agg.filters))
    end)

    it("sums priorities across workshops taking the max per wire", function()
      local un = stage({
        make_workshop({signal("iron-plate", 5)}, {signal("iron-plate", 3)}),
        make_workshop({signal("iron-plate", 2)}),
      })
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      -- workshop 1 contributes max(5,3)=5, workshop 2 contributes 2
      assert.are.equal(7, agg.priorities[Util.item_key("iron-plate", "normal")])
    end)

    it("reads negative values as filters regardless of the other wire", function()
      local un = stage({
        make_workshop({signal("iron-plate", -1)}, {signal("iron-plate", 4)}),
      })
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.is_true(agg.filters[Util.item_key("iron-plate", "normal")])
      assert.is_nil(agg.priorities[Util.item_key("iron-plate", "normal")])
    end)

    it("treats a negative green value as a filter", function()
      local un = stage({make_workshop({signal("copper-plate", 2)}, {signal("copper-plate", -1)})})
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.is_true(agg.filters[Util.item_key("copper-plate", "normal")])
    end)

    it("sums signal-P across workshops using the max per wire", function()
      local un = stage({
        make_workshop({product_signal(10)}, {product_signal(4)}),
        make_workshop({product_signal(20)}),
      })
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      -- max(10,4)=10 + 20 = 30
      assert.are.equal(30, agg.product_limit)
    end)

    it("ignores negative product_limit contributions", function()
      local un = stage({make_workshop({product_signal(-5)})})
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.are.equal(0, agg.product_limit)
    end)

    it("clamps product_limit to MAX_CIRCUIT_PRODUCT_LIMIT", function()
      local un = stage({make_workshop({product_signal(C.MAX_CIRCUIT_PRODUCT_LIMIT + 50)})})
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.are.equal(C.MAX_CIRCUIT_PRODUCT_LIMIT, agg.product_limit)
    end)

    it("keys items by quality", function()
      local un = stage({make_workshop({signal("iron-plate", 3, "legendary")})})
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.are.equal(3, agg.priorities[Util.item_key("iron-plate", "legendary")])
    end)

    it("skips invalid workshops", function()
      local workshop = make_workshop({})
      workshop.valid = false
      local un = stage({workshop})
      local controller = {workshops = un}

      local agg = Circuits.aggregate(controller)

      assert.is_nil(next(agg.priorities))
      assert.are.equal(0, agg.product_limit)
    end)

    it("returns empty aggregate for a controller with no workshops", function()
      local agg = Circuits.aggregate({})
      assert.is_nil(next(agg.priorities))
      assert.is_nil(next(agg.filters))
      assert.are.equal(0, agg.product_limit)
    end)
  end)

  describe("effective_controls", function()
    it("uses circuit priorities when use_circuit_priorities is true", function()
      local un = stage({make_workshop({signal("iron-plate", 5)})})
      local controller = {
        workshops = un,
        use_circuit_priorities = true,
        priorities = {["copper-plate|normal"] = 9},
        filters = {},
        product_limit = 1,
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(5, controls.priorities[Util.item_key("iron-plate", "normal")])
      assert.is_nil(controls.priorities["copper-plate|normal"])
    end)

    it("falls back to manual priorities when use_circuit_priorities is false", function()
      local un = stage({make_workshop({signal("iron-plate", 5)})})
      local controller = {
        workshops = un,
        use_circuit_priorities = false,
        priorities = {["copper-plate|normal"] = 9},
        filters = {},
        product_limit = 1,
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(9, controls.priorities["copper-plate|normal"])
      assert.is_nil(controls.priorities[Util.item_key("iron-plate", "normal")])
    end)

    it("uses circuit filters when use_circuit_filters is true", function()
      local un = stage({make_workshop({signal("iron-plate", -1)})})
      local controller = {
        workshops = un,
        use_circuit_filters = true,
        filters = {},
        priorities = {},
        product_limit = 1,
      }

      local controls = Circuits.effective_controls(controller)

      assert.is_true(controls.filters[Util.item_key("iron-plate", "normal")])
    end)

    it("uses circuit product_limit when use_circuit_product_limit is true", function()
      local un = stage({make_workshop({product_signal(42)})})
      local controller = {
        workshops = un,
        use_circuit_product_limit = true,
        product_limit = 1,
        priorities = {}, filters = {},
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(42, controls.product_limit)
    end)

    it("uses manual product_limit when use_circuit_product_limit is false", function()
      local un = stage({make_workshop({product_signal(42)})})
      local controller = {
        workshops = un,
        use_circuit_product_limit = false,
        product_limit = 7,
        priorities = {}, filters = {},
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(7, controls.product_limit)
    end)

    it("falls back to DEFAULT_PRODUCT_LIMIT when product_limit is non-positive", function()
      local controller = {
        use_circuit_product_limit = false,
        product_limit = 0,
        priorities = {}, filters = {},
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(C.DEFAULT_PRODUCT_LIMIT, controls.product_limit)
    end)

    it("clamps product_limit to MAX_CIRCUIT_PRODUCT_LIMIT and floors it", function()
      local controller = {
        use_circuit_product_limit = false,
        product_limit = 150.7,
        priorities = {}, filters = {},
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(C.MAX_CIRCUIT_PRODUCT_LIMIT, controls.product_limit)
    end)

    it("replaces a non-positive product_limit with the default", function()
      local controller = {
        use_circuit_product_limit = false,
        product_limit = -3,
        priorities = {}, filters = {},
      }

      local controls = Circuits.effective_controls(controller)

      -- the <= 0 guard substitutes DEFAULT_PRODUCT_LIMIT before the floor/clamp
      assert.are.equal(C.DEFAULT_PRODUCT_LIMIT, controls.product_limit)
    end)

    it("floors a fractional product_limit down to an integer", function()
      local controller = {
        use_circuit_product_limit = false,
        product_limit = 5.9,
        priorities = {}, filters = {},
      }

      local controls = Circuits.effective_controls(controller)

      assert.are.equal(5, controls.product_limit)
    end)

    it("attaches the raw circuit aggregate as controls.circuit", function()
      local un = stage({make_workshop({signal("iron-plate", 5)})})
      local controller = {workshops = un, priorities = {}, filters = {}, product_limit = 1}

      local controls = Circuits.effective_controls(controller)

      assert.is_not_nil(controls.circuit)
      assert.are.equal(5, controls.circuit.priorities[Util.item_key("iron-plate", "normal")])
    end)
  end)
end)
