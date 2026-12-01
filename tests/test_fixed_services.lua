-- Tests for FarmShopPhoneServices_fixed.lua
-- Run with: lua test_fixed_services.lua

local Services = dofile("I:/AgentProjects/FS25/mods/FS25_FarmShopPhone/src/FarmShopPhoneServices_fixed.lua")
local internal = Services._internal

print("=== Testing SAT/OBB Intersection ===")

-- Test 1: Two identical axis-aligned pallets touching
local a = {
    x = 0, z = 0, hw = 0.6, hl = 1.2, height = 1.0,
    dirX = 1, dirZ = 0, dirPerpX = 0, dirPerpZ = 1
}
local b = {
    x = 1.2, z = 0, hw = 0.6, hl = 1.2, height = 1.0,
    dirX = 1, dirZ = 0, dirPerpX = 0, dirPerpZ = 1
}
local intersect = internal.obbIntersects(a, b, 0)
print("Test 1 - Touching axis-aligned:", intersect and "FAIL (should be false)" or "PASS")

-- Test 2: Same but with clearance
intersect = internal.obbIntersects(a, b, 0.1)
print("Test 2 - Touching with 0.1 clearance:", intersect and "PASS" or "FAIL (should be true)")

-- Test 3: Overlapping axis-aligned
b.x = 0.5
intersect = internal.obbIntersects(a, b, 0)
print("Test 3 - Overlapping axis-aligned:", intersect and "PASS" or "FAIL")

-- Test 4: Rotated pallets (45 degrees)
local c = {
    x = 0, z = 0, hw = 0.6, hl = 1.2, height = 1.0,
    dirX = math.cos(math.pi/4), dirZ = math.sin(math.pi/4),
    dirPerpX = -math.sin(math.pi/4), dirPerpZ = math.cos(math.pi/4)
}
local d = {
    x = 1.0, z = 1.0, hw = 0.6, hl = 1.2, height = 1.0,
    dirX = math.cos(math.pi/4), dirZ = math.sin(math.pi/4),
    dirPerpX = -math.sin(math.pi/4), dirPerpZ = math.cos(math.pi/4)
}
intersect = internal.obbIntersects(c, d, 0)
print("Test 4 - Rotated 45deg near:", intersect and "PASS" or "FAIL")

-- Test 5: Far apart rotated
d.x = 5.0
d.z = 5.0
intersect = internal.obbIntersects(c, d, 0)
print("Test 5 - Far rotated:", intersect and "FAIL" or "PASS")

print("\n=== Testing Vertical Support ===")

local points = {
    { x = 10, z = 20, y = 0, height = 1.2, width = 1.2, length = 2.4 }
}
local occupied = {}

local upper = { width = 1.2, length = 2.4, height = 1.2 }
local support = internal.findVerticalSupport(10, 20, 1.2, upper, points, occupied)
print("Test 6 - Support found (same center, same size):", support and "PASS" or "FAIL")

local upper2 = { width = 1.5, length = 2.4, height = 1.2 }
support = internal.findVerticalSupport(10, 20, 1.2, upper2, points, occupied)
print("Test 7 - Support rejected (upper wider):", support == nil and "PASS" or "FAIL")

local upper3 = { width = 1.2, length = 2.4, height = 1.2 }
support = internal.findVerticalSupport(10.1, 20, 1.2, upper3, points, occupied)
print("Test 8 - Support rejected (center offset):", support == nil and "PASS" or "FAIL")

support = internal.findVerticalSupport(10, 20, 1.3, upper3, points, occupied)
print("Test 9 - Support rejected (vertical gap):", support == nil and "PASS" or "FAIL")

print("\n=== Testing getSupportedY ===")
local y = internal.getSupportedY(points[1], upper, 0.1)
print("Test 10 - Y = bottom + height + clearance:", math.abs(y - 1.3) < 0.001 and "PASS" or "FAIL (got " .. y .. ")")

print("\n=== Testing Ring Slots ===")
local player = { x = 0, y = 0, z = 0 }
local slots = internal.buildRingSlots(player, 4.5, 1, 0, 0, 1, function(x,z) return 0 end, 1.2, 0.1)
print("Test 11 - Ring slots count:", #slots, "(expected ~23 for R=4.5, width=1.2)")

local slot = slots[1]
print("Test 12 - Slot has groundY, dir, perp:", slot.groundY ~= nil and slot.dx ~= nil and slot.perpX ~= nil and "PASS" or "FAIL")

print("\n=== Testing Full Planner ===")

local ctx = {
    fulfillment = "delivery",
    player = { x = 0, y = 0, z = 0, dirX = 1, dirZ = 0, dirPerpX = 0, dirPerpZ = 1 },
    items = {
        { size = { width = 1.2, height = 1.0, length = 2.4 }, count = 10 }
    },
    occupied = {},
    clearance = 0.1,
    verticalClearance = 0.1,
    maxLayers = 3,
    maxRadius = 15,
    terrainHeightFn = function(x,z) return 0 end
}

local plan = Services.plan(ctx)
print("Test 13 - Plan points:", #plan.points, "(expected 10)")
print("Test 14 - All on layer 0:", (function()
    for _, p in ipairs(plan.points) do if p.layer ~= 0 then return false end end return true end)() and "PASS" or "FAIL")
print("Test 15 - All same ring ~4.5:", (function()
    for _, p in ipairs(plan.points) do if math.abs(p.ring - 4.5) > 0.5 then return false end end return true end)() and "PASS" or "FAIL")

-- Test with more pallets than fit in one ring
ctx.items = { { size = { width = 1.2, height = 1.0, length = 2.4 }, count = 30 } }
plan = Services.plan(ctx)
print("Test 16 - 30 pallets uses layers:", (function()
    local hasLayer1 = false
    for _, p in ipairs(plan.points) do if p.layer == 1 then hasLayer1 = true end end
    return hasLayer1
end)() and "PASS" or "FAIL")

print("\n=== All Tests Complete ===")