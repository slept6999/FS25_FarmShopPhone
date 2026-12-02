-- FarmShopPhoneShop.lua - модуль FS25 Farm Shop Phone (минимум: только подмена spawnPlaces[1]).
-- Использует общий объект FarmShopPhone, не создаёт своё состояние заказа.

local function getText(name)
    return g_i18n:getText(name)
end

local function callMethodSafe(object, methodName)
    if object == nil or object[methodName] == nil then
        return false
    end
    local ok, err = pcall(object[methodName], object)
    if not ok then
        print(string.format("[FarmShopPhone] Failed %s(): %s", methodName, tostring(err)))
        return false
    end
    return true
end

local function playerMovedDistance(before)
    if before == nil or g_localPlayer == nil or g_localPlayer.rootNode == nil then
        return -1
    end
    local x, y, z = getWorldTranslation(g_localPlayer.rootNode)
    return math.sqrt((x - before[1]) ^ 2 + (y - before[2]) ^ 2 + (z - before[3]) ^ 2)
end

--- Открывает штатный интерфейс выбранной торговой точки.
function FarmShopPhone:openStoreInterface(store)
    if store == nil then
        return false
    end

    local mode = store.openMode
    local placeable = store.placeable

    if mode == "trigger" then
        for _, trigger in ipairs(FarmShopPhone.shopTriggers) do
            if trigger ~= nil and (trigger == store.triggerObject
                    or trigger.shopPlayerSpawn == store.triggerNode
                    or trigger.rootNode == store.triggerNode) then
                if g_gui == nil or ShopMenu == nil then
                    print("[FarmShopPhone][UI] ShopMenu недоступен.")
                    return false
                end
                if FarmShopPhoneInputBlocker ~= nil then
                    FarmShopPhoneInputBlocker:allowNextShopMenu()
                end
                local okNav, errNav = pcall(function()
                    g_gui:changeScreen(nil, ShopMenu)
                end)
                if FarmShopPhoneInputBlocker ~= nil then
                    FarmShopPhoneInputBlocker:clearShopMenuPermission()
                end
                if not okNav then
                    print("[FarmShopPhone][UI] changeScreen(ShopMenu) failed: " .. tostring(errNav))
                    return false
                end
                print("[FarmShopPhone][UI] ShopMenu открыт без телепорта.")
                return true
            end
        end
        return false
    end

    if placeable == nil then
        return false
    end

    if mode == "vehicle" then
        local spec = placeable.spec_vehicleBuyingStation
        if spec ~= nil and spec.activatable ~= nil then
            return callMethodSafe(spec.activatable, "run")
        end
    elseif mode == "pallet" then
        local spec = placeable.spec_palletBuyingStation
        if spec ~= nil and spec.activatable ~= nil then
            return callMethodSafe(spec.activatable, "run")
        end
    end

    return false
end

function FarmShopPhone:openShop()
    if g_gui == nil then
        print("[FarmShopPhone][UI] GUI is not available.")
        return false
    end

    local store = self.stores[self.selectedStore]
    if store == nil or not store.canOpenInterface then
        print("[FarmShopPhone][Order] No usable store selected.")
        self:setOrderState(FarmShopPhone.ORDER_STATE.CANCELLED)
        return false
    end
    self.orderStoreName = store.name

    local canAffordCall, callFeeReason = self:canAffordCallFee()
    if not canAffordCall then
        if callFeeReason == "insufficient_funds" then
            self:notifyDeliveryError("FSP_CALL_FEE_INSUFFICIENT")
        else
            self:notifyDeliveryError("FSP_CALL_UNAVAILABLE")
        end
        print("[FarmShopPhone][Order] Store was not opened: call fee unavailable (" .. tostring(callFeeReason) .. ").")
        self:setOrderState(FarmShopPhone.ORDER_STATE.CANCELLED)
        return false
    end

    local dbgSpec = store.placeable ~= nil and store.placeable.spec_vehicleBuyingStation or nil
    print(string.format("[FarmShopPhone][UI] Open requested: storeName=%s storeKind=%s storeMode=%s shopTrigger=%s vehicleBuyingStation=%s",
        tostring(store.name), tostring(store.kind), tostring(store.openMode),
        store.triggerObject ~= nil and "yes" or "no",
        dbgSpec ~= nil and "yes" or "no"))

    FarmShopPhone.orderToken = FarmShopPhone.orderToken + 1
    FarmShopPhone.purchaseConfirmed = false
    FarmShopPhone.pendingDelivery = false
    FarmShopPhone.deliveryTotalCharges = 0
    FarmShopPhone.deliveryFarmId = nil
    self.shopWasVisible = false
    self.catalogOpenedByUs = false
    self.orderSettled = false
    self.settleTimer = 0
    self.restoreTimer = 0
    self.evidenceObjects = 0
    self.evidenceSpent = 0
    self.pendingLoads = {}
    self.pendingLoadCount = 0
    self.pendingWaitTimer = 0
    self.patchedSpawners = {}
    self.callFeeCharged = false
    self.callFeeAmount = 0
    self.deliveryFailure = nil
    self.deliveryPartial = false
    self.lastRestoreConflict = false
    self:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_OPENING)

    if self:isSpawnOverrideActive() then
        self:restoreSpawnPlaces()
    end

    self.orderStore = store

    -- Подготовка точки доставки (подход storeDeliveres: без проверок, просто позиция перед игроком)
    if self.fulfillment == "delivery" then
        if not self:prepareDeliveryTarget(store, FarmShopPhone.DELIVERY_SAFETY.defaultSize) then
            self.fulfillment = "pickup"
            self.deliveryTarget = nil
            if g_currentMission ~= nil and g_currentMission.hud ~= nil then
                g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                    FarmShopPhone:getText("FSP_DELIVERY_UNSAFE"), nil,
                    GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
            end
        else
            -- Подменяем spawnPlaces[1] in-place (подход storeDeliveries)
            if FarmShopPhonePlacement ~= nil then
                local ok, reason = FarmShopPhonePlacement.apply(store, self.deliveryTarget)
                if not ok then
                    print("[FarmShopPhone][Placement] Apply failed: " .. tostring(reason))
                end
            end
        end
    end

    self:closePhone()

    local opened = false
    local okOpen, resOpen = pcall(function()
        return self:openStoreInterface(store)
    end)
    if okOpen then
        opened = resOpen
    else
        print("[FarmShopPhone][UI] Store interface error: " .. tostring(resOpen))
    end

    if not opened then
        local moved = FarmShopPhone:playerMovedDistance(self.debugPlayerBefore)
        print(string.format("[FarmShopPhone][UI] Store interface could not be opened: name=%s kind=%s mode=%s placeable=%s trigger=%s reason=open_interface_failed playerDistance=%.1f playerTeleported=%s",
            tostring(store.name), tostring(store.kind), tostring(store.openMode),
            store.placeable ~= nil and "yes" or "no", store.triggerObject ~= nil and "yes" or "no",
            moved, tostring(moved > 1.0)))
        self:notifyDeliveryError("FSP_STORE_OPEN_FAILED")
        self:abortOrder("shop_interface_unavailable")
        return false
    end

    local moved = FarmShopPhone:playerMovedDistance(self.debugPlayerBefore)
    print(string.format("[FarmShopPhone][UI] Store interface opened: name=%s kind=%s mode=%s placeable=%s playerDistance=%.1f playerTeleported=%s",
        tostring(store.name), tostring(store.kind), tostring(store.openMode),
        store.placeable ~= nil and "yes" or "no", moved, tostring(moved > 1.0)))

    local feeOk, feeCharged, feeReason, callFee = pcall(FarmShopPhone.chargeCallFee, FarmShopPhone)
    if not feeOk or feeCharged == false then
        print("[FarmShopPhone][Order] Плата за звонок не списана: " .. tostring(feeOk and feeReason or feeCharged))
    else
        FarmShopPhone.callFeeAmount = tonumber(callFee) or FarmShopPhone.CALL_FEE
        FarmShopPhone.orderBalanceBefore = FarmShopPhone:getCurrentFarmBalance()
    end

    self.catalogOpenedByUs = true
    self.orderActive = true
    if self.fulfillment == "delivery" then
        self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_PENDING)
    else
        self:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_OPEN)
    end
    return true
end

--- Подготовка точки доставки (подход storeDeliveres: без проверок).
function FarmShopPhone:prepareDelivery(store)
    if self.fulfillment ~= "delivery" then
        return true
    end
    if not self:prepareDeliveryTarget(store, FarmShopPhone.DELIVERY_SAFETY.defaultSize) then
        print("[FarmShopPhone][Delivery] Delivery placement unavailable, falling back to pickup")
        self.fulfillment = "pickup"
        self.deliveryTarget = nil
        if g_currentMission ~= nil and g_currentMission.hud ~= nil then
            g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                FarmShopPhone:getText("FSP_DELIVERY_UNSAFE"), nil,
                GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
        end
        return false
    end
    -- Подменяем spawnPlaces[1] in-place (подход storeDeliveries)
    if FarmShopPhonePlacement ~= nil then
        local ok, reason = FarmShopPhonePlacement.apply(store, self.deliveryTarget)
        if not ok then
            print("[FarmShopPhone][Placement] Apply failed: " .. tostring(reason))
        end
    end
    return true
end
