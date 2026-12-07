--[=[
Файл: FarmShopPhoneFixHB.lua
Назначение: программные нормы упаковки для паллетных станций карты HofBergmann.
Подсистема: точка продажи (PalletSpawner). Placement применяет нормы на время
доставки и возвращает исходные привязки через restore().
Игровые структуры: spawner.fillTypeIdToPallet (fillTypeId -> запись объекта
с полями filename/size), g_fillTypeManager:getFillTypeByName.
Нормы действуют только на объектах HofBergmann: подмена выполняется лишь когда
исходный путь объекта содержит папку продукта этой карты. На других картах и
станциях чужие объекты не затрагиваются. Файлы карты не изменяются.
]=]

FarmShopPhoneFixHB = {}

local savedNormEntries = {}

-- Нормы упаковки по fillType: папка продукта HofBergmann, файл объекта, размер.
local PACKAGING_NORMS = {
    FISHFEED = { folder = "fishFood/", filename = "objects/pallets/fishFood/fishFood.xml", size = { width = 0.4, length = 0.4, height = 0.53 } },
    PIGLETFOOD = { folder = "pigletFoodSack/", filename = "objects/pallets/pigletFoodSack/pigletFoodSack.xml", size = { width = 0.782, length = 0.482, height = 0.134 } },
    MILKPOWDER = { folder = "milkPowderSack/", filename = "objects/pallets/milkPowderSack/milkPowderSack.xml", size = { width = 0.782, length = 0.482, height = 0.134 } },
    DOGFOOD = { folder = "dogFood/", filename = "objects/pallets/dogFood/dogFood.xml", size = { width = 0.782, length = 0.482, height = 0.134 } },
    CATFOOD = { folder = "catFoodPallet/", filename = "objects/pallets/catFoodPallet/catFoodPallet.xml", size = { width = 0.6, length = 0.41, height = 0.15 } },
}

-- Применяет нормы упаковки к спавнеру точки продажи на время доставки:
-- для fillType из PACKAGING_NORMS подменяет запись fillTypeIdToPallet на копию
-- с нужным файлом объекта и размером. Исходные записи сохраняются для restore().
-- Возвращает число применённых норм.
function FarmShopPhoneFixHB.apply(spawner)
    if spawner == nil or type(spawner.fillTypeIdToPallet) ~= "table"
            or g_fillTypeManager == nil or g_fillTypeManager.getFillTypeByName == nil then
        return 0
    end
    local applied = 0
    for fillTypeName, norm in pairs(PACKAGING_NORMS) do
        local fillTypeId = g_fillTypeManager:getFillTypeByName(fillTypeName)
        local original = fillTypeId ~= nil and spawner.fillTypeIdToPallet[fillTypeId] or nil
        local originalFilename = type(original) == "table" and original.filename or nil
        -- Только объекты HofBergmann (папка продукта в исходном пути):
        -- на других картах/станциях чужие объекты не трогаем.
        if type(original) == "table"
                and type(originalFilename) == "string"
                and string.find(originalFilename, norm.folder, 1, true) ~= nil
                and originalFilename ~= norm.filename then
            local entry = {}
            for field, value in pairs(original) do
                entry[field] = value
            end
            entry.filename = norm.filename
            entry.size = { width = norm.size.width, length = norm.size.length, height = norm.size.height }
            savedNormEntries[spawner] = savedNormEntries[spawner] or {}
            if savedNormEntries[spawner][fillTypeId] == nil then
                savedNormEntries[spawner][fillTypeId] = original
            end
            spawner.fillTypeIdToPallet[fillTypeId] = entry
            applied = applied + 1
            print(string.format(
                "[FarmShopPhone][Placement] Packaging norm: %s -> %s (was %s)",
                fillTypeName, norm.filename, tostring(originalFilename)))
        end
    end
    return applied
end

-- Восстанавливает исходные привязки упаковки всех затронутых спавнеров.
function FarmShopPhoneFixHB.restore()
    local count = 0
    for spawner, saved in pairs(savedNormEntries) do
        if type(spawner.fillTypeIdToPallet) == "table" then
            for fillTypeId, original in pairs(saved) do
                spawner.fillTypeIdToPallet[fillTypeId] = original
                count = count + 1
            end
        end
    end
    savedNormEntries = {}
    if count > 0 then
        print(string.format("[FarmShopPhone][Placement] Restored packaging norms: %d", count))
    end
    return true
end
