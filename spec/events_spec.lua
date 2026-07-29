local helpers = require("spec.helpers")

helpers.install_globals()

-- Stub Registration before loading Events.
package.loaded["scripts.registration"] = {
  sync_barrelled_recipes = function() end,
  rebuild_workshops = function() end
}

local Events = require("scripts.events")
local Brain = require("scripts.brain")
local C = require("scripts.constants")

describe("events register_events", function()
  it("registers assess_all_workshops on nth_tick with ASSESS_INTERVAL", function()
    local captured_interval = nil
    local captured_handler = nil

    _G.script.on_nth_tick = function(interval, handler)
      captured_interval = interval
      captured_handler = handler
    end

    _G.script.on_init = function() end
    _G.script.on_configuration_changed = function() end
    _G.script.on_event = function() end
    _G.commands.add_command = function() end

    Events.register_events()

    assert.are.equal(C.ASSESS_INTERVAL, captured_interval)
    assert.are.equal(Brain.assess_all_workshops, captured_handler)
  end)
end)

describe("on_configuration_changed", function()
  it("clears stale upgrade_marked entries", function()
    storage.upgrade_marked = helpers.make_upgrade_marked_entries()

    Events.on_configuration_changed()

    assert.are.same({}, storage.upgrade_marked)
  end)
end)

describe("on_gui_opened (RC-1)", function()
  local Gui = require("scripts.gui")

  before_each(function()
    -- Ensure storage is initialized
    storage.workshops = {}
    storage.brains = {}
    _G.game = {
      tick = 0,
      surfaces = {},
      forces = {},
      get_player = function(idx)
        return _G.game._players and _G.game._players[idx]
      end
    }
  end)

  it("opens the status GUI when clicking a workshop instead of suppressing it", function()
    local gui_opened = false

    local player = {
      valid = true,
      opened = nil,
      surface = {
        find_logistic_network_by_position = function() return nil end
      },
      force = {name = "player"},
      position = {x = 0, y = 0},
      gui = {screen = {}},
      print = function() end
    }
    _G.game._players = {[1] = player}

    -- Stub Gui.get_brain_for_player to return a fake brain,
    -- and Gui.open_status_gui to track the call.
    local original_get_brain = Gui.get_brain_for_player
    local original_open = Gui.open_status_gui
    Gui.get_brain_for_player = function() return {last_analysis = {}} end
    Gui.open_status_gui = function(p, brain)
      gui_opened = true
      p.opened = "frame"
    end

    local entity = {
      valid = true,
      name = C.WORKSHOP_NAME,
      unit_number = 42,
      surface = player.surface,
      force = player.force,
      position = {x = 0, y = 0}
    }

    Events.on_gui_opened({entity = entity, player_index = 1})

    -- Restore stubs
    Gui.get_brain_for_player = original_get_brain
    Gui.open_status_gui = original_open

    assert.is_true(gui_opened,
      "clicking a workshop should open the status GUI, not suppress it")
  end)

  it("does not nil out player.opened when opening workshop GUI", function()
    local player = {
      valid = true,
      opened = nil,
      surface = {
        find_logistic_network_by_position = function() return nil end
      },
      force = {name = "player"},
      position = {x = 0, y = 0},
      gui = {screen = {}},
      print = function() end
    }
    _G.game._players = {[1] = player}

    local original_get_brain = Gui.get_brain_for_player
    local original_open = Gui.open_status_gui
    Gui.get_brain_for_player = function() return {last_analysis = {}} end
    -- Simulate what the real function does: set player.opened to the frame
    Gui.open_status_gui = function(p, brain)
      p.opened = "frame"
    end

    local entity = {
      valid = true,
      name = C.WORKSHOP_NAME,
      unit_number = 42,
      surface = player.surface,
      force = player.force,
      position = {x = 0, y = 0}
    }

    Events.on_gui_opened({entity = entity, player_index = 1})

    Gui.get_brain_for_player = original_get_brain
    Gui.open_status_gui = original_open

    assert.is_not_nil(player.opened,
      "player.opened should not be nilled out — the status GUI should be opened")
  end)

  it("ignores non-workshop entities", function()
    local player = {
      valid = true,
      opened = "something",
      surface = {find_logistic_network_by_position = function() return nil end},
      force = {name = "player"},
      position = {x = 0, y = 0},
      gui = {screen = {}},
      print = function() end
    }
    _G.game._players = {[1] = player}

    local gui_opened = false
    local original_open = Gui.open_status_gui
    Gui.open_status_gui = function() gui_opened = true end

    Events.on_gui_opened({
      entity = {valid = true, name = "assembling-machine-3", unit_number = 1},
      player_index = 1
    })

    Gui.open_status_gui = original_open

    assert.is_false(gui_opened, "should not open status GUI for non-workshop entities")
    assert.are.equal("something", player.opened,
      "player.opened should be untouched for non-workshop entities")
  end)
end)
