local C = require("scripts.constants")
local Util = require("scripts.util")

local M = {}

local function supported_category(workshop, recipe)
  local categories = workshop and workshop.prototype and workshop.prototype.crafting_categories
  for key, value in pairs(categories or {}) do
    local category = type(key) == "string" and key or value
    if type(category) == "string" and recipe.has_category(category) then return true end
  end
  return false
end

local function visible_to_mall(recipe)
  return not recipe.hidden
      or string.sub(recipe.name, 1, #C.BARRELLED_RECIPE_PREFIX) == C.BARRELLED_RECIPE_PREFIX
end

function M.ingredients(recipe, crafts, quality)
  local result = {}
  quality = Util.quality_name(quality)
  for _, ingredient in pairs(recipe and recipe.ingredients or {}) do
    local amount = Util.fixed_ingredient_amount(ingredient)
    if ingredient.type ~= "item" or not amount then return nil end
    Util.add_count(result, ingredient.name, amount * (crafts or 1), quality)
  end
  return result
end

function M.outputs(recipe, crafts, quality)
  local result = {}
  quality = Util.quality_name(quality)
  for _, product in pairs(recipe and recipe.products or {}) do
    local amount = Util.fixed_product_amount(product)
    if product.type ~= "item" or not amount then return nil end
    Util.add_count(result, product.name, amount * (crafts or 1), quality)
  end
  return result
end

local function product_amount(recipe, item_name)
  local total
  for _, product in pairs(recipe.products or {}) do
    if product.type ~= "item" then return nil end
    local amount = Util.fixed_product_amount(product)
    if not amount then return nil end
    if product.name == item_name then total = (total or 0) + amount end
  end
  return total
end

function M.invalidate(force)
  if not storage.logistic_nexus_v3 then return end
  storage.logistic_nexus_v3.recipe_indexes = storage.logistic_nexus_v3.recipe_indexes or {}
  if force then storage.logistic_nexus_v3.recipe_indexes[force.index] = nil
  else storage.logistic_nexus_v3.recipe_indexes = {} end
end

local function build_index(force, workshop)
  local index = {}
  for _, recipe in pairs(force.recipes or {}) do
    if recipe.valid and recipe.enabled and visible_to_mall(recipe)
        and supported_category(workshop, recipe)
        and M.ingredients(recipe, 1, "normal") then
      for _, product in pairs(recipe.products or {}) do
        local amount = product.type == "item" and product_amount(recipe, product.name)
        if amount then
          index[product.name] = index[product.name] or {}
          index[product.name][#index[product.name] + 1] = {
            name = recipe.name,
            amount = amount,
            named = recipe.name == product.name,
            energy = recipe.energy or 0
          }
        end
      end
    end
  end
  for _, candidates in pairs(index) do
    table.sort(candidates, function(a, b)
      if a.named ~= b.named then return a.named end
      if a.energy ~= b.energy then return a.energy < b.energy end
      return a.name < b.name
    end)
  end
  return index
end

function M.for_item(force, workshop, item_name)
  if not (force and workshop and workshop.valid) then return nil end
  local root = storage.logistic_nexus_v3
  root.recipe_indexes = root.recipe_indexes or {}
  local index = root.recipe_indexes[force.index]
  if not index then
    index = build_index(force, workshop)
    root.recipe_indexes[force.index] = index
  end
  local entry = index[item_name] and index[item_name][1]
  local recipe = entry and force.recipes[entry.name]
  if recipe and recipe.valid and recipe.enabled and supported_category(workshop, recipe) then
    return recipe, entry.amount
  end
  return nil
end

return M
