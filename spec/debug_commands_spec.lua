local helpers = require("spec.helpers")

helpers.install_globals()

-- Tracks player.print output across a test.
local prints
local player
local force
local workshop_entity

local Network, Storage, Recipes, Reservations, Util, DebugCommands

-- Loads the real runtime modules (other specs may have stubbed them) and a
-- fresh copy of the module under test.
local function load_real_modules()
  for _, mod in ipairs({
    "scripts.util", "scripts.constants",
    "runtime.network", "runtime.storage", "runtime.recipes",
    "runtime.construction_reservations", "scripts.debug_commands",
  }) do
    package.loaded[mod] = nil
  end
  Network = require("runtime.network")
  Storage = require("runtime.storage")
  Recipes = require("runtime.recipes")
  Reservations = require("runtime.construction_reservations")
  Util = require("scripts.util")
  DebugCommands = require("scripts.debug_commands")
end

before_each(function()
  helpers.install_globals()
  storage.logistic_nexus_v3 = {}
  game.tick = 0
  prints = {}
  force = { index = 1, recipes = {} }
  workshop_entity = {
    valid = true,
    name = "logistic-nexus-workshop",
    unit_number = 1,
    force = force,
  }
  player = {
    force = force,
    selected = workshop_entity,
    print = function(msg) table.insert(prints, msg) end,
  }
  game.get_player = function() return player end
  game.forces = { player = force }
  load_real_modules()
end)

after_each(function()
  package.loaded["scripts.debug_commands"] = nil
end)

local function printed_contains(substr)
  for _, msg in ipairs(prints) do
    if string.find(msg, substr, 1, true) then return true end
  end
  return false
end

describe("debug commands", function()
  describe("register_commands", function()
    it("registers all three debug commands via commands.add_command", function()
      local registered = {}
      _G.commands = { add_command = function(name, desc, cb) registered[name] = cb end }
      DebugCommands.register_commands()
      assert.is_not_nil(registered["logistic-nexus-debug"])
      assert.is_not_nil(registered["logistic-nexus-debug-construction"])
      assert.is_not_nil(registered["logistic-nexus-status"])
    end)
  end)

  describe("debug_mall_item", function()
    before_each(function()
      local recipe = helpers.make_recipe({
        name = "concrete",
        ingredients = {{type = "item", name = "iron-ore", amount = 2}},
        products = {{type = "item", name = "concrete", amount = 1}},
      })
      Recipes.for_item = function() return recipe, 1 end
    end)

    it("prints recipe info to the player for a valid item", function()
      DebugCommands.debug_mall_item(player, "concrete")
      assert.is_true(printed_contains("recipe"))
      assert.is_true(printed_contains("concrete"))
      assert.is_true(printed_contains("ingredient"))
    end)

    it("prints no recipe found for an invalid item", function()
      Recipes.for_item = function() return nil, nil end
      DebugCommands.debug_mall_item(player, "does-not-exist")
      assert.is_true(printed_contains("no recipe found"))
      assert.is_true(printed_contains("does-not-exist"))
    end)

    it("defaults to concrete when the command parameter is empty", function()
      local called_with
      Recipes.for_item = function(_, _, item_name) called_with = item_name; return nil, nil end
      local registered = {}
      _G.commands = { add_command = function(name, desc, cb) registered[name] = cb end }
      DebugCommands.register_commands()
      registered["logistic-nexus-debug"]({player_index = 1, parameter = ""})
      assert.are.equal("concrete", called_with)
    end)

    it("defaults to concrete when the command parameter is nil", function()
      local called_with
      Recipes.for_item = function(_, _, item_name) called_with = item_name; return nil, nil end
      local registered = {}
      _G.commands = { add_command = function(name, desc, cb) registered[name] = cb end }
      DebugCommands.register_commands()
      registered["logistic-nexus-debug"]({player_index = 1, parameter = nil})
      assert.are.equal("concrete", called_with)
    end)
  end)

  describe("debug_status", function()
    it("prints the mainframe last_analysis summary", function()
      local root = Storage.init()
      root.mainframes = {
        ["net1"] = {
          last_analysis = {
            tick = 100,
            worker_count = 5,
            idle_count = 2,
            assigned_count = 3,
            targets = {
              {name = "iron-plate", quality = "normal", missing = 10, remaining = 4}
            }
          }
        }
      }
      DebugCommands.debug_status({player_index = 1})
      assert.is_true(printed_contains("5 workers"))
      assert.is_true(printed_contains("2 idle"))
      assert.is_true(printed_contains("3 assigned"))
      assert.is_true(printed_contains("iron-plate"))
    end)

    it("prints a no-analysis message when no mainframe has run yet", function()
      DebugCommands.debug_status({player_index = 1})
      assert.is_true(printed_contains("no allocation analysis"))
    end)
  end)

  describe("debug_construction_item", function()
    it("prints the reserved count for the item across networks", function()
      local root = Storage.init()
      local network = { valid = true, force = { index = 1 }, network_id = 7 }
      root.mainframes = { ["net1"] = { network = network, surface_index = 1 } }
      local net_key = Network.key(network, 1)
      Reservations.reserve(net_key, Util.item_key("iron-plate", "normal"), 5, 10)

      DebugCommands.debug_construction_item(player, "iron-plate")

      assert.is_true(printed_contains("reserved=5"))
      assert.is_true(printed_contains("iron-plate"))
    end)

    it("prints a no-reservations message when nothing is reserved", function()
      local root = Storage.init()
      local network = { valid = true, force = { index = 1 }, network_id = 7 }
      root.mainframes = { ["net1"] = { network = network, surface_index = 1 } }

      DebugCommands.debug_construction_item(player, "iron-plate")

      assert.is_true(printed_contains("no reservations"))
    end)

    it("prints no-networks message when no mainframes exist", function()
      DebugCommands.debug_construction_item(player, "iron-plate")
      assert.is_true(printed_contains("no logistic networks"))
    end)
  end)
end)
