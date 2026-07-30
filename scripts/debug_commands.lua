-- Logistic Nexus
-- Debug commands for diagnosing mall, construction, and allocation issues.
-- Registered by runtime/events.lua via M.register_commands().

local C = require("scripts.constants")
local Util = require("scripts.util")
local Network = require("runtime.network")
local Storage = require("runtime.storage")
local Recipes = require("runtime.recipes")
local Reservations = require("runtime.construction_reservations")

local M = {}

local PREFIX = "Logistic Nexus"

------------------------------------------------------------
-- HELPERS
------------------------------------------------------------

local function resolve_force(player)
  if player and player.force then return player.force end
  if game.forces and game.forces.player then return game.forces.player end
  return nil
end

-- Returns a workshop entity to drive recipe lookups: the player's selected
-- entity if it is a Nexus workshop, otherwise the first valid workshop in
-- storage.
local function find_workshop(player)
  local selected = player and player.selected
  if selected and selected.valid and C.WORKSHOP_NAMES[selected.name] then
    return selected
  end
  local root = Storage.init()
  for _, worker in pairs(root.workers or {}) do
    local entity = worker and worker.entity
    if entity and entity.valid then return entity end
  end
  return nil
end

local function emit(player)
  if player then return function(msg) player.print(msg) end end
  return function(msg) log(msg) end
end

------------------------------------------------------------
-- /logistic-nexus-debug <item-name>
-- Prints the recipe chain, ingredients, and products for an item.
------------------------------------------------------------
function M.debug_mall_item(player, item_name)
  if not player then return end
  local force = resolve_force(player)
  local workshop = find_workshop(player)
  if not (force and workshop) then
    player.print(PREFIX .. " debug: no workshop or force found.")
    return
  end
  local recipe, product_amount = Recipes.for_item(force, workshop, item_name)
  if not recipe then
    player.print(PREFIX .. " debug: no recipe found for " .. item_name .. ".")
    return
  end
  local ingredients = Util.counts_to_ingredients(Recipes.ingredients(recipe, 1, "normal"))
  local products = Util.counts_to_ingredients(Recipes.outputs(recipe, 1, "normal"))
  player.print(string.format(
    "%s debug: %s -> recipe %s (product x%d)",
    PREFIX, item_name, recipe.name, product_amount or 0))
  for _, ing in ipairs(ingredients) do
    player.print(string.format("  ingredient %s x%d", ing.name, ing.amount))
  end
  for _, prod in ipairs(products) do
    player.print(string.format("  product %s x%d", prod.name, prod.amount))
  end
end

------------------------------------------------------------
-- /logistic-nexus-debug-construction <item-name>
-- Prints construction ghost reservation status across networks.
------------------------------------------------------------
function M.debug_construction_item(player, item_name)
  if not (player and item_name and item_name ~= "") then return end
  local item_key = Util.item_key(item_name, "normal")
  local root = Storage.init()
  local found_network = false
  local found_reservation = false
  for _, frame in pairs(root.mainframes or {}) do
    local network = frame.network
    if network and network.valid then
      found_network = true
      local network_key = Network.key(network, frame.surface_index or 0)
      local reserved = Reservations.get(network_key, item_key)
      if reserved > 0 then
        player.print(string.format(
          "%s construction debug: %s reserved=%d network=%s",
          PREFIX, item_name, reserved, tostring(network_key)))
        found_reservation = true
      end
    end
  end
  if not found_network then
    player.print(PREFIX .. " construction debug: no logistic networks found.")
  elseif not found_reservation then
    player.print(PREFIX .. " construction debug: no reservations for " .. item_name .. ".")
  end
end

------------------------------------------------------------
-- /logistic-nexus-status
-- Prints the network allocation analysis from the mainframe.
------------------------------------------------------------
function M.debug_status(command)
  local player = command and command.player_index and game.get_player(command.player_index)
  local print = emit(player)
  local root = Storage.init()
  local analysis
  for _, frame in pairs(root.mainframes or {}) do
    if frame.last_analysis then analysis = frame.last_analysis; break end
  end
  if not analysis then
    print(PREFIX .. " status: no allocation analysis available yet.")
    return
  end
  print(string.format(
    "%s status: %d workers, %d idle, %d assigned; %d targets (tick %d).",
    PREFIX,
    analysis.worker_count or 0,
    analysis.idle_count or 0,
    analysis.assigned_count or 0,
    #(analysis.targets or {}),
    analysis.tick or game.tick))
  for _, target in ipairs(analysis.targets or {}) do
    print(string.format("  %s missing=%d remaining=%d",
      Util.status_item_name(target.name, target.quality),
      target.missing or 0,
      target.remaining or 0))
  end
end

------------------------------------------------------------
-- Command registration
------------------------------------------------------------
local function on_debug_mall(command)
  local player = command and command.player_index and game.get_player(command.player_index)
  if not player then return end
  local item_name = command.parameter
  if not item_name or item_name == "" then item_name = "concrete" end
  M.debug_mall_item(player, item_name)
end

local function on_debug_construction(command)
  local player = command and command.player_index and game.get_player(command.player_index)
  if not player then return end
  local item_name = command.parameter
  if not item_name or item_name == "" then item_name = "concrete" end
  M.debug_construction_item(player, item_name)
end

local function on_status(command)
  M.debug_status(command)
end

function M.register_commands()
  commands.add_command("logistic-nexus-debug",
    "Print recipe chain and plan trace for an item.", on_debug_mall)
  commands.add_command("logistic-nexus-debug-construction",
    "Print construction ghost counts and reservations for an item.", on_debug_construction)
  commands.add_command("logistic-nexus-status",
    "Print network allocation analysis.", on_status)
end

return M
