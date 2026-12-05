-- FarmShopPhoneDelivery.lua — точка доставки (подход storeDeliveres: без проверок, без валидации).
-- Позиция и направление берутся из камеры, как в модуле Store Deliveries.

local function getText(name)
    return g_i18n:getText(name)
end

--- Подготовить точку доставки перед игроком (подход storeDeliveres).
-- Камера FS смотрит вперёд по локальной оси -Z.
-- Поворот: getWorldRotation(cam) — поворот камеры.
-- Teleport: getWorldTranslation(cam) — позиция камеры.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local cam = getCamera()
    local terrainRootNode = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    local playerNode = g_localPlayer ~= nil and g_localPlayer.rootNode or nil
    if cam == nil or terrainRootNode == nil or playerNode == nil then
        return false
    end

    -- The camera's local +Z is opposite its view direction in FS25. Convert
    -- that vector to a normalized world-space forward/left basis.
    local dx, _, dz = localDirectionToWorld(cam, 0, 0, 1)
    local horizontalLength = math.sqrt(dx * dx + dz * dz)
    if horizontalLength == 0 then
        return false
    end
    dx, dz = dx / horizontalLength, dz / horizontalLength
    local playerX, playerY, playerZ = getWorldTranslation(playerNode)
    local distance = 10
    local sideOffset = 2.45
    local x = playerX - dx * distance - dz * sideOffset
    local z = playerZ - dz * distance + dx * sideOffset
    local y = getTerrainHeightAtWorldPos(terrainRootNode, x, playerY, z)

    local rx, ry, rz = getWorldRotation(cam)
    local tX, tY, tZ = getWorldTranslation(cam)

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        dz, 0, -dx,   -- dirX, dirY, dirZ (зеркально, как в storeDeliveres)
        dx, 0, dz,    -- dirPerpX, dirPerpY, dirPerpZ
        tX, tY, tZ    -- teleportX, teleportY, teleportZ
    }

    return true
end

--- Обновление точки доставки при движении игрока.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end
