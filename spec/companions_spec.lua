local helpers = require("spec.helpers")

helpers.install_globals()
helpers.install_workshop_stubs()

-- Load the real companions + network modules against the status stub.
package.loaded["scripts.companions"] = nil
package.loaded["runtime.network"] = nil

local C = require("scripts.constants")
local Util = require("scripts.util")
local Companions = require("scripts.companions")

-- A logistic section mock that records set_slot / clear_slot calls.
local function make_section(opts)
  opts = opts or {}
  local cleared = {}
  local set = {}
  return {
    valid = true,
    filters_count = opts.filters_count or 0,
    cleared = cleared,
    set = set,
    clear_slot = function(slot) cleared[slot] = true end,
    set_slot = function(index, spec) set[index] = spec end,
  }
end

-- A requester entity mock. `get_logistic_point` returns a point holding the
-- section; configure_requester writes trash_not_requested onto the point.
local function make_requester(opts)
  opts = opts or {}
  local section = make_section(opts)
  local point = {
    valid = true,
    sections_count = opts.sections_count == nil and 1 or opts.sections_count,
    trash_not_requested = nil,
    get_section = function() return section end,
    add_section = function() return section end,
    _section = section,
  }
  return {
    valid = opts.valid ~= false,
    name = opts.name or C.REQUESTER_NAME,
    unit_number = opts.unit_number or 1,
    get_logistic_point = function() return point end,
    _point = point,
    _section = section,
  }
end

local function ingredient(name, amount, quality)
  return {name = name, amount = amount, quality = quality}
end

describe("companions", function()
  describe("companion_layout", function()
    it("returns requester and provider specs offset from the workshop", function()
      local workshop = {position = {x = 10, y = 20}}
      local layout = Companions.companion_layout(workshop)

      assert.are.equal(C.REQUESTER_NAME, layout.requester.name)
      assert.are.equal(C.PROVIDER_NAME, layout.provider.name)
      assert.are.equal(10 + 1.5, layout.requester.position.x)
      assert.are.equal(20 + 0.5, layout.requester.position.y)
      assert.are.equal(10 + 1.5, layout.provider.position.x)
      assert.are.equal(20 + 1.5, layout.provider.position.y)
    end)

    it("companion_spec applies the given deltas", function()
      local spec = Companions.companion_spec({position = {x = 0, y = 0}}, "foo", -1, 2)
      assert.are.equal("foo", spec.name)
      assert.are.equal(-1, spec.position.x)
      assert.are.equal(2, spec.position.y)
    end)
  end)

  describe("set_requester_requests", function()
    it("sets a slot per ingredient with min=max=amount", function()
      local requester = make_requester()
      local ingredients = {ingredient("iron-ore", 4), ingredient("copper-ore", 7)}

      local ok = Companions.set_requester_requests(requester, ingredients)

      assert.is_true(ok)
      local set = requester._section.set
      assert.are.equal("iron-ore", set[1].value.name)
      assert.are.equal("item", set[1].value.type)
      assert.are.equal(4, set[1].min)
      assert.are.equal(4, set[1].max)
      assert.are.equal("copper-ore", set[2].value.name)
      assert.are.equal(7, set[2].min)
      assert.are.equal(7, set[2].max)
    end)

    it("uses the ingredient quality in the slot value", function()
      local requester = make_requester()
      Companions.set_requester_requests(requester, {ingredient("iron-ore", 2, "legendary")})

      assert.are.equal("legendary", requester._section.set[1].value.quality)
      assert.are.equal("=", requester._section.set[1].value.comparator)
    end)

    it("clears existing slots before setting new ones", function()
      local requester = make_requester({filters_count = 2})
      Companions.set_requester_requests(requester, {ingredient("iron-ore", 1)})

      -- clear_count = max(REQUEST_SLOT_CLEAR_COUNT, filters_count, #ingredients)
      -- so at least slots 1 and 2 were cleared.
      assert.is_true(requester._section.cleared[1])
      assert.is_true(requester._section.cleared[2])
    end)

    it("leaves trash_not_requested enabled after a successful set", function()
      local requester = make_requester()
      Companions.set_requester_requests(requester, {ingredient("iron-ore", 1)})

      assert.is_true(requester._point.trash_not_requested)
    end)

    it("returns false for an invalid requester", function()
      local requester = make_requester({valid = false})
      local ok = Companions.set_requester_requests(requester, {ingredient("iron-ore", 1)})
      assert.is_false(ok)
    end)

    it("returns false when no logistic point exists", function()
      local requester = {
        valid = true, name = C.REQUESTER_NAME, unit_number = 1,
        get_logistic_point = function() return nil end,
      }
      local ok = Companions.set_requester_requests(requester, {ingredient("iron-ore", 1)})
      assert.is_false(ok)
    end)
  end)

  describe("clear_requester_requests", function()
    it("clears at least REQUEST_SLOT_CLEAR_COUNT slots", function()
      local requester = make_requester({filters_count = 0})
      Companions.clear_requester_requests(requester)

      for slot = 1, C.REQUEST_SLOT_CLEAR_COUNT do
        assert.is_true(requester._section.cleared[slot],
          "slot " .. slot .. " was not cleared")
      end
    end)

    it("clears more slots when filters_count exceeds the default", function()
      local requester = make_requester({filters_count = C.REQUEST_SLOT_CLEAR_COUNT + 5})
      Companions.clear_requester_requests(requester)

      assert.is_true(requester._section.cleared[C.REQUEST_SLOT_CLEAR_COUNT + 5])
    end)

    it("is a no-op when no section is available", function()
      local requester = {
        valid = true, name = C.REQUESTER_NAME, unit_number = 1,
        get_logistic_point = function() return nil end,
      }
      -- Should not error.
      Companions.clear_requester_requests(requester)
    end)
  end)

  describe("freeze_requester_batch", function()
    it("disables trash_not_requested and clears requests", function()
      local requester = make_requester()
      requester._point.trash_not_requested = true

      Companions.freeze_requester_batch(requester)

      assert.is_false(requester._point.trash_not_requested)
      assert.is_true(requester._section.cleared[1])
    end)

    it("adds a section when none exist", function()
      local requester = make_requester({sections_count = 0})
      Companions.freeze_requester_batch(requester)

      assert.is_false(requester._point.trash_not_requested)
      assert.is_true(requester._section.cleared[1])
    end)
  end)

  describe("configure_requester", function()
    it("sets trash_not_requested true by default", function()
      local requester = make_requester()
      Companions.configure_requester(requester)
      assert.is_true(requester._point.trash_not_requested)
    end)

    it("sets trash_not_requested false when passed false", function()
      local requester = make_requester()
      Companions.configure_requester(requester, false)
      assert.is_false(requester._point.trash_not_requested)
    end)

    it("ignores non-requester entities", function()
      local requester = make_requester({name = "something-else"})
      Companions.configure_requester(requester, true)
      assert.is_nil(requester._point.trash_not_requested)
    end)
  end)
end)
