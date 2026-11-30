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


local function getText(name)
    return g_i18n:getText(name)
end

--- Снимок всех скалярных полей места спавна (полное восстановление и проверка).
function FarmShopPhone:snapshotPlace(place)
    local snap = {}
    if place == nil then
        return snap
    end
    for key, value in pairs(place) do
        local valueType = type(value)
        if valueType == "number" or valueType == "string" or valueType == "boolean" then
            snap[key] = value
        end
    end
    return snap
end

function FarmShopPhone:saveSpawnPlace(place)
    return self:snapshotPlace(place)
end

--- Восстанавливает все известные скалярные поля места спавна из снимка.
function FarmShopPhone:restoreSpawnPlace(place, backup)
    if place == nil or backup == nil then
        return
    end
    for key, value in pairs(backup) do
        if place[key] ~= nil then
            place[key] = value
        end
    end
end

--- Сравнение двух снимков по всем полям (числа — с допуском).
local function snapshotsEqual(a, b)
    for key, value in pairs(a) do
        local other = b[key]
        if type(value) == "number" and type(other) == "number" then
            if math.abs(value - other) > 1e-4 then
                return false, key
            end
        elseif other ~= value then
            return false, key
        end
    end
    return true, nil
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
    if self.deliveryOriginNode == nil or not isAlive(self.deliveryOriginNode) then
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

local function replaceSpawnList(list, backup, ringPlaces)
    backup[list] = {}
    for _, place in ipairs(list) do
        table.insert(backup[list], place)
    end
    for i = #list, 1, -1 do
        list[i] = nil
    end
    for _, place in ipairs(ringPlaces) do
        table.insert(list, place)
    end
end

local function restoreSpawnList(list, backup)
    local original = backup[list]
    if original == nil then
        return
    end
    for i = #list, 1, -1 do
        list[i] = nil
    end
    for _, place in ipairs(original) do
        table.insert(list, place)
    end
    backup[list] = nil
end

--- Сохраняет исходную первую точку спавна магазина, если она ещё не сохранена.
function FarmShopPhone:captureOriginalSpawnPlace(target)
    if g_currentMission == nil then
        return false
    end

    local list = g_currentMission.storeSpawnPlaces
    local base = list ~= nil and list[1] or nil
    if base == nil then
        print("[FarmShopPhone] Delivery skipped: no store spawn place on this map.")
        return false
    end

    local ringPlaces = self:buildRingSpawnPlaces(base, target, 42)
    if #ringPlaces == 0 then
        return false
    end
    self.storeSpawnListBackup = self.storeSpawnListBackup or {}
    replaceSpawnList(list, self.storeSpawnListBackup, ringPlaces)

    local playerPos = FarmShopPhone:getPlayerPosition()
    if playerPos ~= nil then
        base.teleportX, base.teleportY, base.teleportZ = playerPos[1], playerPos[2], playerPos[3]
    end

    self.deliveryApplied = true
    self.appliedSpawnSnapshot = nil
    print(string.format("[FarmShopPhone][Delivery] Ring delivery applied: X=%.1f Z=%.1f (%d points)",
        target[1], target[3], #ringPlaces))
    return true
end

--- Подменяет общие storeSpawnPlaces кольцом точек вокруг игрока.
--- Вызывается для обычных магазинов (не паллетных станций).
function FarmShopPhone:applyDeliverySpawnPlace(target)
    if target == nil then
        return false
    end
    return self:captureOriginalSpawnPlace(target)
end

--- Возвращает исходное место появления покупок.
-- Идемпотентно. Сравниваются ВСЕ изменённые поля, а не только координаты.
-- При конфликте (значения изменил другой мод) восстановление НЕ считается
-- успешным: возвращается false и выставляется lastRestoreConflict.
function FarmShopPhone:restoreSpawnPlaceToOriginal()
    if not self.deliveryApplied then
        return true
    end
    local list = g_currentMission ~= nil and g_currentMission.storeSpawnPlaces or nil
    if list ~= nil and self.storeSpawnListBackup ~= nil then
        restoreSpawnList(list, self.storeSpawnListBackup)
    end
    self.deliveryApplied = false
    self.appliedSpawnSnapshot = nil
    print("[FarmShopPhone][SpawnRestore] Ring delivery points restored.")
    return true
end

--- Переносит места спавна паллет паллетной станции в точку доставки.
-- Паллетные магазины создают товар через собственный PalletSpawner станции,
-- а не через общий storeSpawnPlaces, поэтому подменяются именно его места.
function FarmShopPhone:applyPalletSpawnPlaces(placeable, target)
    if placeable == nil or target == nil then
        return false
    end

    -- Use the stored delivery size for collision checking
    local size = self.deliverySize or FarmShopPhone.DELIVERY_SAFETY.defaultSize

    -- ПРОВЕРКА БЕЗОПАСНОСТИ для паллетной доставки
    local safe, reason = self:isDeliveryLocationSafe(target[1], target[2], target[3], size)
    if not safe then
        print("[FarmShopPhone] Pallet delivery skipped: " .. (reason or "unsafe location"))
        self:showDeliveryError(reason)
        
        -- Пытаемся найти безопасное место рядом
        local safeTarget = self:findSafeDeliveryLocation(target[1], target[2], target[3], target, size)
        if safeTarget ~= nil then
            print("[FarmShopPhone] Found safe alternative delivery location for pallet")
            target = safeTarget
        else
            return false
        end
    end

    local spec = placeable.spec_palletBuyingStation
    if spec == nil or spec.palletSpawner == nil then
        return false
    end

    local spawner = spec.palletSpawner
    local lists = { spawner.spawnPlaces }
    for _, list in pairs(spawner.fillTypeToSpawnPlaces or {}) do
        table.insert(lists, list)
    end

    local base = nil
    local originalPlaces = {}
    local seen = {}
    for _, list in ipairs(lists) do
        for _, place in ipairs(list) do
            if place ~= nil and not seen[place] then
                seen[place] = true
                table.insert(originalPlaces, place)
                if base == nil then base = place end
            end
        end
    end
    if base == nil then
        print("[FarmShopPhone] Pallet delivery unavailable: station has no spawn places.")
        return false
    end

    local ringPlaces = self:buildRingSpawnPlaces(base, target, 42)
    if #ringPlaces == 0 then
        return false
    end
    local keys = {}
    for key, value in pairs(base) do
        table.insert(keys, key .. "=" .. type(value))
    end
    print("[FarmShopPhone][Delivery] Base place keys: " .. table.concat(keys, ", "))

    self.palletSpawnBackup = { placeable = placeable, places = {} }
    for _, place in ipairs(originalPlaces) do
        table.insert(self.palletSpawnBackup.places, {
            place = place, snapshot = self:snapshotPlace(place)
        })
    end
    self.palletListBackup = {}
    for _, list in ipairs(lists) do
        replaceSpawnList(list, self.palletListBackup, ringPlaces)
    end

    self.palletAppliedSnapshot = {}
    for _, place in ipairs(ringPlaces) do
        table.insert(self.palletAppliedSnapshot, {
            place = place, values = self:snapshotPlace(place)
        })
    end

    self.palletDeliveryApplied = true
    self.patchedSpawners[spawner] = true
    print(string.format("[FarmShopPhone][Delivery] Pallet ring applied: X=%.1f Z=%.1f (%d points)",
        target[1], target[3], #ringPlaces))
    print(string.format("[FarmShopPhone][Delivery] Ring sample: (%.1f,%.1f) (%.1f,%.1f) (%.1f,%.1f)",
        ringPlaces[1].startX, ringPlaces[1].startZ,
        ringPlaces[2].startX, ringPlaces[2].startZ,
        ringPlaces[3].startX, ringPlaces[3].startZ))
    return true
end


--- Возвращает места спавна паллет. Сравниваются ВСЕ изменённые поля.
-- При конфликте восстановление не считается успешным (false).
function FarmShopPhone:restorePalletSpawnPlaces()
    if not self.palletDeliveryApplied or self.palletSpawnBackup == nil then
        return true
    end

    local appliedByPlace = {}
    if self.palletAppliedSnapshot ~= nil then
        for _, snap in ipairs(self.palletAppliedSnapshot) do
            appliedByPlace[snap.place] = snap.values
        end
    end

    local ok = true
    for _, entry in ipairs(self.palletSpawnBackup.places) do
        local place = entry.place
        local applied = appliedByPlace[place]

        if applied ~= nil then
            local current = self:snapshotPlace(place)
            local equal, badKey = snapshotsEqual(applied, current)
            if not equal then
                print(string.format("[FarmShopPhone][SpawnRestore] WARNING: место паллеты изменила другая система (поле '%s'); пропуск.",
                    tostring(badKey)))
                self.lastRestoreConflict = true
                ok = false
            else
                self:restoreSpawnPlace(place, entry.snapshot)
            end
        else
            self:restoreSpawnPlace(place, entry.snapshot)
        end
    end

    if self.palletListBackup ~= nil then
        for list, _ in pairs(self.palletListBackup) do
            restoreSpawnList(list, self.palletListBackup)
        end
    end
    self.palletListBackup = nil
    self.palletDeliveryApplied = false
    self.palletSpawnBackup = nil
    self.palletAppliedSnapshot = nil
    self.patchedSpawners = {}

    if ok then
        print("[FarmShopPhone][SpawnRestore] Pallet delivery point restored.")
    end
    return ok
end

