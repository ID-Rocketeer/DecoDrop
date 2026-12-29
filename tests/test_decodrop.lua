-- =============================================================================
-- Comprehensive Unit & Integration Test Suite for DecoDrop
-- =============================================================================

local T = require("tests.test_framework")
local ESOMock = require("tests.eso_mock")

local describe = T.describe
local beforeEach = T.beforeEach
local it = T.it
local assertEqual = T.assertEqual
local assertNotEqual = T.assertNotEqual
local assertTrue = T.assertTrue
local assertFalse = T.assertFalse
local assertNil = T.assertNil
local assertNotNil = T.assertNotNil
local assertContains = T.assertContains

local function readFile(path)
    local f = assert(io.open(path, "r"), "Could not open file: " .. path)
    local content = f:read("*a")
    f:close()
    return content
end

-- =============================================================================
-- 1. Manifest, Bindings.xml, and Lua 5.1 Compatibility Tests
-- =============================================================================

describe("Addon Packaging & Lua 5.1 Compatibility", function()
    it("loads DecoDrop.lua before Bindings.xml in DecoDrop.txt", function()
        local manifest = readFile("DecoDrop.txt")
        local luaPos = string.find(manifest, "DecoDrop.lua", 1, true)
        local xmlPos = string.find(manifest, "Bindings.xml", 1, true)
        assertNotNil(luaPos, "DecoDrop.lua must be listed in DecoDrop.txt")
        assertNotNil(xmlPos, "Bindings.xml must be listed in DecoDrop.txt")
        assertTrue(luaPos < xmlPos, "DecoDrop.lua must load before Bindings.xml so keybind strings and handler exist")
        assertContains(manifest, "## SavedVariables: DecoDropSavedVariables")
        assertContains(manifest, "## APIVersion:")
        local apiLine = string.match(manifest, "## APIVersion:%s*([^\r\n]+)")
        assertNotNil(apiLine, "APIVersion line must have version numbers")
        local count = 0
        for _ in string.gmatch(apiLine, "%d+") do
            count = count + 1
        end
        assertTrue(count >= 1 and count <= 2, "ESO ignores APIVersion entries beyond the first two")
    end)

    it("declares DECODROP_PLACE_ALL action calling DecoDrop.OnKeybindPressed() in Bindings.xml", function()
        local xml = readFile("Bindings.xml")
        assertContains(xml, 'name="SI_KEYBINDINGS_LAYER_GENERAL"')
        assertContains(xml, 'name="DecoDrop"')
        assertContains(xml, 'name="DECODROP_PLACE_ALL"')
        assertContains(xml, "<Down>DecoDrop.OnKeybindPressed()</Down>")
    end)

    it("does not use Lua 5.2+ features that would fail in ESO's Lua 5.1 VM", function()
        local source = readFile("DecoDrop.lua")
        assertNil(string.find(source, "table.unpack", 1, true), "table.unpack is Lua 5.2+ only")
        assertNil(string.find(source, "_ENV", 1, true), "_ENV is Lua 5.2+ only")
        assertNil(string.find(source, "\ngoto ", 1, true), "goto is Lua 5.2+ only")
        assertNil(string.find(source, "::", 1, true), "goto labels are Lua 5.2+ only")
    end)
end)

-- =============================================================================
-- 2. Initialization & Registration Tests
-- =============================================================================

describe("Initialization & Registration", function()
    it("registers keybind string ID, slash commands, SavedVariables, and unregisters EVENT_ADD_ON_LOADED", function()
        local mock = ESOMock.new({ withLAM = true })
        mock:LoadAddon("DecoDrop.lua")

        assertEqual(mock.strings["SI_BINDING_NAME_DECODROP_PLACE_ALL"], "Place All Inventory Furnishings")
        assertNotNil(DecoDrop.savedVars, "savedVars should be initialized")
        assertTrue(DecoDrop.savedVars.requireInventoryMode)
        assertTrue(DecoDrop.savedVars.sameLocation)
        assertTrue(DecoDrop.savedVars.skipLocked)
        assertTrue(DecoDrop.savedVars.skipJunk)
        assertEqual(DecoDrop.savedVars.placementDelayMs, 400)
        assertNotNil(SLASH_COMMANDS["/decodrop"])
        assertNotNil(SLASH_COMMANDS["/dd"])
        assertEqual(mock:CountRegisteredEvents("DecoDrop"), 0, "EVENT_ADD_ON_LOADED should be unregistered after load")
        assertNotNil(mock.lam.panels["DecoDrop_SettingsPanel"], "LAM2 panel should be registered")
        assertNotNil(mock.lam.options["DecoDrop_SettingsPanel"], "LAM2 options should be registered")
    end)

    it("ignores EVENT_ADD_ON_LOADED for unrelated addons", function()
        local mock = ESOMock.new({ withLAM = false })
        local chunk = assert(loadfile("DecoDrop.lua"))
        chunk()

        mock:FireEvent(EVENT_ADD_ON_LOADED, "SomeOtherAddon")
        assertNil(DecoDrop.savedVars)
        assertNil(SLASH_COMMANDS["/decodrop"])

        mock:FireEvent(EVENT_ADD_ON_LOADED, "DecoDrop")
        assertNotNil(DecoDrop.savedVars)
        assertNotNil(SLASH_COMMANDS["/decodrop"])
    end)

    it("initializes cleanly without LibAddonMenu-2.0 installed", function()
        local mock = ESOMock.new({ withLAM = false })
        mock:LoadAddon("DecoDrop.lua")

        assertNotNil(DecoDrop.savedVars)
        assertNotNil(SLASH_COMMANDS["/decodrop"])
        assertNil(mock.lam.panels["DecoDrop_SettingsPanel"])
    end)
end)

-- =============================================================================
-- 3. Pre-condition Guards (Inventory Mode, House, Permissions, Combat)
-- =============================================================================

describe("Pre-condition Guards", function()
    local mock

    beforeEach(function()
        mock = ESOMock.new()
        mock:LoadAddon("DecoDrop.lua")
        mock:AddItem(0, { name = "Nord Chair", placeable = true })
    end)

    it("blocks hotkey when Inventory is closed and requireInventoryMode is true", function()
        mock.activeScene = "hud"
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertTrue(mock:HasChatContaining("Open your Inventory first"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)

    it("blocks /decodrop when Inventory is closed and requireInventoryMode is true", function()
        mock.activeScene = "hud"
        SLASH_COMMANDS["/decodrop"]("")
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertTrue(mock:HasChatContaining("/decodrop invonly"))
    end)

    it("allows triggering in gamepad inventory mode", function()
        mock.activeScene = "gamepad_inventory_root"
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Nord Chair")
    end)

    it("allows triggering outside Inventory when requireInventoryMode is false", function()
        mock.activeScene = "hud"
        DecoDrop.savedVars.requireInventoryMode = false
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
    end)

    it("blocks when player is not inside a house", function()
        mock.houseId = 0
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertTrue(mock:HasChatContaining("must be inside a player house"))
    end)

    it("blocks when previewing a house", function()
        mock.isPreview = true
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertTrue(mock:HasChatContaining("previewing a house"))
    end)

    it("blocks when player lacks house edit permissions", function()
        mock.canEditHouse = false
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertTrue(mock:HasChatContaining("do not have permission"))
    end)

    it("blocks when player is in combat", function()
        mock.inCombat = true
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertTrue(mock:HasChatContaining("while in combat"))
    end)

    it("exits cleanly when inventory has no furnishings", function()
        mock.backpack = {}
        mock:AddItem(0, { name = "Iron Sword", placeable = false, itemType = ITEMTYPE_WEAPON })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertEqual(#mock.calls.tryPlaceFromSlot, 0)
        assertEqual(#mock.calls.modeChanges, 0)
        assertTrue(mock:HasChatContaining("No eligible furnishings"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)
end)

-- =============================================================================
-- 4. Inventory Scanning, Filtering & Stacks
-- =============================================================================

describe("Inventory Scanning, Filtering & Stacks", function()
    local mock

    beforeEach(function()
        mock = ESOMock.new()
        mock:LoadAddon("DecoDrop.lua")
    end)

    it("places all furnishings while ignoring non-furnishings, locked, and junk items", function()
        mock:AddItem(0, { name = "Health Potion", placeable = false, itemType = ITEMTYPE_FOOD })
        mock:AddItem(1, { name = "Redguard Rug", placeable = true })
        mock:AddItem(2, { name = "Locked Throne", placeable = true, locked = true })
        mock:AddItem(3, { name = "Junk Crate", placeable = true, junk = true })
        mock:AddItem(5, { name = "Alinor Lamp", placeable = true })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertEqual(mock.placedHistory[1].name, "Redguard Rug")
        assertEqual(mock.placedHistory[2].name, "Alinor Lamp")
        assertTrue(HasItemInSlot(BAG_BACKPACK, 0), "Non-furnishing must remain")
        assertTrue(HasItemInSlot(BAG_BACKPACK, 2), "Locked furnishing must remain")
        assertTrue(HasItemInSlot(BAG_BACKPACK, 3), "Junk furnishing must remain")
        assertFalse(HasItemInSlot(BAG_BACKPACK, 1), "Placed furnishing should be gone")
        assertFalse(HasItemInSlot(BAG_BACKPACK, 5), "Placed furnishing should be gone")
    end)

    it("places locked and junk furnishings when skipLocked and skipJunk are disabled", function()
        DecoDrop.savedVars.skipLocked = false
        DecoDrop.savedVars.skipJunk = false

        mock:AddItem(0, { name = "Locked Throne", placeable = true, locked = true })
        mock:AddItem(1, { name = "Junk Crate", placeable = true, junk = true })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertEqual(mock.placedHistory[1].name, "Locked Throne")
        assertEqual(mock.placedHistory[2].name, "Junk Crate")
    end)

    it("places every item in stacked furnishing slots until each stack is empty", function()
        mock:AddItem(0, { name = "Breton Stool", placeable = true, stack = 4 })
        mock:AddItem(2, { name = "Nord Table", placeable = true, stack = 2 })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 6)
        assertEqual(mock.placedHistory[1].name, "Breton Stool")
        assertEqual(mock.placedHistory[4].name, "Breton Stool")
        assertEqual(mock.placedHistory[5].name, "Nord Table")
        assertEqual(mock.placedHistory[6].name, "Nord Table")
        assertFalse(HasItemInSlot(BAG_BACKPACK, 0))
        assertFalse(HasItemInSlot(BAG_BACKPACK, 2))
        assertTrue(mock:HasChatContaining("Done! Placed 6 furnishing(s)."))
    end)

    it("falls back to GetItemType == ITEMTYPE_FURNISHING if IsItemPlaceableFurniture is nil", function()
        IsItemPlaceableFurniture = nil
        mock:AddItem(0, { name = "Iron Sword", itemType = ITEMTYPE_WEAPON })
        mock:AddItem(1, { name = "Khajiit Brazier", itemType = ITEMTYPE_FURNISHING })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Khajiit Brazier")
    end)
end)

-- =============================================================================
-- 5. Housing Editor Flow, Events & Cleanup
-- =============================================================================

describe("Housing Editor Placement State Machine", function()
    local mock

    beforeEach(function()
        mock = ESOMock.new()
        mock:LoadAddon("DecoDrop.lua")
    end)

    it("uses ZO_TryPlaceFurnitureFromInventorySlot first, then HousingEditorCreateItemFurnitureForPlacement when sameLocation is false", function()
        DecoDrop.savedVars.sameLocation = false
        mock:AddItem(0, { name = "Chair 1", placeable = true })
        mock:AddItem(1, { name = "Chair 2", placeable = true })
        mock:AddItem(2, { name = "Chair 3", placeable = true })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 3)
        assertEqual(#mock.calls.tryPlaceFromSlot, 1, "First item should use inventory right-click Place action")
        assertEqual(#mock.calls.createForPlacement, 2, "Subsequent items should use HousingEditorCreateItemFurnitureForPlacement")
        assertEqual(mock.calls.requestSelectedPlacement, 3)
        assertEqual(#mock.calls.requestItemPlacement, 0)
    end)

    it("exits Housing Editor when done if exitEditorWhenDone is true, and stays open if false", function()
        mock:AddItem(0, { name = "Lamp", placeable = true })
        DecoDrop.savedVars.exitEditorWhenDone = true

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()
        assertEqual(mock.editorMode, HOUSING_EDITOR_MODE_DISABLED)

        -- Second run with exitEditorWhenDone = false
        mock.activeScene = "inventory"
        mock:AddItem(0, { name = "Lamp 2", placeable = true })
        DecoDrop.savedVars.exitEditorWhenDone = false

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()
        assertEqual(mock.editorMode, HOUSING_EDITOR_MODE_SELECTION)
    end)

    it("waits and retries when entering HOUSING_EDITOR_MODE_PLACEMENT is delayed", function()
        mock:AddItem(0, { name = "Delayed Vase", placeable = true })
        mock.hooks.onTryPlace = function(bagId, slotIndex)
            mock.activeScene = "hud"
            -- Simulate 300ms lag before client finishes entering placement mode
            zo_callLater(function()
                mock.editorMode = HOUSING_EDITOR_MODE_PLACEMENT
                mock.heldSlot = slotIndex
            end, 300)
            return true
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Delayed Vase")
    end)

    it("does not double-count when both EVENT_HOUSING_FURNITURE_PLACED and REQUEST_RESULT(SUCCESS) fire", function()
        mock:AddItem(0, { name = "Single Chair", placeable = true })
        mock:AddItem(1, { name = "Second Chair", placeable = true })

        -- Default mock already fires both events for every placement
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertTrue(mock:HasChatContaining("Done! Placed 2 furnishing(s)."))
    end)

    it("unregisters all run event listeners after finishing", function()
        mock:AddItem(0, { name = "Chair", placeable = true })

        DecoDrop.OnKeybindPressed()
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 4)

        mock:RunAllTimers()
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)
end)

-- =============================================================================
-- 6. Error Handling, Retries, Cancellation & Timeouts
-- =============================================================================

describe("Error Handling, Retries & Interruptions", function()
    local mock

    beforeEach(function()
        mock = ESOMock.new()
        mock:LoadAddon("DecoDrop.lua")
    end)

    it("cancels immediately when hotkey is pressed again mid-run", function()
        mock:AddItem(0, { name = "Item 1", placeable = true })
        mock:AddItem(1, { name = "Item 2", placeable = true })
        mock:AddItem(2, { name = "Item 3", placeable = true })

        DecoDrop.OnKeybindPressed()
        -- Advance just enough to finish item 1 (600ms inventory camera settle + 50ms server ack)
        mock:AdvanceTime(700)
        assertEqual(#mock.placedHistory, 1)

        -- Press hotkey again while Inventory is already closed -> must cancel!
        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1, "No further items should be placed after cancel")
        assertTrue(mock:HasChatContaining("Cancelled by user"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
        assertEqual(mock.editorMode, HOUSING_EDITOR_MODE_DISABLED)
    end)

    it("retries after rate-limit error and succeeds once server clears", function()
        mock:AddItem(0, { name = "Throttled Chair", placeable = true })
        local attempts = 0
        mock.hooks.onRequestPlace = function(heldSlot)
            attempts = attempts + 1
            if attempts == 1 then
                -- Simulate server returning rate-limit error asynchronously
                zo_callLater(function()
                    mock:FireEvent(EVENT_HOUSING_EDITOR_REQUEST_RESULT, HOUSING_REQUEST_RESULT_REQUEST_IN_PROGRESS)
                end, 50)
                return "HANDLED"
            end
            return nil -- fall through to normal placement success
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(attempts, 2)
        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Throttled Chair")
    end)

    it("skips a single unplaceable item and still places remaining items without looping forever", function()
        mock:AddItem(0, { name = "Broken Item", placeable = true })
        mock:AddItem(1, { name = "Good Chair", placeable = true })

        mock.hooks.onRequestPlace = function(heldSlot)
            if heldSlot == 0 then
                return HOUSING_REQUEST_RESULT_INVALID_POSITION
            end
            return nil
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Good Chair")
        assertTrue(HasItemInSlot(BAG_BACKPACK, 0), "Skipped item remains in backpack")
        assertFalse(HasItemInSlot(BAG_BACKPACK, 1), "Valid item was placed")
        assertTrue(mock:HasChatContaining("Placed 1 furnishing(s), skipped 1"))
    end)

    it("stops after 3 consecutive placement failures (e.g., house furnishing cap reached)", function()
        for i = 0, 5 do
            mock:AddItem(i, { name = "Chair " .. i, placeable = true })
        end

        mock.hooks.onRequestPlace = function()
            return HOUSING_REQUEST_RESULT_TOTAL_CAP_REACHED
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertEqual(mock.calls.requestSelectedPlacement, 3, "Should stop after 3 consecutive failures")
        assertTrue(mock:HasChatContaining("House furnishing limit reached"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)

    it("stops immediately on fatal permission error", function()
        mock:AddItem(0, { name = "Chair 1", placeable = true })
        mock:AddItem(1, { name = "Chair 2", placeable = true })

        mock.hooks.onRequestPlace = function()
            return HOUSING_REQUEST_RESULT_PERMISSION_FAILED
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 0)
        assertEqual(mock.calls.requestSelectedPlacement, 1)
        assertTrue(mock:HasChatContaining("Permission denied"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)

    it("aborts cleanly if player zones out of the house mid-run", function()
        mock:AddItem(0, { name = "Chair 1", placeable = true })
        mock:AddItem(1, { name = "Chair 2", placeable = true })

        DecoDrop.OnKeybindPressed()
        mock:AdvanceTime(700)
        assertEqual(#mock.placedHistory, 1)

        mock.houseId = 0
        mock:FireEvent(EVENT_PLAYER_ACTIVATED)
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertTrue(mock:HasChatContaining("left the house"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)

    it("aborts cleanly if player enters combat mid-run", function()
        mock:AddItem(0, { name = "Chair 1", placeable = true })
        mock:AddItem(1, { name = "Chair 2", placeable = true })

        DecoDrop.OnKeybindPressed()
        mock:AdvanceTime(700)
        assertEqual(#mock.placedHistory, 1)

        mock.inCombat = true
        mock:FireEvent(EVENT_PLAYER_COMBAT_STATE, true)
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertTrue(mock:HasChatContaining("entered combat"))
        assertEqual(mock:CountRegisteredEvents("DecoDrop_Run"), 0)
    end)

    it("recovers via timeout fallback when event is missed but item stack actually decreased", function()
        mock:AddItem(0, { name = "Silent Chair", placeable = true })
        mock:AddItem(1, { name = "Next Chair", placeable = true })

        mock.hooks.onRequestPlace = function(heldSlot)
            if heldSlot == 0 then
                -- Remove item from bag without firing any placement event
                mock:RemoveOneFromSlot(0)
                mock.editorMode = HOUSING_EDITOR_MODE_SELECTION
                mock.heldSlot = nil
                table.insert(mock.placedHistory, { slotIndex = 0, name = "Silent Chair" })
                return "HANDLED"
            end
            return nil
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertTrue(mock:HasChatContaining("Done! Placed 2 furnishing(s)."))
    end)

    it("skips item on true placement timeout when stack did not change", function()
        mock:AddItem(0, { name = "Stuck Chair", placeable = true })
        mock:AddItem(1, { name = "Good Chair", placeable = true })

        mock.hooks.onRequestPlace = function(heldSlot)
            if heldSlot == 0 then
                -- Do nothing at all -> triggers 2500ms timeout
                return "HANDLED"
            end
            return nil
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Good Chair")
        assertTrue(mock:HasChatContaining("Placed 1 furnishing(s), skipped 1"))
    end)

    it("skips slot cleanly if placement mode never activates after max retries", function()
        mock:AddItem(0, { name = "Refused Item", placeable = true })
        mock:AddItem(1, { name = "Normal Chair", placeable = true })

        mock.hooks.onTryPlace = function(bagId, slotIndex)
            mock.activeScene = "hud"
            if slotIndex == 0 then
                -- Never enters HOUSING_EDITOR_MODE_PLACEMENT
                mock.editorMode = HOUSING_EDITOR_MODE_SELECTION
                return true
            end
            return false
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Normal Chair")
        assertTrue(mock:HasChatContaining("Placed 1 furnishing(s), skipped 1"))
    end)

    it("skips slot after exhausting max rate-limit retries instead of looping forever", function()
        mock:AddItem(0, { name = "Perma-Throttled", placeable = true })
        mock:AddItem(1, { name = "Normal Chair", placeable = true })

        mock.hooks.onRequestPlace = function(heldSlot)
            if heldSlot == 0 then
                return HOUSING_REQUEST_RESULT_TOO_MANY_REQUESTS
            end
            return nil
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Normal Chair")
        assertTrue(mock:HasChatContaining("Placed 1 furnishing(s), skipped 1"))
    end)

    it("handles synchronous boolean false and enum errors returned by HousingEditorCreateItemFurnitureForPlacement", function()
        DecoDrop.savedVars.sameLocation = false
        mock:AddItem(0, { name = "First Chair", placeable = true })
        mock:AddItem(1, { name = "Boolean False Chair", placeable = true })
        mock:AddItem(2, { name = "Enum Error Chair", placeable = true })
        mock:AddItem(3, { name = "Fourth Chair", placeable = true })

        mock.hooks.onCreatePlace = function(bagId, slotIndex)
            if slotIndex == 1 then
                return false
            elseif slotIndex == 2 then
                return HOUSING_REQUEST_RESULT_INVALID_POSITION
            end
            mock.editorMode = HOUSING_EDITOR_MODE_PLACEMENT
            mock.heldSlot = slotIndex
            return true
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertEqual(mock.placedHistory[1].name, "First Chair")
        assertEqual(mock.placedHistory[2].name, "Fourth Chair")
        assertTrue(mock:HasChatContaining("Placed 2 furnishing(s), skipped 2"))
    end)

    it("handles boolean true and false returned synchronously by HousingEditorRequestSelectedPlacement without crashing GetString", function()
        mock:AddItem(0, { name = "Rejected Chair", placeable = true })
        mock:AddItem(1, { name = "Boolean True Chair", placeable = true })

        mock.hooks.onRequestPlace = function(heldSlot)
            if heldSlot == 0 then
                return false
            elseif heldSlot == 1 then
                mock:RemoveOneFromSlot(1)
                mock.editorMode = HOUSING_EDITOR_MODE_SELECTION
                mock.heldSlot = nil
                table.insert(mock.placedHistory, { slotIndex = 1, name = "Boolean True Chair" })
                zo_callLater(function()
                    mock:FireEvent(EVENT_HOUSING_FURNITURE_PLACED, #mock.placedHistory, 0)
                end, 50)
                return true
            end
            return nil
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 1)
        assertEqual(mock.placedHistory[1].name, "Boolean True Chair")
        assertTrue(mock:HasChatContaining("Placed 1 furnishing(s), skipped 1"))
    end)
end)

-- =============================================================================
-- 7. Same-Location Stacking (Anchor, Direct Placement & Fallback)
-- =============================================================================

describe("Same-Location Stacking", function()
    local mock

    beforeEach(function()
        mock = ESOMock.new({
            surfaceDragEnabled = true,
            previewCoords = { x = 4200, y = 350, z = 8100, pitch = 0.25, yaw = 1.2, roll = -0.1 },
        })
        mock:LoadAddon("DecoDrop.lua")
    end)

    it("locks anchor from item #1 and places all remaining items at those exact coordinates via HousingEditorRequestItemPlacement", function()
        mock:AddItem(0, { name = "Chair 1", placeable = true })
        mock:AddItem(1, { name = "Table 2", placeable = true })
        mock:AddItem(2, { name = "Rug 3", placeable = true, stack = 2 })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 4)
        assertEqual(#mock.calls.tryPlaceFromSlot, 1, "Only item #1 should use preview placement")
        assertEqual(mock.calls.requestSelectedPlacement, 1)
        assertEqual(#mock.calls.requestItemPlacement, 3, "Items #2-#4 should use direct coordinate placement")

        for i = 1, 4 do
            assertEqual(mock.placedHistory[i].x, 4200, "Item " .. i .. " x should match anchor")
            assertEqual(mock.placedHistory[i].y, 350, "Item " .. i .. " y should match anchor")
            assertEqual(mock.placedHistory[i].z, 8100, "Item " .. i .. " z should match anchor")
        end
        -- Direct placements keep pitch/roll level (0) and match anchor yaw
        assertEqual(mock.calls.requestItemPlacement[1].pitch, 0)
        assertEqual(mock.calls.requestItemPlacement[1].yaw, 1.2)
        assertEqual(mock.calls.requestItemPlacement[1].roll, 0)
    end)

    it("captures anchor even if REQUEST_RESULT(SUCCESS) arrives before EVENT_HOUSING_FURNITURE_PLACED", function()
        mock:AddItem(0, { name = "Anchor Chair", placeable = true })
        mock:AddItem(1, { name = "Stacked Chair", placeable = true })

        mock.hooks.onRequestPlace = function(heldSlot)
            if heldSlot == 0 then
                mock:RemoveOneFromSlot(0)
                mock.editorMode = HOUSING_EDITOR_MODE_SELECTION
                mock.heldSlot = nil
                mock.worldFurniture[1] = { x = 5555, y = 444, z = 7777, pitch = 0, yaw = 0.5, roll = 0 }
                table.insert(mock.placedHistory, { furnitureId = 1, slotIndex = 0, name = "Anchor Chair", x = 5555, y = 444, z = 7777 })
                -- Fire REQUEST_RESULT first, then FURNITURE_PLACED 20ms later
                zo_callLater(function()
                    mock:FireEvent(EVENT_HOUSING_EDITOR_REQUEST_RESULT, HOUSING_REQUEST_RESULT_SUCCESS)
                end, 30)
                zo_callLater(function()
                    mock:FireEvent(EVENT_HOUSING_FURNITURE_PLACED, 1, 0)
                end, 50)
                return "HANDLED"
            end
            return nil
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertEqual(#mock.calls.requestItemPlacement, 1)
        assertEqual(mock.placedHistory[2].x, 5555)
        assertEqual(mock.placedHistory[2].y, 444)
        assertEqual(mock.placedHistory[2].z, 7777)
    end)

    it("falls back to preview + Surface Drag off + HousingEditorRequestChangePosition if direct placement is synchronously rejected, and restores Surface Drag", function()
        mock:AddItem(0, { name = "Item 1", placeable = true })
        mock:AddItem(1, { name = "Item 2", placeable = true })
        mock:AddItem(2, { name = "Item 3", placeable = true })

        mock.hooks.onRequestItemPlacement = function()
            return HOUSING_REQUEST_RESULT_INVALID_POSITION
        end

        assertTrue(mock.surfaceDragEnabled, "Surface Drag starts enabled")

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 3, "All 3 items should still be placed via fallback")
        assertEqual(#mock.calls.requestItemPlacement, 1, "Should only attempt rejected direct placement once")
        assertEqual(#mock.calls.createForPlacement, 2, "Items #2 and #3 should use preview fallback")
        assertEqual(#mock.calls.changePosition, 2, "Items #2 and #3 should be snapped to anchor coordinates")
        assertTrue(mock.surfaceDragEnabled, "Surface Drag should be restored after run finishes")
        assertEqual(mock.calls.toggleSurfaceDrag, 2, "Surface Drag should be toggled off once and restored once")

        for i = 1, 3 do
            assertEqual(mock.placedHistory[i].x, 4200)
            assertEqual(mock.placedHistory[i].y, 350)
            assertEqual(mock.placedHistory[i].z, 8100)
        end
    end)

    it("falls back cleanly when HousingEditorRequestItemPlacement throws a Lua error", function()
        mock:AddItem(0, { name = "Item 1", placeable = true })
        mock:AddItem(1, { name = "Item 2", placeable = true })

        mock.hooks.onRequestItemPlacement = function()
            error("simulated signature mismatch")
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        assertEqual(#mock.calls.changePosition, 1)
        assertEqual(mock.placedHistory[2].x, 4200)
        assertEqual(mock.placedHistory[2].y, 350)
        assertEqual(mock.placedHistory[2].z, 8100)
        assertTrue(mock.surfaceDragEnabled, "Surface Drag must be restored")
    end)

    it("falls back without skipping when HousingEditorRequestItemPlacement fails asynchronously on first try", function()
        mock:AddItem(0, { name = "Item 1", placeable = true })
        mock:AddItem(1, { name = "Item 2", placeable = true })

        mock.hooks.onRequestItemPlacement = function()
            zo_callLater(function()
                mock:FireEvent(EVENT_HOUSING_EDITOR_REQUEST_RESULT, HOUSING_REQUEST_RESULT_INVALID_POSITION)
            end, 50)
            return "HANDLED"
        end

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2, "Item #2 should be retried via preview fallback rather than skipped")
        assertEqual(#mock.calls.changePosition, 1)
        assertEqual(mock.placedHistory[2].x, 4200)
        assertEqual(mock.placedHistory[2].y, 350)
        assertEqual(mock.placedHistory[2].z, 8100)
        assertTrue(mock.surfaceDragEnabled)
    end)

    it("restores Surface Drag if the user cancels mid-run during fallback placement", function()
        mock:AddItem(0, { name = "Item 1", placeable = true })
        mock:AddItem(1, { name = "Item 2", placeable = true })
        mock:AddItem(2, { name = "Item 3", placeable = true })

        mock.hooks.onRequestItemPlacement = function()
            return false
        end

        DecoDrop.OnKeybindPressed()
        -- Advance past item #1 (650ms) + 400ms cooldown into item #2 preview (which disables Surface Drag)
        mock:AdvanceTime(1100)
        assertFalse(mock.surfaceDragEnabled, "Surface Drag should be disabled mid-run during preview fallback")

        -- Cancel mid-run
        DecoDrop.OnKeybindPressed()
        assertTrue(mock.surfaceDragEnabled, "Surface Drag must be restored immediately on cancel")
    end)

    it("grounds smaller items at groundY instead of floating when a tall center-pivoted item is placed first", function()
        -- Floor level is y = 350.
        -- Item #1 is a 3m tall pillar with center pivot (minY = -1.5m), so its pivot sits at y = 500 while its base sits at y = 350.
        mock:AddItem(0, {
            name = "Tall Pillar",
            placeable = true,
            localBounds = { minX = -0.5, minY = -1.5, minZ = -0.5, maxX = 0.5, maxY = 1.5, maxZ = 0.5 },
        })
        -- Item #2 is a small cup with bottom pivot (minY = 0)
        mock:AddItem(1, {
            name = "Small Cup",
            placeable = true,
            localBounds = { minX = -0.1, minY = 0.0, minZ = -0.1, maxX = 0.1, maxY = 0.2, maxZ = 0.1 },
        })
        -- Item #3 is a 1m crate with center pivot (minY = -0.5m) -> needs +50cm lift so base sits at 350
        mock:AddItem(2, {
            name = "Center-Pivot Crate",
            placeable = true,
            localBounds = { minX = -0.5, minY = -0.5, minZ = -0.5, maxX = 0.5, maxY = 0.5, maxZ = 0.5 },
        })
        -- Item #4 has an elevated mesh (minY = +0.4m) -> needs -40cm drop so base sits at 350
        mock:AddItem(3, {
            name = "Floating Lantern",
            placeable = true,
            localBounds = { minX = -0.2, minY = 0.4, minZ = -0.2, maxX = 0.2, maxY = 0.8, maxZ = 0.2 },
        })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 4)

        -- Every single item's world bottom (minWorldY) must sit flush on groundY = 350
        for i = 1, 4 do
            local fid = mock.placedHistory[i].furnitureId
            local _, minWorldY = HousingEditorGetFurnitureWorldBounds(fid)
            assertEqual(minWorldY, 350, "Item " .. i .. " (" .. mock.placedHistory[i].name .. ") must sit on groundY=350")
            assertEqual(mock.placedHistory[i].x, 4200)
            assertEqual(mock.placedHistory[i].z, 8100)
        end

        -- Small Cup (bottom pivot) landed on 350 immediately with zero extra ChangePosition needed;
        -- Crate (+50cm) and Lantern (-40cm) were adjusted via ChangePosition.
        assertEqual(mock.placedHistory[1].y, 500)
        assertEqual(mock.placedHistory[2].y, 350)
        assertEqual(mock.placedHistory[3].y, 400)
        assertEqual(mock.placedHistory[4].y, 310)
        assertEqual(#mock.calls.changePosition, 2)
    end)

    it("falls back to LocalBounds (meters * 100) if WorldBounds returns all zeros", function()
        HousingEditorGetFurnitureWorldBounds = function()
            return 0, 0, 0, 0, 0, 0
        end

        mock:AddItem(0, {
            name = "Tall Pillar",
            placeable = true,
            localBounds = { minX = -0.5, minY = -1.2, minZ = -0.5, maxX = 0.5, maxY = 1.2, maxZ = 0.5 },
        })
        mock:AddItem(1, {
            name = "Rug",
            placeable = true,
            localBounds = { minX = -0.8, minY = 0.0, minZ = -0.8, maxX = 0.8, maxY = 0.05, maxZ = 0.8 },
        })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 2)
        -- Pillar pivot at 350 - (-120) = 470 -> LocalBounds computes groundY = 470 + (-120) = 350
        assertEqual(mock.placedHistory[1].y, 470)
        assertEqual(mock.placedHistory[2].y, 350)
    end)

    it("refreshes anchor groundY and delays item #2 alignment when bounds are not ready on frame 0", function()
        -- Simulate ESO returning 0,0,0,0,0,0 bounds until 100ms after placement
        local placedAtMs = {}
        local origWorldBounds = HousingEditorGetFurnitureWorldBounds
        local origLocalBounds = HousingEditorGetFurnitureLocalBounds
        local origRequestPlace = HousingEditorRequestSelectedPlacement
        local origItemPlacement = HousingEditorRequestItemPlacement

        HousingEditorRequestSelectedPlacement = function(...)
            local res = origRequestPlace(...)
            local fid = #mock.placedHistory
            placedAtMs[fid] = mock.nowMs + 50 -- matches event fire time
            return res
        end
        HousingEditorRequestItemPlacement = function(...)
            local res = origItemPlacement(...)
            local fid = #mock.placedHistory
            placedAtMs[fid] = mock.nowMs + 50
            return res
        end
        HousingEditorGetFurnitureWorldBounds = function(fid)
            if placedAtMs[fid] and (mock.nowMs - placedAtMs[fid]) < 100 then
                -- Simulate unloaded ESO mesh returning a zero-volume point box (x,y,z,x,y,z)
                local x, y, z = HousingEditorGetFurnitureWorldPosition(fid)
                return x, y, z, x, y, z
            end
            return origWorldBounds(fid)
        end
        HousingEditorGetFurnitureLocalBounds = function(fid)
            if placedAtMs[fid] and (mock.nowMs - placedAtMs[fid]) < 100 then
                return 0, 0, 0, 0, 0, 0
            end
            return origLocalBounds(fid)
        end

        mock:AddItem(0, {
            name = "Tall Pillar",
            placeable = true,
            localBounds = { minX = -0.5, minY = -1.5, minZ = -0.5, maxX = 0.5, maxY = 1.5, maxZ = 0.5 },
        })
        mock:AddItem(1, {
            name = "Small Cup",
            placeable = true,
            localBounds = { minX = -0.1, minY = 0.0, minZ = -0.1, maxX = 0.1, maxY = 0.2, maxZ = 0.1 },
        })
        mock:AddItem(2, {
            name = "Center-Pivot Box",
            placeable = true,
            localBounds = { minX = -0.4, minY = -0.4, minZ = -0.4, maxX = 0.4, maxY = 0.4, maxZ = 0.4 },
        })

        DecoDrop.OnKeybindPressed()
        mock:RunAllTimers()

        assertEqual(#mock.placedHistory, 3)
        -- Item #1 bounds loaded before item #2 started -> groundY refreshed to 350!
        assertEqual(mock.placedHistory[1].y, 500)
        assertEqual(mock.placedHistory[2].y, 350)
        -- Item #3 bounds loaded during 150ms align settle -> lifted +40cm to 390 so base = 350!
        assertEqual(mock.placedHistory[3].y, 390)
        for i = 1, 3 do
            local _, minWorldY = origWorldBounds(mock.placedHistory[i].furnitureId)
            assertEqual(minWorldY, 350, "Item " .. i .. " base must sit flush on groundY=350")
        end
    end)

    it("temporarily enables Surface Drag for item #1 when Surface Drag starts OFF, then restores it to OFF", function()
        local offMock = ESOMock.new({
            surfaceDragEnabled = false,
            previewCoords = { x = 4200, y = 350, z = 8100, pitch = 0, yaw = 1.0, roll = 0 },
        })
        offMock:LoadAddon("DecoDrop.lua")
        offMock:AddItem(0, { name = "First Chair", placeable = true })
        offMock:AddItem(1, { name = "Second Chair", placeable = true })

        local surfaceDragDuringFirstPlace = nil
        local origSelectedPlace = HousingEditorRequestSelectedPlacement
        HousingEditorRequestSelectedPlacement = function(...)
            surfaceDragDuringFirstPlace = offMock.surfaceDragEnabled
            return origSelectedPlace(...)
        end

        assertFalse(offMock.surfaceDragEnabled, "Surface Drag starts OFF")

        DecoDrop.OnKeybindPressed()
        offMock:RunAllTimers()

        assertTrue(surfaceDragDuringFirstPlace, "Surface Drag should be temporarily ON when placing item #1")
        assertFalse(offMock.surfaceDragEnabled, "Surface Drag must be restored to OFF when done")
        assertEqual(#offMock.placedHistory, 2)
    end)

    it("waits inventorySettleDelayMs on item #1 when triggered from Inventory so camera finishes panning back", function()
        mock:AddItem(0, { name = "First Chair", placeable = true })

        DecoDrop.OnKeybindPressed()
        -- At 300ms (past standard 150ms settleDelayMs), item #1 should still be waiting for camera settle
        mock:AdvanceTime(300)
        assertEqual(mock.calls.requestSelectedPlacement, 0, "Should not confirm before inventorySettleDelayMs elapses")

        mock:AdvanceTime(350)
        assertEqual(mock.calls.requestSelectedPlacement, 1, "Should confirm once inventorySettleDelayMs elapses")
        mock:RunAllTimers()
        assertEqual(#mock.placedHistory, 1)
    end)
end)

-- =============================================================================
-- 8. Slash Commands & LibAddonMenu-2.0 Settings Panel
-- =============================================================================

describe("Slash Commands & Settings Panel", function()
    local mock

    beforeEach(function()
        mock = ESOMock.new({ withLAM = true, boundHotkey = "F9" })
        mock:LoadAddon("DecoDrop.lua")
    end)

    it("reports accurate counts via /decodrop count", function()
        mock:AddItem(0, { name = "Chair", placeable = true, stack = 3 })
        mock:AddItem(1, { name = "Table", placeable = true, stack = 1 })
        mock:AddItem(2, { name = "Locked", placeable = true, locked = true })
        mock:AddItem(3, { name = "Sword", placeable = false, itemType = ITEMTYPE_WEAPON })

        SLASH_COMMANDS["/decodrop"]("count")
        assertTrue(mock:HasChatContaining("Found 4 eligible furnishing(s) across 2 inventory slot(s)."))
    end)

    it("validates and updates delay via /decodrop delay", function()
        SLASH_COMMANDS["/decodrop"]("delay 650")
        assertEqual(DecoDrop.savedVars.placementDelayMs, 650)

        SLASH_COMMANDS["/decodrop"]("delay 50")
        assertEqual(DecoDrop.savedVars.placementDelayMs, 650, "Too-small delay should be rejected")

        SLASH_COMMANDS["/decodrop"]("delay 9999")
        assertEqual(DecoDrop.savedVars.placementDelayMs, 650, "Too-large delay should be rejected")

        SLASH_COMMANDS["/decodrop"]("delay nope")
        assertEqual(DecoDrop.savedVars.placementDelayMs, 650, "Non-numeric delay should be rejected")
    end)

    it("toggles invonly, stack, locked, junk, and debug via slash commands and /dd alias", function()
        SLASH_COMMANDS["/dd"]("invonly")
        assertFalse(DecoDrop.savedVars.requireInventoryMode)

        SLASH_COMMANDS["/dd"]("stack")
        assertFalse(DecoDrop.savedVars.sameLocation)

        SLASH_COMMANDS["/dd"]("sameloc")
        assertTrue(DecoDrop.savedVars.sameLocation)

        SLASH_COMMANDS["/dd"]("locked")
        assertFalse(DecoDrop.savedVars.skipLocked)

        SLASH_COMMANDS["/dd"]("junk")
        assertFalse(DecoDrop.savedVars.skipJunk)

        SLASH_COMMANDS["/dd"]("debug")
        assertTrue(DecoDrop.savedVars.debug)
    end)

    it("prints help with currently bound hotkey via /decodrop help", function()
        SLASH_COMMANDS["/decodrop"]("help")
        assertTrue(mock:HasChatContaining("Hotkey: [F9]"))
        assertTrue(mock:HasChatContaining("/decodrop delay"))
        assertTrue(mock:HasChatContaining("/decodrop stack"))
    end)

    it("wires LibAddonMenu-2.0 controls to savedVars and dynamic hotkey text", function()
        local options = mock.lam.options["DecoDrop_SettingsPanel"]
        assertNotNil(options)
        assertContains(options[1].text(), "F9")

        -- Toggle Require Inventory Mode via LAM control
        local invOption = options[2]
        assertEqual(invOption.getFunc(), true)
        invOption.setFunc(false)
        assertEqual(DecoDrop.savedVars.requireInventoryMode, false)

        -- Toggle Stack All at Same Location via LAM control
        local stackOption = options[3]
        assertEqual(stackOption.getFunc(), true)
        stackOption.setFunc(false)
        assertEqual(DecoDrop.savedVars.sameLocation, false)

        -- Update Placement Delay via LAM slider
        local delayOption = options[6]
        delayOption.setFunc(750)
        assertEqual(DecoDrop.savedVars.placementDelayMs, 750)
    end)
end)
