-- FarmShopPhonePlacement.lua — redirects the game's native store and pallet spawn areas.

FarmShopPhonePlacement = {}

local savedPalletSpawnAreas = {}
local activeKind = nil
local palletDeliveryAreaSize = 10

local function copyPalletSpawnPlace(basePlace, target)
    if type(basePlace) ~= "table" then
        return nil
    end

    local place = {}
    for field, value in pairs(basePlace) do
        place[field] = value
    end

    local targetDirX, targetDirZ = tonumber(target[7]), tonumber(target[9])
    local targetPerpX, targetPerpZ = tonumber(target[10]), tonumber(target[12])
    if targetDirX == nil or targetDirZ == nil
            or targetPerpX == nil or targetPerpZ == nil then
        return nil
    end

    -- The native spawner accepts candidate rectangles. A single square lets
    -- PlacementManager pack successive pallets together instead of scattering
    -- them over the station's multiple areas.
    local targetDirLength = math.sqrt(targetDirX * targetDirX + targetDirZ * targetDirZ)
    local targetPerpLength = math.sqrt(targetPerpX * targetPerpX + targetPerpZ * targetPerpZ)
    if targetDirLength == 0 or targetPerpLength == 0 then
        return nil
    end
    targetDirX, targetDirZ = targetDirX / targetDirLength, targetDirZ / targetDirLength
    targetPerpX, targetPerpZ = targetPerpX / targetPerpLength, targetPerpZ / targetPerpLength
    local halfSize = palletDeliveryAreaSize * 0.5
    place.startX = target[1] - halfSize * (targetDirX + targetPerpX)
    place.startY = target[2]
    place.startZ = target[3] - halfSize * (targetDirZ + targetPerpZ)
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = targetDirX, target[8], targetDirZ
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = targetPerpX, target[11], targetPerpZ
    place.width = palletDeliveryAreaSize
    place.length = palletDeliveryAreaSize

    -- Some pallet spawners use x/y/z aliases instead of startX/startY/startZ.
    if place.x ~= nil then place.x = place.startX end
    if place.y ~= nil then place.y = place.startY end
    if place.z ~= nil then place.z = place.startZ end

    return place
end

local function redirectSpawnPlaceList(sourcePlaces, target)
    if type(sourcePlaces) ~= "table" then
        return nil
    end

    local basePlace = sourcePlaces[1]
    if basePlace == nil then
        return nil
    end
    local place = copyPalletSpawnPlace(basePlace, target)
    return place ~= nil and { place } or nil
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
        print(string.format("[FarmShopPhone][Placement] Restored native pallet spawn areas for %d PalletSpawner(s).", count))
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
        return false, "предыдущая очередь спавна паллет ещё не завершена"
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

        local deliveryPlaces = redirectSpawnPlaceList(spawner.spawnPlaces, target)
        if deliveryPlaces == nil then
            return false, "у паллетной станции нет корректных мест спавна"
        end

        local originalFillTypeLists = spawner.fillTypeToSpawnPlaces
        local deliveryFillTypeLists = nil
        local fillTypeCount = 0
        if type(originalFillTypeLists) == "table" then
            deliveryFillTypeLists = {}
            for fillType, sourcePlaces in pairs(originalFillTypeLists) do
                local places = redirectSpawnPlaceList(sourcePlaces, target)
                if places == nil then
                    return false, string.format(
                        "у fillType %s нет корректных мест спавна", tostring(fillType))
                end
                deliveryFillTypeLists[fillType] = places
                fillTypeCount = fillTypeCount + 1
            end
        end

        savedPalletSpawnAreas[spawner] = {
            spawnPlaces = spawner.spawnPlaces,
            fillTypeToSpawnPlaces = originalFillTypeLists
        }
        spawner.spawnPlaces = deliveryPlaces
        if deliveryFillTypeLists ~= nil then
            spawner.fillTypeToSpawnPlaces = deliveryFillTypeLists
        end

        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
        activeKind = kind
        print(string.format(
            "[FarmShopPhone][Placement] Compact pallet area redirected: places=%d fillTypes=%d area=%.1fx%.1fm target=(%.1f, %.1f, %.1f)",
            #deliveryPlaces, fillTypeCount,
            palletDeliveryAreaSize, palletDeliveryAreaSize,
            target[1], target[2], target[3]))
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
