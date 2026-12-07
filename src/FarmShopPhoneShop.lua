--[=[
Файл: FarmShopPhoneShop.lua
Назначение: открыть оригинальный игровой интерфейс выбранного магазина и начать заказ.
Подсистема: переход из интерфейса телефона в штатный каталог; готовит размещение,
проверяет плату за звонок, создаёт токен заказа и управляет состояниями открытия.
Зависимости: список магазинов из FarmShopPhoneStores; блокировщик ShopMenu;
геометрия/размещение из FarmShopPhoneDelivery/Placement; финансы из Finance;
состояния и сброс из Core; UI предоставляет выбор магазина и доставки.
Игровые API: g_gui:changeScreen, ShopMenu, placeable specs/activatable:run,
getWorldTranslation, HUD notifications и FarmShopPhoneInputBlocker.
Данные: self.stores[selectedStore], fulfillment, deliveryTarget, player position.
Изменяет: orderToken, orderActive, orderStore, флаги ожидания/подтверждения,
состояние автомата, списание и параметры восстановления PalletSpawner.
Функции вызываются при выборе способа получения и подтверждении открытия магазина;
сам файл не рисует каталог и не покупает товар.
]=]

-- Получает строку локализации по ключу name.
local function getText(name)
    -- Назначение: получить локализованный текст по ключу name из игровых l10n.
    -- Возвращает строку; используется обработчиком fallback; состояние не меняет.
    return g_i18n:getText(name)
end

local function callMethodSafe(object, methodName)
    -- Назначение: вызвать без аргументов метод объекта под защитой pcall.
    -- Возвращает false при отсутствии объекта/метода или исключении, true при вызове без ошибки.
    -- methodName — имя метода; ошибки записываются в log. Сам результат метода отбрасывается.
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

-- Считает расстояние игрока от снимка before; возвращает -1 если координаты отсутствуют.
local function playerMovedDistance(before)
    -- Назначение: измерить евклидово смещение игрока от снимка before после открытия UI.
    -- before — {x,y,z} либо nil; возвращает метры или -1, если координаты недоступны.
    if before == nil or g_localPlayer == nil or g_localPlayer.rootNode == nil then
        return -1
    end
    local x, y, z = getWorldTranslation(g_localPlayer.rootNode)
    return math.sqrt((x - before[1]) ^ 2 + (y - before[2]) ^ 2 + (z - before[3]) ^ 2)
end

-- Откатывает delivery в pickup, пишет reason и уведомляет игрока; возвращает false.
local function fallBackToPickup(phone, reason)
    -- Назначение: безопасно отменить delivery и переключить заказ на самовывоз.
    -- phone — общее состояние, reason — диагностическая причина. Возвращает false,
    -- очищает deliveryTarget, пишет лог и показывает уведомление, если HUD существует.
    phone.fulfillment = "pickup"
    phone.deliveryTarget = nil
    print("[FarmShopPhone][Delivery] Delivery placement unavailable; using pickup (" ..
        tostring(reason) .. ").")
    if g_currentMission ~= nil and g_currentMission.hud ~= nil then
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
            phone:getText("FSP_DELIVERY_UNSAFE"), nil,
            GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
    end
    return false
end

-- Назначение: открыть исходный UI магазина, не подменяя его каталогом мода.
-- store — запись discovery с openMode и ссылками trigger/placeable. Возвращает bool.
-- Для trigger разрешает следующий ShopMenu через InputBlocker и вызывает changeScreen;
-- для vehicle/pallet вызывает activatable:run. Ошибки/недостающие API дают false.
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

-- Запускает заказ выбранного магазина: проверяет интерфейс/баланс, готовит размещение,
-- закрывает телефон, открывает оригинальный каталог и активирует order tracking.
function FarmShopPhone:openShop()
    -- Назначение: начать сессию покупки у выбранной точки: валидировать её и средства,
    -- подготовить delivery при необходимости, закрыть телефон, открыть штатный магазин,
    -- списать звонок и активировать отслеживание покупки. Аргументов кроме self нет.
    -- Возвращает bool; при провале закрывает/отменяет заказ, при успехе сохраняет orderStore,
    -- снимок баланса и orderToken, а затем переводит автомат в DELIVERY_PENDING/SHOP_OPEN.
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
    self.evidenceObjects = 0
    self.evidenceSpent = 0
    self.pendingLoads = {}
    self.pendingLoadCount = 0
    self.pendingWaitTimer = 0
    self.callFeeCharged = false
    self.callFeeAmount = 0
    self.deliveryFailure = nil
    self.deliveryPartial = false
    self:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_OPENING)

    self.orderStore = store

    -- Перед каждым открытием магазина точка заново вычисляется по текущей позиции игрока.
    if self.fulfillment == "delivery" then
        self:prepareDelivery(store)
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
        local moved = playerMovedDistance(self.debugPlayerBefore)
        print(string.format("[FarmShopPhone][UI] Store interface could not be opened: name=%s kind=%s mode=%s placeable=%s trigger=%s reason=open_interface_failed playerDistance=%.1f playerTeleported=%s",
            tostring(store.name), tostring(store.kind), tostring(store.openMode),
            store.placeable ~= nil and "yes" or "no", store.triggerObject ~= nil and "yes" or "no",
            moved, tostring(moved > 1.0)))
        self:notifyDeliveryError("FSP_STORE_OPEN_FAILED")
        self:abortOrder("shop_interface_unavailable")
        return false
    end

    local moved = playerMovedDistance(self.debugPlayerBefore)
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
    self.lastCatalogEvidence = self.evidenceObjects or 0
    self.orderActive = true
    if self.fulfillment == "delivery" and store.kind == "palletBuying" then
        self.restoreTimer = FarmShopPhone.PALLET_SPAWN_RESTORE_DELAY_MS
    end
    if self.fulfillment == "delivery" then
        self:setOrderState(FarmShopPhone.ORDER_STATE.DELIVERY_PENDING)
    else
        self:setOrderState(FarmShopPhone.ORDER_STATE.SHOP_OPEN)
    end
    return true
end

-- Назначение: подготовить доставочную точку до открытия каталога.
-- store — выбранная запись магазина. Возвращает true при самовывозе/успешной настройке,
-- false с fallback-to-pickup при недоступной позиции, модуле или ошибке Placement.apply.
-- Меняет fulfillment/target через fallBackToPickup, при успехе — игровые spawn areas.
function FarmShopPhone:prepareDelivery(store)
    if self.fulfillment ~= "delivery" then
        return true
    end

    if not self:prepareDeliveryTarget(store, FarmShopPhone.DELIVERY_SAFETY.defaultSize) then
        return fallBackToPickup(self, "player position unavailable")
    end

    if FarmShopPhonePlacement == nil or FarmShopPhonePlacement.apply == nil then
        return fallBackToPickup(self, "placement module unavailable")
    end

    local callOk, applied, reason = pcall(
        FarmShopPhonePlacement.apply, store, self.deliveryTarget)
    if not callOk or not applied then
        return fallBackToPickup(self, callOk and reason or applied)
    end

    return true
end

-- Выбирает delivery, меняет order state и возвращает prepareDelivery для текущего магазина.
function FarmShopPhone:selectDelivery()
    -- Назначение: выбрать способ получения delivery и сразу подготовить зону.
    -- Аргумент self; возвращает prepareDelivery для выбранного магазина, меняет fulfillment
    -- и состояние заказа. При невозможности размещения prepareDelivery переключит на pickup.
    self.fulfillment = "delivery"
    self:setOrderState(FarmShopPhone.ORDER_STATE.FULFILLMENT_SELECTED)
    return self:prepareDelivery(self.stores[self.selectedStore])
end
