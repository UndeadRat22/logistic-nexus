local helpers = require("spec.helpers")

helpers.install_globals()
helpers.install_workshop_stubs()

local Util = require("scripts.util")
local Worker = require("runtime.worker")

describe("worker", function()
  local function make_inventory(contents)
    contents = contents or {}
    return {
      valid = true,
      is_empty = function() return not next(contents) end,
      get_contents = function()
        local result = {}
        for name, count in pairs(contents) do
          result[#result + 1] = {name = name, count = count, quality = "normal"}
        end
        return result
      end,
      get_item_count = function(_, item)
        if type(item) == "string" then return contents[item] or 0 end
        return contents[item.name] or 0
      end,
      insert = function(_, stack)
        local name = stack.name
        contents[name] = (contents[name] or 0) + stack.count
        return stack.count
      end,
      remove = function(_, stack)
        local name = stack.name
        local available = contents[name] or 0
        local removed = math.min(available, stack.count)
        contents[name] = available - removed
        if contents[name] <= 0 then contents[name] = nil end
        return removed
      end,
    }
  end

  local function make_entity(opts)
    opts = opts or {}
    local input_contents = {}
    local output_contents = {}
    return {
      valid = true,
      name = "logistic-nexus-workshop",
      unit_number = opts.unit_number or 1,
      products_finished = opts.products_finished or 0,
      crafting_progress = opts.crafting_progress or 0,
      force = opts.force or {index = 1, recipes = {}},
      surface = opts.surface or {index = 1},
      position = opts.position or {x = 0, y = 0},
      get_recipe = function() return nil, nil end,
      set_recipe = function() return {} end,
      get_output_inventory = function() return make_inventory(output_contents) end,
      get_inventory = function(_, index)
        if index == defines.inventory.crafter_input then
          return make_inventory(input_contents)
        end
        return make_inventory({})
      end,
      insert = function(_, stack) return stack.count end,
      _input_contents = input_contents,
      _output_contents = output_contents,
    }
  end

  local function make_worker(opts)
    opts = opts or {}
    local entity = opts.entity or make_entity(opts)
    return {
      entity = entity,
      companions = opts.companions or {
        requester = {valid = true, get_inventory = function() return make_inventory({}) end},
        provider = {valid = true, insert = function() return 0 end},
      },
      pending_returns = {},
      state = opts.state or "idle",
      job = opts.job,
      mf_key = opts.mf_key or "frame-key",
    }
  end

  local function make_target(name, quality)
    return {name = name or "iron-plate", quality = quality or "normal"}
  end

  describe("is_idle", function()
    it("returns true for a worker with idle state and no job", function()
      local worker = make_worker()
      assert.is_true(Worker.is_idle(worker))
    end)

    it("returns false for a worker with a job", function()
      local worker = make_worker({state = "busy", job = {state = "planning"}})
      assert.is_false(Worker.is_idle(worker))
    end)

    it("returns false for a worker with non-idle state", function()
      local worker = make_worker({state = "busy"})
      assert.is_false(Worker.is_idle(worker))
    end)

    it("returns false for nil worker", function()
      assert.falsy(Worker.is_idle(nil))
    end)
  end)

  describe("assign", function()
    local recipe, Recipes

    before_each(function()
      recipe = helpers.make_recipe({
        name = "iron-plate",
        ingredients = {{type = "item", name = "iron-ore", amount = 1}},
        products = {{type = "item", name = "iron-plate", amount = 1}},
      })
      Recipes = require("runtime.recipes")
      -- Stub Recipes.for_item to return our test recipe
      Recipes.for_item = function() return recipe, 1 end
    end)

    it("returns true and creates a job for an idle worker", function()
      local worker = make_worker()
      local target = make_target("iron-plate")

      local result = Worker.assign(worker, target)

      assert.is_true(result)
      assert.is_not_nil(worker.job)
      assert.are.equal("iron-plate", worker.job.target)
      assert.are.equal("normal", worker.job.quality)
      assert.are.equal(1, worker.job.product_amount)
      assert.are.equal("busy", worker.state)
    end)

    it("returns false for a non-idle worker", function()
      local worker = make_worker({state = "busy", job = {state = "crafting"}})
      local target = make_target("iron-plate")

      local result = Worker.assign(worker, target)

      assert.is_false(result)
    end)

    it("sets initial job state to planning", function()
      local worker = make_worker()
      Worker.assign(worker, make_target("iron-plate"))
      assert.are.equal("planning", worker.job.state)
    end)

    it("sets assigned_tick", function()
      local worker = make_worker()
      Worker.assign(worker, make_target("iron-plate"))
      assert.are.equal(game.tick, worker.job.assigned_tick)
    end)

    it("returns false when recipe is not found", function()
      local Recipes = require("runtime.recipes")
      Recipes.for_item = function() return nil, nil end
      local worker = make_worker()

      local result = Worker.assign(worker, make_target("nonexistent"))

      assert.is_false(result)
      assert.is_nil(worker.job)
    end)
  end)

  describe("promised_output", function()
    it("returns target, quality, amount for active job", function()
      local worker = make_worker({
        state = "busy",
        job = {target = "iron-plate", quality = "normal", product_amount = 2, aborting = false}
      })

      local name, quality, amount = Worker.promised_output(worker)
      assert.are.equal("iron-plate", name)
      assert.are.equal("normal", quality)
      assert.are.equal(2, amount)
    end)

    it("returns nil for aborting job", function()
      local worker = make_worker({
        state = "busy",
        job = {target = "iron-plate", quality = "normal", product_amount = 1, aborting = true}
      })

      local name = Worker.promised_output(worker)
      assert.is_nil(name)
    end)

    it("returns nil for worker with no job", function()
      local worker = make_worker()
      local name = Worker.promised_output(worker)
      assert.is_nil(name)
    end)
  end)

  describe("poll", function()
    it("returns invalid for nil worker", function()
      assert.are.equal("invalid", Worker.poll(nil))
    end)

    it("returns invalid for worker with invalid entity", function()
      local worker = make_worker()
      worker.entity.valid = false
      assert.are.equal("invalid", Worker.poll(worker))
    end)

    it("returns blocked when companions are missing", function()
      local worker = make_worker()
      worker.companions = {requester = {valid = false}, provider = {valid = false}}
      -- ensure_companions stub returns nil (invalid entity for fail)
      local Companions = package.loaded["scripts.companions"]
      Companions.ensure_companions = function() return nil end
      assert.are.equal("blocked", Worker.poll(worker))
    end)

    it("returns idle when no job", function()
      local worker = make_worker()
      local Network = package.loaded["runtime.network"]
      Network.for_worker = function() return {valid = true} end
      assert.are.equal("idle", Worker.poll(worker))
    end)
  end)

  describe("force_purge", function()
    it("sets job to purging state with aborting flag", function()
      local worker = make_worker()
      local legacy = {internal_inventory = {["iron-plate|normal"] = 5}, item = "iron-plate", quality = "normal"}

      Worker.force_purge(worker, legacy)

      assert.is_not_nil(worker.job)
      assert.are.equal("purging", worker.job.state)
      assert.is_true(worker.job.aborting)
      assert.are.equal("iron-plate", worker.job.target)
    end)

    it("transfers legacy internal_inventory to pending_returns", function()
      local worker = make_worker()
      local legacy = {internal_inventory = {["iron-plate|normal"] = 5, ["copper-plate|normal"] = 3}}

      Worker.force_purge(worker, legacy)

      assert.are.equal(5, worker.pending_returns["iron-plate|normal"])
      assert.are.equal(3, worker.pending_returns["copper-plate|normal"])
    end)
  end)
end)
