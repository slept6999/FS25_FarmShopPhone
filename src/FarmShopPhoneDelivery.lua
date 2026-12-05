-- FarmShopPhoneDelivery.lua — автоматическая зона перед игроком с осями StoreDeliveries.

local function getText(name)
    return g_i18n:getText(name)
end

local DELIVERY_AREA_GAP = 2.5
local DEFAULT_AREA_WIDTH = 4.9
local DEFAULT_AREA_LENGTH = 4.9

--- Подготовить зону доставки по направлению камеры и позиции персонажа.
-- Ближайшая к персонажу длинная сторона находится в 2.5 м от него.
-- Поворот: getWorldRotation(cam) — поворот камеры.
-- Teleport: getWorldTranslation(cam) — позиция камеры.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local cam = getCamera()
    local terrainRootNode = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if cam == nil or terrainRootNode == nil then
        return false
    end

    -- Keep the player outside the area, 2.5 m from its near edge, and centered
    -- across the long side. The long side is aligned across the camera heading.
    local storePlace = g_currentMission.storeSpawnPlaces ~= nil
        and g_currentMission.storeSpawnPlaces[1] or nil
    local width = storePlace ~= nil and tonumber(storePlace.width) or nil
    local length = storePlace ~= nil and tonumber(storePlace.length) or nil
    if width == nil or width <= 0 then width = DEFAULT_AREA_WIDTH end
    if length == nil or length <= 0 then length = DEFAULT_AREA_LENGTH end
    local areaWidth = math.max(width, length)
    local areaLength = math.min(width, length)

    local dx, _, dz = localDirectionToWorld(cam, 0, 0, 1)
    local directionLength = math.sqrt(dx * dx + dz * dz)
    if directionLength <= 0 then
        return false
    end
    dx, dz = dx / directionLength, dz / directionLength
    local playerNode = g_localPlayer ~= nil and g_localPlayer.rootNode or nil
    local playerX, playerY, playerZ
    if playerNode ~= nil then
        playerX, playerY, playerZ = getWorldTranslation(playerNode)
    else
        playerX, playerY, playerZ = getWorldTranslation(cam)
    end

    -- Pallet/store area width follows the long side (camera-right axis).
    -- Its near edge is ahead of the player, so the player's projection falls
    -- at the middle of that long edge while remaining outside the rectangle.
    local dirX, dirZ = dz, -dx
    local x = playerX - dirX * areaWidth * 0.5 - dx * (DELIVERY_AREA_GAP + areaLength)
    local z = playerZ - dirZ * areaWidth * 0.5 - dz * (DELIVERY_AREA_GAP + areaLength)
    local y = playerY
    y = getTerrainHeightAtWorldPos(terrainRootNode, x, y, z)

    local rx, ry, rz = getWorldRotation(cam)
    local tX, tY, tZ = getWorldTranslation(cam)

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        dirX, 0, dirZ,
        dx, 0, dz,    -- dirPerpX, dirPerpY, dirPerpZ
        tX, tY, tZ,   -- teleportX, teleportY, teleportZ
        areaWidth, areaLength
    }

    return true
end

--- Обновление точки доставки при движении игрока.
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end
