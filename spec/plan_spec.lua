local helpers = require("spec.helpers")

helpers.install_globals()

local Plan = require("runtime.plan")
local Util = require("scripts.util")

describe("plan", function()
  before_each(function()
    helpers.install_globals()
    storage.logistic_nexus_v3 = { recipe_indexes = {} }
  end)

  local function make_recipe(opts)
    return helpers.make_recipe(opts)
  end

  describe("ballpark satisfied by supply", function()
    it("requests materials from supply without crafting", function()
      local recipes = {
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = {{type = "item", name = "iron-ore", amount = 2}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }

      local plan, blocked = Plan.ballpark(workshop, force, "iron-plate", "normal", supply)

      assert.is_not_nil(plan)
      assert.is_nil(blocked)
      assert.are.equal("iron-plate", plan.target)
      assert.are.equal("normal", plan.quality)
      assert.are.equal(1, plan.product_amount)
      assert.are.equal(2, plan.requests[Util.item_key("iron-ore", "normal")])
      assert.are.equal(3, plan.supply_after[Util.item_key("iron-ore", "normal")])
      assert.are.equal(2, plan.supply_used[Util.item_key("iron-ore", "normal")])
    end)

    it("does not mutate the caller's supply table", function()
      local recipes = {
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = {{type = "item", name = "iron-ore", amount = 2}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }

      Plan.ballpark(workshop, force, "iron-plate", "normal", supply)

      assert.are.equal(5, supply[Util.item_key("iron-ore", "normal")])
    end)
  end)

  describe("ballpark internal crafting", function()
    it("crafts intermediates recursively when supply lacks them", function()
      local recipes = helpers.make_iron_gear_recipes(make_recipe)
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }

      local plan = Plan.ballpark(workshop, force, "iron-gear-wheel", "normal", supply)

      assert.is_not_nil(plan)
      assert.are.equal("iron-gear-wheel", plan.target)
      -- iron-ore is requested from the network, not iron-plate
      assert.are.equal(2, plan.requests[Util.item_key("iron-ore", "normal")])
      assert.is_nil(plan.requests[Util.item_key("iron-plate", "normal")])
      -- two steps: iron-plate then iron-gear-wheel (final)
      assert.are.equal(2, #plan.steps)
      assert.are.equal("iron-plate", plan.steps[1].item)
      assert.are.equal(2, plan.steps[1].crafts)
      assert.are.equal("iron-gear-wheel", plan.steps[2].item)
      assert.is_true(plan.steps[2].final)
    end)

    it("uses local buffer output before requesting from network", function()
      -- A recipe producing two of an item used as its own later ingredient:
      -- craft 1 batch of "gear-2" (needs 1 plate, makes 2 plates),
      -- then the root needs 1 plate — covered by leftover buffer.
      local recipes = {
        ["plate-2"] = make_recipe({
          name = "plate-2",
          ingredients = {{type = "item", name = "iron-ore", amount = 1}},
          products = {{type = "item", name = "iron-plate", amount = 2}}
        }),
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = {{type = "item", name = "iron-ore", amount = 1}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "normal")] = 5 }

      local plan = Plan.ballpark(workshop, force, "iron-plate", "normal", supply)

      assert.is_not_nil(plan)
      -- Prefer the named recipe "iron-plate" over "plate-2" for the root.
      assert.are.equal("iron-plate", plan.steps[#plan.steps].item)
    end)
  end)

  describe("ballpark blocked", function()
    it("returns nil with missing-material when an intermediate has no recipe", function()
      local recipes = {
        ["iron-gear-wheel"] = make_recipe({
          name = "iron-gear-wheel",
          ingredients = {{type = "item", name = "iron-plate", amount = 2}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()

      local plan, blocked = Plan.ballpark(workshop, force, "iron-gear-wheel", "normal", {})

      assert.is_nil(plan)
      assert.are.equal("missing-material", blocked.reason)
      assert.are.equal("iron-plate", blocked.item.name)
    end)

    it("returns nil with uncraftable when the target has no recipe", function()
      local force = helpers.make_force({})
      local workshop = helpers.make_workshop()

      local plan, blocked = Plan.ballpark(workshop, force, "iron-plate", "normal", {})

      assert.is_nil(plan)
      assert.are.equal("uncraftable", blocked.reason)
    end)

    it("detects crafting cycles", function()
      local recipes = {
        ["item-a"] = make_recipe({
          name = "item-a",
          ingredients = {{type = "item", name = "item-b", amount = 1}},
          products = {{type = "item", name = "item-a", amount = 1}}
        }),
        ["item-b"] = make_recipe({
          name = "item-b",
          ingredients = {{type = "item", name = "item-a", amount = 1}},
          products = {{type = "item", name = "item-b", amount = 1}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()

      local plan, blocked = Plan.ballpark(workshop, force, "item-a", "normal", {})

      assert.is_nil(plan)
      assert.are.equal("cycle", blocked.reason)
    end)

    it("returns nil with unsupported when recipe has fluid ingredients", function()
      local recipes = {
        ["oil-refining"] = make_recipe({
          name = "oil-refining",
          ingredients = {{type = "fluid", name = "crude-oil", amount = 10}},
          products = {{type = "item", name = "plastic-bar", amount = 1}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()

      local plan, blocked = Plan.ballpark(workshop, force, "plastic-bar", "normal", {})

      assert.is_nil(plan)
      assert.are.equal("uncraftable", blocked.reason)
    end)
  end)

  describe("ballpark supply accounting", function()
    it("records supply_used as the difference from original supply", function()
      local recipes = {
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = {{type = "item", name = "iron-ore", amount = 2}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local ore_key = Util.item_key("iron-ore", "normal")
      local supply = { [ore_key] = 10 }

      local plan = Plan.ballpark(workshop, force, "iron-plate", "normal", supply)

      assert.are.equal(2, plan.supply_used[ore_key])
      assert.are.equal(8, plan.supply_after[ore_key])
    end)

    it("leaves unrelated supply entries untouched", function()
      local recipes = {
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = {{type = "item", name = "iron-ore", amount = 2}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local ore_key = Util.item_key("iron-ore", "normal")
      local copper_key = Util.item_key("copper-ore", "normal")
      local supply = { [ore_key] = 5, [copper_key] = 7 }

      local plan = Plan.ballpark(workshop, force, "iron-plate", "normal", supply)

      assert.are.equal(7, plan.supply_after[copper_key])
      assert.is_nil(plan.supply_used[copper_key])
    end)
  end)

  describe("ballpark quality", function()
    it("propagates quality to ingredient and output keys", function()
      local recipes = {
        ["iron-plate"] = make_recipe({
          name = "iron-plate",
          ingredients = {{type = "item", name = "iron-ore", amount = 1}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [Util.item_key("iron-ore", "legendary")] = 3 }

      local plan = Plan.ballpark(workshop, force, "iron-plate", "legendary", supply)

      assert.is_not_nil(plan)
      assert.are.equal("legendary", plan.quality)
      assert.are.equal(1, plan.requests[Util.item_key("iron-ore", "legendary")])
    end)
  end)
end)
