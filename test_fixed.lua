dofile("src/FarmShopPhoneServices_fixed.lua")
ctx = {
    fulfillment = "delivery",
    player = {x=0,y=0,z=0,dirX=1,dirZ=0,dirPerpX=0,dirPerpZ=1},
    items = {{size={width=1.2,height=1.0,length=2.4},count=10}},
    occupied = {},
    clearance = 0.1,
    verticalClearance = 0.1,
    maxLayers = 3,
    maxRadius = 15,
    terrainHeightFn = function(x,z) return 0 end,
    layout = {}
}
plan = FarmShopPhoneServices.plan(ctx)
print("plan.mode: " .. plan.mode)
print("Length: " .. #plan.points)
for i, p in ipairs(plan.points) do
    print(i .. " x=" .. p.x .. " y=" .. p.y .. " z=" .. p.z .. " layer=" .. p.layer .. " ring=" .. p.ring)
end
