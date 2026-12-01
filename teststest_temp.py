import lupa
lua = lupa.LuaRuntime(unpack_returned_tuples=True)

with open('src/FarmShopPhoneServices_fixed.lua', encoding='utf-8-sig') as f:
    code = f.read()

lua.execute(code)
Services = lua.eval('FarmShopPhoneServices')

lua.execute('''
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
''')
plan = Services.plan(lua.eval('ctx'))
print('plan.mode:', plan.mode)

h = chr(35)
lua_code = "print('Length: ' .. " + h + "plan.points)"
lua_code += "; for i,p in ipairs(plan.points) do print(i .. ' x=' .. p.x .. ' y=' .. p.y .. ' z=' .. p.z .. ' layer=' .. p.layer .. ' ring=' .. p.ring) end"
lua.execute(lua_code, {plan=plan})
