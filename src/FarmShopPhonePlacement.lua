-- FarmShopPhonePlacement.lua — move native spawn places to the delivery point.

FarmShopPhonePlacement = {}

local savedPalletSpawnAreas = {}
local activeKind = nil

local function getPlayerOffsetText(target)
    if type(target[1]) ~= "number" or type(target[3]) ~= "number"
            or type(target[13]) ~= "number" or type(target[14]) ~= "number"
            or type(target[15]) ~= "number" then
        return ""
    end
    local dx = target[1] - target[13]
    local dz = target[3] - target[15]
    return string.format(" player=(%.1f, %.1f, %.1f) offset=%.1fm",
        target[13], target[14], target[15], math.sqrt(dx * dx + dz * dz))
end

local function makeDeliverySpawnPlace(sourcePlace, target)
    if type(sourcePlace) ~= "table" then
        return nil
    end
    local place = {}
    for field, value in pairs(sourcePlace) do
        place[field] = value
    end
    place.startX, place.startY, place.startZ = target[1], target[2], target[3]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    place.teleportX, place.teleportY, place.teleportZ = target[13], target[14], target[15]
    return place
end

local function makeFillTypeSpawnLists(sourceLists, deliveryPlace)
    local lists = {}
    local count = 0
    for fillType in pairs(type(sourceLists) == "table" and sourceLists or {}) do
        local place = {}
        for field, value in pairs(deliveryPlace) do
            place[field] = value
        end
        lists[fillType] = { place }
        count = count + 1
    end
    return lists, count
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
        local mission = g_currentMission
        local storePlace = mission ~= nil and mission.storeSpawnPlaces ~= nil
            and mission.storeSpawnPlaces[1] or nil
        if storePlace == nil then
            return false, "нет основной точки спавна магазина"
        end
        local deliveryPlace = makeDeliverySpawnPlace(storePlace, target)
        local deliveryPlaces = { deliveryPlace }
        local deliveryFillTypeLists, fillTypeCount =
            makeFillTypeSpawnLists(spawner.fillTypeToSpawnPlaces, deliveryPlace)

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
            "[FarmShopPhone][Placement] Store delivery area routed to PalletSpawner: places=%d fillTypes=%d target=(%.1f, %.1f, %.1f)%s",
            #deliveryPlaces, fillTypeCount, target[1], target[2], target[3],
            getPlayerOffsetText(target)))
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
    print(string.format("[FarmShopPhone][Placement] Store spawn location set: target=(%.1f, %.1f, %.1f)%s",
        target[1], target[2], target[3], getPlayerOffsetText(target)))
    return true, nil
end
