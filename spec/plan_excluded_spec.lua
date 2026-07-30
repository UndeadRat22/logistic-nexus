local helpers = require("spec.helpers")

helpers.install_globals()

local Plan = require("runtime.plan")
local Util = require("scripts.util")

describe("plan excluded items", function()
  before_each(function()
    helpers.install_globals()
    storage.logistic_nexus_v3 = { recipe_indexes = {} }
  end)

  local function make_recipe(opts)
    return helpers.make_recipe(opts)
  end

  describe("ballpark with excluded items", function()
    it("returns nil with 'excluded' reason for an excluded intermediate", function()
      local recipes = helpers.make_iron_gear_recipes(make_recipe)
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local excluded = { ["iron-plate"] = true }

      local plan, blocked = Plan.ballpark(
        workshop, force, "iron-gear-wheel", "normal", {}, excluded
      )

      assert.is_nil(plan)
      assert.are.equal("excluded", blocked.reason)
      assert.are.equal("iron-plate", blocked.item.name)
      assert.are.equal("normal", blocked.item.quality)
    end)

    it("returns nil with 'excluded' reason for an excluded top-level target", function()
      local recipes = {
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = { { type = "item", name = "iron-ore", amount = 1 } }
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local excluded = { ["iron-plate"] = true }

      local plan, blocked = Plan.ballpark(
        workshop, force, "iron-plate", "normal", {}, excluded
      )

      assert.is_nil(plan)
      assert.are.equal("excluded", blocked.reason)
      assert.are.equal("iron-plate", blocked.item.name)
    end)

    it("does not exclude an item whose name differs from the excluded set", function()
      local recipes = helpers.make_iron_gear_recipes(make_recipe)
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }
      -- excluding an unrelated name should not block the plan
      local excluded = { ["copper-plate"] = true }

      local plan, blocked = Plan.ballpark(
        workshop, force, "iron-gear-wheel", "normal", supply, excluded
      )

      assert.is_not_nil(plan)
      assert.is_nil(blocked)
    end)

    it("succeeds normally when no excluded set is passed", function()
      local recipes = helpers.make_iron_gear_recipes(make_recipe)
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }

      local plan, blocked = Plan.ballpark(
        workshop, force, "iron-gear-wheel", "normal", supply
      )

      assert.is_not_nil(plan)
      assert.is_nil(blocked)
      assert.are.equal("iron-gear-wheel", plan.target)
    end)

    it("succeeds normally with an empty excluded set", function()
      local recipes = helpers.make_iron_gear_recipes(make_recipe)
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }

      local plan, blocked = Plan.ballpark(
        workshop, force, "iron-gear-wheel", "normal", supply, {}
      )

      assert.is_not_nil(plan)
      assert.is_nil(blocked)
    end)

    it("blocks the deepest excluded intermediate in a multi-step chain", function()
      -- chain: gear-assembly -> iron-plate -> iron-ore (excluded: iron-ore)
      local recipes = {
        ["gear-assembly"] = make_recipe({
          name = "gear-assembly",
          ingredients = { { type = "item", name = "iron-plate", amount = 2 } }
        }),
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = { { type = "item", name = "iron-ore", amount = 1 } }
        }),
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local excluded = { ["iron-ore"] = true }

      local plan, blocked = Plan.ballpark(
        workshop, force, "gear-assembly", "normal", {}, excluded
      )

      assert.is_nil(plan)
      assert.are.equal("excluded", blocked.reason)
      assert.are.equal("iron-ore", blocked.item.name)
    end)
  end)
end)
