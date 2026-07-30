local helpers = require("spec.helpers")

helpers.install_globals()
helpers.install_workshop_stubs()

local C = require("scripts.constants")
local Worker = require("runtime.worker")

describe("worker stall detection", function()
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
      insert = function(_, stack) return stack.count end,
      remove = function(_, stack)
        local name = stack.name
        local available = contents[name] or 0
        local removed = math.min(available, stack.count)
        contents[name] = available - removed
        return removed
      end,
    }
  end

  local function make_crafting_worker(opts)
    opts = opts or {}
    return {
      entity = {
        valid = true,
        products_finished = opts.products_finished or 0,
        crafting_progress = opts.crafting_progress or 0,
        force = {index = 1, recipes = {}},
        set_recipe = function() return {} end,
        get_output_inventory = function() return make_inventory({}) end,
        get_inventory = function(_, index)
          return make_inventory({})
        end,
        insert = function(_, stack) return stack.count end,
      },
      companions = {
        requester = {
          valid = true,
          get_inventory = function() return make_inventory({}) end,
        },
        provider = {valid = true, insert = function() return 0 end},
      },
      pending_returns = {},
      state = "busy",
      job = {
        state = "crafting",
        target = opts.target or "iron-plate",
        quality = "normal",
        stack = {{
          item = opts.target or "iron-plate",
          recipe_name = opts.target or "iron-plate",
          crafts = opts.crafts or 1,
          ingredients = {},
          outputs = {},
        }},
        manifest = {},
      },
    }
  end

  -- Drive a single crafting tick: sets up current_frame + stall baseline.
  local function prime(worker)
    worker.job.finished_target = 999
    Worker.poll(worker)
    return worker
  end

  describe("stall triggers after CRAFTING_STALL_TICKS with zero progress", function()
    it("aborts when progress stays zero for 2400 ticks", function()
      local worker = make_crafting_worker({crafting_progress = 0})
      game.tick = 0
      prime(worker)
      assert.are.equal("crafting", worker.job.state)
      game.tick = C.CRAFTING_STALL_TICKS
      Worker.poll(worker)
      assert.are.equal("purging", worker.job.state)
      assert.is_true(worker.job.aborting)
    end)

    it("does NOT abort just before the threshold", function()
      local worker = make_crafting_worker({crafting_progress = 0})
      game.tick = 0
      prime(worker)
      game.tick = C.CRAFTING_STALL_TICKS - 1
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
      assert.is_nil(worker.job.aborting)
    end)
  end)

  describe("no stall when crafting_progress > 0", function()
    it("slow recipes are still cooking => no abort", function()
      local worker = make_crafting_worker({crafting_progress = 0.05})
      game.tick = 0
      prime(worker)
      game.tick = C.CRAFTING_STALL_TICKS + 1000
      worker.entity.crafting_progress = 0.05
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
      assert.is_nil(worker.job.aborting)
    end)

    it("resets the stall timer when progress resumes after zero", function()
      local worker = make_crafting_worker({crafting_progress = 0})
      game.tick = 0
      prime(worker)
      game.tick = 2000
      Worker.poll(worker)  -- zero progress, approaching threshold
      assert.are.equal("crafting", worker.job.state)
      -- progress resumes, timer resets
      worker.entity.crafting_progress = 0.1
      game.tick = 2001
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
      assert.is_nil(worker.job.step_stall_tick)
      -- now go idle again for less than threshold since reset tick is nil
      worker.entity.crafting_progress = 0
      game.tick = 2002
      Worker.poll(worker)
      -- stall tick re-established, not yet expired
      assert.are.equal("crafting", worker.job.state)
    end)
  end)

  describe("stall timer resets when frame/step changes", function()
    it("sets a fresh step_stall_tick when a new frame is loaded", function()
      local worker = make_crafting_worker({crafting_progress = 0})
      game.tick = 0
      prime(worker)
      -- Simulate completing one frame and starting another: clear current_frame
      worker.job.current_frame = nil
      worker.job.stack[1] = {
        item = "iron-plate", recipe_name = "iron-plate", crafts = 1,
        ingredients = {}, outputs = {},
      }
      game.tick = 5000  -- would have stalled under the old baseline
      Worker.poll(worker)
      -- New frame setup resets step_stall_tick to current tick, not aborted
      assert.are.equal("crafting", worker.job.state)
      assert.is_nil(worker.job.aborting)
    end)
  end)

  describe("stall resets when products_finished advances (multi-step)", function()
    it("advancing a product resets the stall baseline", function()
      -- crafts = 2 keeps finished_target above the single advancing product so
      -- the stall-reset branch (last_step_check ~= finished) is exercised,
      -- not the step-completion branch.
      local worker = make_crafting_worker({crafting_progress = 0, products_finished = 0, crafts = 2})
      game.tick = 0
      prime(worker)
      game.tick = 2000
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
      -- a product completes (products_finished increments) => step changed
      worker.entity.products_finished = 1
      worker.entity.crafting_progress = 0
      game.tick = 2001
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
      -- stall window restarts from tick 2001
      game.tick = 2001 + C.CRAFTING_STALL_TICKS - 1
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
    end)
  end)

  describe("blocked-item TTL", function()
    it("records blocked_item and blocked_tick on stall abort", function()
      local worker = make_crafting_worker({crafting_progress = 0, target = "iron-gear-wheel"})
      game.tick = 0
      prime(worker)
      game.tick = C.CRAFTING_STALL_TICKS
      Worker.poll(worker)
      assert.are.equal("purging", worker.job.state)
      assert.are.equal("iron-gear-wheel", worker.blocked_item)
      assert.are.equal(C.CRAFTING_STALL_TICKS, worker.blocked_tick)
    end)

    it("constants define the expected stall and TTL durations", function()
      assert.are.equal(2400, C.CRAFTING_STALL_TICKS)
      assert.are.equal(3600, C.BLOCKED_ITEM_TTL)
    end)
  end)
end)
