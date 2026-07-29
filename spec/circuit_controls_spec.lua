local helpers = require("spec.helpers")

helpers.install_globals()
helpers.install_workshop_stubs()

-- Additional stubs specific to circuit-controls tests.
local Network = {
  get_requester_point = function() return nil end,
  get_item_count_from_inventory = function() return 0 end,
  targeted_delivery_count = function() return 0 end
}
package.loaded["scripts.network"] = Network

local Construction = {
  reserve_construction_output = function() end
}
package.loaded["scripts.construction"] = Construction

local Planner = {
  build_candidate_plan = function() return nil, {reason = "test"} end,
  apply_supply_use = function() end
}
package.loaded["scripts.planner"] = Planner

local Storage = {
  preflight_replans_remaining = 0
}
package.loaded["scripts.storage"] = Storage

local Workshop = require("scripts.workshop")
local C = require("scripts.constants")

describe("read_workshop_circuit_controls", function()
  local function make_entity(signals)
    return {
      valid = true,
      name = "logistic-nexus-workshop",
      unit_number = 1,
      get_signals = function()
        return signals or {}
      end
    }
  end

  it("returns excluded_items table with item signals excluded", function()
    local entity = make_entity({
      {
        signal = {type = "item", name = "solar-panel"},
        count = 1
      },
      {
        signal = {type = "item", name = "iron-plate"},
        count = 5
      }
    })

    local controls = Workshop.read_workshop_circuit_controls(entity)

    assert.is_true(controls.excluded_items["solar-panel"])
    assert.is_true(controls.excluded_items["iron-plate"])
    assert.is_nil(controls.excluded_items["copper-plate"])
  end)

  it("returns default product_limit when no signal-P is present", function()
    local entity = make_entity({})

    local controls = Workshop.read_workshop_circuit_controls(entity)

    assert.are.equal(C.DEFAULT_PRODUCT_LIMIT, controls.product_limit)
  end)

  it("sets product_limit from signal-P", function()
    local entity = make_entity({
      {
        signal = {type = "virtual", name = "signal-P"},
        count = 5
      }
    })

    local controls = Workshop.read_workshop_circuit_controls(entity)

    assert.are.equal(5, controls.product_limit)
  end)

  it("ignores zero and negative signals", function()
    local entity = make_entity({
      {
        signal = {type = "item", name = "solar-panel"},
        count = 0
      },
      {
        signal = {type = "item", name = "iron-plate"},
        count = -3
      }
    })

    local controls = Workshop.read_workshop_circuit_controls(entity)

    assert.is_nil(controls.excluded_items["solar-panel"])
    assert.is_nil(controls.excluded_items["iron-plate"])
  end)

  it("returns safe defaults when entity is invalid", function()
    local entity = {valid = false}

    local controls = Workshop.read_workshop_circuit_controls(entity)

    assert.are.same({}, controls.excluded_items)
    assert.are.equal(C.DEFAULT_PRODUCT_LIMIT, controls.product_limit)
  end)
end)

describe("choose_independent_job respects circuit exclusion", function()
  -- This test exercises the real integration: an item excluded by circuit
  -- signal must be skipped by choose_independent_job. Before the fix, the
  -- function read controls.excludedItems (camelCase, always nil) instead of
  -- controls.excluded_items (snake_case), so excluded items were never skipped.

  local Brain = require("scripts.brain")
  local Planner = require("scripts.planner")

  local function make_workshop_data(excluded_item)
    local entity = {
      valid = true,
      name = "logistic-nexus-workshop",
      unit_number = 1,
      get_signals = function()
        if not excluded_item then return {} end
        return {
          {
            signal = {type = "item", name = excluded_item},
            count = 1
          }
        }
      end
    }
    return {
      entity = entity,
      companions = {requester = {valid = true}},
      assignment = nil,
      job_queue = {}
    }
  end

  local function make_candidate(name)
    return {
      key = name .. "|normal",
      shortage = {name = name, quality = "normal"},
      product_amount = 1,
      remaining_units = 5,
      machine_count = 0,
      blocked_reason = nil
    }
  end

  it("skips candidates whose item is excluded by circuit signal", function()
    local workshop_data = make_workshop_data("solar-panel")
    local brain = {recipe_choices = {}, raw_supply_counts = {}}
    local network = {valid = true, force = {name = "player"}}

    local candidates = {
      make_candidate("solar-panel"),
      make_candidate("iron-plate")
    }

    -- Planner returns a plan for any candidate it's asked about.
    -- If solar-panel is correctly excluded, the planner will only be
    -- called for iron-plate, and we'll get a non-nil result.
    local call_count = 0
    Planner.build_candidate_plan = function(_, _, _, candidate, _)
      call_count = call_count + 1
      return {
        target_item = candidate.shortage.name,
        target_quality = "normal",
        target_recipe = candidate.shortage.name,
        product_amount = 1,
        requests = {},
        steps = {},
        network_used = {},
        plan_name = candidate.shortage.name,
        plan_quality = "normal",
        plan_priority = 1,
        construction_requested = 0
      }, nil
    end

    local plan, candidate = Brain.choose_independent_job(
      brain, workshop_data, network, candidates, {}
    )

    -- Should have skipped solar-panel and planned iron-plate instead
    assert.is_not_nil(plan)
    assert.are.equal("iron-plate", candidate.shortage.name)
    assert.are.equal(1, call_count) -- only called once (for iron-plate)
  end)

  it("returns nil when all candidates are excluded", function()
    local workshop_data = make_workshop_data("solar-panel")
    local brain = {recipe_choices = {}, raw_supply_counts = {}}
    local network = {valid = true, force = {name = "player"}}

    local candidates = {
      make_candidate("solar-panel"),
      make_candidate("solar-panel")
    }

    Planner.build_candidate_plan = function()
      return {requests = {}, steps = {}, network_used = {}}, nil
    end

    local plan = Brain.choose_independent_job(
      brain, workshop_data, network, candidates, {}
    )

    assert.is_nil(plan)
  end)
end)

describe("read_workshop_circuit_controls: excluded subgroups (RC-3)", function()
  -- Factorio 2.0 circuit networks cannot carry item-subgroup signals
  -- (SignalIDType only supports item, fluid, virtual, recipe, entity,
  -- space-location, asteroid-chunk, quality). The mod's startup setting
  -- 'logistic-nexus-excluded-categories' was defined in settings.lua but
  -- never implemented — it's dead code. This test verifies the setting
  -- is parsed and merged into excluded_items.

  local WorkshopCircuit = require("scripts.workshop_circuit")

  local function make_entity(signals)
    return {
      valid = true,
      name = "logistic-nexus-workshop",
      unit_number = 1,
      get_signals = function()
        return signals or {}
      end
    }
  end

  before_each(function()
    _G.prototypes = _G.prototypes or {}
    _G.prototypes.item = _G.prototypes.item or {}
    _G.prototypes["item-group"] = _G.prototypes["item-group"] or {}
    _G.prototypes["item-subgroup"] = _G.prototypes["item-subgroup"] or {}
  end)

  after_each(function()
    _G.settings = nil
  end)

  it("excludes all items in a subgroup listed in the startup setting", function()
    -- Simulate: subgroup 'intermediate-products' contains iron-plate and copper-plate
    _G.prototypes["item-subgroup"]["intermediate-products"] = {
      name = "intermediate-products",
      group = {name = "intermediate-products"}
    }
    _G.prototypes.item["iron-plate"] = {
      name = "iron-plate",
      type = "item",
      subgroup = {name = "intermediate-products"}
    }
    _G.prototypes.item["copper-plate"] = {
      name = "copper-plate",
      type = "item",
      subgroup = {name = "intermediate-products"}
    }
    _G.prototypes.item["iron-ore"] = {
      name = "iron-ore",
      type = "item",
      subgroup = {name = "raw-material"}
    }

    _G.settings = {
      startup = {
        ["logistic-nexus-excluded-categories"] = {
          value = "intermediate-products"
        }
      }
    }

    local controls = WorkshopCircuit.read_workshop_circuit_controls(make_entity())

    assert.is_true(controls.excluded_items["iron-plate"],
      "iron-plate should be excluded (in blocked subgroup)")
    assert.is_true(controls.excluded_items["copper-plate"],
      "copper-plate should be excluded (in blocked subgroup)")
    assert.is_nil(controls.excluded_items["iron-ore"],
      "iron-ore should NOT be excluded (different subgroup)")
  end)

  it("supports multiple comma-separated subgroups", function()
    _G.prototypes["item-subgroup"]["intermediate-products"] = {
      name = "intermediate-products",
      group = {name = "intermediate-products"}
    }
    _G.prototypes["item-subgroup"]["raw-material"] = {
      name = "raw-material",
      group = {name = "raw-material"}
    }
    _G.prototypes.item["iron-plate"] = {
      name = "iron-plate",
      type = "item",
      subgroup = {name = "intermediate-products"}
    }
    _G.prototypes.item["iron-ore"] = {
      name = "iron-ore",
      type = "item",
      subgroup = {name = "raw-material"}
    }
    _G.prototypes.item["coal"] = {
      name = "coal",
      type = "item",
      subgroup = {name = "other"}
    }

    _G.settings = {
      startup = {
        ["logistic-nexus-excluded-categories"] = {
          value = "intermediate-products, raw-material"
        }
      }
    }

    local controls = WorkshopCircuit.read_workshop_circuit_controls(make_entity())

    assert.is_true(controls.excluded_items["iron-plate"])
    assert.is_true(controls.excluded_items["iron-ore"])
    assert.is_nil(controls.excluded_items["coal"])
  end)

  it("merges subgroup exclusions with circuit signal exclusions", function()
    _G.prototypes["item-subgroup"]["intermediate-products"] = {
      name = "intermediate-products",
      group = {name = "intermediate-products"}
    }
    _G.prototypes.item["iron-plate"] = {
      name = "iron-plate",
      type = "item",
      subgroup = {name = "intermediate-products"}
    }
    _G.prototypes.item["copper-plate"] = {
      name = "copper-plate",
      type = "item",
      subgroup = {name = "other"}
    }

    _G.settings = {
      startup = {
        ["logistic-nexus-excluded-categories"] = {
          value = "intermediate-products"
        }
      }
    }

    -- Circuit signal also blocks copper-plate directly
    local entity = make_entity({
      {
        signal = {type = "item", name = "copper-plate"},
        count = 1
      }
    })

    local controls = WorkshopCircuit.read_workshop_circuit_controls(entity)

    assert.is_true(controls.excluded_items["iron-plate"],
      "iron-plate excluded via subgroup setting")
    assert.is_true(controls.excluded_items["copper-plate"],
      "copper-plate excluded via circuit signal")
  end)

  it("handles empty setting gracefully", function()
    _G.settings = {
      startup = {
        ["logistic-nexus-excluded-categories"] = {
          value = ""
        }
      }
    }

    local controls = WorkshopCircuit.read_workshop_circuit_controls(make_entity())

    assert.are.same({}, controls.excluded_items)
  end)
end)
