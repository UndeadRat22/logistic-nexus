-- Logistic Nexus
-- Construction reservations with TTL.
-- Prevents duplicate construction jobs across workshops for the same item:
-- when demand.finalize subtracts reserved counts, two workshops assigned the
-- same item no longer both build the full amount.
-- Reservations live in Storage.init().construction_reservations, keyed by
-- network_key .. "|" .. item_key, each entry {count=N, tick=game.tick}.

local C = require("scripts.constants")
local Util = require("scripts.util")
local Network = require("runtime.network")
local Storage = require("runtime.storage")

local M = {}

local function store()
  local root = Storage.init()
  if not root.construction_reservations then
    root.construction_reservations = {}
  end
  return root.construction_reservations
end

local function full_key(network_key, item_key)
  return (network_key or "") .. "|" .. item_key
end

local function expired(entry)
  return not entry or (game.tick - (entry.tick or 0)) > C.CONSTRUCTION_RESERVATION_TTL
end

-- Reserve up to `count` against a shared cap of `target`; returns the amount
-- actually reserved (so callers can track per-workshop allocations).
function M.reserve(network_key, item_key, count, target)
  local s = store()
  local full = full_key(network_key, item_key)
  local entry = s[full]
  local existing = (not expired(entry)) and (entry.count or 0) or 0
  local room = math.max(0, (target or 0) - existing)
  local reserved = math.min(count or 0, room)
  if reserved > 0 then
    if expired(entry) then
      entry = { count = 0, tick = game.tick }
      s[full] = entry
    end
    entry.count = entry.count + reserved
    entry.tick = game.tick
  end
  return reserved
end

-- Returns the reserved count, or 0 if the reservation is missing/expired.
function M.get(network_key, item_key)
  local entry = store()[full_key(network_key, item_key)]
  if expired(entry) then return 0 end
  return entry.count or 0
end

-- Decrements a reservation by `count`; removes it at (or below) zero.
function M.release(network_key, item_key, count)
  local s = store()
  local full = full_key(network_key, item_key)
  local entry = s[full]
  if expired(entry) then
    if entry then s[full] = nil end
    return 0
  end
  local removed = math.min(count or 0, entry.count or 0)
  entry.count = entry.count - removed
  if entry.count <= 0 then
    s[full] = nil
  end
  return removed
end

-- Clamp reservations for `network_key` to live request counts (keyed by
-- item_key) and drop stale/expired entries. Items absent from live_counts are
-- treated as no longer requested and removed.
function M.prune(network_key, live_counts)
  local s = store()
  local prefix = (network_key or "") .. "|"
  for full, entry in pairs(s) do
    if full:sub(1, #prefix) == prefix then
      if expired(entry) then
        s[full] = nil
      else
        local item_key = full:sub(#prefix + 1)
        local live = live_counts and live_counts[item_key]
        if live then
          if entry.count > live then entry.count = live end
          if entry.count <= 0 then s[full] = nil end
        else
          s[full] = nil
        end
      end
    end
  end
end

-- Releases reservations for each item_to_place_this of a built entity, across
-- every construction network covering its position.
function M.release_for_built_entity(entity)
  if not (entity and entity.valid) then return end
  local surface = entity.surface
  local force = entity.force
  if not (surface and force) then return end
  local items = entity.prototype and entity.prototype.items_to_place_this
  if not items then return end
  local networks
  local ok = pcall(function()
    networks = surface.find_logistic_networks_by_construction_area(
      {{entity.position.x, entity.position.y}, {entity.position.x, entity.position.y}},
      force
    )
  end)
  if not ok or not networks then return end
  local quality = entity.quality
  for _, item in pairs(items) do
    local count = item.count or 0
    if count > 0 and item.name then
      local item_key = Util.item_key(item.name, quality)
      for _, network in pairs(networks) do
        if network and network.valid then
          local network_key = Network.key(network, surface.index)
          if network_key then
            M.release(network_key, item_key, count)
          end
        end
      end
    end
  end
end

return M
