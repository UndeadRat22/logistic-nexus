local helpers = require("spec.helpers")

helpers.install_globals()

local Circuits = require("scripts.circuits")

-- Helper to set the excluded-categories startup setting value.
local function set_excluded_setting(value)
  _G.settings = {
    startup = {
      ["logistic-nexus-excluded-categories"] = { value = value }
    }
  }
end

-- Helper to build a mock item prototype with a subgroup.
local function make_item(name, subgroup)
  return { type = "item", name = name, subgroup = subgroup }
end

describe("circuits excluded subgroups", function()
  before_each(function()
    helpers.install_globals()
    set_excluded_setting("")
    _G.prototypes = { item = {}, quality = {} }
  end)

  describe("parse_excluded_subgroups", function()
    it("parses comma-separated subgroups into a set", function()
      set_excluded_setting("raw-material,intermediates")
      local result = Circuits.parse_excluded_subgroups()
      assert.is_true(result["raw-material"])
      assert.is_true(result["intermediates"])
      assert.is_nil(result["other"])
    end)

    it("trims whitespace around subgroup names", function()
      set_excluded_setting(" raw-material , intermediates ")
      local result = Circuits.parse_excluded_subgroups()
      assert.is_true(result["raw-material"])
      assert.is_true(result["intermediates"])
      assert.is_nil(result[" raw-material "])
      assert.is_nil(result[" intermediates "])
    end)

    it("returns an empty set for a blank setting", function()
      set_excluded_setting("")
      local result = Circuits.parse_excluded_subgroups()
      assert.is_nil(next(result))
    end)

    it("ignores whitespace-only entries between commas", function()
      set_excluded_setting("raw-material, , intermediates")
      local result = Circuits.parse_excluded_subgroups()
      assert.is_true(result["raw-material"])
      assert.is_true(result["intermediates"])
      -- no empty-string key leaks in
      assert.is_nil(result[""])
    end)

    it("returns an empty set when the setting is missing", function()
      _G.settings = { startup = {} }
      local result = Circuits.parse_excluded_subgroups()
      assert.is_nil(next(result))
    end)

    it("returns an empty set when settings is nil", function()
      _G.settings = nil
      local result = Circuits.parse_excluded_subgroups()
      assert.is_nil(next(result))
    end)

    it("returns an empty set when the setting value is not a string", function()
      _G.settings = { startup = { ["logistic-nexus-excluded-categories"] = { value = 123 } } }
      local result = Circuits.parse_excluded_subgroups()
      assert.is_nil(next(result))
    end)
  end)

  describe("items_in_excluded_subgroups", function()
    it("expands subgroups into item names via prototypes.item", function()
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
          ["copper-plate"] = make_item("copper-plate", { name = "raw-material" }),
          ["transport-belt"] = make_item("transport-belt", { name = "logistics" }),
        }
      }
      local excluded = { ["raw-material"] = true }
      local items = Circuits.items_in_excluded_subgroups(excluded)
      assert.is_true(items["iron-plate"])
      assert.is_true(items["copper-plate"])
      assert.is_nil(items["transport-belt"])
    end)

    it("items NOT in excluded subgroups do not appear", function()
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
          ["steel-plate"] = make_item("steel-plate", { name = "intermediates" }),
        }
      }
      local excluded = { ["raw-material"] = true }
      local items = Circuits.items_in_excluded_subgroups(excluded)
      assert.is_true(items["iron-plate"])
      assert.is_nil(items["steel-plate"])
    end)

    it("supports subgroup given as a string instead of a table", function()
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", "raw-material"),
        }
      }
      local excluded = { ["raw-material"] = true }
      local items = Circuits.items_in_excluded_subgroups(excluded)
      assert.is_true(items["iron-plate"])
    end)

    it("skips items whose subgroup is nil", function()
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
          ["no-group-item"] = { type = "item", name = "no-group-item", subgroup = nil },
        }
      }
      local excluded = { ["raw-material"] = true }
      local items = Circuits.items_in_excluded_subgroups(excluded)
      assert.is_true(items["iron-plate"])
      assert.is_nil(items["no-group-item"])
    end)

    it("returns an empty set when excluded_subgroups is empty", function()
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
        }
      }
      local items = Circuits.items_in_excluded_subgroups({})
      assert.is_nil(next(items))
    end)

    it("returns an empty set when prototypes.item is unavailable", function()
      _G.prototypes = {}
      local items = Circuits.items_in_excluded_subgroups({ ["raw-material"] = true })
      assert.is_nil(next(items))
    end)
  end)

  describe("effective_controls subgroup exclusions", function()
    local function make_controller(filters)
      return {
        workshops = {},
        use_circuit_filters = false,
        filters = filters or {},
        use_circuit_priorities = false,
        priorities = {},
        use_circuit_product_limit = false,
        product_limit = 3,
      }
    end

    it("includes items in excluded subgroups in excluded_items", function()
      set_excluded_setting("raw-material")
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
          ["copper-plate"] = make_item("copper-plate", { name = "raw-material" }),
          ["transport-belt"] = make_item("transport-belt", { name = "logistics" }),
        }
      }
      local controls = Circuits.effective_controls(make_controller())
      assert.is_true(controls.excluded_items["iron-plate"])
      assert.is_true(controls.excluded_items["copper-plate"])
      assert.is_nil(controls.excluded_items["transport-belt"])
    end)

    it("merges circuit filter exclusions with subgroup exclusions", function()
      set_excluded_setting("raw-material")
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
        }
      }
      local controls = Circuits.effective_controls(
        make_controller({ ["steel-plate|normal"] = true })
      )
      assert.is_true(controls.excluded_items["iron-plate"])
      assert.is_true(controls.excluded_items["steel-plate"])
    end)

    it("uses circuit filters when use_circuit_filters is true", function()
      set_excluded_setting("")
      local controller = make_controller()
      controller.use_circuit_filters = true
      -- circuit.filters come from M.aggregate; with empty workshops the
      -- aggregate filters are empty, so only manual exclusion paths apply.
      controller.filters = { ["steel-plate|normal"] = true }
      local controls = Circuits.effective_controls(controller)
      -- use_circuit_filters true => controls.filters is circuit.filters (empty),
      -- so steel-plate should NOT be excluded.
      assert.is_nil(controls.excluded_items["steel-plate"])
      assert.is_nil(next(controls.excluded_items))
    end)

    it("returns an empty excluded_items set when nothing is excluded", function()
      set_excluded_setting("")
      _G.prototypes = {
        item = {
          ["iron-plate"] = make_item("iron-plate", { name = "raw-material" }),
        }
      }
      local controls = Circuits.effective_controls(make_controller())
      assert.is_nil(next(controls.excluded_items))
    end)
  end)
end)
