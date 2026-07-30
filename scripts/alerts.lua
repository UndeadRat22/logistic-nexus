-- Logistic Nexus
-- Flying-text alerts for blocked items, with per-item cooldown.

local C = require("scripts.constants")
local Util = require("scripts.util")

local M = {}

function M.should_alert(brain, item_name, tick)
  if not brain then return true end
  brain.last_alerts = brain.last_alerts or {}
  local last = brain.last_alerts[item_name]
  if not last then return true end
  return tick - last >= C.ALERT_COOLDOWN_TICKS
end

function M.record_alert(brain, item_name, tick)
  if not brain then return end
  brain.last_alerts = brain.last_alerts or {}
  brain.last_alerts[item_name] = tick
end

function M.alert_blocked_item(brain, workshop_data, item_name, blocked_reason, tick)
  if not M.should_alert(brain, item_name, tick) then
    return
  end

  M.record_alert(brain, item_name, tick)

  local entity = workshop_data and workshop_data.entity
  if not (entity and entity.valid and entity.surface) then
    return
  end

  local display = Util.status_item_name(item_name, "normal")
  local text = {"logistic-nexus.alert-blocked", display, blocked_reason or "unknown"}

  local ok = pcall(function()
    entity.surface.create_local_flying_text({
      position = entity.position,
      text = text,
    })
  end)

  if not ok then
    pcall(function()
      entity.surface.create_entity({
        name = "flying-text",
        position = entity.position,
        text = text,
      })
    end)
  end
end

return M
