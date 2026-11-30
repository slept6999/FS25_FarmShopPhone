-- FarmShopPhoneSpawner.lua — модуль FS25 Farm Shop Phone.
-- Использует общий объект FarmShopPhone, не создаёт своё состояние заказа.

--- Высота рельефа в точке. Возвращает nil для невалидной координаты.
local function deliveryTerrainHeight(x, z)
    local node = g_currentMission ~= nil and g_currentMission.terrainRootNode or g_terrainNode
    if node == nil then
        return nil
    end

    local ok, height = pcall(getTerrainHeightAtWorldPos, node, x, 0, z)
    if not ok or height == nil or height < -1000 then
        return nil
    end

    return height
end


--- Кольца вокруг точки доставки: 8 + 14 + 20 позиций, радиусы 4.5/7/9.5 м.
local RING_SPAWN = {
    radii = { 4.5, 7.0, 9.5 },
    slots = { 8, 14, 20 }
}

local function cloneSpawnPlace(source)
    local place = {}
    for key, value in pairs(source or {}) do
        -- Все скалярные поля копируем; startNode заменим на нейтральный узел ниже.
        if type(value) ~= "table" then
            place[key] = value
        end
    end
    if place.rotX == nil then place.rotX = 0 end
    if place.rotY == nil then place.rotY = 0 end
    if place.rotZ == nil then place.rotZ = 0 end
    return place
end

--- Строит компактные точки по концентрическим кольцам вокруг игрока.
function FarmShopPhone:buildRingSpawnPlaces(basePlace, target, maxPlaces)
    local places = {}
    if basePlace == nil or target == nil then
        return places
    end

    -- FindPlaceTask использует place.startNode как базу для локальных координат.
    -- Узел магазина сместил бы кольцо, поэтому создаём нейтральный узел в начале
    -- мира: startX/Y/Z кольца тогда уже являются мировыми координатами.
    if self.deliveryOriginNode == nil
        or (isAlive ~= nil and not isAlive(self.deliveryOriginNode)) then
        self.deliveryOriginNode = createTransformGroup("FarmShopPhoneDeliveryOrigin")
        link(self.deliveryOriginNode, getRootNode())
        setTranslation(self.deliveryOriginNode, 0, 0, 0)
        setRotation(self.deliveryOriginNode, 0, 0, 0)
    end

    local forwardX = target.dirX or 1
    local forwardZ = target.dirZ or 0
    local perpX = target.dirPerpX or 0
    local perpZ = target.dirPerpZ or 1
    for ring, radius in ipairs(RING_SPAWN.radii) do
        local slots = RING_SPAWN.slots[ring] or 8
        for i = 1, slots do
            if maxPlaces ~= nil and #places >= maxPlaces then
                return places
            end
            local angle = (2 * math.pi * (i - 1)) / slots + (ring - 1) * 0.35
            local cosA, sinA = math.cos(angle), math.sin(angle)
            local dx = forwardX * cosA + perpX * sinA
            local dz = forwardZ * cosA + perpZ * sinA
            local place = cloneSpawnPlace(basePlace)
            place.startNode = self.deliveryOriginNode
            place.startX = target[1] + dx * radius
            place.startZ = target[3] + dz * radius
            place.startY = deliveryTerrainHeight(place.startX, place.startZ) or target[2]
            place.dirX, place.dirY, place.dirZ = dx, 0, dz
            place.dirPerpX, place.dirPerpY, place.dirPerpZ = -dz, 0, dx
            if target.rotX ~= nil then
                place.rotX, place.rotY, place.rotZ = target.rotX, target.rotY, target.rotZ
            end
            table.insert(places, place)
        end
    end
    return places
end
