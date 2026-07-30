-- Data-stage tests for the MK2 workshop and Space Age inserter fallback.
local helpers = require("spec.helpers")

-- Collects ingredient names from a recipe into a lookup set.
local function ingredient_set(recipe)
  local set = {}
  for _, ing in pairs(recipe.ingredients or {}) do
    set[ing.name] = ing.amount or true
  end
  return set
end

-- Runs the full data stage (prototypes + data + final-fixes) with the given
-- space-age mod state. Clears cached modules so each run is independent.
local function run_data_stage(space_age)
  package.loaded["prototypes.entity"] = nil
  package.loaded["prototypes.item"] = nil
  package.loaded["prototypes.recipe"] = nil
  package.loaded["data"] = nil
  package.loaded["data-final-fixes"] = nil

  helpers.install_globals()
  helpers.install_data_stage_util()
  helpers.install_table_deepcopy()
  helpers.make_data_raw()
  _G.mods = space_age and { ["space-age"] = "2.0" } or {}

  require("data")
  require("data-final-fixes")
end

describe("workshop mk2 data stage", function()
  describe("without space-age", function()
    before_each(function()
      run_data_stage(false)
    end)

    it("creates the MK2 assembling-machine prototype", function()
      local mk2 = data.raw["assembling-machine"]["logistic-nexus-workshop-mk2"]
      assert.is_not_nil(mk2)
      assert.are.equal("logistic-nexus-workshop-mk2", mk2.name)
    end)

    it("copies crafting_categories from assembling-machine-3 (same as MK1)", function()
      local mk2 = data.raw["assembling-machine"]["logistic-nexus-workshop-mk2"]
      local mk1 = data.raw["assembling-machine"]["logistic-nexus-workshop"]
      local ref = data.raw["assembling-machine"]["assembling-machine-3"]
      assert.are.same(ref.crafting_categories, mk2.crafting_categories)
      assert.are.same(mk1.crafting_categories, mk2.crafting_categories)
    end)

    it("MK2 is faster than MK1 and has more module slots", function()
      local mk2 = data.raw["assembling-machine"]["logistic-nexus-workshop-mk2"]
      local mk1 = data.raw["assembling-machine"]["logistic-nexus-workshop"]
      assert.is_true(mk2.crafting_speed > mk1.crafting_speed)
      assert.is_true(mk2.module_slots > mk1.module_slots)
    end)

    it("MK2 is minable to its own item", function()
      local mk2 = data.raw["assembling-machine"]["logistic-nexus-workshop-mk2"]
      assert.are.equal("logistic-nexus-workshop-mk2", mk2.minable.result)
    end)

    it("creates the MK2 item prototype with place_result", function()
      local item = data.raw.item["logistic-nexus-workshop-mk2"]
      assert.is_not_nil(item)
      assert.are.equal("logistic-nexus-workshop-mk2", item.name)
      assert.are.equal("logistic-nexus-workshop-mk2", item.place_result)
    end)

    it("creates the MK2 recipe with the expected ingredients", function()
      local recipe = data.raw.recipe["logistic-nexus-workshop-mk2"]
      assert.is_not_nil(recipe)
      local ings = ingredient_set(recipe)
      assert.is_not_nil(ings["assembling-machine-3"])
      assert.is_not_nil(ings["processing-unit"])
    end)

    it("MK2 recipe uses bulk-inserter without space-age", function()
      local recipe = data.raw.recipe["logistic-nexus-workshop-mk2"]
      local ings = ingredient_set(recipe)
      assert.is_not_nil(ings["bulk-inserter"])
      assert.is_nil(ings["stack-inserter"])
    end)
  end)

  describe("with space-age active", function()
    before_each(function()
      run_data_stage(true)
    end)

    it("MK2 recipe uses stack-inserter", function()
      local recipe = data.raw.recipe["logistic-nexus-workshop-mk2"]
      local ings = ingredient_set(recipe)
      assert.is_not_nil(ings["stack-inserter"])
      assert.is_nil(ings["bulk-inserter"])
    end)

    it("still creates the MK2 entity and item", function()
      assert.is_not_nil(data.raw["assembling-machine"]["logistic-nexus-workshop-mk2"])
      assert.is_not_nil(data.raw.item["logistic-nexus-workshop-mk2"])
    end)
  end)

  describe("WORKSHOP_NAMES constant", function()
    before_each(function()
      helpers.install_globals()
      package.loaded["scripts.constants"] = nil
    end)

    it("defines the MK2 name constant", function()
      local C = require("scripts.constants")
      assert.are.equal("logistic-nexus-workshop-mk2", C.WORKSHOP_MK2_NAME)
    end)

    it("contains both MK1 and MK2 names", function()
      local C = require("scripts.constants")
      assert.is_true(C.WORKSHOP_NAMES[C.WORKSHOP_NAME])
      assert.is_true(C.WORKSHOP_NAMES[C.WORKSHOP_MK2_NAME])
    end)
  end)
end)
