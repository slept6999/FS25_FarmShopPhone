-- FarmShopPhoneShop.lua — модуль FS25 Farm Shop Phone.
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
-- Способ открытия берётся из проверенного ранее openMode (см. getStoreOpenMode).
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
                -- Штатный ShopMenu напрямую, без ванильной телепортации игрока к точке
                -- (подтверждено игровым тестом: каталог наполняется, позиция не меняется).
                if g_gui == nil or ShopMenu == nil then
                    print("[FarmShopPhone][UI] ShopMenu недоступен.")
                    return false
                end
                -- Одноразовое разрешение на наш собственный вызов ShopMenu:
                -- блокировщик разрешает только его и сразу сбрасывает флаг.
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

--- Собирает явный ShopContext для сервисного фасада.
--- Ничего не ищет «где-то в мире»: все данные фиксируются на момент вызова.
function FarmShopPhone:buildShopRequest(store)
    local pos = self:getPlayerPosition() or {}
    local playerFarmId = g_localPlayer ~= nil and g_localPlayer.farmId or nil
    return {
        shop = {
            id = store ~= nil and store.name or nil,
            name = store ~= nil and store.name or nil,
            kind = store ~= nil and store.kind or nil,
            openMode = store ~= nil and store.openMode or nil,
            ref = store ~= nil and (store.placeable or store.triggerObject) or nil
        },
        fulfillment = self.fulfillment,
        player = {
            x = pos[1] or 0,
            y = pos[2] or 0,
            z = pos[3] or 0
        },
        farmId = self.activeFarmId or playerFarmId or 0,
        fees = {
            rate = self.deliveryRate or 0.025,
            min = self.deliveryMinCharge or 100,
            max = self.deliveryMaxCharge or 5000
        },
        orderToken = self.orderToken or FarmShopPhone.orderToken or 0
    }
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
        print("[FarmShopPhone][Order] Store was not opened: call fee unavailable (" ..
            tostring(callFeeReason) .. ").")
        self:setOrderState(FarmShopPhone.ORDER_STATE.CANCELLED)
        return false
    end

    local dbgSpec = store.placeable ~= nil and store.placeable.spec_vehicleBuyingStation or nil
    print(string.format("[FarmShopPhone][UI] Open requested: storeName=%s storeKind=%s storeMode=%s shopTrigger=%s vehicleBuyingStation=%s",
        tostring(store.name), tostring(store.kind), tostring(store.openMode),
        store.triggerObject ~= nil and "yes" or "no",
        dbgSpec ~= nil and "yes" or "no"))

    -- Новая операция: новый токен заказа; сбрасываем доказательства.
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

    -- Если предыдущий заказ ещё не завершён, сначала возвращаем места спавна.
    if self:isSpawnOverrideActive() then
        self:restoreSpawnPlaces()
    end

    self.orderStore = store
    local request = self:buildShopRequest(store)
    local fsm = self.orderFSM
    if fsm == nil and FarmShopPhoneServices ~= nil and FarmShopPhoneServices.newOrderFSM ~= nil then
        fsm = FarmShopPhoneServices.newOrderFSM()
    end
    self.orderFSM = fsm
    -- Новая операция начинается только из состояние idle; занятый FSM не трогаем.
    local fsmState = fsm:state()
    if fsmState == "settled" or fsmState == "failed" then
        fsm:reset()
    end
    local resolveFailed = false
    local facadeResult = nil

    if FarmShopPhoneServices ~= nil and FarmShopPhoneServices.openShop ~= nil then
            -- terrainHeightFn для planner: использует общую функцию из FarmShopPhoneCore
                    local function terrainHeightFn(x, z)
                        if FarmShopPhone.deliveryTerrainHeight ~= nil then
                            return FarmShopPhone.deliveryTerrainHeight(x, z)
                        end
                        return nil
                    end
                    request.terrainHeightFn = terrainHeightFn

            facadeResult = FarmShopPhoneServices.openShop(request, {
                fsm = fsm,
                resolveStore = function(ctx)
                    if ctx.fulfillment == "delivery" then
                        if not self:prepareDeliveryTarget(store, FarmShopPhone.DELIVERY_SAFETY.defaultSize) then
                            resolveFailed = true
                            return { ok = false }
                        end
                        self:beginSpawnOverride()
                    end
                    return { ok = true, store = store }
                end,
                apply = function(plan)
                                if self.fulfillment ~= "delivery" or self.deliveryTarget == nil then
                                    error("нет точки доставки")
                                end
                                if FarmShopPhonePlacement == nil then
                                    error("модуль размещения недоступен")
                                end
                                local ok, result, failReason = pcall(FarmShopPhonePlacement.apply, store, self.deliveryTarget, plan)
                                if not ok or result ~= true then
                                    error(tostring(failReason or result))
                                end
                                return FarmShopPhoneServices.Spawner.track(
                                    "fsp_placement_" .. tostring(self.orderToken),
                                    function() FarmShopPhonePlacement.restore() end,
                                    plan)
                            end
            })
    else
        facadeResult = { ok = true, mode = self.fulfillment }
    end

    if not facadeResult.ok then
            if resolveFailed then
                -- Delivery placement failed, fall back to pickup instead of blocking the shop
                print("[FarmShopPhone][Delivery] Delivery placement unavailable, falling back to pickup: " .. tostring(facadeResult.reason or "unknown"))
                self.fulfillment = "pickup"
                self.deliveryTarget = nil
                if g_currentMission ~= nil and g_currentMission.hud ~= nil then
                    g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                        FarmShopPhone:getText("FSP_DELIVERY_UNSAFE"), nil,
                        GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
                end
            elseif self.fulfillment == "delivery" then
                -- Placement unavailable, fall back to pickup
                print("[FarmShopPhone][Delivery] Placement unavailable: " .. tostring(facadeResult.reason))
                if facadeResult.token ~= nil then
                    FarmShopPhoneServices.Spawner.release(facadeResult.token)
                end
                if FarmShopPhonePlacement ~= nil then
                    FarmShopPhonePlacement.restore()
                end
                self.fulfillment = "pickup"
                self.deliveryTarget = nil
                if g_currentMission ~= nil and g_currentMission.hud ~= nil then
                    g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
                        FarmShopPhone:getText("FSP_DELIVERY_UNSAFE"), nil,
                        GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
                end
            else
                self:setOrderState(FarmShopPhone.ORDER_STATE.CANCELLED)
                return false
            end
        elseif self.fulfillment == "pickup" then
        -- Фасад коротко замкнул путь самовывоза: старые spawn-списки не трогаем.
        self:restoreSpawnPlaces()
    end

    if facadeResult.ok and self.fulfillment == "delivery" then
            local pos = self:getPlayerPosition()
            self.deliveryAnchor = pos ~= nil and { pos[1], pos[2], pos[3] } or nil
            self.deliveryTrackTimer = 0
            -- Обновляем точку доставки по текущей позиции игрока перед открытием каталога
            self:refreshDeliveryPlacement()
        end

    -- Запоминаем позицию игрока до открытия (диагностика телепортации).
    self.debugPlayerBefore = nil
    if g_localPlayer ~= nil and g_localPlayer.rootNode ~= nil then
        self.debugPlayerBefore = {getWorldTranslation(g_localPlayer.rootNode)}
    end

    -- При открытии каталога закрываем телефон, чтобы не блокировать ввод.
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
        -- Резервного перехода на общий ShopMenu нет: иначе игрок может купить
        -- в чужой торговой точке вместо выбранной. Отменяем подготовку заказа.
        local moved = FarmShopPhone:playerMovedDistance(self.debugPlayerBefore)
        print(string.format("[FarmShopPhone][UI] Store interface could not be opened: name=%s kind=%s mode=%s placeable=%s trigger=%s reason=open_interface_failed playerDistance=%.1f playerTeleported=%s",
            tostring(store.name), tostring(store.kind), tostring(store.openMode),
            store.placeable ~= nil and "yes" or "no", store.triggerObject ~= nil and "yes" or "no",
            moved, tostring(moved > 1.0)))
        -- Плата за звонок НЕ списывается: точку открыть не удалось («трубку не сняли»).
        self:notifyDeliveryError("FSP_STORE_OPEN_FAILED")
        self:abortOrder("shop_interface_unavailable")
        return false
    end

    local moved = FarmShopPhone:playerMovedDistance(self.debugPlayerBefore)
    print(string.format("[FarmShopPhone][UI] Store interface opened: name=%s kind=%s mode=%s placeable=%s playerDistance=%.1f playerTeleported=%s",
        tostring(store.name), tostring(store.kind), tostring(store.openMode),
        store.placeable ~= nil and "yes" or "no", moved, tostring(moved > 1.0)))

    -- Телефонный звонок состоялся: точка открыта успешно — только теперь списываем плату.
    local feeOk, feeCharged, feeReason, callFee = pcall(FarmShopPhone.chargeCallFee, FarmShopPhone)
    if not feeOk or feeCharged == false then
        print("[FarmShopPhone][Order] Плата за звонок не списана: " .. tostring(feeOk and feeReason or feeCharged))
    else
        -- chargeCallFee возвращает (true, status, fee). Сохраняем сумму для истории.
        FarmShopPhone.callFeeAmount = tonumber(callFee) or FarmShopPhone.CALL_FEE
        -- Базис для резервного расчёта цены: звонок уже списан, доставка ещё нет.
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

