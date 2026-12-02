-- FarmShopPhonePlacement.lua — единый модуль временной подмены мест спавна.
--
-- Правила модуля:
--  1. Все списки спавна восстанавливаются из одних и тех же снимков.
--  2. Повторное применение всегда начинается с полного восстановления.
--  3. Ошибка размещения НЕ блокирует открытие магазина: вызывающий код решает сам
--     сам, что делать. Модуль никогда не вызывает abortOrder.
--  4. Кольцо строится только через FarmShopPhone:buildRingSpawnPlaces.

FarmShopPhonePlacement = {}

local listBackups = {}
local active = false
local activeKind = nil

local function tableContains(list, value)
    for i = 1, #list do
        if list[i] == value then
            return true
        end
    end
    return false
end

local function clearList(list)
    for i = #list, 1, -1 do
        list[i] = nil
    end
end

local function captureList(list)
    if list == nil or listBackups[list] ~= nil then
        return
    end
    local original = {}
    for i = 1, #list do
        original[i] = list[i]
    end
    listBackups[list] = original
end

local function replaceList(list, ringPlaces)
    captureList(list)
    clearList(list)
    for i = 1, #ringPlaces do
        list[i] = ringPlaces[i]
    end
end

local function restoreList(list, original)
    clearList(list)
    for i = 1, #original do
        list[i] = original[i]
    end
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
        FarmShopPhone.deliveryOriginNode =
            createTransformGroup("FarmShopPhoneDeliveryOrigin")
        link(FarmShopPhone.deliveryOriginNode, getRootNode())
        setTranslation(FarmShopPhone.deliveryOriginNode, 0, 0, 0)
        setRotation(FarmShopPhone.deliveryOriginNode, 0, 0, 0)
    end)
    return ok and FarmShopPhone.deliveryOriginNode ~= nil
end

local function isValidPlaceable(placeable, kind)
    if placeable == nil then
        return false
    end
    if kind == "palletBuying" and placeable.spec_palletBuyingStation == nil then
        return false
    end
    if kind == "vehicleBuying" and placeable.spec_vehicleBuyingStation == nil then
        return false
    end
    local root = placeable.rootNode
    if root ~= nil and entityExists ~= nil and not entityExists(root) then
        return false
    end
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
    -- Сбрасываем реестр подменённых спавнеров
    if FarmShopPhone ~= nil then
        FarmShopPhone.patchedSpawners = {}
    end
    if count > 0 then
        print("[FarmShopPhone][Placement] Restored " .. tostring(count) .. " spawn list(s).")
    end
    return true
end

function FarmShopPhonePlacement.isActive()
    return active
end

function FarmShopPhonePlacement.getKind()
    return activeKind
end

--- Применяет план размещения (с поддержкой слоёв/ярусов).
--- @param store table
--- @param target table
--- @param plan table|nil — план с points={x,y,z,dx,dz,...}, если nil — строит только кольцо
--- @return boolean ok, string|nil reason
function FarmShopPhonePlacement.apply(store, target, plan)
    -- Повторное применение всегда начинается с чистого состояния.
    FarmShopPhonePlacement.restore()

    if target == nil then
        return false, "нет точки доставки"
    end
    if not ensureOriginNode() then
        return false, "не удалось создать нейтральный узел спавна"
    end
    if FarmShopPhone == nil or FarmShopPhone.buildRingSpawnPlaces == nil then
        return false, "построитель кольца недоступен"
    end

    local lists = {}
    local kind = store ~= nil and store.kind or nil

    if kind == "palletBuying" then
        local placeable = store.placeable
        if not isValidPlaceable(placeable, kind) then
            return false, "паллетная станция недоступна"
        end
        local spawner = placeable.spec_palletBuyingStation.palletSpawner
        if spawner == nil then
            return false, "у станции нет PalletSpawner"
        end
        if spawner.spawnPlaces ~= nil then
            lists[#lists + 1] = spawner.spawnPlaces
        end
        for _, list in pairs(spawner.fillTypeToSpawnPlaces or {}) do
            if list ~= nil and not tableContains(lists, list) then
                lists[#lists + 1] = list
            end
        end
        -- Регистрируем спавнер для отслеживания неудач размещения
        FarmShopPhone.patchedSpawners = FarmShopPhone.patchedSpawners or {}
        FarmShopPhone.patchedSpawners[spawner] = true
    else
        local mission = g_currentMission
        local list = mission ~= nil and mission.storeSpawnPlaces or nil
        if list ~= nil then
            lists[1] = list
        end
    end

    if #lists == 0 then
        return false, "нет списков спавна"
    end

    local base = nil
    for _, list in ipairs(lists) do
        if #list > 0 and list[1] ~= nil then
            base = list[1]
            break
        end
    end
    if base == nil then
        return false, "списки спавна пусты"
    end

    local ringPlaces = {}
    if plan ~= nil and plan.points ~= nil and #plan.points > 0 then
        -- Используем точки из плана (уже с учётом слоёв/ярусов).
        for _, point in ipairs(plan.points) do
            local place = cloneSpawnPlace(base)
            place.startNode = FarmShopPhone.deliveryOriginNode
            place.startX = point.x
            place.startY = point.y
            place.startZ = point.z
            place.dirX, place.dirY, place.dirZ = point.dx, 0, point.dz
            place.dirPerpX, place.dirPerpY, place.dirPerpZ = -point.dz, 0, point.dx
            if point.rotX ~= nil then
                place.rotX, place.rotY, place.rotZ = point.rotX, point.rotY, point.rotZ
            end
            table.insert(ringPlaces, place)
        end
        print(string.format("[FarmShopPhone][Placement] Plan points used: %d (layers included)", #plan.points))
    else
        -- Фолбэк: строим только наземное кольцо.
        ringPlaces = FarmShopPhone:buildRingSpawnPlaces(base, target, 42)
        if #ringPlaces == 0 then
            return false, "кольцо не построено"
        end
    end

    for _, list in ipairs(lists) do
        replaceList(list, ringPlaces)
    end

    active = true
    activeKind = kind
    print(string.format("[FarmShopPhone][Placement] Applied %d ring point(s) for kind=%s at X=%.1f Z=%.1f",
        #ringPlaces, tostring(kind), target[1], target[3]))
    if #ringPlaces >= 3 then
        print(string.format("[FarmShopPhone][Placement] Ring sample: (%.1f,%.1f,%.1f) (%.1f,%.1f,%.1f) (%.1f,%.1f,%.1f)",
            ringPlaces[1].startX, ringPlaces[1].startY, ringPlaces[1].startZ,
            ringPlaces[2].startX, ringPlaces[2].startY, ringPlaces[2].startZ,
            ringPlaces[3].startX, ringPlaces[3].startY, ringPlaces[3].startZ))
    end
    return true, nil
end
