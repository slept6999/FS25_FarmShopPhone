-- FarmShopPhonePlacement.lua — redirects the game's native store and pallet spawn areas.

FarmShopPhonePlacement = {}

local savedPalletSpawnAreas = {}
local activeKind = nil
local palletGridSize = 5
local palletGridCellSize = 2.5

local function createPalletGrid(basePlace, target)
    if type(basePlace) ~= "table" then
        return nil
    end

    local dirX = target[7] or basePlace.dirX
    local dirZ = target[9] or basePlace.dirZ
    local perpX = target[10] or basePlace.dirPerpX
    local perpZ = target[12] or basePlace.dirPerpZ
    if type(dirX) ~= "number" or type(dirZ) ~= "number"
            or type(perpX) ~= "number" or type(perpZ) ~= "number" then
        return nil
    end

    local directionLength = math.sqrt(dirX * dirX + dirZ * dirZ)
    local perpendicularLength = math.sqrt(perpX * perpX + perpZ * perpZ)
    if directionLength == 0 or perpendicularLength == 0 then
        return nil
    end
    dirX, dirZ = dirX / directionLength, dirZ / directionLength
    perpX, perpZ = perpX / perpendicularLength, perpZ / perpendicularLength

    local places = {}
    local halfGrid = (palletGridSize - 1) / 2
    for ring = 0, halfGrid do
        for row = -ring, ring do
            for column = -ring, ring do
                if math.max(math.abs(row), math.abs(column)) == ring then
                    local place = {}
                    for field, value in pairs(basePlace) do
                        place[field] = value
                    end

                    local offsetX = column * palletGridCellSize * dirX
                        + row * palletGridCellSize * perpX
                    local offsetZ = column * palletGridCellSize * dirZ
                        + row * palletGridCellSize * perpZ
                    place.startX = target[1] + offsetX
                        - palletGridCellSize * 0.5 * (dirX + perpX)
                    place.startY = target[2]
                    place.startZ = target[3] + offsetZ
                        - palletGridCellSize * 0.5 * (dirZ + perpZ)
                    place.rotX = target[4] or basePlace.rotX
                    place.rotY = target[5] or basePlace.rotY
                    place.rotZ = target[6] or basePlace.rotZ
                    place.dirX = dirX
                    place.dirY = target[8] or basePlace.dirY or 0
                    place.dirZ = dirZ
                    place.dirPerpX = perpX
                    place.dirPerpY = target[11] or basePlace.dirPerpY or 0
                    place.dirPerpZ = perpZ
                    place.width = palletGridCellSize
                    place.length = palletGridCellSize
                    if place.x ~= nil then place.x = place.startX end
                    if place.y ~= nil then place.y = place.startY end
                    if place.z ~= nil then place.z = place.startZ end
                    places[#places + 1] = place
                end
            end
        end
    end

    return places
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

        local mission = g_currentMission
        local basePlace = mission ~= nil and mission.storeSpawnPlaces ~= nil
            and mission.storeSpawnPlaces[1] or nil
        local deliveryPlaces = createPalletGrid(basePlace, target)
        if deliveryPlaces == nil then
            return false, "не удалось построить квадратную область спавна паллет"
        end

        local originalFillTypeLists = spawner.fillTypeToSpawnPlaces
        local deliveryFillTypeLists = {}
        local fillTypeCount = 0
        for fillType in pairs(originalFillTypeLists or {}) do
            deliveryFillTypeLists[fillType] = deliveryPlaces
            fillTypeCount = fillTypeCount + 1
        end

        savedPalletSpawnAreas[spawner] = {
            spawnPlaces = spawner.spawnPlaces,
            fillTypeToSpawnPlaces = originalFillTypeLists
        }
        spawner.spawnPlaces = deliveryPlaces
        if originalFillTypeLists ~= nil then
            spawner.fillTypeToSpawnPlaces = deliveryFillTypeLists
        end

        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
        activeKind = kind
        print(string.format(
            "[FarmShopPhone][Placement] Native pallet grid redirected: grid=%dx%d cell=%.1fm fillTypes=%d center=(%.1f, %.1f, %.1f)",
            palletGridSize, palletGridSize, palletGridCellSize, fillTypeCount,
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
