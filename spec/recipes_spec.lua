local helpers = require("spec.helpers")

helpers.install_globals()

local Recipes = require("runtime.recipes")

describe("recipes", function()
  before_each(function()
    helpers.install_globals()
    storage.logistic_nexus_v3 = { recipe_indexes = {} }
  end)

  describe("ingredients", function()
    it("returns key->amount table scaled by crafts", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {
          {type = "item", name = "iron-ore", amount = 2},
          {type = "item", name = "copper-ore", amount = 3}
        }
      })
      local result = Recipes.ingredients(recipe, 3, "normal")
      assert.are.equal(6, result["iron-ore|normal"])
      assert.are.equal(9, result["copper-ore|normal"])
    end)

    it("merges duplicate ingredient names", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {
          {type = "item", name = "iron-ore", amount = 2},
          {type = "item", name = "iron-ore", amount = 3}
        }
      })
      local result = Recipes.ingredients(recipe, 1, "normal")
      assert.are.equal(5, result["iron-ore|normal"])
    end)

    it("sets quality in the key", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local result = Recipes.ingredients(recipe, 1, "legendary")
      assert.are.equal(1, result["iron-ore|legendary"])
      assert.is_nil(result["iron-ore|normal"])
    end)

    it("returns nil when an ingredient is a fluid", function()
      local recipe = helpers.make_recipe({
        name = "oil",
        ingredients = {{type = "fluid", name = "crude-oil", amount = 10}}
      })
      assert.is_nil(Recipes.ingredients(recipe, 1, "normal"))
    end)

    it("returns nil when an ingredient has probability", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1, probability = 0.5}}
      })
      assert.is_nil(Recipes.ingredients(recipe, 1, "normal"))
    end)

    it("returns empty table for recipe with no ingredients", function()
      local recipe = helpers.make_recipe({name = "iron-ore", ingredients = {}})
      local result = Recipes.ingredients(recipe, 1, "normal")
      assert.are.same({}, result)
    end)
  end)

  describe("outputs", function()
    it("returns key->amount table scaled by crafts", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        products = {{type = "item", name = "iron-plate", amount = 2}}
      })
      local result = Recipes.outputs(recipe, 3, "normal")
      assert.are.equal(6, result["iron-plate|normal"])
    end)

    it("returns nil when a product is a fluid", function()
      local recipe = helpers.make_recipe({
        name = "oil",
        products = {{type = "fluid", name = "water", amount = 10}}
      })
      assert.is_nil(Recipes.outputs(recipe, 1, "normal"))
    end)

    it("returns nil when a product has probability", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        products = {{type = "item", name = "iron-plate", amount = 2, probability = 0.5}}
      })
      assert.is_nil(Recipes.outputs(recipe, 1, "normal"))
    end)

    it("aggregates multiple products matching the same name", function()
      local recipe = helpers.make_recipe({
        name = "dual",
        products = {
          {type = "item", name = "iron-plate", amount = 2},
          {type = "item", name = "iron-plate", amount = 3}
        }
      })
      local result = Recipes.outputs(recipe, 1, "normal")
      assert.are.equal(5, result["iron-plate|normal"])
    end)
  end)

  describe("for_item", function()
    it("returns the recipe and product amount for an item", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = recipe})
      local workshop = helpers.make_workshop()

      local found, amount = Recipes.for_item(force, workshop, "iron-plate")
      assert.are.equal(recipe, found)
      assert.are.equal(1, amount)
    end)

    it("returns nil when no recipe produces the item", function()
      local force = helpers.make_force({})
      local workshop = helpers.make_workshop()
      assert.is_nil(Recipes.for_item(force, workshop, "nonexistent"))
    end)

    it("returns nil when force is nil", function()
      local workshop = helpers.make_workshop()
      assert.is_nil(Recipes.for_item(nil, workshop, "iron-plate"))
    end)

    it("returns nil when workshop is invalid", function()
      local force = helpers.make_force({})
      assert.is_nil(Recipes.for_item(force, {valid = false}, "iron-plate"))
    end)

    it("excludes disabled recipes", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        enabled = false,
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = recipe})
      local workshop = helpers.make_workshop()
      assert.is_nil(Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("excludes hidden non-barrelled recipes", function()
      local recipe = helpers.make_recipe({
        name = "secret",
        hidden = true,
        products = {{type = "item", name = "iron-plate", amount = 1}},
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["secret"] = recipe})
      local workshop = helpers.make_workshop()
      assert.is_nil(Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("includes hidden barrelled recipes", function()
      local recipe = helpers.make_recipe({
        name = "logistic-nexus-barrelled-water",
        hidden = true,
        products = {{type = "item", name = "water-barrel", amount = 1}},
        ingredients = {{type = "item", name = "barrel", amount = 1}}
      })
      local force = helpers.make_force({["logistic-nexus-barrelled-water"] = recipe})
      local workshop = helpers.make_workshop()
      local found = Recipes.for_item(force, workshop, "water-barrel")
      assert.are.equal(recipe, found)
    end)

    it("skips recipes whose category the workshop lacks", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        categories = {advanced = true},
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = recipe})
      local workshop = helpers.make_workshop({crafting = true})
      assert.is_nil(Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("prefers named recipes over non-named", function()
      local named = helpers.make_recipe({
        name = "iron-plate",
        energy = 2,
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local other = helpers.make_recipe({
        name = "alt-iron",
        energy = 0.5,
        products = {{type = "item", name = "iron-plate", amount = 1}},
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = named, ["alt-iron"] = other})
      local workshop = helpers.make_workshop()
      assert.are.equal(named, Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("breaks energy ties by name ascending", function()
      local recipe_b = helpers.make_recipe({
        name = "b-recipe",
        energy = 1,
        products = {{type = "item", name = "iron-plate", amount = 1}},
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local recipe_a = helpers.make_recipe({
        name = "a-recipe",
        energy = 1,
        products = {{type = "item", name = "iron-plate", amount = 1}},
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["b-recipe"] = recipe_b, ["a-recipe"] = recipe_a})
      local workshop = helpers.make_workshop()
      assert.are.equal(recipe_a, Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("caches the index across calls", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = recipe})
      local workshop = helpers.make_workshop()

      -- First call builds the index
      local found = Recipes.for_item(force, workshop, "iron-plate")
      assert.are.equal(recipe, found)
      -- Second call uses the cached index (still returns the same recipe)
      local found2 = Recipes.for_item(force, workshop, "iron-plate")
      assert.are.equal(recipe, found2)
    end)
  end)

  describe("invalidate", function()
    it("clears the cached index for a force", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = recipe})
      local workshop = helpers.make_workshop()

      Recipes.for_item(force, workshop, "iron-plate")
      Recipes.invalidate(force)
      force.recipes["iron-plate"] = nil

      assert.is_nil(Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("clears all caches when no force given", function()
      local recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1}}
      })
      local force = helpers.make_force({["iron-plate"] = recipe})
      local workshop = helpers.make_workshop()

      Recipes.for_item(force, workshop, "iron-plate")
      Recipes.invalidate()
      force.recipes["iron-plate"] = nil

      assert.is_nil(Recipes.for_item(force, workshop, "iron-plate"))
    end)

    it("is a no-op when storage is uninitialized", function()
      storage.logistic_nexus_v3 = nil
      assert.has_no_errors(function() Recipes.invalidate() end)
    end)
  end)
end)
