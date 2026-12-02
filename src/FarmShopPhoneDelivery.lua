-- FarmShopPhoneDelivery.lua -- модуль доставки FS25 Farm Shop Phone.
-- Подход storeDeliveries: подмена storeSpawnPlaces[1], игра сама ставит паллеты.

local function getText(name)
    return g_i18n:getText(name)
end

--- Логирование для отладки.
local function logValidation(msg)
    if FarmShopPhone.DELIVERY_SAFETY and FarmShopPhone.DELIVERY_SAFETY.debug then
        print("[FarmShopPhone][DeliveryValidation] " .. msg)
    end
end

--- Проверка рельефа и уклона в точке.
-- @return boolean ok, string reasonKey, number groundY
local function checkTerrain(x, z, size)
    local mission = g_currentMission
    if mission == nil or mission.terrainRootNode == nil then
        return false, "FSP_DELIVERY_INVALID", 0
    end

    local hx, hz = size.width * 0.5, size.length * 0.5
    local samples = {
        { 0, 0 },           -- центр
        { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 },  -- углы
        { 0, -1 }, { 0, 1 }, { -1, 0 }, { 1, 0 }     -- середины сторон
    }

    local heights = {}
    for _, s in ipairs(samples) do
        local sx = x + s[1] * size.width * 0.5
        local sz = z + s[2] * size.length * 0.5
        local h = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, sx, 0, sz)
        if h == nil or h == -math.huge then
            return false, "FSP_DELIVERY_WATER", 0
        end
        table.insert(heights, h)
    end

    local minH, maxH = math.min(unpack(heights)), math.max(unpack(heights))
    local heightDiff = maxH - minH
    if heightDiff > 0.5 then
        return false, "FSP_DELIVERY_UNEVEN", 0
    end

    local run = math.max(size.width, size.length)
    local slopeDeg = math.deg(math.atan(heightDiff / math.max(0.5, run)))
    if slopeDeg > 15.0 then
        return false, "FSP_DELIVERY_STEEP", 0
    end

    return true, nil, heights[1]  -- centre height
end

--- Проверка коллизий в области.
local function checkCollisions(x, y, z, size)
    if overlapBox == nil or CollisionFlag == nil then
        return true  -- API недоступно, доверяем игре
    end

    local mask = (CollisionFlag.VEHICLE or 0) + (CollisionFlag.DYNAMIC_OBJECT or 0)
            + (CollisionFlag.STATIC_OBJECT or 0) + (CollisionFlag.BUILDING or 0)
            + (CollisionFlag.TREE or 0) + (CollisionFlag.WATER or 0)
    if mask == 0 then return true end

    local hw, hh, hl = size.width * 0.5, size.height * 0.5, size.length * 0.5
    local hit = false
    local function cb() hit = true end

    local ok, err = pcall(overlapBox, x, y + size.height * 0.5, z, 0, 0, 0,
        size.width * 0.5, size.height * 0.5, size.length * 0.5,
        "callback", nil, mask, true, true, false, true)
    if not ok then return false end
    return not hit
end

--- Проверка дистанции до игрока/машины.
local function checkPlayerClearance(x, z, size)
    local player = g_localPlayer
    if player == nil then return true end

    local checkNode
    if player.getCurrentVehicle and player:getCurrentVehicle() then
        checkNode = player:getCurrentVehicle().rootNode
    elseif player.rootNode then
        checkNode = player.rootNode
    else
        return true
    end

    local ox, _, oz = getWorldTranslation(checkNode)
    local dist = math.sqrt((x - ox)^2 + (z - oz)^2)
    local footprint = math.max(size.width, size.length) * 0.5
    return dist >= 3.0 + footprint
end

--- Комплексная проверка точки доставки.
-- @return boolean ok, string reasonKey, number groundY
local function validateDeliveryLocation(x, z, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }

    local ok, reason, groundY = checkTerrain(x, z, size)
    if not ok then return false, reason, 0 end

    if not checkCollisions(x, groundY, z, size) then
        return false, "FSP_DELIVERY_OBSTRUCTED", 0
    end

    if not checkPlayerClearance(x, z, size) then
        return false, "FSP_DELIVERY_TOO_CLOSE", 0
    end

    return true, nil, groundY
end

--- Захват позиции звонка (позиция игрока).
function FarmShopPhone:captureCallPosition()
    local player = g_localPlayer
    if player == nil or player.rootNode == nil then
        return false
    end
    self.callPosition = { getWorldTranslation(player.rootNode) }
    return true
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
    return dirX, dirZ, -dirZ, dirX
end

--- Получение позиции камеры для доставки (перед игроком).
local function getDeliveryPosition(distance)
    distance = distance or 10.0
    local player = g_localPlayer
    if player == nil or player.rootNode == nil then
        return nil
    end
    local cam = getCamera()
    if cam == nil then
        local x, y, z = getWorldTranslation(player.rootNode)
        local dirX, dirZ, perpX, perpZ = getPlayerDirection()
        return x + dirX * distance, 0, z + dirZ * distance, dirX, dirZ, -dirZ, dirX
    end

    local cx, cy, cz = localToWorld(getCamera(), 0, 0, -distance)
    local groundY = getTerrainHeightAtWorldPos(g_currentMission.terrainRootNode, cx, 0, cz)
    local dirX, dirZ, perpX, perpZ = getPlayerDirection()
    return cx, groundY, cz, 0, 0, 0, dirX, dirZ, -dirZ, dirX
end

--- Проверка этапа А: подготовить точку доставки перед открытием каталога.
function FarmShopPhone:prepareDeliveryTarget(store, size)
    size = size or { width = 2.0, height = 1.2, length = 2.4 }

    -- Для паллетных магазинов используем реальные размеры паллет
    if store and store.kind == "palletBuying" and store.placeable then
        local spec = store.placeable.spec_palletBuyingStation
        if spec and spec.palletSpawner and spec.palletSpawner.pallets then
            for _, pallet in ipairs(spec.palletSpawner.pallets) do
                if pallet and pallet.size then
                    size = {
                        width = pallet.size.width or pallet.size.x or 2.0,
                        height = pallet.size.height or pallet.size.y or 1.2,
                        length = pallet.size.length or pallet.size.z or 2.4
                    }
                    break
                end
            end
        end
    elseif store and (store.kind == "vehicleBuying" or store.kind == "vehicleSelling") and store.placeable then
        size = { width = 4.0, height = 2.0, length = 6.0 }
    end

    self.deliverySize = size

    -- Получаем позицию доставки перед игроком (по направлению камеры)
    local x, y, z, rx, ry, rz, dirX, dirZ, perpX, perpZ = getDeliveryPosition(10.0)
    if x == nil then
        self:notifyDeliveryError("FSP_DELIVERY_FAILED")
        return false
    end

    -- Проверяем безопасность точки
    local safe, reason, groundY = validateDeliveryLocation(x, z, size)
    if not safe then
        self:notifyDeliveryError(reason or "FSP_DELIVERY_UNSAFE")
        return false
    end

    local dirX, dirZ, perpX, perpZ = getPlayerDirection()

    self.deliveryTarget = {
        x, groundY, z,
        0, 0, 0,  -- rotX, rotY, rotZ
        dirX, 0, dirZ,
        perpX, 0, perpZ
    }
    self.deliveryTarget[2] = groundY

    return true
end

--- Подмена storeSpawnPlaces[1] на точку доставки.
-- Игра сама разместит паллеты/технику в этой точке.
function FarmShopPhone:beginSpawnOverride()
    if self.deliveryTarget == nil then return false end

    local target = self.deliveryTarget
    local storePlace = g_currentMission.storeSpawnPlaces[1]
    if storePlace == nil then return false end

    -- Сохраняем оригинальные значения для восстановления
    self.storedSpawnPlace = {
        startX = storePlace.startX, startY = storePlace.startY, startZ = storePlace.startZ,
        rotX = storePlace.rotX, rotY = storePlace.rotY, rotZ = storePlace.rotZ,
        dirX = storePlace.dirX, dirY = storePlace.dirY, dirZ = storePlace.dirZ,
        dirPerpX = storePlace.dirPerpX, dirPerpY = storePlace.dirPerpY, dirPerpZ = storePlace.dirPerpZ,
        teleportX = storePlace.teleportX, teleportY = storePlace.teleportY, teleportZ = storePlace.teleportZ,
    }

    -- Подменяем точку спавна
    storePlace.startX, storePlace.startY, storePlace.startZ = target[1], target[2], target[3]
    storePlace.rotX, storePlace.rotY, storePlace.rotZ = target[4], target[5], target[6]
    storePlace.dirX, storePlace.dirY, storePlace.dirZ = target[7], target[8], target[9]
    storePlace.dirPerpX, storePlace.dirPerpY, storePlace.dirPerpZ = target[10], target[11], target[12]
    storePlace.teleportX, storePlace.teleportY, storePlace.teleportZ = nil, nil, nil

    print(string.format("[FarmShopPhone] Delivery spawn override: X=%.1f Y=%.1f Z=%.1f", target[1], target[2], target[3]))
    return true
end

--- Восстановление оригинальных мест спавна.
function FarmShopPhone:restoreSpawnPlaces()
    if self.storedSpawnPlace == nil then return true end

    local storePlace = g_currentMission.storeSpawnPlaces[1]
    if storePlace == nil then return false end

    local s = self.storedSpawnPlace
    storePlace.startX, storePlace.startY, storePlace.startZ = s.startX, s.startY, s.startZ
    storePlace.rotX, storePlace.rotY, storePlace.rotZ = s.rotX, s.rotY, s.rotZ
    storePlace.dirX, storePlace.dirY, storePlace.dirZ = s.dirX, s.dirY, s.dirZ
    storePlace.dirPerpX, storePlace.dirPerpY, storePlace.dirPerpZ = s.dirPerpX, s.dirPerpY, s.dirPerpZ
    storePlace.teleportX, storePlace.teleportY, storePlace.teleportZ = s.teleportX, s.teleportY, s.teleportZ

    self.storedSpawnPlace = nil
    print("[FarmShopPhone] Spawn places restored")
    return true
end

--- Обновление точки доставки при движении игрока (опционально).
function FarmShopPhone:refreshDeliveryPlacement()
    if self.fulfillment ~= "delivery" or self.orderStore == nil then return false end
    return self:prepareDeliveryTarget(self.orderStore, self.deliverySize)
end

-- Экспорт функций для совместимости
FarmShopPhone.validateDeliveryLocation = function(x, z, size)
    local ok, _, groundY = validateDeliveryLocation(x, z, size)
    return ok
end
