-- FarmShopPhonePlacement.lua -- модуль подмены мест спавна для доставки FS25 Farm Shop Phone.
-- Подход storeDeliveries: подмена storeSpawnPlaces[1] / palletSpawner.spawnPlaces на точку доставки.
-- Игра сама размещает паллеты/технику в этой точке (учитывает коллизии, вертикальную укладку, постройки).

FarmShopPhonePlacement = {}

local listBackups = {}
local active = false
local activeKind = nil

local function tableContains(list, value)
    for i = 1, #list do
        if list[i] == value then return true end
    end
    return false
end

local function clearList(list)
    for i = #list, 1, -1 do list[i] = nil end
end

local function captureList(list)
    if list == nil or listBackups[list] ~= nil then return end
    local original = {}
    for i = 1, #list do original[i] = list[i] end
    listBackups[list] = original
end

local function replaceList(list, places)
    captureList(list)
    clearList(list)
    for i = 1, #places do list[i] = places[i] end
end

local function restoreList(list, original)
    clearList(list)
    for i = 1, #original do list[i] = original[i] end
end

local function ensureOriginNode()
    if FarmShopPhone.deliveryOriginNode ~= nil
        and (isAlive == nil or isAlive(FarmShopPhone.deliveryOriginNode)) then
        return true
    end
    if createTransformGroup == nil or getRootNode == nil or setTranslation == nil or setRotation == nil then
        return false
    end
    local ok = pcall(function()
        FarmShopPhone.deliveryOriginNode = createTransformGroup("FarmShopPhoneDeliveryOrigin")
        link(FarmShopPhone.deliveryOriginNode, getRootNode())
        setTranslation(FarmShopPhone.deliveryOriginNode, 0, 0, 0)
        setRotation(FarmShopPhone.deliveryOriginNode, 0, 0, 0)
    end)
    return ok and FarmShopPhone.deliveryOriginNode ~= nil
end

local function isValidPlaceable(placeable, kind)
    if placeable == nil then return false end
    if kind == "palletBuying" and placeable.spec_palletBuyingStation == nil then return false end
    if kind == "vehicleBuying" and placeable.spec_vehicleBuyingStation == nil then return false end
    local root = placeable.rootNode
    if root ~= nil and entityExists ~= nil and not entityExists(root) then return false end
    return true
end

--- Восстанавливает ВСЕ списки, изменённые модулем. Идемпотентно.
function FarmShopPhonePlacement.restore()
    local count = 0
    for list, original in pairs(listBackups) do
        restoreList(list, original)
        listBackups[list] = nil
        count = count + 1
    end
    active = false
    activeKind = nil
    if FarmShopPhone ~= nil then FarmShopPhone.patchedSpawners = {} end
    if count > 0 then print("[FarmShopPhone][Placement] Restored " .. tostring(count) .. " spawn list(s).") end
    return true
end

function FarmShopPhonePlacement.isActive() return active end
function FarmShopPhonePlacement.getKind() return activeKind end

--- Применяет подмену точки спавна для доставки (подход storeDeliveries).
-- Для vehicleBuying/vehicleSelling: подменяет g_currentMission.storeSpawnPlaces[1]
-- Для palletBuying: подменяет palletSpawner.spawnPlaces и fillTypeToSpawnPlaces
--- @param store table
--- @param target table -- deliveryTarget из prepareDeliveryTarget {x,y,z, rotX,rotY,rotZ, dirX,dirY,dirZ, dirPerpX,dirPerpY,dirPerpZ}
--- @return boolean ok, string|nil reason
function FarmShopPhonePlacement.apply(store, target)
    -- Повторное применение всегда начинается с чистого состояния.
    FarmShopPhonePlacement.restore()

    if target == nil then
        return false, "нет точки доставки"
    end
    if not ensureOriginNode() then
        return false, "не удалось создать нейтральный узел спавна"
    end

    local lists = {}
    local kind = store ~= nil and store.kind or nil

    if kind == "palletBuying" then
        local placeable = store.placeable
        if not isValidPlaceable(placeable, kind) then
            return false, "паллетная станция недоступна"
        end
        local spawner = placeable.spec_palletBuyingStation.palletSpawner
        if spawner == nil then return false, "у станции нет PalletSpawner" end
        if spawner.spawnPlaces ~= nil then lists[#lists + 1] = spawner.spawnPlaces end
        for _, list in pairs(spawner.fillTypeToSpawnPlaces or {}) do
            if list ~= nil and not tableContains(lists, list) then lists[#lists + 1] = list end
        end
        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
    else
        -- vehicleBuying, vehicleSelling, иные -- используем storeSpawnPlaces[1] (как storeDeliveries)
        local mission = g_currentMission
        local list = mission ~= nil and mission.storeSpawnPlaces or nil
        if list ~= nil then lists[1] = list end
    end

    if #lists == 0 then
        return false, "нет списков спавна"
    end

    -- Берём первый элемент как шаблон для клонирования
    local base = nil
    for _, list in ipairs(lists) do
        if #list > 0 and list[1] ~= nil then base = list[1]; break end
    end
    if base == nil then return false, "списки спавна пусты" end

    -- Создаём ОДНУ точку доставки (target уже содержит мировые координаты и ориентацию)
    local place = {}
    for key, value in pairs(base) do
        if type(value) ~= "table" then place[key] = value end
    end
    place.startNode = FarmShopPhone.deliveryOriginNode
    place.startX, place.startY, place.startZ = target[1], target[2], target[3]
    place.rotX, place.rotY, place.rotZ = target[4], target[5], target[6]
    place.dirX, place.dirY, place.dirZ = target[7], target[8], target[9]
    place.dirPerpX, place.dirPerpY, place.dirPerpZ = target[10], target[11], target[12]
    -- teleport убираем -- игра сама решит, куда телепортировать
    place.teleportX, place.teleportY, place.teleportZ = nil, nil, nil

    local deliveryPlaces = { place }

    for _, list in ipairs(lists) do
        replaceList(list, deliveryPlaces)
    end

    active = true
    activeKind = kind
    print(string.format("[FarmShopPhone][Placement] Delivery override applied for kind=%s at X=%.1f Y=%.1f Z=%.1f",
        tostring(kind), target[1], target[2], target[3]))
    return true, nil
end

--- Совместимость со старым API: принимает план, но игнорирует его (storeDeliveries не нужен план).
function FarmShopPhonePlacement.applyWithPlan(store, target, plan)
    -- План больше не нужен -- игра сама укладывает паллеты/технику
    return FarmShopPhonePlacement.apply(store, target)
end
