local helpers = require("spec.helpers")

helpers.install_globals()
local C = require("scripts.constants")

describe("constants", function()
  describe("workshop names", function()
    it("defines the workshop name", function()
      assert.are.equal("logistic-nexus-workshop", C.WORKSHOP_NAME)
    end)

    it("includes the workshop in WORKSHOP_NAMES", function()
      assert.is_true(C.WORKSHOP_NAMES[C.WORKSHOP_NAME])
      assert.is_nil(C.WORKSHOP_NAMES["logistic-nexus-requester"])
    end)
  end)

  describe("companion names", function()
    it("defines requester and provider names", function()
      assert.are.equal("logistic-nexus-requester", C.REQUESTER_NAME)
      assert.are.equal("logistic-nexus-provider", C.PROVIDER_NAME)
    end)

    it("includes companions in COMPANION_NAMES", function()
      assert.is_true(C.COMPANION_NAMES[C.REQUESTER_NAME])
      assert.is_true(C.COMPANION_NAMES[C.PROVIDER_NAME])
    end)
  end)

  describe("recipe prefixes", function()
    it("defines barrelled and display prefixes", function()
      assert.are.equal("logistic-nexus-barrelled-", C.BARRELLED_RECIPE_PREFIX)
      assert.are.equal("logistic-nexus-display-", C.DISPLAY_RECIPE_PREFIX)
    end)
  end)

  describe("runtime schema", function()
    it("is version 3", function()
      assert.are.equal(3, C.RUNTIME_SCHEMA)
    end)
  end)

  describe("interval defaults", function()
    it("defines cycle and poll tick defaults", function()
      assert.are.equal(600, C.DEFAULT_MF_CYCLE_TICKS)
      assert.are.equal(300, C.DEFAULT_FACTORY_POLL_TICKS)
      assert.are.equal(7200, C.DEFAULT_ABORT_TIMEOUT_TICKS)
    end)

    it("clamps intervals within min and max", function()
      assert.is_true(C.MIN_INTERVAL_TICKS <= C.DEFAULT_MF_CYCLE_TICKS)
      assert.is_true(C.MAX_INTERVAL_TICKS >= C.DEFAULT_MF_CYCLE_TICKS)
      assert.are.equal(60, C.MIN_INTERVAL_TICKS)
      assert.are.equal(216000, C.MAX_INTERVAL_TICKS)
    end)
  end)

  describe("product limits", function()
    it("defines default and max circuit product limits", function()
      assert.are.equal(3, C.DEFAULT_PRODUCT_LIMIT)
      assert.are.equal(100, C.MAX_CIRCUIT_PRODUCT_LIMIT)
    end)
  end)

  describe("construction scan", function()
    it("defines block size and budget", function()
      assert.are.equal(128, C.CONSTRUCTION_SCAN_BLOCK_SIZE)
      assert.are.equal(4, C.CONSTRUCTION_BLOCK_BUDGET)
    end)

    it("lists construction request entity types", function()
      assert.are.same({
        "entity-ghost",
        "tile-ghost",
        "item-request-proxy"
      }, C.CONSTRUCTION_REQUEST_TYPES)
    end)
  end)
end)
