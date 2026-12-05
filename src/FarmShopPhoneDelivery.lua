-- FarmShopPhoneDelivery.lua — автоматическая зона перед игроком с осями StoreDeliveries.

local function getText(name)
    return g_i18n:getText(name)
end

-- StoreDeliveries offsets its spawn-area start 2.45 m to camera-left so the
-- player faces the middle of the area's long edge. Keep that offset, but use
-- the player's root position as the origin and camera yaw only for direction.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local cam = getCamera()
    local playerNode = g_localPlayer ~= nil and g_localPlayer.rootNode or nil
    local terrainRootNode = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if cam == nil or playerNode == nil or terrainRootNode == nil then
        return false
    end

    -- StoreDeliveries uses camera local -Z as forward and -2.45 on local X
    -- for the left edge of a 4.9 m long side. Normalize on the ground plane
    -- so looking up/down cannot skew the spawn area's axes.
    local backX, _, backZ = localDirectionToWorld(cam, 0, 0, 1)
    local horizontalLength = math.sqrt(backX * backX + backZ * backZ)
    if horizontalLength <= 0 then
        return false
    end
    backX, backZ = backX / horizontalLength, backZ / horizontalLength
    local forwardX, forwardZ = -backX, -backZ
    local rightX, rightZ = backZ, -backX

    local playerX, playerY, playerZ = getWorldTranslation(playerNode)
    local forwardDistance = 2.5
    local halfLongSide = 2.45
    local x = playerX + forwardX * forwardDistance - rightX * halfLongSide
    local y = playerY
    local z = playerZ + forwardZ * forwardDistance - rightZ * halfLongSide
    y = getTerrainHeightAtWorldPos(terrainRootNode, x, y, z)

    local rx, ry, rz = getWorldRotation(cam)

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        rightX, 0, rightZ, -- длинная сторона зоны направлена вправо от камеры
        backX, 0, backZ,   -- dirPerpX, dirPerpY, dirPerpZ
        playerX, playerY, playerZ -- телепортация/ориентир от позиции персонажа
    }

    return true
end

--- Обновление точки доставки при движении игрока.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end
