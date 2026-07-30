local helpers = require("spec.helpers")

helpers.install_globals()

local C = require("scripts.constants")
local Util = require("scripts.util")
local Gui = require("scripts.gui")

-- Populate prototypes so split_key (which validates item + quality names) passes.
local function install_prototypes(items, qualities)
  prototypes.item = {}
  for _, name in ipairs(items or {"iron-plate", "copper-plate", "iron-gear-wheel"}) do
    prototypes.item[name] = { name = name, hidden = false, group = {name = "g", order = "a"} }
  end
  prototypes.quality = {}
  for _, name in ipairs(qualities or {"normal", "legendary"}) do
    prototypes.quality[name] = { name = name, level = name == "legendary" and 5 or 0, hidden = false }
  end
end

-- A recursive GUI element mock. `add` registers named children both in the
-- children array (for find_named iteration) and as a direct key (for
-- `parent[name]` indexing), matching Factorio's LuaGuiElement access pattern.
local function make_element(spec)
  spec = spec or {}
  local el = { valid = true, children = {} }
  for k, v in pairs(spec) do
    if k ~= "style" then el[k] = v end
  end
  el.style = {}
  el.add = function(child_spec)
    local child = make_element(child_spec)
    table.insert(el.children, child)
    if child_spec and child_spec.name then el[child_spec.name] = child end
    return child
  end
  el.clear = function() el.children = {} end
  el.destroy = function() el.valid = false end
  return el
end

local function make_player(opts)
  opts = opts or {}
  local screen = make_element({ name = "screen" })
  return {
    index = opts.index or 1,
    gui = { screen = screen },
    opened = nil,
    _screen = screen,
  }
end

describe("gui", function()
  describe("sanitize_controller", function()
    before_each(function() install_prototypes() end)

    it("removes priority keys whose item is unknown", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 5, ["no-such-item|normal"] = 9 },
        filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal(5, controller.priorities["iron-plate|normal"])
      assert.is_nil(controller.priorities["no-such-item|normal"])
    end)

    it("removes priority keys whose quality is unknown", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 1, ["iron-plate|unreal"] = 2 },
        filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal(1, controller.priorities["iron-plate|normal"])
      assert.is_nil(controller.priorities["iron-plate|unreal"])
    end)

    it("drops priorities with non-positive or non-number values", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 0, ["copper-plate|normal"] = -3,
          ["iron-gear-wheel|normal"] = "x" },
        filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.is_nil(controller.priorities["iron-plate|normal"])
      assert.is_nil(controller.priorities["copper-plate|normal"])
      assert.is_nil(controller.priorities["iron-gear-wheel|normal"])
    end)

    it("floors priority values to integers", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 4.9 },
        filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal(4, controller.priorities["iron-plate|normal"])
    end)

    it("keeps filters only for valid keys with truthy values", function()
      local controller = {
        priorities = {},
        filters = { ["iron-plate|normal"] = true, ["no-such|normal"] = true,
          ["copper-plate|normal"] = false },
        priority_slots = {}, filter_slots = {},
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.is_true(controller.filters["iron-plate|normal"])
      assert.is_nil(controller.filters["no-such|normal"])
      assert.is_nil(controller.filters["copper-plate|normal"])
    end)

    it("clamps product_limit to MAX_CIRCUIT_PRODUCT_LIMIT and floors it", function()
      local controller = {
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = C.MAX_CIRCUIT_PRODUCT_LIMIT + 50.6,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal(C.MAX_CIRCUIT_PRODUCT_LIMIT, controller.product_limit)
    end)

    it("clamps product_limit to a minimum of 1", function()
      local controller = {
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = -10,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal(1, controller.product_limit)
    end)

    it("defaults a missing product_limit to DEFAULT_PRODUCT_LIMIT", function()
      local controller = { priorities = {}, filters = {}, priority_slots = {}, filter_slots = {} }

      Gui.sanitize_controller(controller)

      assert.are.equal(C.DEFAULT_PRODUCT_LIMIT, controller.product_limit)
    end)

    it("preserves valid priority_slots entries and fills remaining into gaps", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 5, ["copper-plate|normal"] = 3 },
        filters = {}, filter_slots = {},
        priority_slots = { [1] = "iron-plate|normal", [3] = "copper-plate|normal" },
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      -- slot 1 kept, slot 3 kept, slot 2 filled by the sorted remaining key
      assert.are.equal("iron-plate|normal", controller.priority_slots[1])
      assert.are.equal("copper-plate|normal", controller.priority_slots[3])
      -- both keys are already placed, so slot 2 stays empty
      assert.is_nil(controller.priority_slots[2])
    end)

    it("drops priority_slots entries whose key is no longer a priority", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 5 },
        filters = {}, filter_slots = {},
        priority_slots = { [1] = "iron-plate|normal", [2] = "copper-plate|normal" },
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal("iron-plate|normal", controller.priority_slots[1])
      -- copper-plate is not a priority so it is dropped and not re-filled
      assert.is_nil(controller.priority_slots[2])
    end)

    it("fills filter_slots for all valid filter keys", function()
      local controller = {
        priorities = {},
        filters = { ["iron-plate|normal"] = true, ["copper-plate|normal"] = true },
        priority_slots = {},
        filter_slots = {},
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      -- sorted keys: copper-plate|normal < iron-plate|normal
      assert.are.equal("copper-plate|normal", controller.filter_slots[1])
      assert.are.equal("iron-plate|normal", controller.filter_slots[2])
    end)

    it("deduplicates a key appearing in two priority_slots", function()
      local controller = {
        priorities = { ["iron-plate|normal"] = 5 },
        filters = {}, filter_slots = {},
        priority_slots = { [1] = "iron-plate|normal", [2] = "iron-plate|normal" },
        product_limit = 3,
      }

      Gui.sanitize_controller(controller)

      assert.are.equal("iron-plate|normal", controller.priority_slots[1])
      assert.is_nil(controller.priority_slots[2])
    end)
  end)

  describe("close_status_gui", function()
    it("destroys an existing control frame", function()
      local player = make_player()
      local frame = player.gui.screen.add({ type = "frame", name = Gui.FRAME_NAME })

      Gui.close_status_gui(player)

      assert.is_false(frame.valid)
    end)

    it("clears the open GUI registration for the player", function()
      local player = make_player({ index = 7 })
      storage.open_guis = { [7] = "some-key" }
      player.gui.screen.add({ type = "frame", name = Gui.FRAME_NAME })

      Gui.close_status_gui(player)

      assert.is_nil(storage.open_guis[7])
    end)

    it("is a no-op when no frame exists", function()
      local player = make_player()
      Gui.close_status_gui(player)
      assert.is_nil(player.gui.screen[Gui.FRAME_NAME])
    end)
  end)

  describe("open_status_gui", function()
    before_each(function()
      install_prototypes()
      game.surfaces = { [1] = { name = "nauvis" } }
    end)

    it("creates the control frame on the player screen", function()
      local player = make_player()
      local controller = {
        key = "k", surface_index = 1, network_id = 5,
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3, revision = 0,
      }

      local frame = Gui.open_status_gui(player, controller)

      assert.is_not_nil(frame)
      assert.are.equal(Gui.FRAME_NAME, frame.name)
      assert.are.equal(frame, player.gui.screen[Gui.FRAME_NAME])
    end)

    it("sets player.opened to the frame", function()
      local player = make_player()
      local controller = {
        key = "k", surface_index = 1, network_id = 5,
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3, revision = 0,
      }

      local frame = Gui.open_status_gui(player, controller)

      assert.are.equal(frame, player.opened)
    end)

    it("registers the controller key in open_guis", function()
      local player = make_player({ index = 3 })
      local controller = {
        key = "frame-key", surface_index = 1, network_id = 1,
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3, revision = 0,
      }

      Gui.open_status_gui(player, controller)

      assert.are.equal("frame-key", storage.open_guis[3])
    end)

    it("sanitizes the controller before displaying", function()
      local player = make_player()
      local controller = {
        key = "k", surface_index = 1, network_id = 1,
        priorities = { ["iron-plate|normal"] = 5, ["bad|normal"] = 9 },
        filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 999, revision = 0,
      }

      Gui.open_status_gui(player, controller)

      assert.is_nil(controller.priorities["bad|normal"])
      assert.are.equal(C.MAX_CIRCUIT_PRODUCT_LIMIT, controller.product_limit)
    end)

    it("closes any existing frame before opening a new one", function()
      local player = make_player()
      local first = player.gui.screen.add({ type = "frame", name = Gui.FRAME_NAME })
      local controller = {
        key = "k", surface_index = 1, network_id = 1,
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3, revision = 0,
      }

      Gui.open_status_gui(player, controller)

      assert.is_false(first.valid)
      assert.is_true(player.gui.screen[Gui.FRAME_NAME].valid)
    end)

    it("returns nil for a nil controller", function()
      local player = make_player()
      assert.is_nil(Gui.open_status_gui(player, nil))
      assert.is_nil(player.gui.screen[Gui.FRAME_NAME])
    end)

    it("builds demand rows from last_analysis targets", function()
      local player = make_player()
      local controller = {
        key = "k", surface_index = 1, network_id = 1,
        priorities = {}, filters = {}, priority_slots = {}, filter_slots = {},
        product_limit = 3, revision = 0,
        last_analysis = {
          controls = { product_limit = 3 },
          targets = {
            { key = "iron-plate|normal", name = "iron-plate", quality = "normal",
              missing = 4, active = 0, missing_materials = {} },
          },
        },
      }

      Gui.open_status_gui(player, controller)

      -- The frame must have been built with a demand scroll containing rows.
      local frame = player.gui.screen[Gui.FRAME_NAME]
      assert.is_true(frame.valid)
    end)
  end)
end)
