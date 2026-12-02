-- FarmShopPhoneDelivery.lua — точка доставки (подход storeDeliveres: без проверок, без валидации).
-- Просто вычисляет позицию перед игроком по направлению камеры, как в storeDeliveres.

local function getText(name)
    return g_i18n:getText(name)
end

--- Получение направления взгляда игрока.
local function getPlayerDirection()
    local player = g_localPlayer
    if player == nil or player.rootNode == nil then
        return 1, 0, 0, 1  -- dirX, dirZ, dirPerpX, dirPerpZ
    end
    local rx, ry, rz = getWorldRotation(player.rootNode)
    local dirX = math.sin(ry)
    local dirZ = math.cos(ry)
    local perpX = -dirZ
    local perpZ = dirX
    return dirX, dirZ, perpX, perpZ
end

--- Получение позиции перед игроком (по направлению камеры).
local function getDeliveryPosition(distance)
    distance = distance or 10.0
    local player = g_localPlayer
    if player == nil or player.rootNode == nil then
        return nil
    end
    local cam = getCamera()
    local cx, cy, cz
    if cam == nil then
        local x, y, z = getWorldTranslation(player.rootNode)
        local dirX, dirZ, perpX, perpZ = getPlayerDirection()
        return x + dirX * distance, 0, z + dirZ * distance, dirX, dirZ, perpX, perpZ
    end
    cx, cy, cz = localToWorld(getCamera(), 0, 0, -distance)
    local groundY = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 0, cz)
    local dirX, dirZ, perpX, perpZ = getPlayerDirection()
    return cx, groundY, cz, 0, 0, 0, dirX, dirZ, perpX, perpZ
end

--- Подготовить точку доставки перед игроком (без проверок, как storeDeliveres).
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local x, y, z, rx, ry, rz, dirX, dirZ, perpX, perpZ = getDeliveryPosition(10.0)
    if x == nil then
        return false
    end

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        dirX, 0, dirZ,
        perpX, 0, perpZ
    }
    self.deliveryTarget[2] = y

    return true
end

--- Обновление точки доставки при движении игрока.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end
