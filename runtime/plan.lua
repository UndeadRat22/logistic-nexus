local Util = require("scripts.util")
local Recipes = require("runtime.recipes")

local M = {}

local function consume(counts, key, amount)
  local used = math.min(counts[key] or 0, amount)
  counts[key] = (counts[key] or 0) - used
  if counts[key] <= 0 then counts[key] = nil end
  return used
end

function M.ballpark(workshop, force, target_name, quality, supply, excluded, craft_count)
  craft_count = craft_count or 1
  local ledger = Util.copy_counts(supply)
  local local_buffer, requests, steps = {}, {}, {}
  local trail = {}
  quality = Util.quality_name(quality)

  if excluded and excluded[target_name] then
    return nil, {reason = "excluded", item = {name = target_name, quality = quality, amount = 1}}
  end

  local satisfy
  satisfy = function(name, amount, item_quality)
    if excluded and excluded[name] then
      return false, {reason = "excluded", item = {name = name, quality = item_quality, amount = amount}}
    end
    local key = Util.item_key(name, item_quality)
    amount = amount - consume(local_buffer, key, amount)
    if amount <= 0 then return true end

    local network_used = consume(ledger, key, amount)
    if network_used > 0 then
      requests[key] = (requests[key] or 0) + network_used
      amount = amount - network_used
    end
    if amount <= 0 then return true end

    if trail[key] then
      return false, {reason = "cycle", item = {name = name, quality = item_quality, amount = amount}}
    end
    local recipe, product_amount = Recipes.for_item(force, workshop, name)
    if not (recipe and product_amount and product_amount > 0) then
      return false, {reason = "missing-material", item = {name = name, quality = item_quality, amount = amount}}
    end

    local crafts = math.ceil(amount / product_amount)
    local ingredients = Recipes.ingredients(recipe, crafts, item_quality)
    local outputs = Recipes.outputs(recipe, crafts, item_quality)
    if not (ingredients and outputs) then
      return false, {reason = "unsupported", item = {name = name, quality = item_quality, amount = amount}}
    end

    trail[key] = true
    for ingredient_key, ingredient_amount in pairs(ingredients) do
      local ingredient_name, ingredient_quality = Util.split_item_key(ingredient_key)
      local ok, blocked = satisfy(ingredient_name, ingredient_amount, ingredient_quality)
      if not ok then trail[key] = nil; return false, blocked end
    end
    trail[key] = nil

    steps[#steps + 1] = {
      item = name,
      quality = item_quality,
      recipe_name = recipe.name,
      crafts = crafts,
      ingredients = ingredients,
      outputs = outputs
    }
    for output_key, output_amount in pairs(outputs) do
      local_buffer[output_key] = (local_buffer[output_key] or 0) + output_amount
    end
    if consume(local_buffer, key, amount) < amount then
      return false, {reason = "unsupported-output", item = {name = name, quality = item_quality, amount = amount}}
    end
    return true
  end

  local root_recipe, product_amount = Recipes.for_item(force, workshop, target_name)
  if not (root_recipe and product_amount) then
    return nil, {reason = "uncraftable", item = {name = target_name, quality = quality, amount = 1}}
  end
  local root_ingredients = Recipes.ingredients(root_recipe, craft_count, quality)
  local root_outputs = Recipes.outputs(root_recipe, craft_count, quality)
  if not (root_ingredients and root_outputs) then
    return nil, {reason = "unsupported", item = {name = target_name, quality = quality, amount = craft_count}}
  end
  for key, amount in pairs(root_ingredients) do
    local name, ingredient_quality = Util.split_item_key(key)
    local ok, blocked = satisfy(name, amount, ingredient_quality)
    if not ok then return nil, blocked end
  end
  steps[#steps + 1] = {
    item = target_name,
    quality = quality,
    recipe_name = root_recipe.name,
    crafts = craft_count,
    ingredients = root_ingredients,
    outputs = root_outputs,
    final = true
  }

  local used = {}
  for key, original in pairs(supply) do
    local amount = original - (ledger[key] or 0)
    if amount > 0 then used[key] = amount end
  end
  return {
    target = target_name,
    quality = quality,
    product_amount = product_amount * craft_count,
    batch_count = craft_count,
    requests = requests,
    steps = steps,
    supply_after = ledger,
    supply_used = used
  }
end

-- Binary-search for the maximum number of batches (1..max_batches) whose
-- ingredients the supply can cover. Feasibility is monotonic: if N batches
-- fit, so do all counts below N, since fewer batches need less supply.
-- Returns the highest-feasible plan, or nil when even a single batch fails.
function M.ballpark_batch(workshop, force, target_name, quality, supply, max_batches, excluded)
  max_batches = max_batches or 1
  if max_batches <= 1 then
    return M.ballpark(workshop, force, target_name, quality, supply, excluded, 1)
  end
  local low, high, best = 1, max_batches, nil
  while low <= high do
    local mid = math.floor((low + high) / 2)
    local plan = M.ballpark(workshop, force, target_name, quality, supply, excluded, mid)
    if plan then
      best = plan
      low = mid + 1
    else
      high = mid - 1
    end
  end
  return best
end

return M
