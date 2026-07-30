local helpers = require("spec.helpers")

helpers.install_globals()

local Plan = require("runtime.plan")
local Util = require("scripts.util")

-- Recipe used across these tests: 1 ore -> 2 widgets per craft.
-- product_amount = 2, so a single batch produces 2 widgets and consumes 1 ore.
-- N batches consume N ore and produce 2*N widgets; plan.product_amount = 2*N.
local WIDGET_PRODUCT = 2

describe("plan_batch", function()
  before_each(function()
    helpers.install_globals()
    storage.logistic_nexus_v3 = { recipe_indexes = {} }
  end)

  local function make_recipe(opts)
    return helpers.make_recipe(opts)
  end

  local function widget_recipes()
    return {
      ["widget"] = make_recipe({
        name = "widget",
        ingredients = {{type = "item", name = "ore", amount = 1}},
        products = {{type = "item", name = "widget", amount = WIDGET_PRODUCT}}
      })
    }
  end

  local function ore_key()
    return Util.item_key("ore", "normal")
  end

  local function setup()
    local force = helpers.make_force(widget_recipes())
    local workshop = helpers.make_workshop()
    return force, workshop
  end

  describe("single batch (max_batches <= 1)", function()
    it("returns a one-batch plan matching ballpark() when max_batches=1", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 5 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 1)

      assert.is_not_nil(plan)
      assert.are.equal(1, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT, plan.product_amount)
      assert.are.equal(1, plan.steps[#plan.steps].crafts)
    end)

    it("defaults max_batches to 1 when omitted", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 5 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply)

      assert.is_not_nil(plan)
      assert.are.equal(1, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT, plan.product_amount)
    end)

    it("matches a direct ballpark() call for a single batch", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 5 }

      local batched = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 1)
      local direct = Plan.ballpark(workshop, force, "widget", "normal", supply, nil, 1)

      assert.are.equal(direct.batch_count, batched.batch_count)
      assert.are.equal(direct.product_amount, batched.product_amount)
      assert.are.equal(direct.steps[#direct.steps].crafts, batched.steps[#batched.steps].crafts)
    end)
  end)

  describe("partial supply picks the maximum feasible batch count", function()
    it("produces a 3-batch plan when supply covers 3 of 5 batches", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 3 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(3, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT * 3, plan.product_amount)
      assert.are.equal(3, plan.steps[#plan.steps].crafts)
    end)

    it("produces a 2-batch plan when supply covers exactly 2 batches", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 2 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(2, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT * 2, plan.product_amount)
    end)
  end)

  describe("supply exceeds max_batches", function()
    it("caps at max_batches when supply could cover more", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 10 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(5, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT * 5, plan.product_amount)
      assert.are.equal(5, plan.steps[#plan.steps].crafts)
    end)
  end)

  describe("binary search edge cases", function()
    it("supply for exactly 1 batch yields a 1-batch plan", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 1 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(1, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT, plan.product_amount)
    end)

    it("supply for exactly max_batches yields a max-batch plan", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 5 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(5, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT * 5, plan.product_amount)
    end)

    it("returns nil when supply is empty (cannot craft even one batch)", function()
      local force, workshop = setup()

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", {}, 5)

      assert.is_nil(plan)
    end)

    it("returns nil when max_batches > 1 but no batch is feasible", function()
      local force, workshop = setup()
      local supply = { [Util.item_key("copper-ore", "normal")] = 99 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_nil(plan)
    end)
  end)

  describe("product_amount multiplier", function()
    it("product_amount equals single_batch_product_amount times batch_count", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 4 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(4, plan.batch_count)
      assert.are.equal(WIDGET_PRODUCT * 4, plan.product_amount)
    end)

    it("does not mutate the caller's supply table across the search", function()
      local force, workshop = setup()
      local supply = { [ore_key()] = 4 }

      Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.are.equal(4, supply[ore_key()])
    end)
  end)

  describe("intermediate crafting respects batch count", function()
    it("multiplies intermediate ingredient demand by the batch count", function()
      -- widget needs 1 gear; gear needs 1 ore and produces 2 gears per craft.
      -- batch_count=4 needs 4 gears -> ceil(4/2)=2 gear crafts -> 2 ore (fits).
      -- batch_count=5 needs 5 gears -> ceil(5/2)=3 gear crafts -> 3 ore (no fit).
      local recipes = {
        ["widget"] = make_recipe({
          name = "widget",
          ingredients = {{type = "item", name = "gear", amount = 1}},
          products = {{type = "item", name = "widget", amount = 1}}
        }),
        ["gear"] = make_recipe({
          name = "gear",
          ingredients = {{type = "item", name = "ore", amount = 1}},
          products = {{type = "item", name = "gear", amount = 2}}
        })
      }
      local force = helpers.make_force(recipes)
      local workshop = helpers.make_workshop()
      local supply = { [ore_key()] = 2 }

      local plan = Plan.ballpark_batch(workshop, force, "widget", "normal", supply, 5)

      assert.is_not_nil(plan)
      assert.are.equal(4, plan.batch_count)
      -- gear step crafts ceil(4/2) = 2
      local gear_step
      for _, step in ipairs(plan.steps) do
        if step.item == "gear" then gear_step = step end
      end
      assert.is_not_nil(gear_step)
      assert.are.equal(2, gear_step.crafts)
    end)
  end)
end)
