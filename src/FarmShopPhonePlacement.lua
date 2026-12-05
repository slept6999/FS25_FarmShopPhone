-- FarmShopPhonePlacement.lua — applies the StoreDeliveries spawn point.

FarmShopPhonePlacement = {}

function FarmShopPhonePlacement.restore()
    -- StoreDeliveries leaves storeSpawnPlaces[1] at the selected location.
    -- There are no pallet-specific spawn lists to replace or restore here.
    return true
end

function FarmShopPhonePlacement.restoreIfIdle()
    if FarmShopPhone ~= nil and (FarmShopPhone.pendingLoadCount or 0) > 0 then
        return false
    end
    return FarmShopPhonePlacement.restore()
end

function FarmShopPhonePlacement.apply(store, target)
    if not FarmShopPhonePlacement.restoreIfIdle() then
        return false, "предыдущая загрузка заказа ещё не завершена"
    end
    if type(target) ~= "table"
            or type(target[1]) ~= "number"
            or type(target[2]) ~= "number"
            or type(target[3]) ~= "number" then
        return false, "нет корректной точки доставки"
    end

    local mission = g_currentMission
    local place = mission ~= nil and mission.storeSpawnPlaces ~= nil
        and mission.storeSpawnPlaces[1] or nil
    if place == nil then
        return false, "нет основной точки спавна магазина"
    end

    -- Match StoreDeliveries: update only the game's primary store spawn place.
    place.startX, place.startY, place.startZ = target[1], target[2], target[3]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    place.teleportX, place.teleportY, place.teleportZ = target[13], target[14], target[15]
    print(string.format("[FarmShopPhone][Placement] StoreDeliveries spawn point set: at X=%.1f Y=%.1f Z=%.1f",
        target[1], target[2], target[3]))
    return true, nil
end
