local helpers = require("spec.helpers")

helpers.install_globals()

local Reservations
local Storage
local Network
local C = require("scripts.constants")

-- Reservation keys are network_key .. "|" .. item_key, where network_key is
-- frame.key (force|surface|network_id) and item_key is name|quality.
describe("construction reservations", function()
  before_each(function()
    helpers.install_globals()
    storage.logistic_nexus_v3 = {}
    game.tick = 0
    -- Ensure the real network module (other specs may have stubbed it).
    package.loaded["runtime.network"] = nil
    package.loaded["runtime.construction_reservations"] = nil
    Network = require("runtime.network")
    Storage = require("runtime.storage")
    Reservations = require("runtime.construction_reservations")
  end)

  after_each(function()
    package.loaded["runtime.construction_reservations"] = nil
  end)

  describe("reserve", function()
    it("reserves up to count when target not yet met", function()
      local reserved = Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      assert.are.equal(5, reserved)
      assert.are.equal(5, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("does not exceed the target cap", function()
      local reserved = Reservations.reserve("net1", "iron-plate|normal", 10, 5)
      assert.are.equal(5, reserved)
      assert.are.equal(5, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("clamps against shared reservation total across calls", function()
      Reservations.reserve("net1", "iron-plate|normal", 6, 10)
      local reserved_b = Reservations.reserve("net1", "iron-plate|normal", 6, 10)
      assert.are.equal(4, reserved_b)
      assert.are.equal(10, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("returns 0 when target already met", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 5)
      local reserved = Reservations.reserve("net1", "iron-plate|normal", 3, 5)
      assert.are.equal(0, reserved)
      assert.are.equal(5, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("isolates reservations per network", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      assert.are.equal(0, Reservations.get("net2", "iron-plate|normal"))
    end)

    it("isolates reservations per item within a network", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      assert.are.equal(0, Reservations.get("net1", "copper-plate|normal"))
    end)

    it("treats an expired reservation as empty when reserving again", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 5)
      game.tick = C.CONSTRUCTION_RESERVATION_TTL + 1
      -- Stale entry should not block a fresh reservation up to target.
      local reserved = Reservations.reserve("net1", "iron-plate|normal", 5, 5)
      assert.are.equal(5, reserved)
      assert.are.equal(5, Reservations.get("net1", "iron-plate|normal"))
    end)
  end)

  describe("get", function()
    it("returns 0 for missing reservations", function()
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("returns the reserved count before TTL expiry", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      game.tick = C.CONSTRUCTION_RESERVATION_TTL
      assert.are.equal(5, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("returns 0 after TTL expiry", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      game.tick = C.CONSTRUCTION_RESERVATION_TTL + 1
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
    end)
  end)

  describe("release", function()
    it("decrements the reservation count", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      Reservations.release("net1", "iron-plate|normal", 2)
      assert.are.equal(3, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("removes the reservation at zero", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      Reservations.release("net1", "iron-plate|normal", 5)
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
      assert.is_nil(Storage.init().construction_reservations["net1|iron-plate|normal"])
    end)

    it("clamps release to the available count", function()
      Reservations.reserve("net1", "iron-plate|normal", 3, 10)
      Reservations.release("net1", "iron-plate|normal", 10)
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("no-ops on missing reservations", function()
      Reservations.release("net1", "iron-plate|normal", 5)
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
    end)
  end)

  describe("prune", function()
    it("clamps reservation count down to the live request count", function()
      Reservations.reserve("net1", "iron-plate|normal", 8, 10)
      Reservations.prune("net1", { ["iron-plate|normal"] = 3 })
      assert.are.equal(3, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("preserves reservations for items still requested", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      Reservations.prune("net1", { ["iron-plate|normal"] = 10 })
      assert.are.equal(5, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("removes reservations for items no longer requested", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      Reservations.prune("net1", {})
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("removes stale reservations past TTL", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      game.tick = C.CONSTRUCTION_RESERVATION_TTL + 1
      Reservations.prune("net1", { ["iron-plate|normal"] = 10 })
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
    end)

    it("does not touch other networks' reservations", function()
      Reservations.reserve("net1", "iron-plate|normal", 5, 10)
      Reservations.reserve("net2", "iron-plate|normal", 7, 10)
      Reservations.prune("net1", {})
      assert.are.equal(0, Reservations.get("net1", "iron-plate|normal"))
      assert.are.equal(7, Reservations.get("net2", "iron-plate|normal"))
    end)
  end)

  describe("release_for_built_entity", function()
    local function make_network(id)
      return { valid = true, network_id = id, force = { index = 1 } }
    end

    local function make_entity(network, items, quality)
      return {
        valid = true,
        quality = quality or "normal",
        position = { x = 0, y = 0 },
        force = network.force,
        surface = {
          index = 1,
          find_logistic_networks_by_construction_area = function()
            return { network }
          end
        },
        prototype = { items_to_place_this = items }
      }
    end

    it("releases reservations for all items_to_place_this entries", function()
      local network = make_network(1)
      local net_key = Network.key(network, 1)
      Reservations.reserve(net_key, "item-a|normal", 5, 10)
      Reservations.reserve(net_key, "item-b|normal", 3, 10)

      local entity = make_entity(network, {
        { name = "item-a", count = 2 },
        { name = "item-b", count = 1 }
      })
      Reservations.release_for_built_entity(entity)

      assert.are.equal(3, Reservations.get(net_key, "item-a|normal"))
      assert.are.equal(2, Reservations.get(net_key, "item-b|normal"))
    end)

    it("removes the reservation when fully released", function()
      local network = make_network(1)
      local net_key = Network.key(network, 1)
      Reservations.reserve(net_key, "iron-plate|normal", 5, 10)

      local entity = make_entity(network, {
        { name = "iron-plate", count = 5 }
      })
      Reservations.release_for_built_entity(entity)

      assert.are.equal(0, Reservations.get(net_key, "iron-plate|normal"))
      assert.is_nil(Storage.init().construction_reservations[net_key .. "|iron-plate|normal"])
    end)

    it("ignores invalid entities without error", function()
      Reservations.release_for_built_entity({ valid = false })
    end)

    it("ignores entities without items_to_place_this", function()
      local network = make_network(1)
      local entity = {
        valid = true,
        quality = "normal",
        position = { x = 0, y = 0 },
        force = network.force,
        surface = {
          index = 1,
          find_logistic_networks_by_construction_area = function() return { network } end
        },
        prototype = {}
      }
      Reservations.release_for_built_entity(entity)
    end)
  end)
end)
