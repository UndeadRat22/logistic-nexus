local helpers = require("spec.helpers")

helpers.install_globals()
helpers.install_workshop_stubs()

-- Force the real runtime modules to load against the stubs above so that
-- Registration.unregister exercises the real Worker.flush_inventories.
for _, mod in ipairs({
  "runtime.storage", "runtime.topology", "runtime.recipes",
  "runtime.worker", "runtime.registration",
}) do
  package.loaded[mod] = nil
end

local Util = require("scripts.util")
local C = require("scripts.constants")
local Storage = require("runtime.storage")
local Registration = require("runtime.registration")

-- Quality-aware LuaInventory mock. All accessors use dot notation
-- (single argument), matching how Factorio's C-backed inventory API is
-- called in the runtime (e.g. `inv.insert(stack)`, `inv.remove(stack)`).
local function make_inventory(items)
  items = items or {}
  local store = {}
  for _, it in ipairs(items) do
    local key = Util.item_key(it.name, it.quality or "normal")
    store[key] = (store[key] or 0) + it.count
  end
  return {
    valid = true,
    _store = store,
    is_empty = function() return not next(store) end,
    get_contents = function()
      local out = {}
      for key, count in pairs(store) do
        local name, quality = Util.split_item_key(key)
        out[#out + 1] = {name = name, count = count, quality = quality}
      end
      return out
    end,
    insert = function(stack)
      local key = Util.item_key(stack.name, stack.quality or "normal")
      store[key] = (store[key] or 0) + stack.count
      return stack.count
    end,
    remove = function(stack)
      local key = Util.item_key(stack.name, stack.quality or "normal")
      local have = store[key] or 0
      local removed = math.min(have, stack.count)
      store[key] = have - removed
      if store[key] <= 0 then store[key] = nil end
      return removed
    end,
    get_item_count = function(item)
      local name, quality
      if type(item) == "string" then
        name, quality = item, "normal"
      else
        name, quality = item.name, item.quality or "normal"
      end
      return store[Util.item_key(name, quality)] or 0
    end,
  }
end

-- Destination (loot buffer) mock. `capacity` nil == unlimited.
local function make_destination(capacity)
  local inserted = {}
  local used = 0
  return {
    valid = true,
    inserted = inserted,
    insert = function(stack)
      local count = stack.count
      if capacity then count = math.min(count, math.max(0, capacity - used)) end
      if count > 0 then
        local key = Util.item_key(stack.name, stack.quality or "normal")
        inserted[key] = (inserted[key] or 0) + count
        used = used + count
      end
      return count
    end,
  }
end

local function make_surface()
  local spills = {}
  return {
    index = 1,
    spills = spills,
    spill_item_stack = function(params) spills[#spills + 1] = params end,
  }
end

local function make_companion(opts)
  opts = opts or {}
  local chest = make_inventory(opts.chest or {})
  return {
    valid = true,
    unit_number = opts.unit_number,
    name = opts.name or C.REQUESTER_NAME,
    get_inventory = function(index)
      if index == defines.inventory.chest then return chest end
      return nil
    end,
    _chest = chest,
  }
end

local function make_entity(opts)
  opts = opts or {}
  local surface = opts.surface or make_surface()
  local input = make_inventory(opts.input or {})
  local output = make_inventory(opts.output or {})
  local modules = make_inventory(opts.modules or {})
  return {
    valid = true,
    name = C.WORKSHOP_NAME,
    unit_number = opts.unit_number or 1,
    surface = surface,
    position = opts.position or {x = 5, y = 7},
    get_inventory = function(index)
      if index == defines.inventory.crafter_input then return input end
      if index == defines.inventory.crafter_output then return output end
      if index == defines.inventory.assembling_machine_modules then return modules end
      return nil
    end,
    get_output_inventory = function() return output end,
    _input = input,
    _output = output,
    _modules = modules,
    _surface = surface,
  }
end

local function make_worker(opts)
  opts = opts or {}
  local entity = opts.entity or make_entity(opts)
  local companions = opts.companions or {
    requester = make_companion({
      unit_number = 100, name = C.REQUESTER_NAME, chest = opts.requester,
    }),
    provider = make_companion({
      unit_number = 101, name = C.PROVIDER_NAME, chest = opts.provider,
    }),
  }
  return {
    entity = entity,
    companions = companions,
    pending_returns = opts.pending_returns or {},
    state = opts.state or "busy",
    job = opts.job,
    _input = entity._input,
    _output = entity._output,
    _modules = entity._modules,
    _surface = entity._surface,
  }
end

local function stage(worker)
  local root = Storage.init()
  root.workers[worker.entity.unit_number] = worker
  return root
end

local function total(items)
  local sum = 0
  for _, it in ipairs(items or {}) do sum = sum + it.count end
  return sum
end

describe("Registration.unregister item-loss prevention", function()
  before_each(function()
    helpers.install_globals()
    package.loaded["scripts.companions"].destroy_companions = function() end
    Storage.init()
  end)

  it("flushes crafter output inventory to destination", function()
    local worker = make_worker({output = {{name = "iron-plate", count = 10}}})
    stage(worker)
    local destination = make_destination()

    Registration.unregister(worker.entity, destination)

    assert.are.equal(10, destination.inserted[Util.item_key("iron-plate", "normal")])
    assert.is_nil(next(worker._output._store))
    assert.is_nil(Storage.init().workers[worker.entity.unit_number])
  end)

  it("flushes requester chest to destination", function()
    local worker = make_worker({requester = {{name = "iron-ore", count = 4}}})
    stage(worker)
    local destination = make_destination()

    Registration.unregister(worker.entity, destination)

    assert.are.equal(4, destination.inserted[Util.item_key("iron-ore", "normal")])
    assert.is_nil(next(worker.companions.requester._chest._store))
  end)

  it("flushes crafter input inventory to destination", function()
    local worker = make_worker({input = {{name = "iron-ore", count = 7}}})
    stage(worker)
    local destination = make_destination()

    Registration.unregister(worker.entity, destination)

    assert.are.equal(7, destination.inserted[Util.item_key("iron-ore", "normal")])
    assert.is_nil(next(worker._input._store))
  end)

  it("flushes pending_returns to destination", function()
    local worker = make_worker({
      pending_returns = {[Util.item_key("copper-plate", "normal")] = 6},
    })
    stage(worker)
    local destination = make_destination()

    Registration.unregister(worker.entity, destination)

    assert.are.equal(6, destination.inserted[Util.item_key("copper-plate", "normal")])
    assert.is_nil(next(worker.pending_returns))
  end)

  it("spills overflow on the ground when destination is full", function()
    local worker = make_worker({output = {{name = "iron-plate", count = 12}}})
    stage(worker)
    local destination = make_destination(0)  -- no room, everything spills

    Registration.unregister(worker.entity, destination)

    assert.is_nil(next(destination.inserted))
    local spills = worker._surface.spills
    assert.are.equal(1, #spills)
    assert.are.equal("iron-plate", spills[1].stack.name)
    assert.are.equal(12, spills[1].stack.count)
    assert.are.same(worker.entity.position, spills[1].position)
    assert.is_nil(next(worker._output._store))
  end)

  it("spills only the overflow and keeps the rest in destination", function()
    local worker = make_worker({output = {{name = "iron-plate", count = 10}}})
    stage(worker)
    local destination = make_destination(4)  -- room for 4, 6 spill

    Registration.unregister(worker.entity, destination)

    assert.are.equal(4, destination.inserted[Util.item_key("iron-plate", "normal")])
    local spills = worker._surface.spills
    assert.are.equal(1, #spills)
    assert.are.equal(6, spills[1].stack.count)
  end)

  it("loses no items across all inventories and pending_returns", function()
    local worker = make_worker({
      input = {{name = "iron-ore", count = 3}},
      output = {{name = "iron-plate", count = 5}},
      modules = {{name = "effectivity-module", count = 2}},
      requester = {{name = "iron-ore", count = 4}},
      provider = {{name = "iron-gear-wheel", count = 1}},
      pending_returns = {[Util.item_key("copper-plate", "normal")] = 6},
    })
    local expected = 3 + 5 + 2 + 4 + 1 + 6
    stage(worker)
    local destination = make_destination()

    Registration.unregister(worker.entity, destination)

    local got = 0
    for _, count in pairs(destination.inserted) do got = got + count end
    assert.are.equal(expected, got)
    assert.are.equal(0, #worker._surface.spills)
    assert.is_nil(next(worker._input._store))
    assert.is_nil(next(worker._output._store))
    assert.is_nil(next(worker._modules._store))
    assert.is_nil(next(worker.companions.requester._chest._store))
    assert.is_nil(next(worker.companions.provider._chest._store))
    assert.is_nil(next(worker.pending_returns))
  end)

  it("clears an active job so intermediate outputs are not stranded", function()
    local worker = make_worker({
      output = {{name = "iron-gear-wheel", count = 8}},
      job = {
        state = "crafting",
        target = "iron-gear-wheel",
        quality = "normal",
        stack = {{item = "iron-gear-wheel", quality = "normal"}},
      },
    })
    stage(worker)
    local destination = make_destination()

    Registration.unregister(worker.entity, destination)

    assert.are.equal(8, destination.inserted[Util.item_key("iron-gear-wheel", "normal")])
    assert.is_nil(worker.job)
  end)

  it("destroys companions and removes the worker from storage", function()
    local destroyed = false
    package.loaded["scripts.companions"].destroy_companions = function()
      destroyed = true
    end
    local worker = make_worker()
    local root = stage(worker)
    local unit_number = worker.entity.unit_number

    Registration.unregister(worker.entity, make_destination())

    assert.is_true(destroyed)
    assert.is_nil(root.workers[unit_number])
    assert.is_nil(Storage.init().workers[unit_number])
    assert.is_nil(storage.status_keys[unit_number])
  end)

  it("is a no-op for an entity without a registered worker", function()
    local entity = make_entity({unit_number = 999})
    local destination = make_destination()

    Registration.unregister(entity, destination)

    assert.is_nil(next(destination.inserted))
  end)

  it("is a no-op for an entity without a unit_number", function()
    local destination = make_destination()
    Registration.unregister({valid = true}, destination)
    assert.is_nil(next(destination.inserted))
  end)
end)
