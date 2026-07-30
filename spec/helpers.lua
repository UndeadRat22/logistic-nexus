-- Factorio API mocks for unit testing.
-- Stubs the global tables that Factorio scripts expect to find:
-- defines, storage, game, script, commands, rendering, remote.

-- Deeply builds a nested table from a dot-separated path.
local function build_path(root, path)
  local current = root
  for part in string.gmatch(path, "[^%.]+") do
    current[part] = current[part] or {}
    current = current[part]
  end
  return current
end

local M = {}

-- Builds a `defines` table with nested sub-tables from dot paths.
-- e.g. M.make_defines({ "inventory.chest", "entity_status_diode.green" })
function M.make_defines(paths)
  local defines = {}
  for _, path in ipairs(paths) do
    build_path(defines, path)
  end
  return defines
end

-- The full set of defines paths used across all AG Mall modules.
function M.default_defines()
  return M.make_defines({
    "inventory.chest",
    "inventory.character_main",
    "inventory.character_guns",
    "inventory.character_ammo",
    "inventory.character_armor",
    "inventory.spider_trunk",
    "inventory.car_trunk",
    "inventory.cargo_wagon",
    "inventory.hub_main",
    "inventory.cargo_landing_pad_main",
    "inventory.crafter_input",
    "inventory.crafter_output",
    "inventory.assembling_machine_modules",
    "entity_status_diode.green",
    "entity_status_diode.red",
    "entity_status_diode.yellow",
    "logistic_member_index.logistic_container",
    "wire_connector_id.circuit_red",
    "wire_connector_id.circuit_green",
    "mouse_button_type.left",
    "mouse_button_type.right",
    "events.on_built_entity",
    "events.on_robot_built_entity",
    "events.script_raised_built",
    "events.script_raised_revive",
    "events.on_player_mined_entity",
    "events.on_robot_mined_entity",
    "events.on_entity_died",
    "events.script_raised_destroy",
    "events.on_marked_for_upgrade",
    "events.on_cancelled_upgrade",
    "events.on_gui_opened",
    "events.on_gui_click",
    "events.on_gui_elem_changed",
    "events.on_gui_text_changed",
    "events.on_gui_checked_state_changed",
    "events.on_gui_value_changed",
    "events.on_gui_confirmed",
    "events.on_gui_closed",
    "events.on_tick",
    "events.on_entity_logistic_slot_changed",
    "events.on_research_finished",
    "events.on_research_reversed",
    "events.on_technology_effects_reset",
  })
end

-- Installs mock globals so that requiring a module does not error.
function M.install_globals()
  _G.defines = M.default_defines()
  _G.storage = {}
  _G.game = { tick = 0, surfaces = {}, forces = {}, get_player = function() return nil end }
  _G.script = { active_mods = {} }
  _G.commands = {}
  _G.rendering = {}
  _G.remote = {}
  _G.prototypes = { item = {}, quality = {} }
end

-- Removes the mock globals (call in after_each if needed).
function M.uninstall_globals()
  _G.defines = nil
  _G.storage = nil
  _G.game = nil
  _G.script = nil
  _G.commands = nil
  _G.rendering = nil
  _G.remote = nil
  _G.prototypes = nil
end

-- ------------------------------------------------------------------
-- Data-stage mocks (used by data-final-fixes and entity spec files)
-- ------------------------------------------------------------------

function M.install_data_stage_util()
  _G.util = {
    by_pixel = function(x, y)
      return {x / 32, y / 32}
    end
  }
  _G.circuit_connector_definitions = {
    create_vector = function() return {} end
  }
  _G.universal_connector_template = {}
end

-- Minimal deep_copy for _G.table.deepcopy.
local function deep_copy(original)
  local copy
  if type(original) == "table" then
    copy = {}
    for key, value in next, original, nil do
      copy[deep_copy(key)] = deep_copy(value)
    end
    setmetatable(copy, deep_copy(getmetatable(original)))
  else
    copy = original
  end
  return copy
end

function M.install_table_deepcopy()
  _G.table = _G.table or {}
  _G.table.deepcopy = deep_copy
end

function M.make_base_assembling_machine(name)
  return {
    type = "assembling-machine",
    name = name,
    flags = {},
    crafting_categories = {"crafting"},
    graphics_set = {
      animation = {
        layers = {
          {filename = ""},
          {filename = ""}
        }
      }
    }
  }
end

function M.make_base_container(name)
  return {
    type = "logistic-container",
    name = name,
    flags = {}
  }
end

function M.make_base_inserter(name)
  return {
    type = "inserter",
    name = name,
    flags = {}
  }
end

-- Builds a mock _G.data table with minimal raw prototypes.
function M.make_data_raw(recipes)
  _G.data = {
    raw = {
      recipe = recipes or {
        ["transport-belt"] = {
          type = "recipe",
          name = "transport-belt",
          category = "pressing",
          ingredients = {{type = "item", name = "iron-plate", amount = 1}},
          results = {{type = "item", name = "transport-belt", amount = 1}}
        },
        ["iron-plate"] = {
          type = "recipe",
          name = "iron-plate",
          category = "smelting",
          ingredients = {{type = "item", name = "iron-ore", amount = 1}},
          results = {{type = "item", name = "iron-plate", amount = 1}}
        }
      },
      technology = {},
      ["assembling-machine"] = {
        ["assembling-machine-1"] = M.make_base_assembling_machine("assembling-machine-1"),
        ["assembling-machine-3"] = M.make_base_assembling_machine("assembling-machine-3")
      },
      ["logistic-container"] = {
        ["requester-chest"] = M.make_base_container("requester-chest"),
        ["active-provider-chest"] = M.make_base_container("active-provider-chest")
      },
      ["inserter"] = {
        ["fast-inserter"] = M.make_base_inserter("fast-inserter")
      }
    },
    extend = function(self, entries)
      for _, entry in ipairs(entries) do
        local category = self.raw[entry.type]
        if not category then
          category = {}
          self.raw[entry.type] = category
        end
        category[entry.name] = entry
      end
    end
  }
end

function M.make_settings()
  _G.settings = {
    startup = {
      ["logistic-nexus-excluded-categories"] = {value = ""}
    }
  }
end

-- ------------------------------------------------------------------
-- Shared test-data builders
-- ------------------------------------------------------------------

-- Builds a recipe mock suitable for runtime.recipes indexing.
function M.make_recipe(opts)
  opts = opts or {}
  local name = opts.name or "iron-plate"
  return {
    name = name,
    valid = opts.valid ~= false,
    enabled = opts.enabled ~= false,
    hidden = opts.hidden or false,
    energy = opts.energy or 1,
    category = opts.category or "crafting",
    products = opts.products or {{type = "item", name = name, amount = opts.amount or 1}},
    ingredients = opts.ingredients or {},
    has_category = function(cat)
      local cats = opts.categories or {crafting = true}
      return cats[cat] == true
    end
  }
end

function M.make_force(recipes)
  return { index = 1, recipes = recipes or {} }
end

function M.make_workshop(categories)
  return {
    valid = true,
    prototype = { crafting_categories = categories or {crafting = true} }
  }
end

-- Creates the standard iron-gear-wheel / iron-plate recipe chain used by
-- plan and worker tests for internal crafting.
function M.make_iron_gear_recipes(make_recipe)
  return {
    ["iron-gear-wheel"] = make_recipe({
      name = "iron-gear-wheel",
      ingredients = {{type = "item", name = "iron-plate", amount = 2}}
    }),
    ["iron-plate"] = make_recipe({
      name = "iron-plate",
      ingredients = {{type = "item", name = "iron-ore", amount = 1}}
    })
  }
end

-- ------------------------------------------------------------------
-- Module stubs
-- ------------------------------------------------------------------

function M.stub_status()
  return {
    set_custom_status = function() end,
    set_idle_status = function() end,
    set_blocked_status = function() end,
    set_no_network_status = function() end,
    set_no_shortage_status = function() end,
    set_working_status = function() end,
    set_finishing_status = function() end,
    set_goal_sprite = function() end,
    destroy_goal_sprite = function() end,
  }
end

function M.stub_companions()
  return {
    set_requester_requests = function() return true end,
    clear_requester_requests = function() end,
    freeze_requester_batch = function() end,
    configure_requester = function() end,
    ensure_companions = function(entity)
      return { requester = {valid = true}, provider = {valid = true} }
    end,
    destroy_companions = function() end,
    companion_layout = function() return {} end,
  }
end

function M.stub_network()
  return {
    requester_point = function(entity) return entity end,
    for_worker = function() return {} end,
    key = function() return "net-key" end,
    item_counts = function() return {} end,
    owner_counts = function() return {} end,
    owner_inventory = function(owner) return owner end,
    delivery_counts = function() return {} end,
    supply_snapshot = function() return {} end,
    is_internal_owner = function() return false end,
    position_in_construction_area = function() return true end,
  }
end

function M.stub_circuits()
  return {
    aggregate = function()
      return { priorities = {}, filters = {}, product_limit = 0 }
    end,
    effective_controls = function()
      return {
        priorities = {}, filters = {}, product_limit = 3,
        circuit = { priorities = {}, filters = {}, product_limit = 0 }
      }
    end
  }
end

-- Installs the common runtime/script module stubs into package.loaded.
-- Call before requiring the module under test.
function M.install_workshop_stubs()
  package.loaded["scripts.status"] = M.stub_status()
  package.loaded["scripts.companions"] = M.stub_companions()
  package.loaded["runtime.network"] = M.stub_network()
  package.loaded["scripts.circuits"] = M.stub_circuits()
end

return M
