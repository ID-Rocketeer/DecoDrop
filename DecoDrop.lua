-- =============================================================================
-- DecoDrop - Elder Scrolls Online Addon
-- Places all furnishings from your inventory into your current house using
-- a configurable hotkey (Controls -> Keybindings -> DecoDrop) or slash command.
-- =============================================================================

DecoDrop = DecoDrop or {}
DecoDrop.name = "DecoDrop"
DecoDrop.displayName = "DecoDrop"
DecoDrop.version = "1.0.0"

-- Register the localized name shown in Controls -> Keybindings -> DecoDrop.
-- This must run before Bindings.xml is loaded (DecoDrop.lua is listed first in DecoDrop.txt).
ZO_CreateStringId("SI_BINDING_NAME_DECODROP_PLACE_ALL", "Place All Inventory Furnishings")

-- Default user settings (saved per account in SavedVariables)
local DEFAULTS = {
    requireInventoryMode = true, -- Only trigger while Inventory is open
    sameLocation = true,         -- Place all items at the first item's exact world coordinates
    skipLocked = true,           -- Skip player-locked furnishings
    skipJunk = true,             -- Skip junk-marked furnishings
    placementDelayMs = 400,      -- Delay between items (ms) to respect server rate limits
    settleDelayMs = 150,         -- Delay after entering placement mode before confirming drop (ms)
    inventorySettleDelayMs = 600,-- Extra settle delay on item #1 when triggered from Inventory so camera finishes panning back
    exitEditorWhenDone = true,   -- Exit Housing Editor mode when finished
    showChatMessages = true,     -- Show status messages in chat
    debug = false,               -- Verbose logging for troubleshooting
}

-- Runtime state for an active placement run
local state = {
    running = false,
    runId = 0,
    stepId = 0,
    phase = "IDLE", -- IDLE | ENTERING_PLACEMENT | AWAITING_RESULT | COOLDOWN
    currentSlot = nil,
    currentItemName = nil,
    currentStackBefore = 0,
    enterRetries = 0,
    rateLimitRetries = 0,
    placedCount = 0,
    skippedCount = 0,
    consecutiveFailures = 0,
    skippedSlots = {},
    anchor = nil,
    anchorFurnitureId = nil,
    anchorFurnitureKey = nil,
    anchorSurfaceDragChecked = false,
    pendingAlignFurnitureId = nil,
    usedDirectPlacement = false,
    directPlacementConfirmed = false,
    directPlacementUnsupported = false,
    usedPreviewForCurrentItem = false,
    initialSurfaceDrag = nil,
    repositionedIds = {},
}

local MAX_ENTER_RETRIES = 3
local MAX_RATE_LIMIT_RETRIES = 3
local MAX_CONSECUTIVE_FAILURES = 3
local PLACEMENT_TIMEOUT_MS = 2500
local ALIGN_SETTLE_MS = 150

-- =============================================================================
-- Chat & Logging Helpers
-- =============================================================================

local function Print(msg)
    if not DecoDrop.savedVars or DecoDrop.savedVars.showChatMessages then
        d("|cEFEBBE[DecoDrop]|r " .. tostring(msg))
    end
end

local function PrintAlways(msg)
    d("|cEFEBBE[DecoDrop]|r " .. tostring(msg))
end

local function DebugLog(msg)
    if DecoDrop.savedVars and DecoDrop.savedVars.debug then
        d("|c88CCFF[DecoDrop Debug]|r " .. tostring(msg))
    end
end

local function GetHousingResultText(result)
    local text

    if result == nil then
        text = "Unknown error"
    elseif type(result) == "boolean" then
        text = result and "Success" or "Placement request rejected"
    elseif type(result) == "number" and GetString then
        local localized = GetString("SI_HOUSINGREQUESTRESULT", result)
        if localized and localized ~= "" then
            text = localized
        else
            text = "Result code " .. tostring(result)
        end
    else
        text = "Result code " .. tostring(result)
    end

    return text
end

local function IsRequestSuccess(result)
    return result == nil
        or result == true
        or result == HOUSING_REQUEST_RESULT_SUCCESS
end

local function GetBoundHotkeyText()
    local text = "Not Bound"

    if ZO_Keybindings_GetBindingStringFromAction then
        local bound = ZO_Keybindings_GetBindingStringFromAction("DECODROP_PLACE_ALL")
        if bound and bound ~= "" then
            text = bound
        end
    end

    return text
end

-- =============================================================================
-- State & Validation Helpers
-- =============================================================================

--- Returns true if the player currently has the Inventory UI open.
function DecoDrop.IsInInventoryMode()
    local inInventory = false

    if SCENE_MANAGER then
        inInventory = SCENE_MANAGER:IsShowing("inventory")
            or SCENE_MANAGER:IsShowing("gamepad_inventory_root")
    end

    return inInventory
end

--- Verifies the player is in a house they are allowed to decorate and not in combat.
local function CheckCanEditCurrentHouse()
    local canEdit = false
    local err = nil
    local houseId = GetCurrentZoneHouseId()

    if IsUnitInCombat("player") then
        err = "Cannot place furnishings while in combat."
    elseif not houseId or houseId == 0 then
        err = "You must be inside a player house to place furnishings."
    elseif HOUSING_EDITOR_STATE and HOUSING_EDITOR_STATE.IsHousePreview and HOUSING_EDITOR_STATE:IsHousePreview() then
        err = "Cannot place furnishings while previewing a house."
    elseif HOUSING_EDITOR_STATE and HOUSING_EDITOR_STATE.CanLocalPlayerEditHouse and not HOUSING_EDITOR_STATE:CanLocalPlayerEditHouse() then
        err = "You do not have permission to edit this house."
    else
        canEdit = true
    end

    return canEdit, err
end

--- Checks whether a specific backpack slot holds an eligible, placeable furnishing.
local function IsEligibleFurnishing(bagId, slotIndex)
    local eligible = false

    if not HasItemInSlot(bagId, slotIndex) then
        -- Empty slot
    elseif IsItemPlaceableFurniture and not IsItemPlaceableFurniture(bagId, slotIndex) then
        -- Not a placeable furnishing
    elseif not IsItemPlaceableFurniture and GetItemType(bagId, slotIndex) ~= ITEMTYPE_FURNISHING then
        -- Fallback check when IsItemPlaceableFurniture is unavailable
    elseif DecoDrop.savedVars.skipLocked and IsItemPlayerLocked(bagId, slotIndex) then
        -- Player-locked item skipped by setting
    elseif DecoDrop.savedVars.skipJunk and IsItemJunk(bagId, slotIndex) then
        -- Junk item skipped by setting
    else
        eligible = true
    end

    return eligible
end

--- Counts total eligible furnishing items (including stacked items) in BAG_BACKPACK.
local function CountInventoryFurnishings()
    local totalItems = 0
    local totalSlots = 0
    local bagSize = GetBagSize(BAG_BACKPACK)

    for slotIndex = 0, bagSize - 1 do
        if IsEligibleFurnishing(BAG_BACKPACK, slotIndex) then
            local stack = GetSlotStackSize(BAG_BACKPACK, slotIndex) or 1
            totalItems = totalItems + stack
            totalSlots = totalSlots + 1
        end
    end

    return totalItems, totalSlots
end

--- Scans BAG_BACKPACK and returns the first eligible furnishing slot not skipped in this run.
local function FindNextFurnishingSlot()
    local foundSlot = nil
    local foundName = nil
    local bagSize = GetBagSize(BAG_BACKPACK)

    for slotIndex = 0, bagSize - 1 do
        if not state.skippedSlots[slotIndex] and IsEligibleFurnishing(BAG_BACKPACK, slotIndex) then
            foundSlot = slotIndex
            foundName = GetItemName(BAG_BACKPACK, slotIndex) or ("Slot " .. tostring(slotIndex))
            break
        end
    end

    return foundSlot, foundName
end

-- =============================================================================
-- Placement Engine (State Machine)
-- =============================================================================

local ProcessNextFurnishing -- forward declaration

local function UnregisterRunEvents()
    EVENT_MANAGER:UnregisterForEvent(DecoDrop.name .. "_Run", EVENT_HOUSING_FURNITURE_PLACED)
    EVENT_MANAGER:UnregisterForEvent(DecoDrop.name .. "_Run", EVENT_HOUSING_EDITOR_REQUEST_RESULT)
    EVENT_MANAGER:UnregisterForEvent(DecoDrop.name .. "_Run", EVENT_PLAYER_ACTIVATED)
    EVENT_MANAGER:UnregisterForEvent(DecoDrop.name .. "_Run", EVENT_PLAYER_COMBAT_STATE)
end

local function SetSurfaceDragMode(desiredEnabled)
    local changed = false
    if HousingEditorIsSurfaceDragModeEnabled and HousingEditorToggleSurfaceDragMode then
        local current = HousingEditorIsSurfaceDragModeEnabled()
        if current ~= desiredEnabled then
            if state.initialSurfaceDrag == nil then
                state.initialSurfaceDrag = current
            end
            HousingEditorToggleSurfaceDragMode()
            changed = true
            DebugLog("Set Surface Drag mode -> " .. tostring(desiredEnabled))
        end
    end
    return changed
end

local function RestoreSurfaceDragIfNeeded()
    if state.initialSurfaceDrag ~= nil then
        local original = state.initialSurfaceDrag
        state.initialSurfaceDrag = nil
        if HousingEditorIsSurfaceDragModeEnabled
            and HousingEditorToggleSurfaceDragMode
            and HousingEditorIsSurfaceDragModeEnabled() ~= original
        then
            HousingEditorToggleSurfaceDragMode()
            DebugLog("Restored Surface Drag mode -> " .. tostring(original))
        end
    end
end

local function FurnitureIdKey(furnitureId)
    if furnitureId == nil then
        return nil
    elseif Id64ToString then
        return Id64ToString(furnitureId)
    else
        return tostring(furnitureId)
    end
end

local function Round(n)
    return math.floor(n + 0.5)
end

local function HasValidBounds(minX, minY, minZ, maxX, maxY, maxZ)
    return minX ~= nil and minY ~= nil and minZ ~= nil
        and maxX ~= nil and maxY ~= nil and maxZ ~= nil
        and (maxX > minX or maxY > minY or maxZ > minZ)
end

--- Returns the lowest world Y coordinate (in cm) of a placed furnishing and the source used,
--- trying WorldBounds (cm) first, then LocalBounds (meters * 100), or fallbackY.
local function GetFurnitureBottomWorldY(furnitureId, fallbackY)
    local bottomY = fallbackY
    local source = "fallback"

    if furnitureId ~= nil then
        local found = false

        if HousingEditorGetFurnitureWorldBounds then
            local ok, minX, minY, minZ, maxX, maxY, maxZ = pcall(HousingEditorGetFurnitureWorldBounds, furnitureId)
            if ok and HasValidBounds(minX, minY, minZ, maxX, maxY, maxZ) then
                bottomY = minY
                source = "WorldBounds"
                found = true
            end
        end

        if not found and HousingEditorGetFurnitureLocalBounds and fallbackY ~= nil then
            local ok, minX, minY, minZ, maxX, maxY, maxZ = pcall(HousingEditorGetFurnitureLocalBounds, furnitureId)
            if ok and HasValidBounds(minX, minY, minZ, maxX, maxY, maxZ) then
                -- ESO LocalBounds are in meters; world coordinates are in centimeters
                bottomY = fallbackY + Round(minY * 100)
                source = "LocalBounds"
            end
        end
    end

    return bottomY, source
end

local function CaptureAnchorFromFurniture(furnitureId)
    if DecoDrop.savedVars.sameLocation
        and not state.anchor
        and furnitureId ~= nil
        and HousingEditorGetFurnitureWorldPosition
    then
        local okPos, x, y, z = pcall(HousingEditorGetFurnitureWorldPosition, furnitureId)
        if okPos and x and y and z then
            local yaw = 0
            if HousingEditorGetFurnitureOrientation then
                local okOri, _, oriYaw = pcall(HousingEditorGetFurnitureOrientation, furnitureId)
                if okOri and oriYaw then
                    yaw = oriYaw
                end
            end

            local groundY, boundsSource = GetFurnitureBottomWorldY(furnitureId, y)
            local key = FurnitureIdKey(furnitureId)

            state.anchor = {
                x = x,
                y = y,
                z = z,
                groundY = groundY,
                boundsSource = boundsSource,
                pitch = 0,
                yaw = yaw,
                roll = 0,
            }
            state.anchorFurnitureId = furnitureId
            state.anchorFurnitureKey = key
            DebugLog(string.format("Anchor (%s) locked at (%d, %d, %d), groundY=%d (%s), yaw=%.2f",
                tostring(key), x, y, z, groundY, boundsSource, yaw))
        end
    end
end

--- Re-checks item #1's bounds after client mesh loading so groundY is accurate even if
--- WorldBounds wasn't populated yet on the exact frame EVENT_HOUSING_FURNITURE_PLACED fired.
local function RefreshAnchorGroundY()
    if state.anchor and state.anchorFurnitureId ~= nil then
        local groundY, boundsSource = GetFurnitureBottomWorldY(state.anchorFurnitureId, state.anchor.y)
        if boundsSource ~= "fallback"
            and (groundY ~= state.anchor.groundY or state.anchor.boundsSource == "fallback")
        then
            state.anchor.groundY = groundY
            state.anchor.boundsSource = boundsSource
            DebugLog(string.format("Refreshed anchor groundY=%d (%s)", groundY, boundsSource))
        end
    end
end

local function AlignFurnitureToAnchor(furnitureId)
    local moved = false
    local key = FurnitureIdKey(furnitureId)

    if DecoDrop.savedVars.sameLocation
        and state.anchor
        and key ~= nil
        and key ~= state.anchorFurnitureKey
        and not state.repositionedIds[key]
    then
        local curX = state.anchor.x
        local curY = state.anchor.groundY
        local curZ = state.anchor.z

        if HousingEditorGetFurnitureWorldPosition then
            local okPos, x, y, z = pcall(HousingEditorGetFurnitureWorldPosition, furnitureId)
            if okPos and x and y and z then
                curX, curY, curZ = x, y, z
            end
        end

        local bottomY, boundsSource = GetFurnitureBottomWorldY(furnitureId, curY)
        local deltaY = state.anchor.groundY - bottomY
        local targetY = Round(curY + deltaY)

        local needsMove = state.usedPreviewForCurrentItem
            or math.abs(curX - state.anchor.x) >= 2
            or math.abs(curZ - state.anchor.z) >= 2
            or math.abs(deltaY) >= 2

        DebugLog(string.format("Align (%s): cur=(%d,%d,%d) bottomY=%d (%s) groundY=%d deltaY=%d needsMove=%s",
            tostring(key), curX, curY, curZ, bottomY, boundsSource, state.anchor.groundY, deltaY, tostring(needsMove)))

        if needsMove then
            state.repositionedIds[key] = true
            if HousingEditorRequestChangePosition then
                local ok, res = pcall(
                    HousingEditorRequestChangePosition,
                    furnitureId,
                    state.anchor.x,
                    targetY,
                    state.anchor.z
                )
                DebugLog(string.format("HousingEditorRequestChangePosition(%s -> %d,%d,%d): ok=%s res=%s",
                    tostring(key), state.anchor.x, targetY, state.anchor.z, tostring(ok), tostring(res)))
                moved = ok and IsRequestSuccess(res)
            elseif HousingEditorRequestChangePositionAndOrientation then
                local ok, res = pcall(
                    HousingEditorRequestChangePositionAndOrientation,
                    furnitureId,
                    state.anchor.x,
                    targetY,
                    state.anchor.z,
                    state.anchor.pitch,
                    state.anchor.yaw,
                    state.anchor.roll
                )
                DebugLog(string.format("HousingEditorRequestChangePositionAndOrientation(%s -> %d,%d,%d): ok=%s res=%s",
                    tostring(key), state.anchor.x, targetY, state.anchor.z, tostring(ok), tostring(res)))
                moved = ok and IsRequestSuccess(res)
            end
        end
    end

    return moved
end

--- Stops the placement loop, cleans up listeners, and prints a summary.
function DecoDrop.Stop(reason)
    if state.running then
        state.running = false
        state.runId = state.runId + 1
        state.stepId = state.stepId + 1
        state.phase = "IDLE"
        UnregisterRunEvents()

        -- Restore Surface Drag before leaving Housing Editor
        RestoreSurfaceDragIfNeeded()

        -- Exit placement mode (and optionally the Housing Editor) cleanly
        local currentMode = GetHousingEditorMode and GetHousingEditorMode() or nil
        if not currentMode or currentMode == HOUSING_EDITOR_MODE_DISABLED then
            -- Already outside Housing Editor
        elseif DecoDrop.savedVars.exitEditorWhenDone then
            HousingEditorRequestModeChange(HOUSING_EDITOR_MODE_DISABLED)
        elseif currentMode == HOUSING_EDITOR_MODE_PLACEMENT then
            HousingEditorRequestModeChange(HOUSING_EDITOR_MODE_SELECTION)
        end

        local summary = string.format("Placed %d furnishing(s)", state.placedCount)
        if state.skippedCount > 0 then
            summary = summary .. string.format(", skipped %d", state.skippedCount)
        end

        if reason and reason ~= "" then
            Print(reason .. " (" .. summary .. ").")
        else
            Print("Done! " .. summary .. ".")
        end
    end
end

local function ScheduleNextStep(delayMs)
    local myRunId = state.runId
    state.phase = "COOLDOWN"
    zo_callLater(function()
        if state.running and state.runId == myRunId then
            ProcessNextFurnishing()
        end
    end, delayMs or DecoDrop.savedVars.placementDelayMs)
end

local function SkipCurrentSlotAndContinue(reason)
    local slotIndex = state.currentSlot
    local itemName = state.currentItemName or "Unknown"

    if slotIndex ~= nil and not state.skippedSlots[slotIndex] then
        state.skippedSlots[slotIndex] = true
        state.skippedCount = state.skippedCount + 1
    end
    state.consecutiveFailures = state.consecutiveFailures + 1

    DebugLog(string.format("Skipping '%s' (slot %s): %s", itemName, tostring(slotIndex), tostring(reason)))

    -- Release the held preview item if still in placement mode
    if GetHousingEditorMode and GetHousingEditorMode() == HOUSING_EDITOR_MODE_PLACEMENT then
        HousingEditorRequestModeChange(HOUSING_EDITOR_MODE_SELECTION)
    end

    if state.consecutiveFailures >= MAX_CONSECUTIVE_FAILURES then
        DecoDrop.Stop("Stopped after repeated placement failures (" .. tostring(reason) .. ")")
    else
        ScheduleNextStep(DecoDrop.savedVars.placementDelayMs)
    end
end

local function MarkPlacementSucceeded()
    if state.running and state.phase == "AWAITING_RESULT" then
        state.stepId = state.stepId + 1 -- invalidates timeout callback
        state.placedCount = state.placedCount + 1
        state.consecutiveFailures = 0
        state.rateLimitRetries = 0
        if state.usedDirectPlacement then
            state.directPlacementConfirmed = true
        end
        DebugLog(string.format("Placed '%s' (total: %d)", tostring(state.currentItemName), state.placedCount))

        local delayMs = DecoDrop.savedVars.placementDelayMs

        if DecoDrop.savedVars.sameLocation and state.placedCount > 1 then
            -- Wait briefly so client 3D bounds load and the server placement request clears
            -- before checking/adjusting ground alignment.
            local myRunId = state.runId
            local alignDelay = math.min(ALIGN_SETTLE_MS, delayMs)
            state.phase = "COOLDOWN"
            zo_callLater(function()
                if state.running and state.runId == myRunId then
                    local fid = state.pendingAlignFurnitureId
                    state.pendingAlignFurnitureId = nil
                    local moved = false
                    if fid ~= nil then
                        moved = AlignFurnitureToAnchor(fid)
                    end
                    local remainingDelay = moved and delayMs or math.max(0, delayMs - alignDelay)
                    ScheduleNextStep(remainingDelay)
                end
            end, alignDelay)
        else
            ScheduleNextStep(delayMs)
        end
    end
end

local function IsRateLimitError(result)
    local isRateLimit = false

    if result ~= nil then
        isRateLimit = (HOUSING_REQUEST_RESULT_REQUEST_IN_PROGRESS and result == HOUSING_REQUEST_RESULT_REQUEST_IN_PROGRESS)
            or (HOUSING_REQUEST_RESULT_TOO_MANY_REQUESTS and result == HOUSING_REQUEST_RESULT_TOO_MANY_REQUESTS)
            or (HOUSING_REQUEST_RESULT_REQUEST_TOO_FAST and result == HOUSING_REQUEST_RESULT_REQUEST_TOO_FAST)
            or false
    end

    return isRateLimit
end

local function IsFatalHouseError(result)
    local isFatal = false

    if result ~= nil then
        isFatal = (HOUSING_REQUEST_RESULT_PERMISSION_FAILED and result == HOUSING_REQUEST_RESULT_PERMISSION_FAILED)
            or (HOUSING_REQUEST_RESULT_NO_PERMISSION and result == HOUSING_REQUEST_RESULT_NO_PERMISSION)
            or (HOUSING_REQUEST_RESULT_IN_COMBAT and result == HOUSING_REQUEST_RESULT_IN_COMBAT)
            or (HOUSING_REQUEST_RESULT_NOT_IN_HOUSE and result == HOUSING_REQUEST_RESULT_NOT_IN_HOUSE)
            or false
    end

    return isFatal
end

local function HandlePlacementError(result)
    if state.running then
        state.stepId = state.stepId + 1 -- invalidates timeout callback
        local reasonText = GetHousingResultText(result)
        DebugLog("Placement error: " .. reasonText)

        if IsFatalHouseError(result) then
            DecoDrop.Stop("Stopped: " .. reasonText)
        elseif state.usedDirectPlacement
            and not state.directPlacementConfirmed
            and not IsRateLimitError(result)
        then
            -- Direct coordinate placement was rejected before ever succeeding;
            -- switch to preview + reposition fallback and retry this same slot.
            state.directPlacementUnsupported = true
            state.usedDirectPlacement = false
            DebugLog("Direct placement rejected (" .. reasonText .. "); falling back to preview + reposition.")
            ScheduleNextStep(DecoDrop.savedVars.placementDelayMs)
        elseif IsRateLimitError(result) and state.rateLimitRetries < MAX_RATE_LIMIT_RETRIES then
            state.rateLimitRetries = state.rateLimitRetries + 1
            local backoffMs = DecoDrop.savedVars.placementDelayMs + (state.rateLimitRetries * 350)
            DebugLog(string.format("Rate limited; retrying in %dms (attempt %d/%d)",
                backoffMs, state.rateLimitRetries, MAX_RATE_LIMIT_RETRIES))
            if GetHousingEditorMode and GetHousingEditorMode() == HOUSING_EDITOR_MODE_PLACEMENT then
                HousingEditorRequestModeChange(HOUSING_EDITOR_MODE_SELECTION)
            end
            ScheduleNextStep(backoffMs)
        else
            SkipCurrentSlotAndContinue(reasonText)
        end
    end
end

--- Event: Fired by ESO when a furnishing is placed in the house.
local function OnFurniturePlaced(eventCode, furnitureId, collectibleId)
    DebugLog(string.format("EVENT_HOUSING_FURNITURE_PLACED (furnitureId=%s)", tostring(FurnitureIdKey(furnitureId))))
    if state.running then
        if DecoDrop.savedVars.sameLocation then
            if not state.anchor then
                CaptureAnchorFromFurniture(furnitureId)
            elseif FurnitureIdKey(furnitureId) ~= state.anchorFurnitureKey then
                state.pendingAlignFurnitureId = furnitureId
            end
        end

        if state.phase == "AWAITING_RESULT" then
            MarkPlacementSucceeded()
        end
    end
end

--- Event: Fired by ESO with the server's response to a Housing Editor request.
local function OnHousingEditorRequestResult(eventCode, result)
    DebugLog(string.format("EVENT_HOUSING_EDITOR_REQUEST_RESULT (result=%s: %s)",
        tostring(result), GetHousingResultText(result)))

    if not state.running then
        -- Run is not active
    elseif state.phase == "AWAITING_RESULT" and result == HOUSING_REQUEST_RESULT_SUCCESS then
        MarkPlacementSucceeded()
    elseif state.phase == "AWAITING_RESULT" then
        HandlePlacementError(result)
    elseif state.phase == "ENTERING_PLACEMENT" and result ~= HOUSING_REQUEST_RESULT_SUCCESS then
        HandlePlacementError(result)
    end
end

--- Event: Stop safely if the player zones out of the house.
local function OnPlayerActivated()
    if state.running and GetCurrentZoneHouseId() == 0 then
        DecoDrop.Stop("Stopped because you left the house")
    end
end

--- Event: Stop safely if the player enters combat.
local function OnCombatStateChanged(eventCode, inCombat)
    if state.running and inCombat then
        DecoDrop.Stop("Stopped because you entered combat")
    end
end

local function RegisterRunEvents()
    local ns = DecoDrop.name .. "_Run"
    EVENT_MANAGER:RegisterForEvent(ns, EVENT_HOUSING_FURNITURE_PLACED, OnFurniturePlaced)
    EVENT_MANAGER:RegisterForEvent(ns, EVENT_HOUSING_EDITOR_REQUEST_RESULT, OnHousingEditorRequestResult)
    EVENT_MANAGER:RegisterForEvent(ns, EVENT_PLAYER_ACTIVATED, OnPlayerActivated)
    EVENT_MANAGER:RegisterForEvent(ns, EVENT_PLAYER_COMBAT_STATE, OnCombatStateChanged)
end

local function StartPlacementTimeout(myRunId, myStepId)
    zo_callLater(function()
        if state.running and state.runId == myRunId and state.stepId == myStepId and state.phase == "AWAITING_RESULT" then
            -- Check if the item actually left the inventory slot despite a missed event
            local stackNow = HasItemInSlot(BAG_BACKPACK, state.currentSlot)
                and (GetSlotStackSize(BAG_BACKPACK, state.currentSlot) or 0)
                or 0

            if stackNow < state.currentStackBefore then
                DebugLog("Placement timeout fallback: stack decreased, treating as placed.")
                MarkPlacementSucceeded()
            else
                SkipCurrentSlotAndContinue("Placement timed out (check if reticle is pointing at a valid spot)")
            end
        end
    end, PLACEMENT_TIMEOUT_MS)
end

--- Step 2 of placing an item: Once in HOUSING_EDITOR_MODE_PLACEMENT, commit the placement.
local function ConfirmSelectedPlacement(myRunId, myStepId)
    if state.running and state.runId == myRunId and state.stepId == myStepId then
        local mode = GetHousingEditorMode()
        DebugLog(string.format("ConfirmSelectedPlacement: mode=%s (expected %s)",
            tostring(mode), tostring(HOUSING_EDITOR_MODE_PLACEMENT)))

        if mode ~= HOUSING_EDITOR_MODE_PLACEMENT and state.enterRetries < MAX_ENTER_RETRIES then
            state.enterRetries = state.enterRetries + 1
            DebugLog(string.format("Waiting for placement mode (retry %d/%d)...",
                state.enterRetries, MAX_ENTER_RETRIES))
            zo_callLater(function()
                ConfirmSelectedPlacement(myRunId, myStepId)
            end, 200)
        elseif mode ~= HOUSING_EDITOR_MODE_PLACEMENT then
            SkipCurrentSlotAndContinue("Could not enter placement mode for item")
        else
            -- For item #1 in sameLocation mode, ensure Surface Drag is ON so the anchor
            -- snaps flush onto the floor/surface under the reticle rather than floating in mid-air.
            if DecoDrop.savedVars.sameLocation and not state.anchor and not state.anchorSurfaceDragChecked then
                state.anchorSurfaceDragChecked = true
                if SetSurfaceDragMode(true) then
                    zo_callLater(function()
                        ConfirmSelectedPlacement(myRunId, myStepId)
                    end, DecoDrop.savedVars.settleDelayMs)
                    return
                end
            end

            -- Commit the held furnishing at the current reticle/preview position
            state.phase = "AWAITING_RESULT"
            local reqResult = HousingEditorRequestSelectedPlacement()
            DebugLog("HousingEditorRequestSelectedPlacement() returned: " .. tostring(reqResult))

            if not IsRequestSuccess(reqResult) then
                HandlePlacementError(reqResult)
            else
                StartPlacementTimeout(myRunId, myStepId)
            end
        end
    end
end

--- Attempts to place an item directly at the locked anchor coordinates without preview mode.
--- Returns true if the request was dispatched (or handled as a rate-limit/fatal error),
--- or false if direct placement is unsupported and caller should fall back to preview mode.
local function TryDirectAnchorPlacement(slotIndex, myRunId, myStepId)
    local handled = false

    if DecoDrop.savedVars.sameLocation
        and state.anchor
        and HousingEditorRequestItemPlacement
        and not state.directPlacementUnsupported
    then
        state.phase = "AWAITING_RESULT"
        state.usedDirectPlacement = true
        state.usedPreviewForCurrentItem = false

        local callOk, reqResult = pcall(
            HousingEditorRequestItemPlacement,
            BAG_BACKPACK,
            slotIndex,
            state.anchor.x,
            state.anchor.groundY,
            state.anchor.z,
            state.anchor.pitch,
            state.anchor.yaw,
            state.anchor.roll
        )
        DebugLog(string.format("HousingEditorRequestItemPlacement(slot=%d) -> ok=%s, res=%s",
            slotIndex, tostring(callOk), tostring(reqResult)))

        if callOk and IsRequestSuccess(reqResult) then
            StartPlacementTimeout(myRunId, myStepId)
            handled = true
        elseif not state.directPlacementConfirmed
            and (not callOk or (not IsFatalHouseError(reqResult) and not IsRateLimitError(reqResult)))
        then
            state.directPlacementUnsupported = true
            state.usedDirectPlacement = false
            state.phase = "ENTERING_PLACEMENT"
            DebugLog("Direct placement unavailable (" .. tostring(reqResult) .. "); falling back to preview + reposition.")
        else
            HandlePlacementError(reqResult)
            handled = true
        end
    end

    return handled
end

--- Step 1 of placing an item: Find the next furnishing in BAG_BACKPACK and initiate placement.
ProcessNextFurnishing = function()
    if state.running then
        -- Re-verify we are still in a valid house and out of combat
        local ok, err = CheckCanEditCurrentHouse()
        local slotIndex, itemName

        if ok then
            -- (a) Check inventory for a furnishing
            slotIndex, itemName = FindNextFurnishingSlot()
        end

        if not ok then
            DecoDrop.Stop("Stopped: " .. err)
        elseif not slotIndex then
            -- (c) No more furnishings left -> end
            DecoDrop.Stop()
        else
            -- (b) Found a furnishing -> initiate ESO's placement action
            state.stepId = state.stepId + 1
            local myRunId = state.runId
            local myStepId = state.stepId

            state.phase = "ENTERING_PLACEMENT"
            state.currentSlot = slotIndex
            state.currentItemName = itemName
            state.currentStackBefore = GetSlotStackSize(BAG_BACKPACK, slotIndex) or 1
            state.enterRetries = 0
            state.usedDirectPlacement = false
            state.usedPreviewForCurrentItem = false
            state.pendingAlignFurnitureId = nil

            if DecoDrop.savedVars.sameLocation and state.anchor then
                RefreshAnchorGroundY()
            end

            DebugLog(string.format("Starting placement for '%s' (bag=%d, slot=%d, stack=%d)",
                itemName, BAG_BACKPACK, slotIndex, state.currentStackBefore))

            -- If somehow still holding a preview from a previous step, release it first
            local mode = GetHousingEditorMode and GetHousingEditorMode() or HOUSING_EDITOR_MODE_DISABLED
            if mode == HOUSING_EDITOR_MODE_PLACEMENT then
                HousingEditorRequestModeChange(HOUSING_EDITOR_MODE_SELECTION)
                mode = HOUSING_EDITOR_MODE_SELECTION
            end

            -- Fast path: once item #1 locked the anchor, place remaining items directly at that exact spot
            if TryDirectAnchorPlacement(slotIndex, myRunId, myStepId) then
                return
            end

            -- Preview path: disable Surface Drag on subsequent items when sameLocation is active
            -- so previews never stack toward the player before being snapped to the anchor
            if DecoDrop.savedVars.sameLocation and state.placedCount > 0 then
                SetSurfaceDragMode(false)
            end

            state.usedPreviewForCurrentItem = true
            local wasInInventory = DecoDrop.IsInInventoryMode()

            -- Use ZO_TryPlaceFurnitureFromInventorySlot (the native right-click "Place" action)
            -- when Inventory is open or the Housing Editor isn't active yet; otherwise use
            -- HousingEditorCreateItemFurnitureForPlacement directly.
            local initiated = false

            if (wasInInventory or mode == HOUSING_EDITOR_MODE_DISABLED) and ZO_TryPlaceFurnitureFromInventorySlot then
                ZO_TryPlaceFurnitureFromInventorySlot(BAG_BACKPACK, slotIndex)
                initiated = true
            elseif HousingEditorCreateItemFurnitureForPlacement then
                local createResult = HousingEditorCreateItemFurnitureForPlacement(BAG_BACKPACK, slotIndex)
                DebugLog("HousingEditorCreateItemFurnitureForPlacement() returned: " .. tostring(createResult))
                if IsRequestSuccess(createResult) then
                    initiated = true
                else
                    HandlePlacementError(createResult)
                end
            elseif ZO_TryPlaceFurnitureFromInventorySlot then
                ZO_TryPlaceFurnitureFromInventorySlot(BAG_BACKPACK, slotIndex)
                initiated = true
            else
                DecoDrop.Stop("Stopped: Housing Editor placement API is unavailable")
            end

            if initiated then
                -- When triggered from Inventory, ESO's camera needs a moment to pan back from
                -- the character-preview angle to the player's reticle before confirming item #1.
                local settleMs = DecoDrop.savedVars.settleDelayMs
                if wasInInventory and not state.anchor then
                    local invSettle = DecoDrop.savedVars.inventorySettleDelayMs or 600
                    if invSettle > settleMs then
                        settleMs = invSettle
                    end
                end
                zo_callLater(function()
                    ConfirmSelectedPlacement(myRunId, myStepId)
                end, settleMs)
            end
        end
    end
end

-- =============================================================================
-- Public Entry Points (Hotkey & Slash Commands)
-- =============================================================================

--- Starts dumping all eligible inventory furnishings, or stops if already running.
function DecoDrop.Trigger(triggeredBySlash)
    local ok, err
    local totalItems

    if state.running then
        -- Pressing the hotkey or command while already running acts as an instant cancel
        DecoDrop.Stop("Cancelled by user")
    elseif DecoDrop.savedVars.requireInventoryMode and not DecoDrop.IsInInventoryMode() then
        if triggeredBySlash then
            Print("Open your Inventory first to run DecoDrop (or type /decodrop invonly to allow anywhere in a house).")
        else
            Print("Open your Inventory first to trigger DecoDrop.")
        end
    else
        ok, err = CheckCanEditCurrentHouse()
        if ok then
            totalItems = CountInventoryFurnishings()
        end

        if not ok then
            Print(err)
        elseif totalItems == 0 then
            Print("No eligible furnishings found in your inventory.")
        else
            -- Initialize run state
            state.running = true
            state.runId = state.runId + 1
            state.stepId = 0
            state.phase = "IDLE"
            state.currentSlot = nil
            state.currentItemName = nil
            state.currentStackBefore = 0
            state.enterRetries = 0
            state.rateLimitRetries = 0
            state.placedCount = 0
            state.skippedCount = 0
            state.consecutiveFailures = 0
            state.skippedSlots = {}
            state.anchor = nil
            state.anchorFurnitureId = nil
            state.anchorFurnitureKey = nil
            state.anchorSurfaceDragChecked = false
            state.pendingAlignFurnitureId = nil
            state.usedDirectPlacement = false
            state.directPlacementConfirmed = false
            state.directPlacementUnsupported = false
            state.usedPreviewForCurrentItem = false
            state.initialSurfaceDrag = nil
            state.repositionedIds = {}

            RegisterRunEvents()
            Print(string.format("Placing %d furnishing(s) from inventory... (Press hotkey or /decodrop to stop)", totalItems))
            ProcessNextFurnishing()
        end
    end
end

--- Called directly from Bindings.xml when the user presses their configured hotkey.
function DecoDrop.OnKeybindPressed()
    DecoDrop.Trigger(false)
end

local function PrintHelp()
    PrintAlways("Commands (alias: /dd):")
    PrintAlways("  /decodrop          - Place all inventory furnishings (or stop if running)")
    PrintAlways("  /decodrop stop     - Stop an active placement run")
    PrintAlways("  /decodrop count    - Count eligible furnishings in your inventory")
    PrintAlways("  /decodrop delay N  - Set delay between placements in ms (150-3000, current: "
        .. tostring(DecoDrop.savedVars.placementDelayMs) .. ")")
    PrintAlways("  /decodrop invonly  - Toggle requiring Inventory to be open (current: "
        .. tostring(DecoDrop.savedVars.requireInventoryMode) .. ")")
    PrintAlways("  /decodrop stack    - Toggle placing all items at the same location (current: "
        .. tostring(DecoDrop.savedVars.sameLocation) .. ")")
    PrintAlways("  /decodrop locked   - Toggle skipping locked furnishings (current: "
        .. tostring(DecoDrop.savedVars.skipLocked) .. ")")
    PrintAlways("  /decodrop junk     - Toggle skipping junk furnishings (current: "
        .. tostring(DecoDrop.savedVars.skipJunk) .. ")")
    PrintAlways("  /decodrop debug    - Toggle verbose debug logging (current: "
        .. tostring(DecoDrop.savedVars.debug) .. ")")
    PrintAlways("Hotkey: [" .. GetBoundHotkeyText() .. "] (Configure in Esc -> Controls -> Keybindings -> DecoDrop)")
end

local function HandleSlashCommand(args)
    local trimmed = (args or ""):match("^%s*(.-)%s*$")
    local cmd, param = trimmed:match("^(%S+)%s*(.*)$")
    cmd = cmd and cmd:lower() or ""

    if cmd == "" then
        DecoDrop.Trigger(true)
    elseif cmd == "stop" or cmd == "cancel" then
        if state.running then
            DecoDrop.Stop("Cancelled by user")
        else
            PrintAlways("DecoDrop is not currently running.")
        end
    elseif cmd == "count" then
        local totalItems, totalSlots = CountInventoryFurnishings()
        PrintAlways(string.format("Found %d eligible furnishing(s) across %d inventory slot(s).", totalItems, totalSlots))
    elseif cmd == "delay" then
        local ms = tonumber(param)
        if ms and ms >= 150 and ms <= 3000 then
            DecoDrop.savedVars.placementDelayMs = math.floor(ms)
            PrintAlways("Placement delay set to " .. tostring(DecoDrop.savedVars.placementDelayMs) .. " ms.")
        else
            PrintAlways("Usage: /decodrop delay <150-3000> (current: "
                .. tostring(DecoDrop.savedVars.placementDelayMs) .. " ms)")
        end
    elseif cmd == "invonly" then
        DecoDrop.savedVars.requireInventoryMode = not DecoDrop.savedVars.requireInventoryMode
        PrintAlways("Require Inventory mode: " .. tostring(DecoDrop.savedVars.requireInventoryMode))
    elseif cmd == "stack" or cmd == "sameloc" then
        DecoDrop.savedVars.sameLocation = not DecoDrop.savedVars.sameLocation
        PrintAlways("Stack all at same location: " .. tostring(DecoDrop.savedVars.sameLocation))
    elseif cmd == "locked" then
        DecoDrop.savedVars.skipLocked = not DecoDrop.savedVars.skipLocked
        PrintAlways("Skip locked furnishings: " .. tostring(DecoDrop.savedVars.skipLocked))
    elseif cmd == "junk" then
        DecoDrop.savedVars.skipJunk = not DecoDrop.savedVars.skipJunk
        PrintAlways("Skip junk furnishings: " .. tostring(DecoDrop.savedVars.skipJunk))
    elseif cmd == "debug" then
        DecoDrop.savedVars.debug = not DecoDrop.savedVars.debug
        PrintAlways("Debug logging: " .. tostring(DecoDrop.savedVars.debug))
    else
        PrintHelp()
    end
end

-- =============================================================================
-- Optional Settings Panel (LibAddonMenu-2.0)
-- =============================================================================

local function InitSettingsMenu()
    local LAM = LibAddonMenu2

    if LAM then
        local panelData = {
            type = "panel",
            name = DecoDrop.displayName,
            displayName = "|cEFEBBE" .. DecoDrop.displayName .. "|r",
            author = "Qwarx",
            version = DecoDrop.version,
            registerForRefresh = true,
            registerForDefaults = true,
        }

        local optionsData = {
            {
                type = "description",
                title = "Hotkey Configuration",
                text = function()
                    return "Current Hotkey: |cFFFFFF" .. GetBoundHotkeyText() .. "|r\n"
                        .. "Set or change your hotkey in |cEFEBBEControls -> Keybindings -> DecoDrop -> Place All Inventory Furnishings|r.\n"
                        .. "Tip: Choose a key not already used by Inventory shortcuts (for example: F9, Ctrl+P, Alt+P, or NumPad 0)."
                end,
            },
            {
                type = "checkbox",
                name = "Require Inventory Mode",
                tooltip = "When enabled, DecoDrop only triggers while your Inventory screen is open. Pressing the hotkey again while placing always cancels.",
                getFunc = function() return DecoDrop.savedVars.requireInventoryMode end,
                setFunc = function(value) DecoDrop.savedVars.requireInventoryMode = value end,
                default = DEFAULTS.requireInventoryMode,
            },
            {
                type = "checkbox",
                name = "Stack All at Same Location",
                tooltip = "Places the first furnishing where you are aiming, then places every remaining furnishing at those exact same coordinates so the pile never creeps toward you.",
                getFunc = function() return DecoDrop.savedVars.sameLocation end,
                setFunc = function(value) DecoDrop.savedVars.sameLocation = value end,
                default = DEFAULTS.sameLocation,
            },
            {
                type = "checkbox",
                name = "Skip Locked Furnishings",
                tooltip = "Do not place furnishings that you have marked as Locked in your inventory.",
                getFunc = function() return DecoDrop.savedVars.skipLocked end,
                setFunc = function(value) DecoDrop.savedVars.skipLocked = value end,
                default = DEFAULTS.skipLocked,
            },
            {
                type = "checkbox",
                name = "Skip Junk Furnishings",
                tooltip = "Do not place furnishings marked as Junk.",
                getFunc = function() return DecoDrop.savedVars.skipJunk end,
                setFunc = function(value) DecoDrop.savedVars.skipJunk = value end,
                default = DEFAULTS.skipJunk,
            },
            {
                type = "slider",
                name = "Delay Between Placements (ms)",
                tooltip = "Pause between placing each item. Increase if you see 'too fast' errors on high latency.",
                min = 150,
                max = 2000,
                step = 50,
                getFunc = function() return DecoDrop.savedVars.placementDelayMs end,
                setFunc = function(value) DecoDrop.savedVars.placementDelayMs = value end,
                default = DEFAULTS.placementDelayMs,
            },
            {
                type = "checkbox",
                name = "Exit Housing Editor When Done",
                tooltip = "Automatically close the Housing Editor after all inventory furnishings have been placed.",
                getFunc = function() return DecoDrop.savedVars.exitEditorWhenDone end,
                setFunc = function(value) DecoDrop.savedVars.exitEditorWhenDone = value end,
                default = DEFAULTS.exitEditorWhenDone,
            },
            {
                type = "checkbox",
                name = "Show Chat Messages",
                tooltip = "Display status and summary messages in chat.",
                getFunc = function() return DecoDrop.savedVars.showChatMessages end,
                setFunc = function(value) DecoDrop.savedVars.showChatMessages = value end,
                default = DEFAULTS.showChatMessages,
            },
            {
                type = "checkbox",
                name = "Debug Logging",
                tooltip = "Log detailed ESO Housing API calls and events to chat for troubleshooting.",
                getFunc = function() return DecoDrop.savedVars.debug end,
                setFunc = function(value) DecoDrop.savedVars.debug = value end,
                default = DEFAULTS.debug,
            },
        }

        LAM:RegisterAddonPanel(DecoDrop.name .. "_SettingsPanel", panelData)
        LAM:RegisterOptionControls(DecoDrop.name .. "_SettingsPanel", optionsData)
    end
end

-- =============================================================================
-- Addon Initialization
-- =============================================================================

local function OnAddOnLoaded(eventCode, addonName)
    if addonName == DecoDrop.name then
        EVENT_MANAGER:UnregisterForEvent(DecoDrop.name, EVENT_ADD_ON_LOADED)

        DecoDrop.savedVars = ZO_SavedVars:NewAccountWide("DecoDropSavedVariables", 1, nil, DEFAULTS)

        SLASH_COMMANDS["/decodrop"] = HandleSlashCommand
        SLASH_COMMANDS["/dd"] = HandleSlashCommand

        InitSettingsMenu()
    end
end

EVENT_MANAGER:RegisterForEvent(DecoDrop.name, EVENT_ADD_ON_LOADED, OnAddOnLoaded)
