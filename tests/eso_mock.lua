-- =============================================================================
-- ESO API Mock Harness for offline unit testing of DecoDrop
-- Simulates ESO globals, BAG_BACKPACK, Housing Editor, Events, Scenes, Timers,
-- SavedVariables, Slash Commands, and optional LibAddonMenu-2.0.
-- =============================================================================

local ESOMock = {}

function ESOMock.new(opts)
    opts = opts or {}

    local mock = {
        nowMs = 0,
        timers = {},
        nextTimerId = 1,
        events = {}, -- [eventCode][namespace] = callback
        strings = {},
        chatLog = {},
        backpack = {}, -- [slotIndex] = { name, stack, itemType, placeable, locked, junk }
        bagSize = opts.bagSize or 20,
        houseId = opts.houseId ~= nil and opts.houseId or 42,
        isPreview = opts.isPreview or false,
        canEditHouse = opts.canEditHouse ~= nil and opts.canEditHouse or true,
        inCombat = opts.inCombat or false,
        activeScene = opts.activeScene or "inventory",
        editorMode = 0, -- HOUSING_EDITOR_MODE_DISABLED
        surfaceDragEnabled = opts.surfaceDragEnabled ~= false, -- default ON like ESO
        heldSlot = nil,
        boundHotkey = opts.boundHotkey or "Ctrl+P",
        placedHistory = {},
        worldFurniture = {}, -- [furnitureId] = { x, y, z, pitch, yaw, roll }
        nextPreviewCoords = opts.previewCoords or { x = 1000, y = 200, z = 3000, pitch = 0.1, yaw = 1.5, roll = 0.05 },
        calls = {
            tryPlaceFromSlot = {},
            createForPlacement = {},
            requestSelectedPlacement = 0,
            requestItemPlacement = {},
            changePosition = {},
            toggleSurfaceDrag = 0,
            modeChanges = {},
        },
        -- Optional behavior overrides for testing edge cases & failures
        hooks = {
            onTryPlace = nil,            -- function(bagId, slotIndex) -> boolean handled
            onCreatePlace = nil,         -- function(bagId, slotIndex) -> result or nil
            onRequestPlace = nil,        -- function(heldSlot) -> result or nil (return "HANDLED" to skip default)
            onRequestItemPlacement = nil, -- function(bagId, slotIndex, x, y, z, pitch, yaw, roll) -> result or nil
            onChangePosition = nil,      -- function(furnitureId, x, y, z) -> result or nil
        },
        lam = {
            panels = {},
            options = {},
        },
    }

    -- -------------------------------------------------------------------------
    -- ESO Constants
    -- -------------------------------------------------------------------------
    BAG_BACKPACK = 1

    ITEMTYPE_FURNISHING = 61
    ITEMTYPE_WEAPON = 1
    ITEMTYPE_FOOD = 4

    HOUSING_EDITOR_MODE_DISABLED = 0
    HOUSING_EDITOR_MODE_BROWSE = 1
    HOUSING_EDITOR_MODE_SELECTION = 2
    HOUSING_EDITOR_MODE_PLACEMENT = 3

    EVENT_ADD_ON_LOADED = 65536
    EVENT_HOUSING_FURNITURE_PLACED = 131604
    EVENT_HOUSING_EDITOR_REQUEST_RESULT = 131610
    EVENT_PLAYER_ACTIVATED = 131072
    EVENT_PLAYER_COMBAT_STATE = 131073

    HOUSING_REQUEST_RESULT_SUCCESS = 0
    HOUSING_REQUEST_RESULT_REQUEST_IN_PROGRESS = 10
    HOUSING_REQUEST_RESULT_TOO_MANY_REQUESTS = 11
    HOUSING_REQUEST_RESULT_REQUEST_TOO_FAST = 12
    HOUSING_REQUEST_RESULT_PERMISSION_FAILED = 20
    HOUSING_REQUEST_RESULT_NO_PERMISSION = 21
    HOUSING_REQUEST_RESULT_IN_COMBAT = 22
    HOUSING_REQUEST_RESULT_NOT_IN_HOUSE = 23
    HOUSING_REQUEST_RESULT_TOTAL_CAP_REACHED = 30
    HOUSING_REQUEST_RESULT_INVALID_POSITION = 31

    local RESULT_STRINGS = {
        [HOUSING_REQUEST_RESULT_SUCCESS] = "Success",
        [HOUSING_REQUEST_RESULT_REQUEST_IN_PROGRESS] = "Request already in progress",
        [HOUSING_REQUEST_RESULT_TOO_MANY_REQUESTS] = "Too many requests",
        [HOUSING_REQUEST_RESULT_REQUEST_TOO_FAST] = "Requests are too fast",
        [HOUSING_REQUEST_RESULT_PERMISSION_FAILED] = "Permission denied",
        [HOUSING_REQUEST_RESULT_NO_PERMISSION] = "No house permission",
        [HOUSING_REQUEST_RESULT_IN_COMBAT] = "Cannot do that in combat",
        [HOUSING_REQUEST_RESULT_NOT_IN_HOUSE] = "Not inside a house",
        [HOUSING_REQUEST_RESULT_TOTAL_CAP_REACHED] = "House furnishing limit reached",
        [HOUSING_REQUEST_RESULT_INVALID_POSITION] = "Invalid placement position",
    }

    -- -------------------------------------------------------------------------
    -- Helper Methods on mock instance
    -- -------------------------------------------------------------------------

    function mock:AddItem(slotIndex, item)
        self.backpack[slotIndex] = {
            name = item.name or ("Item " .. tostring(slotIndex)),
            stack = item.stack or 1,
            itemType = item.itemType or (item.placeable == false and ITEMTYPE_WEAPON or ITEMTYPE_FURNISHING),
            placeable = item.placeable ~= false,
            locked = item.locked or false,
            junk = item.junk or false,
            -- Local bounds in meters (matches real ESO API); default bottom-pivoted 1m cube
            localBounds = item.localBounds or {
                minX = -0.5, minY = 0.0, minZ = -0.5,
                maxX = 0.5, maxY = 1.0, maxZ = 0.5,
            },
        }
    end

    function mock:RemoveOneFromSlot(slotIndex)
        local item = self.backpack[slotIndex]
        if not item then
            return false
        end
        if item.stack > 1 then
            item.stack = item.stack - 1
        else
            self.backpack[slotIndex] = nil
        end
        return true
    end

    function mock:FireEvent(eventCode, ...)
        local listeners = self.events[eventCode]
        if not listeners then
            return
        end
        -- Copy keys first so callbacks can safely unregister during dispatch
        local snapshot = {}
        for ns, cb in pairs(listeners) do
            table.insert(snapshot, { ns = ns, cb = cb })
        end
        for _, entry in ipairs(snapshot) do
            if self.events[eventCode] and self.events[eventCode][entry.ns] then
                entry.cb(eventCode, ...)
            end
        end
    end

    function mock:CountRegisteredEvents(namespace)
        local count = 0
        for _, listeners in pairs(self.events) do
            if listeners[namespace] then
                count = count + 1
            end
        end
        return count
    end

    function mock:AdvanceTime(deltaMs)
        local targetTime = self.nowMs + deltaMs
        while true do
            local nextIdx = nil
            local nextDue = nil
            for i, t in ipairs(self.timers) do
                if t.dueMs <= targetTime and (nextDue == nil or t.dueMs < nextDue) then
                    nextDue = t.dueMs
                    nextIdx = i
                end
            end
            if not nextIdx then
                break
            end
            local timer = table.remove(self.timers, nextIdx)
            self.nowMs = timer.dueMs
            timer.fn()
        end
        self.nowMs = targetTime
    end

    function mock:RunAllTimers(maxTicks)
        maxTicks = maxTicks or 200
        local ticks = 0
        while #self.timers > 0 and ticks < maxTicks do
            local nextIdx = 1
            for i = 2, #self.timers do
                if self.timers[i].dueMs < self.timers[nextIdx].dueMs then
                    nextIdx = i
                end
            end
            local timer = table.remove(self.timers, nextIdx)
            self.nowMs = timer.dueMs
            timer.fn()
            ticks = ticks + 1
        end
        return ticks
    end

    function mock:GetLastChat()
        return self.chatLog[#self.chatLog]
    end

    function mock:HasChatContaining(substring)
        for _, line in ipairs(self.chatLog) do
            if string.find(line, substring, 1, true) then
                return true
            end
        end
        return false
    end

    -- -------------------------------------------------------------------------
    -- Install Mocked ESO Globals
    -- -------------------------------------------------------------------------

    SLASH_COMMANDS = {}
    DecoDrop = nil
    DecoDropSavedVariables = nil

    function d(msg)
        table.insert(mock.chatLog, tostring(msg))
    end

    function ZO_CreateStringId(stringId, value)
        mock.strings[stringId] = value
        _G[stringId] = stringId
    end

    function GetString(prefix, enumVal)
        if enumVal ~= nil then
            -- Match ESO's C-layer strict type check on contextId
            assert(type(enumVal) == "number", "Checking type on argument contextId failed in GetString_lua")
        end
        if prefix == "SI_HOUSINGREQUESTRESULT" then
            return RESULT_STRINGS[enumVal] or ""
        end
        return mock.strings[prefix] or ""
    end

    function ZO_Keybindings_GetBindingStringFromAction(actionName)
        if actionName == "DECODROP_PLACE_ALL" then
            return mock.boundHotkey
        end
        return ""
    end

    function zo_callLater(fn, delayMs)
        table.insert(mock.timers, {
            id = mock.nextTimerId,
            dueMs = mock.nowMs + (delayMs or 0),
            fn = fn,
        })
        mock.nextTimerId = mock.nextTimerId + 1
    end

    ZO_SavedVars = {
        NewAccountWide = function(_, savedVarName, version, namespace, defaults)
            local copy = {}
            for k, v in pairs(defaults) do
                copy[k] = v
            end
            _G[savedVarName] = copy
            return copy
        end,
    }

    EVENT_MANAGER = {
        RegisterForEvent = function(_, namespace, eventCode, callback)
            mock.events[eventCode] = mock.events[eventCode] or {}
            mock.events[eventCode][namespace] = callback
        end,
        UnregisterForEvent = function(_, namespace, eventCode)
            if mock.events[eventCode] then
                mock.events[eventCode][namespace] = nil
            end
        end,
    }

    SCENE_MANAGER = {
        IsShowing = function(_, sceneName)
            return mock.activeScene == sceneName
        end,
        ShowBaseScene = function()
            mock.activeScene = "hud"
        end,
    }

    HOUSING_EDITOR_STATE = {
        IsHousePreview = function()
            return mock.isPreview
        end,
        CanLocalPlayerEditHouse = function()
            return mock.canEditHouse
        end,
    }

    function IsUnitInCombat(unitTag)
        return unitTag == "player" and mock.inCombat
    end

    function GetCurrentZoneHouseId()
        return mock.houseId
    end

    function GetBagSize(bagId)
        if bagId == BAG_BACKPACK then
            return mock.bagSize
        end
        return 0
    end

    function HasItemInSlot(bagId, slotIndex)
        return bagId == BAG_BACKPACK and mock.backpack[slotIndex] ~= nil
    end

    function GetSlotStackSize(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item and item.stack or 0
    end

    function GetItemName(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item and item.name or ""
    end

    function GetItemType(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item and item.itemType or 0
    end

    function IsItemPlaceableFurniture(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item ~= nil and item.placeable == true
    end

    function IsItemPlayerLocked(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item ~= nil and item.locked == true
    end

    function IsItemJunk(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item ~= nil and item.junk == true
    end

    function GetHousingEditorMode()
        return mock.editorMode
    end

    function HousingEditorRequestModeChange(newMode)
        table.insert(mock.calls.modeChanges, newMode)
        mock.editorMode = newMode
        if newMode ~= HOUSING_EDITOR_MODE_PLACEMENT then
            mock.heldSlot = nil
        end
        return HOUSING_REQUEST_RESULT_SUCCESS
    end

    local function isSlotPlaceable(bagId, slotIndex)
        local item = bagId == BAG_BACKPACK and mock.backpack[slotIndex]
        return item ~= nil and (item.placeable == true or item.itemType == ITEMTYPE_FURNISHING)
    end

    function ZO_TryPlaceFurnitureFromInventorySlot(bagId, slotIndex)
        table.insert(mock.calls.tryPlaceFromSlot, { bagId = bagId, slotIndex = slotIndex })
        if mock.hooks.onTryPlace then
            if mock.hooks.onTryPlace(bagId, slotIndex) then
                return
            end
        end
        -- Realistic ESO behavior: closes Inventory, enters placement mode holding slot item
        mock.activeScene = "hud"
        if HasItemInSlot(bagId, slotIndex) and isSlotPlaceable(bagId, slotIndex) then
            mock.editorMode = HOUSING_EDITOR_MODE_PLACEMENT
            mock.heldSlot = slotIndex
        end
    end

    function HousingEditorCreateItemFurnitureForPlacement(bagId, slotIndex)
        table.insert(mock.calls.createForPlacement, { bagId = bagId, slotIndex = slotIndex })
        if mock.hooks.onCreatePlace then
            return mock.hooks.onCreatePlace(bagId, slotIndex)
        end
        -- Real ESO returns boolean true on success, false on failure
        if HasItemInSlot(bagId, slotIndex) and isSlotPlaceable(bagId, slotIndex) then
            mock.editorMode = HOUSING_EDITOR_MODE_PLACEMENT
            mock.heldSlot = slotIndex
            return true
        end
        return false
    end

    function HousingEditorRequestSelectedPlacement()
        mock.calls.requestSelectedPlacement = mock.calls.requestSelectedPlacement + 1
        if mock.hooks.onRequestPlace then
            local custom = mock.hooks.onRequestPlace(mock.heldSlot)
            if custom == "HANDLED" then
                return HOUSING_REQUEST_RESULT_SUCCESS
            elseif custom ~= nil then
                return custom
            end
        end

        local slotIndex = mock.heldSlot
        if slotIndex == nil or not HasItemInSlot(BAG_BACKPACK, slotIndex) then
            return HOUSING_REQUEST_RESULT_INVALID_POSITION
        end

        local itemRecord = mock.backpack[slotIndex]
        local itemName = itemRecord.name
        local itemBounds = itemRecord.localBounds
        mock:RemoveOneFromSlot(slotIndex)
        mock.editorMode = HOUSING_EDITOR_MODE_SELECTION
        mock.heldSlot = nil
        local furnitureId = #mock.placedHistory + 1
        -- Simulate ESO's reticle creeping back toward player when Surface Drag is ON
        local drift = mock.surfaceDragEnabled and ((furnitureId - 1) * 50) or 0
        -- When placed on the ground at nextPreviewCoords.y, pivot Y sits at groundY - minLocalY*100
        local pivotY = mock.nextPreviewCoords.y - math.floor(itemBounds.minY * 100 + 0.5)
        local placedPos = {
            x = mock.nextPreviewCoords.x - drift,
            y = pivotY,
            z = mock.nextPreviewCoords.z - drift,
            pitch = mock.nextPreviewCoords.pitch,
            yaw = mock.nextPreviewCoords.yaw,
            roll = mock.nextPreviewCoords.roll,
            localBounds = itemBounds,
        }
        mock.worldFurniture[furnitureId] = placedPos
        table.insert(mock.placedHistory, {
            furnitureId = furnitureId,
            slotIndex = slotIndex,
            name = itemName,
            x = placedPos.x,
            y = placedPos.y,
            z = placedPos.z,
            pitch = placedPos.pitch,
            yaw = placedPos.yaw,
            roll = placedPos.roll,
        })

        -- Simulate asynchronous server confirmation arriving 50ms later
        zo_callLater(function()
            mock:FireEvent(EVENT_HOUSING_FURNITURE_PLACED, furnitureId, 0)
            mock:FireEvent(EVENT_HOUSING_EDITOR_REQUEST_RESULT, HOUSING_REQUEST_RESULT_SUCCESS)
        end, 50)

        return HOUSING_REQUEST_RESULT_SUCCESS
    end

    function HousingEditorGetFurnitureWorldPosition(furnitureId)
        local f = mock.worldFurniture[furnitureId]
        if f then
            return f.x, f.y, f.z
        end
        return nil
    end

    function HousingEditorGetFurnitureOrientation(furnitureId)
        local f = mock.worldFurniture[furnitureId]
        if f then
            return f.pitch, f.yaw, f.roll
        end
        return nil
    end

    function HousingEditorGetFurnitureLocalBounds(furnitureId)
        local f = mock.worldFurniture[furnitureId]
        if f and f.localBounds then
            local b = f.localBounds
            return b.minX, b.minY, b.minZ, b.maxX, b.maxY, b.maxZ
        end
        return nil
    end

    function HousingEditorGetFurnitureWorldBounds(furnitureId)
        local f = mock.worldFurniture[furnitureId]
        if f and f.localBounds then
            local b = f.localBounds
            return f.x + math.floor(b.minX * 100 + 0.5),
                f.y + math.floor(b.minY * 100 + 0.5),
                f.z + math.floor(b.minZ * 100 + 0.5),
                f.x + math.floor(b.maxX * 100 + 0.5),
                f.y + math.floor(b.maxY * 100 + 0.5),
                f.z + math.floor(b.maxZ * 100 + 0.5)
        end
        return nil
    end

    function HousingEditorIsSurfaceDragModeEnabled()
        return mock.surfaceDragEnabled
    end

    function HousingEditorToggleSurfaceDragMode()
        mock.calls.toggleSurfaceDrag = mock.calls.toggleSurfaceDrag + 1
        mock.surfaceDragEnabled = not mock.surfaceDragEnabled
    end

    function HousingEditorRequestItemPlacement(bagId, slotIndex, x, y, z, pitch, yaw, roll)
        table.insert(mock.calls.requestItemPlacement, {
            bagId = bagId,
            slotIndex = slotIndex,
            x = x,
            y = y,
            z = z,
            pitch = pitch,
            yaw = yaw,
            roll = roll,
        })
        if mock.hooks.onRequestItemPlacement then
            local custom = mock.hooks.onRequestItemPlacement(bagId, slotIndex, x, y, z, pitch, yaw, roll)
            if custom == "HANDLED" then
                return HOUSING_REQUEST_RESULT_SUCCESS
            elseif custom ~= nil then
                return custom
            end
        end

        if bagId ~= BAG_BACKPACK or not HasItemInSlot(bagId, slotIndex) then
            return HOUSING_REQUEST_RESULT_INVALID_POSITION
        end

        local itemRecord = mock.backpack[slotIndex]
        local itemName = itemRecord.name
        local itemBounds = itemRecord.localBounds
        mock:RemoveOneFromSlot(slotIndex)
        local furnitureId = #mock.placedHistory + 1
        local placedPos = { x = x, y = y, z = z, pitch = pitch, yaw = yaw, roll = roll, localBounds = itemBounds }
        mock.worldFurniture[furnitureId] = placedPos
        table.insert(mock.placedHistory, {
            furnitureId = furnitureId,
            slotIndex = slotIndex,
            name = itemName,
            x = x,
            y = y,
            z = z,
            pitch = pitch,
            yaw = yaw,
            roll = roll,
        })

        zo_callLater(function()
            mock:FireEvent(EVENT_HOUSING_FURNITURE_PLACED, furnitureId, 0)
            mock:FireEvent(EVENT_HOUSING_EDITOR_REQUEST_RESULT, HOUSING_REQUEST_RESULT_SUCCESS)
        end, 50)

        return HOUSING_REQUEST_RESULT_SUCCESS
    end

    function HousingEditorRequestChangePosition(furnitureId, x, y, z)
        table.insert(mock.calls.changePosition, {
            furnitureId = furnitureId,
            x = x,
            y = y,
            z = z,
        })
        if mock.hooks.onChangePosition then
            local custom = mock.hooks.onChangePosition(furnitureId, x, y, z)
            if custom ~= nil then
                return custom
            end
        end
        local f = mock.worldFurniture[furnitureId]
        if f then
            f.x, f.y, f.z = x, y, z
            for _, entry in ipairs(mock.placedHistory) do
                if entry.furnitureId == furnitureId then
                    entry.x, entry.y, entry.z = x, y, z
                end
            end
            return HOUSING_REQUEST_RESULT_SUCCESS
        end
        return HOUSING_REQUEST_RESULT_INVALID_POSITION
    end

    function HousingEditorRequestChangePositionAndOrientation(furnitureId, x, y, z, pitch, yaw, roll)
        local res = HousingEditorRequestChangePosition(furnitureId, x, y, z)
        local f = mock.worldFurniture[furnitureId]
        if f then
            f.pitch, f.yaw, f.roll = pitch, yaw, roll
        end
        return res
    end

    if opts.withLAM ~= false then
        LibAddonMenu2 = {
            RegisterAddonPanel = function(_, panelId, panelData)
                mock.lam.panels[panelId] = panelData
            end,
            RegisterOptionControls = function(_, panelId, optionsData)
                mock.lam.options[panelId] = optionsData
            end,
        }
    else
        LibAddonMenu2 = nil
    end

    --- Loads DecoDrop.lua cleanly inside this mocked ESO environment.
    function mock:LoadAddon(addonPath)
        local chunk, loadErr = loadfile(addonPath or "DecoDrop.lua")
        assert(chunk, "Failed to load DecoDrop.lua: " .. tostring(loadErr))
        chunk()
        self:FireEvent(EVENT_ADD_ON_LOADED, "DecoDrop")
    end

    return mock
end

return ESOMock
