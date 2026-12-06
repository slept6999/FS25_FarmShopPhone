--[=[
Файл: FarmShopPhoneFinance.lua
Назначение: расчёт и безопасное списание платы за телефонный звонок и доставку.
Подсистема: финансовые операции; FarmShopPhoneOrders инициирует списание и передаёт
суммы в историю; FarmShopPhone.lua задаёт ставки, пороги и состояние подтверждения.
Функции: чтение баланса фермы, расчёт округлённой комиссии, проверка affordability,
списание через g_currentMission:addMoney и отложенное подтверждение через update() ядра.
Игровые API: g_farmManager:getFarmById, farm:getBalance, mission:getFarmId/addMoney,
MoneyType.OTHER, HUD notifications, g_i18n:formatMoney.
Вход: сумма товара, farmId, callbacks и финансовый контекст. Выход: кортежи bool/reason/fee;
при успешном действии меняются деньги игры и поля callFeeCharged, evidenceSpent,
chargeVerifyPending, deliveryFarmId, purchaseConfirmed/pendingDelivery.
Загружается после FarmShopPhone.lua; методы вызываются из order finalization и UI.
]=]

-- Назначение: безопасно прочитать баланс фермы текущего игрока.
-- Параметр self — FarmShopPhone. Результат number или nil, если миссия, ферма,
-- метод API либо вызов недоступны/завершились ошибкой. Игровые данные не изменяются.
function FarmShopPhone:getCurrentFarmBalance()
    local mission = g_currentMission
    if mission == nil or mission.getFarmId == nil then
        return nil
    end
    local farmId = mission:getFarmId()
    if farmId == nil or g_farmManager == nil or g_farmManager.getFarmById == nil then
        return nil
    end
    local farm = g_farmManager:getFarmById(farmId)
    if farm == nil or farm.getBalance == nil then
        return nil
    end
    local ok, balance = pcall(farm.getBalance, farm)
    if not ok then
        return nil
    end
    return tonumber(balance)
end

-- Назначение: вычислить тариф доставки из суммы покупок.
-- Параметры: self и total — сумма покупок; результат — целое число в валюте игры,
-- округлённое через floor(x+0.5) и ограниченное deliveryMinCharge..deliveryMaxCharge.
-- Деньги не списываются; при nil total используется 0.
function FarmShopPhone:computeDeliveryFee(total)
    local fee = math.floor((total or 0) * FarmShopPhone.deliveryRate + 0.5)
    local minFee = FarmShopPhone.deliveryMinCharge or 100
    local maxFee = FarmShopPhone.deliveryMaxCharge or 5000
    if fee < minFee then fee = minFee end
    if fee > maxFee then fee = maxFee end
    return fee
end

-- Назначение: выполнить переданную операцию списания и проверить реальное изменение баланса.
-- Аргументы: farmId — ID фермы; amount — ожидаемая сумма; chargeFn — функция списания;
-- onUnconfirmed — необязательный callback неуспеха; kind — метка "call"/"delivery".
-- Результат: false,error при Lua-ошибке; true,nil при подтверждённом списании или
-- недоступном балансе; true,"deferred" если изменение надо проверить позже. При
-- неподтверждённой операции создаёт FarmShopPhone.chargeVerifyPending на 3000 мс.
function FarmShopPhone:withChargeVerification(farmId, amount, chargeFn, onUnconfirmed, kind)
    local farm = g_farmManager ~= nil and g_farmManager:getFarmById(farmId) or nil
    local balanceBefore = (farm ~= nil and farm.getBalance ~= nil) and farm:getBalance() or nil

    local okCall, err = pcall(chargeFn)
    if not okCall then
        return false, tostring(err)
    end

    if balanceBefore == nil then
        -- Проверить нечем (нет farmManager/getBalance) - считаем успехом.
        return true, nil
    end

    local okAfter, balanceAfter = pcall(function() return farm:getBalance() end)
    local expected = amount or 0
    if okAfter then
        local delta = balanceBefore - balanceAfter
        if math.abs(delta - expected) <= 0.01 then
            return true, nil
        end
        print(string.format("[FarmShopPhone][Delivery] Баланс изменился на %.2f, ожидалось списание %.2f - проверяем позже.",
            delta, expected))
    end

    FarmShopPhone.chargeVerifyPending = {
        farm = farm,
        amount = amount,
        before = balanceBefore,
        remaining = 3000,  -- 3 секунды вместо 1
        kind = kind,
        onUnconfirmed = onUnconfirmed
    }
    print(string.format("[FarmShopPhone][Delivery] Списание %s не подтверждено сразу - отложенная проверка (3 с).",
        tostring(amount)))
    return true, "deferred"
end

-- Назначение: проверить доступность текущей фермы и достаточность средств на CALL_FEE.
-- Параметр self; возвращает true,nil,nil либо false,reason[,balance], где reason:
-- no_mission, balance_unavailable, insufficient_funds. Баланс только читается.
function FarmShopPhone:canAffordCallFee()
    local farmId = nil
    if g_currentMission ~= nil and g_currentMission.getFarmId ~= nil then
        farmId = g_currentMission:getFarmId()
    end
    if g_currentMission == nil or farmId == nil then
        return false, "no_mission"
    end

    local farm = g_farmManager ~= nil and g_farmManager:getFarmById(farmId) or nil
    if farm == nil or farm.getBalance == nil then
        return false, "balance_unavailable"
    end

    local okBalance, balance = pcall(farm.getBalance, farm)
    if not okBalance or balance == nil then
        return false, "balance_unavailable"
    end
    if balance < FarmShopPhone.CALL_FEE then
        return false, "insufficient_funds", balance
    end

    return true, nil, nil
end

-- Показывает critical HUD notification о неподтверждённой комиссии; без HUD — no-op.
local function notifyDeliveryFeeFailure()
    -- Назначение: показать уведомление о том, что списание доставки не подтвердилось.
    -- Параметров и результата нет; при наличии HUD использует l10n-ключ и notification sound.
    if g_currentMission ~= nil and g_currentMission.hud ~= nil then
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
            FarmShopPhone:getText("FSP_DELIVERY_FEE_FAILED"), nil,
            GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
    end
end

-- Назначение: списать единую доставочную комиссию после подтверждённого создания товаров.
-- Параметр self; сумма берётся из evidenceSpent, ставка/минимум/максимум — из настроек.
-- Возвращает charged,reason[,fee]: not_confirmed, nothing_to_charge, charge_error,
-- deferred или charged. Фактическое списание идёт через withChargeVerification;
-- повторного списания при отложенной проверке эта функция не запускает.
function FarmShopPhone:chargeDeliveryFee()
    if not FarmShopPhone.purchaseConfirmed then
        FarmShopPhone:logValidation("delivery fee not charged: purchase not confirmed by object creation")
        return false, "not_confirmed"
    end

    local total = self.evidenceSpent or 0
    if total <= 0 then
        FarmShopPhone:logValidation("delivery fee not charged: no purchases recorded")
        return true, "nothing_to_charge"
    end

    local fee = self:computeDeliveryFee(total)
    if fee <= 0 then
        self.evidenceSpent = 0
        return true, "nothing_to_charge"
    end

    local farmId = FarmShopPhone.deliveryFarmId or (g_currentMission ~= nil and g_currentMission:getFarmId() or nil)
    if g_currentMission == nil or farmId == nil then
        print("[FarmShopPhone][Delivery] WARNING: плата не списана (нет миссии/фермы).")
        return false, "charge_error"
    end

    local chargedOk, chargeErr = self:withChargeVerification(farmId, fee, function()
        g_currentMission:addMoney(-fee, farmId, MoneyType.OTHER)
    end, function()
        print("[FarmShopPhone][Delivery] WARNING: плата за доставку не подтверждена; повторного списания не будет.")
        notifyDeliveryFeeFailure()
    end, "delivery")
    if not chargedOk then
        print("[FarmShopPhone][Delivery] ERROR списания платы: " .. tostring(chargeErr))
        return false, "charge_error"
    end

    -- Note: if deferred, notification and cleanup will happen in deferred check
    if chargeErr == "deferred" then
        print(string.format("[FarmShopPhone][Delivery] Delivery fee %d pending verification (purchases %.2f)", fee, total))
        return true, "deferred", fee
    end

    local text = string.format("%s: -%s", FarmShopPhone:getText("FSP_DELIVERY_FEE"), g_i18n:formatMoney(fee, 0, false, true))
    if g_currentMission.hud ~= nil then
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO, text, nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
    end

    print(string.format("[FarmShopPhone][Delivery] Delivery fee charged: %d (purchases %.2f)", fee, total))

    -- Caller will reset evidenceSpent/deliveryTotalCharges after history entry is recorded.
    FarmShopPhone.deliveryFarmId = nil
    FarmShopPhone.purchaseConfirmed = false
    FarmShopPhone.pendingDelivery = false
    return true, "charged", fee
end

-- Назначение: единожды списать CALL_FEE за открытие выбранного магазина из телефона.
-- Параметр self; возвращает bool,reason[,fee], причины: already/no_mission,
-- affordability reason, error, deferred или charged. Меняет callFeeCharged только после
-- прямого/отложенного подтверждения и показывает уведомление при прямом списании.
function FarmShopPhone:chargeCallFee()
    if self.callFeeCharged then
        return true, "already"
    end

    local farmId = nil
    if g_currentMission ~= nil and g_currentMission.getFarmId ~= nil then
        farmId = g_currentMission:getFarmId()
    end
    local fee = FarmShopPhone.CALL_FEE

    if g_currentMission == nil or farmId == nil then
        print("[FarmShopPhone][Order] Плата за звонок не списана: миссия/ферма недоступны.")
        return false, "no_mission"
    end

    local canAfford, affordReason, balance = self:canAffordCallFee()
    if not canAfford then
        if affordReason == "insufficient_funds" then
            print(string.format("[FarmShopPhone][Order] Плата за звонок не списана: недостаточно средств (%.2f < %d).",
                balance or 0, fee))
        else
            print("[FarmShopPhone][Order] Плата за звонок не списана: миссия/ферма недоступны.")
        end
        return false, affordReason
    end

    local chargedOk, chargeErr = self:withChargeVerification(farmId, fee, function()
        g_currentMission:addMoney(-fee, farmId, MoneyType.OTHER)
    end, function()
        print("[FarmShopPhone][Order] WARNING: плата за звонок не подтверждена; повторного списания не будет.")
    end, "call")
    if not chargedOk then
        print("[FarmShopPhone][Order] ERROR списания платы за звонок: " .. tostring(chargeErr))
        return false, "error"
    end

    -- Note: if deferred, notification and callFeeCharged will be set in deferred check
    if chargeErr == "deferred" then
        print("[FarmShopPhone][Order] Плата за звонок " .. fee .. " pending verification")
        return true, "deferred", fee
    end

    self.callFeeCharged = true
    print("[FarmShopPhone][Order] Плата за звонок списана: " .. fee)
    if g_currentMission.hud ~= nil then
        g_currentMission.hud:addSideNotification(FSBaseMission.INGAME_NOTIFICATION_INFO,
            string.format("%s: -%s", FarmShopPhone:getText("FSP_CALL_FEE"), g_i18n:formatMoney(fee, 0, false, true)),
            nil, GuiSoundPlayer.SOUND_SAMPLES.NOTIFICATION)
    end
    return true, "charged", fee
end


