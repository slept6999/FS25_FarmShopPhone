-- FarmShopPhoneDelivery.lua — автоматическая зона перед игроком с осями StoreDeliveries.

local function getText(name)
    return g_i18n:getText(name)
end

--- Поставить точку доставки в 2.5 м перед персонажем по направлению камеры.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local cam = getCamera()
    local playerNode = g_localPlayer ~= nil and g_localPlayer.rootNode or nil
    local terrainRootNode = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if cam == nil or playerNode == nil or terrainRootNode == nil then
        return false
    end

    -- Camera local -Z is the viewing direction used by StoreDeliveries' own
    -- localToWorld(cam, ..., -distance) placement formula. Use it only for
    -- heading; anchor the target to the character root so camera orbit/zoom
    -- cannot move the delivery area away from the player.
    local lookX, _, lookZ = localDirectionToWorld(cam, 0, 0, -1)
    local lookLength = math.sqrt(lookX * lookX + lookZ * lookZ)
    if lookLength <= 0 then
        return false
    end
    lookX, lookZ = lookX / lookLength, lookZ / lookLength

    local playerX, playerY, playerZ = getWorldTranslation(playerNode)
    local distance = 2.5
    local x = playerX + lookX * distance
    local y = playerY
    local z = playerZ + lookZ * distance
    y = getTerrainHeightAtWorldPos(terrainRootNode, x, y, z)
    local dx, _, dz = localDirectionToWorld(cam, 0, 0, 1)

    local rx, ry, rz = getWorldRotation(cam)

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        dz, 0, -dx,   -- оси зоны из StoreDeliveries
        dx, 0, dz,    -- dirPerpX, dirPerpY, dirPerpZ
        playerX, playerY, playerZ -- телепортация/ориентир от позиции персонажа
    }

    return true
end

--- Обновление точки доставки при движении игрока.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end
