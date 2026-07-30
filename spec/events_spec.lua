local helpers = require("spec.helpers")

helpers.install_globals()

-- Track calls to stubbed modules
local calls

local function reset_calls()
  calls = {}
end

local function track(name)
  return function(...) calls[name] = (calls[name] or 0) + 1 end
end

-- Stub all dependencies of events.lua
local stub_root

local function install_stubs()
  reset_calls()
  stub_root = {
    workers = {}, mainframes = {}, worker_due = {}, upgrades = {},
    settings = {mf_cycle_ticks = 600, factory_poll_ticks = 300, abort_timeout_ticks = 7200},
    next_topology_tick = 0,
  }

  package.loaded["runtime.storage"] = {
    init = function() return stub_root end,
    root = function() return stub_root end,
    settings = function() return stub_root.settings end,
    take_due_workers = function() return {} end,
    schedule_worker = track("schedule_worker"),
    reschedule_all_workers = track("reschedule_all"),
  }

  package.loaded["runtime.registration"] = {
    register = track("register"),
    unregister = track("unregister"),
    unregister_companion = track("unregister_companion"),
    sync_recipes = track("sync_recipes"),
    scan_existing = track("scan_existing"),
    capture_legacy = function() return nil end,
    install_legacy_configs = function() end,
  }

  package.loaded["runtime.topology"] = {
    reconcile = track("reconcile"),
    for_entity = function() return nil end,
    mark_due = function() end,
  }

  package.loaded["runtime.mainframe"] = {
    process_all = track("mainframe_process_all"),
    process_frame = function() end,
  }

  package.loaded["runtime.worker"] = {
    poll = function() return "idle" end,
    force_purge = function() end,
    is_idle = function() return true end,
    promised_output = function() return nil end,
    assign = function() return false end,
  }

  package.loaded["scripts.gui"] = {
    open_status_gui = function() end,
    close_status_gui = function() end,
    refresh_open_guis = track("gui_refresh"),
    on_gui_click = function() return false end,
    on_gui_elem_changed = function() end,
    on_gui_text_changed = function() end,
    on_gui_checked_state_changed = function() end,
    on_gui_value_changed = function() end,
    on_gui_confirmed = function() end,
    FRAME_NAME = "logistic-nexus-control-frame",
  }

  package.loaded["scripts.status"] = helpers.stub_status()
  package.loaded["scripts.companions"] = helpers.stub_companions()
  package.loaded["scripts.circuits"] = helpers.stub_circuits()
end

local Events

before_each(function()
  helpers.install_globals()
  install_stubs()
  _G.script = { active_mods = {} }
  calls = {}
  -- Require fresh each time
  package.loaded["runtime.events"] = nil
  Events = require("runtime.events")
end)

describe("events", function()
  describe("on_built", function()
    it("registers workshop entities", function()
      Events.on_built({
        entity = {valid = true, name = "logistic-nexus-workshop", unit_number = 1}
      })
      assert.are.equal(1, calls.register)
    end)

    it("ignores non-workshop entities", function()
      Events.on_built({
        entity = {valid = true, name = "iron-chest", unit_number = 2}
      })
      assert.is_nil(calls.register)
    end)

    it("ignores invalid entities", function()
      Events.on_built({
        entity = {valid = false, name = "logistic-nexus-workshop"}
      })
      assert.is_nil(calls.register)
    end)
  end)

  describe("on_removed", function()
    it("unregisters workshop entities", function()
      Events.on_removed({
        entity = {valid = true, name = "logistic-nexus-workshop", unit_number = 1}
      })
      assert.are.equal(1, calls.unregister)
    end)

    it("unregisters companion entities", function()
      local C = require("scripts.constants")
      Events.on_removed({
        entity = {valid = true, name = C.REQUESTER_NAME, unit_number = 2}
      })
      assert.are.equal(1, calls.unregister_companion)
    end)

    it("ignores unrelated entities", function()
      Events.on_removed({
        entity = {valid = true, name = "iron-chest", unit_number = 3}
      })
      assert.is_nil(calls.unregister)
      assert.is_nil(calls.unregister_companion)
    end)
  end)

  describe("on_marked_for_upgrade", function()
    it("stores entity in upgrades table", function()
      local root = require("runtime.storage").init()
      Events.on_marked_for_upgrade({
        entity = {valid = true, unit_number = 1}
      })
      assert.is_not_nil(root.upgrades[1])
    end)

    it("ignores entities without unit_number", function()
      local root = require("runtime.storage").init()
      Events.on_marked_for_upgrade({
        entity = {valid = true}
      })
      -- No crash, nothing stored
      local count = 0
      for _ in pairs(root.upgrades) do count = count + 1 end
      assert.are.equal(0, count)
    end)
  end)

  describe("on_cancelled_upgrade", function()
    it("removes entity from upgrades table", function()
      local root = require("runtime.storage").init()
      root.upgrades[1] = {valid = true, unit_number = 1}
      Events.on_cancelled_upgrade({
        entity = {valid = true, unit_number = 1}
      })
      assert.is_nil(root.upgrades[1])
    end)
  end)

  describe("on_tick", function()
    it("calls mainframe process_all", function()
      Events.on_tick()
      assert.are.equal(1, calls.mainframe_process_all)
    end)

    it("calls gui refresh on correct tick", function()
      local C = require("scripts.constants")
      game.tick = C.GUI_REFRESH_INTERVAL
      Events.on_tick()
      assert.are.equal(1, calls.gui_refresh)
    end)

    it("does not call gui refresh on wrong tick", function()
      local C = require("scripts.constants")
      game.tick = C.GUI_REFRESH_INTERVAL - 1
      Events.on_tick()
      assert.is_nil(calls.gui_refresh)
    end)
  end)
end)
