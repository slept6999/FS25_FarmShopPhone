-- FarmShopPhoneCore.lua - модуль FS25 Farm Shop Phone.
-- Использует общий объект FarmShopPhone, не создаёт своё состояние заказа.

local function getText(name)
    return g_i18n:getText(name)
end

--- Устанавливает состояние заказа и журналирует переход (ТЗ s5).
function FarmShopPhone:setOrderState(state)
    if FarmShopPhone.orderState == state then
        return
    end
    print(string.format("[FarmShopPhone][Order] State: %s -> %s", FarmShopPhone.orderState, state))
    FarmShopPhone.orderState = state
end

--

--- Очищает временный контекст заказа (ссылки, флаги, блокировки).
-- Не трогает сведения о реально купленном товаре до завершения обработки доставки.
function FarmShopPhone:resetOrderContext()
    FarmShopPhone.orderState = FarmShopPhone.ORDER_STATE.IDLE
    FarmShopPhone.purchaseConfirmed = false
    FarmShopPhone.pendingDelivery = false
    self.orderActive = false
    self.shopWasVisible = false
    self.catalogOpenedByUs = false
    self.orderSettled = true
    self.settleTimer = 0
    self.evidenceObjects = 0
    self.evidenceItems = {}
    self.evidenceSpent = 0
    self.purchaseSnapshots = {}
    self.lastPurchaseBalance = nil
    self.pendingLoads = {}
    self.pendingLoadCount = 0
    self.expectedLoads = {}
    self.deliveredLoads = {}
    self.refundIssued = false
    self.partialOrdered = nil
    self.partialDelivered = nil
    self.expectedLoads = {}
    self.deliveredLoads = {}
    self.refundIssued = false
    self.partialOrdered = nil
    self.partialDelivered = nil
    self.expectedLoads = {}
    self.deliveredLoads = {}
    self.refundIssued = false
    self.partialOrdered = nil
    self.partialDelivered = nil
    self.pendingWaitTimer = 0
    self.callFeeCharged = false
    self.callFeeAmount = 0
    self.deliveryFailure = nil
    self.deliveryPartial = false
    FarmShopPhone.deliveryTotalCharges = 0
    FarmShopPhone.deliveryFarmId = nil
    self.callPosition = nil
    self.deliveryTarget = nil
    self.deliverySize = nil
    self.orderStoreName = nil
    self.debugPlayerBefore = nil
    FarmShopPhone.chargeVerifyPending = nil
end

--- Очищает временное состояние при выгрузке миссии.
function FarmShopPhone:cleanupDeliveryContext()
    self:resetOrderContext()
    self.restoreTimer = 0
    if FarmShopPhonePlacement ~= nil then
        FarmShopPhonePlacement.restore()
    end
    FarmShopPhone.deliveryTotalCharges = 0
    FarmShopPhone.deliveryFarmId = nil
    self.phoneOpen = false
    print("[FarmShopPhone] Delivery context cleaned up on mission unload.")
end

function FarmShopPhone:captureCallPosition()
    self.callPosition = FarmShopPhone:getPlayerPosition()
    if self.callPosition == nil then
        print("[FarmShopPhone] Cannot capture the order position: local player is unavailable.")
        return false
    end
    return true
end

--- Отладочный лог валидации (по умолчанию выключен).
function FarmShopPhone:logValidation(message)
    if FarmShopPhone.DELIVERY_SAFETY.debug then
        print("[FarmShopPhone][DeliveryValidation] " .. tostring(message))
    end
end

--- Выводит понятное игроку уведомление об ошибке доставки.
function FarmShopPhone:notifyDeliveryError(key)
    if g_currentMission == nil or g_currentMission.hud == nil then
        return
    end

    g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
        FarmShopPhone:getText(key), nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
end

--- Общая функция получения высоты рельефа для доставки.
-- Возвращает nil для невалидной координаты.
function FarmShopPhone.deliveryTerrainHeight(x, z)
    local node = g_currentMission ~= nil and g_currentMission.terrainRootNode or g_terrainNode
    if node == nil then
        return nil
    end

    local ok, height = pcall(getTerrainHeightAtWorldPos, node, x, 0, z)
    if not ok or height == nil or height < -1000 then
        return nil
    end

    return height
end

