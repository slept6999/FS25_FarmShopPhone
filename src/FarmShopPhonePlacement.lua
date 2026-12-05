-- FarmShopPhonePlacement.lua — move native spawn places to the delivery point.

FarmShopPhonePlacement = {}

local savedPalletSpawnAreas = {}
local activeKind = nil

local function getPlacePosition(place)
    if type(place) ~= "table" then
        return nil
    end
    local x = tonumber(place.x or place.startX)
    local y = tonumber(place.y or place.startY)
    local z = tonumber(place.z or place.startZ)
    if x == nil or y == nil or z == nil then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function translateSpawnPlaceList(sourcePlaces, delta)
    if type(sourcePlaces) ~= "table" then
        return nil
    end

    local translated = {}
    for index, sourcePlace in ipairs(sourcePlaces) do
        if type(sourcePlace) ~= "table" then
            return nil
        end
        local place = {}
        for field, value in pairs(sourcePlace) do
            place[field] = value
        end

        local position = getPlacePosition(sourcePlace)
        if position == nil then
            return nil
        end
        if sourcePlace.x ~= nil then
            local value = tonumber(sourcePlace.x)
            if value == nil then return nil end
            place.x = value + delta.x
        end
        if sourcePlace.y ~= nil then
            local value = tonumber(sourcePlace.y)
            if value == nil then return nil end
            place.y = value + delta.y
        end
        if sourcePlace.z ~= nil then
            local value = tonumber(sourcePlace.z)
            if value == nil then return nil end
            place.z = value + delta.z
        end
        if sourcePlace.startX ~= nil then
            local value = tonumber(sourcePlace.startX)
            if value == nil then return nil end
            place.startX = value + delta.x
        end
        if sourcePlace.startY ~= nil then
            local value = tonumber(sourcePlace.startY)
            if value == nil then return nil end
            place.startY = value + delta.y
        end
        if sourcePlace.startZ ~= nil then
            local value = tonumber(sourcePlace.startZ)
            if value == nil then return nil end
            place.startZ = value + delta.z
        end
        translated[index] = place
    end

    if #translated == 0 then
        return nil
    end
    return translated
end

local function translateFillTypeLists(sourceLists, delta)
    if type(sourceLists) ~= "table" then
        return nil, 0
    end
    local translated = {}
    local count = 0
    for fillType, places in pairs(sourceLists) do
        local translatedPlaces = translateSpawnPlaceList(places, delta)
        if translatedPlaces == nil then
            return nil, 0, string.format("у fillType %s нет корректных мест спавна", tostring(fillType))
        end
        translated[fillType] = translatedPlaces
        count = count + 1
    end
    return translated, count
end

function FarmShopPhonePlacement.restore()
    local count = 0
    for spawner, saved in pairs(savedPalletSpawnAreas) do
        spawner.spawnPlaces = saved.spawnPlaces
        spawner.fillTypeToSpawnPlaces = saved.fillTypeToSpawnPlaces
        count = count + 1
    end
    savedPalletSpawnAreas = {}
    activeKind = nil
    if FarmShopPhone ~= nil then
        FarmShopPhone.patchedSpawners = {}
    end
    if count > 0 then
        print(string.format("[FarmShopPhone][Placement] Restored native PalletSpawner lists: %d", count))
    end
    return true
end

function FarmShopPhonePlacement.hasPendingPalletSpawns()
    for spawner in pairs(FarmShopPhone ~= nil and FarmShopPhone.patchedSpawners or {}) do
        local queue = spawner.spawnQueue
        if spawner.currentObjectToSpawn ~= nil
                or (type(queue) == "table" and #queue > 0) then
            return true
        end
    end
    return false
end

function FarmShopPhonePlacement.restoreIfIdle()
    if FarmShopPhone ~= nil and ((FarmShopPhone.pendingLoadCount or 0) > 0
            or FarmShopPhonePlacement.hasPendingPalletSpawns()) then
        return false
    end
    return FarmShopPhonePlacement.restore()
end

function FarmShopPhonePlacement.getKind()
    return activeKind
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

    local kind = store ~= nil and store.kind or nil
    if kind == "palletBuying" then
        local placeable = store.placeable
        local station = placeable ~= nil and placeable.spec_palletBuyingStation or nil
        local spawner = station ~= nil and station.palletSpawner or nil
        if spawner == nil then
            return false, "у паллетной станции нет PalletSpawner"
        end
        local basePlace = type(spawner.spawnPlaces) == "table" and spawner.spawnPlaces[1] or nil
        local origin = getPlacePosition(basePlace)
        if origin == nil then
            return false, "у паллетной станции нет корректной основной точки"
        end
        local delta = { x = target[1] - origin.x, y = target[2] - origin.y, z = target[3] - origin.z }

        -- Translate every configured native rectangle by the same vector.
        -- Preserve its dimensions, orientation, ordering, and fill-type grouping.
        local deliveryPlaces = translateSpawnPlaceList(spawner.spawnPlaces, delta)
        if deliveryPlaces == nil then
            return false, "у паллетной станции нет корректных мест спавна"
        end
        local deliveryFillTypeLists, fillTypeCount, fillTypeError =
            translateFillTypeLists(spawner.fillTypeToSpawnPlaces, delta)
        if fillTypeError ~= nil then
            return false, fillTypeError
        end

        savedPalletSpawnAreas[spawner] = {
            spawnPlaces = spawner.spawnPlaces,
            fillTypeToSpawnPlaces = spawner.fillTypeToSpawnPlaces
        }
        spawner.spawnPlaces = deliveryPlaces
        if deliveryFillTypeLists ~= nil then
            spawner.fillTypeToSpawnPlaces = deliveryFillTypeLists
        end
        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
        activeKind = kind
        print(string.format(
            "[FarmShopPhone][Placement] Native PalletSpawner areas translated: places=%d fillTypes=%d target=(%.1f, %.1f, %.1f)",
            #deliveryPlaces, fillTypeCount, target[1], target[2], target[3]))
        return true, nil
    end

    local mission = g_currentMission
    local place = mission ~= nil and mission.storeSpawnPlaces ~= nil
        and mission.storeSpawnPlaces[1] or nil
    if place == nil then
        return false, "нет основной точки спавна магазина"
    end
    place.startX, place.startY, place.startZ = target[1], target[2], target[3]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    place.teleportX, place.teleportY, place.teleportZ = target[13], target[14], target[15]
    activeKind = kind
    print(string.format("[FarmShopPhone][Placement] Store spawn location set: at X=%.1f Y=%.1f Z=%.1f",
        target[1], target[2], target[3]))
    return true, nil
end
