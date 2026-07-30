local helpers = require("spec.helpers")

helpers.install_globals()
helpers.install_workshop_stubs()

local Worker = require("runtime.worker")

describe("worker state machine", function()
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

  local function make_worker(state, manifest)
    local requester_contents = {}
    return {
      entity = {
        valid = true,
        products_finished = 0,
        crafting_progress = 0,
        force = {index = 1, recipes = {}},
        get_output_inventory = function() return make_inventory({}) end,
        get_inventory = function(_, index)
          if index == defines.inventory.crafter_input then
            return make_inventory({})
          end
          return make_inventory({})
        end,
        insert = function(_, stack) return stack.count end,
      },
      companions = {
        requester = {
          valid = true,
          get_inventory = function() return make_inventory(requester_contents) end,
        },
        provider = {valid = true, insert = function() return 0 end},
      },
      pending_returns = {},
      state = "busy",
      job = {state = state or "planning", stack = {}, manifest = manifest or {}},
    }
  end

  describe("VALID_TRANSITIONS table", function()
    it("allows planning -> dispatch_wait", function()
      assert.is_true(Worker.VALID_TRANSITIONS.planning.dispatch_wait)
    end)

    it("allows dispatch_wait -> awaiting_delivery and adapting", function()
      assert.is_true(Worker.VALID_TRANSITIONS.dispatch_wait.awaiting_delivery)
      assert.is_true(Worker.VALID_TRANSITIONS.dispatch_wait.adapting)
    end)

    it("allows awaiting_delivery -> adapting and crafting", function()
      assert.is_true(Worker.VALID_TRANSITIONS.awaiting_delivery.adapting)
      assert.is_true(Worker.VALID_TRANSITIONS.awaiting_delivery.crafting)
    end)

    it("allows adapting -> planning and awaiting_delivery", function()
      assert.is_true(Worker.VALID_TRANSITIONS.adapting.planning)
      assert.is_true(Worker.VALID_TRANSITIONS.adapting.awaiting_delivery)
    end)

    it("allows crafting -> crafting and purging", function()
      assert.is_true(Worker.VALID_TRANSITIONS.crafting.crafting)
      assert.is_true(Worker.VALID_TRANSITIONS.crafting.purging)
    end)

    it("allows no transitions out of purging", function()
      assert.is_nil(next(Worker.VALID_TRANSITIONS.purging))
    end)

    it("rejects planning -> crafting", function()
      assert.is_nil(Worker.VALID_TRANSITIONS.planning.crafting)
    end)

    it("rejects purging -> planning", function()
      assert.is_nil(Worker.VALID_TRANSITIONS.purging.planning)
    end)
  end)

  describe("transition_state", function()
    it("succeeds on a valid transition", function()
      local job = {state = "planning"}
      Worker.transition_state(job, "dispatch_wait")
      assert.are.equal("dispatch_wait", job.state)
    end)

    it("raises error on invalid transition planning -> crafting", function()
      local job = {state = "planning"}
      assert.has_error(function()
        Worker.transition_state(job, "crafting")
      end, "invalid worker state transition: planning -> crafting")
    end)

    it("raises error on invalid transition purging -> crafting", function()
      local job = {state = "purging"}
      assert.has_error(function()
        Worker.transition_state(job, "crafting")
      end, "invalid worker state transition: purging -> crafting")
    end)

    it("raises error on invalid transition awaiting_delivery -> planning", function()
      local job = {state = "awaiting_delivery"}
      assert.has_error(function()
        Worker.transition_state(job, "planning")
      end, "invalid worker state transition: awaiting_delivery -> planning")
    end)
  end)

  describe("valid transitions via poll", function()
    it("transitions planning -> dispatch_wait", function()
      local worker = make_worker("planning")
      Worker.poll(worker)
      assert.are.equal("dispatch_wait", worker.job.state)
    end)

    it("transitions dispatch_wait -> awaiting_delivery when manifest is covered", function()
      local worker = make_worker("dispatch_wait")
      -- empty manifest => no uncovered => awaiting_delivery
      Worker.poll(worker)
      assert.are.equal("awaiting_delivery", worker.job.state)
    end)

    it("transitions dispatch_wait -> adapting when manifest is uncovered", function()
      local worker = make_worker("dispatch_wait")
      worker.job.manifest = {["iron-plate|normal"] = 5}
      worker.job.last_progress_tick = game.tick
      Worker.poll(worker)
      assert.are.equal("adapting", worker.job.state)
    end)

    it("transitions awaiting_delivery -> crafting when exact manifest present", function()
      local worker = make_worker("awaiting_delivery")
      -- empty manifest + empty chest => exact_manifest true => crafting
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
    end)

    it("stays in crafting when products not finished and no stall", function()
      local worker = make_worker("crafting")
      worker.job.stack = {{
        item = "iron-plate", recipe_name = "iron-plate", crafts = 1,
        ingredients = {}, outputs = {},
      }}
      worker.job.current_frame = worker.job.stack[1]
      worker.job.finished_target = 999
      worker.entity.products_finished = 0
      worker.entity.crafting_progress = 0.1
      Worker.poll(worker)
      assert.are.equal("crafting", worker.job.state)
    end)
  end)

  describe("begin_abort bypasses validation", function()
    it("aborts from crafting to purging on stall", function()
      local worker = make_worker("crafting")
      worker.job.stack = {{
        item = "iron-plate", recipe_name = "iron-plate", crafts = 1,
        ingredients = {}, outputs = {},
      }}
      worker.job.current_frame = worker.job.stack[1]
      worker.job.finished_target = 999
      worker.entity.products_finished = 0
      worker.entity.crafting_progress = 0
      game.tick = 0
      Worker.poll(worker)  -- establishes step_stall_tick baseline
      assert.are.equal("crafting", worker.job.state)
      game.tick = 2400
      Worker.poll(worker)  -- 2400 ticks elapsed with zero progress => stall abort
      assert.are.equal("purging", worker.job.state)
      assert.is_true(worker.job.aborting)
    end)

    it("aborts from planning to purging when requester setup fails", function()
      local Companions = package.loaded["scripts.companions"]
      Companions.set_requester_requests = function() return false end
      local worker = make_worker("planning")
      Worker.poll(worker)
      assert.are.equal("purging", worker.job.state)
      assert.is_true(worker.job.aborting)
      Companions.set_requester_requests = function() return true end
    end)

    it("aborts from adapting to purging on timeout", function()
      local worker = make_worker("adapting")
      worker.job.manifest = {["iron-plate|normal"] = 1}
      worker.job.last_progress_tick = 0
      game.tick = 7201
      Worker.poll(worker)
      assert.are.equal("purging", worker.job.state)
      assert.is_true(worker.job.aborting)
    end)

    it("aborts unknown state via else-branch", function()
      local worker = make_worker("bogus")
      Worker.poll(worker)
      assert.are.equal("purging", worker.job.state)
      assert.is_true(worker.job.aborting)
    end)
  end)
end)
