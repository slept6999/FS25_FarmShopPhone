-- FarmShopPhoneDelivery.lua — автоматическая зона перед игроком с осями StoreDeliveries.

local function getText(name)
    return g_i18n:getText(name)
end

--- Подготовить точку доставки по готовой формуле StoreDeliveries.
-- Сохраняется его боковой сдвиг -2.45 м; точка задаётся в 1.5 м перед камерой.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }
    self.deliverySize = size

    local cam = getCamera()
    local terrainRootNode = g_currentMission ~= nil and g_currentMission.terrainRootNode or nil
    if cam == nil or terrainRootNode == nil then
        return false
    end

    -- This is StoreDeliveries' position formula, with only its forward
    -- distance reduced from 10 m to 1.5 m for automatic nearby delivery.
    local x, y, z = localToWorld(cam, -2.45, 0, -1.5)
    y = getTerrainHeightAtWorldPos(terrainRootNode, x, y, z)
    local dx, _, dz = localDirectionToWorld(cam, 0, 0, 1)

    local rx, ry, rz = getWorldRotation(cam)
    local tX, tY, tZ = getWorldTranslation(cam)

    self.deliveryTarget = {
        x, y, z,
        rx, ry, rz,
        dz, 0, -dx,   -- как в StoreDeliveries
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
