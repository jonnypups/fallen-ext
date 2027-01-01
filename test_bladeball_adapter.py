from pathlib import Path
from lupa import LuaRuntime

repo = Path(__file__).resolve().parent
lua = LuaRuntime(unpack_returned_tuples=True)
lua.execute('''
local vector = {}
vector.__index = function(t, key)
    if key == "Magnitude" then return math.sqrt(t.X^2+t.Y^2+t.Z^2) end
    return vector[key]
end
function vec(x,y,z) return setmetatable({X=x,Y=y,Z=z}, vector) end
vector.__sub=function(a,b) return vec(a.X-b.X,a.Y-b.Y,a.Z-b.Z) end
vector.__div=function(a,b) return vec(a.X/b,a.Y/b,a.Z/b) end
root = { Position=vec(0,0,0), AssemblyLinearVelocity=vec(0,0,0), IsA=function(_, c) return c=="BasePart" end }
humanoid={Health=100}
character={FindFirstChildOfClass=function() return humanoid end, FindFirstChild=function() return root end}
player={Name="Tester",Character=character}
ball={Position=vec(20,0,0), AssemblyLinearVelocity=vec(-100,0,0), target="Tester", realBall=true}
function ball:IsA(c) return c=="BasePart" end
function ball:GetAttribute(k) return self[k] end
function ball:FindFirstChild() return self.zoomies end
disconnects=0
function ball:GetAttributeChangedSignal()
    return {Connect=function(_,fn) targetChanged=fn; return {Disconnect=function() disconnects=disconnects+1 end} end}
end
balls={ball}
folder={GetChildren=function() return balls end}
workspace={FindFirstChild=function() return folder end}
input={GetFocusedTextBox=function() return typing and {} or nil end}
keys={}
virtual={SendKeyEvent=function(_,down)
    if rejectInput then error("permission denied") end
    keys[#keys+1]=down
end}
task={cancel=function(t) t.cancelled=true end, delay=function(_,fn) delayed={fn=fn}; return delayed end}
Enum={KeyCode={F="F"}}
game={GameId=4777817887,PlaceId=13772394625, GetService=function(_,name)
    return ({Players={LocalPlayer=player}, Workspace=workspace, UserInputService=input, VirtualInputManager=virtual})[name]
end}
functions={BindAdapter=function(_,a) adapter=a end}
env={MaDjugaHook={BladeBall={Functions=functions}}}
function getgenv() return env end
''')
lua.execute((repo / 'MaDjugaHook-BladeBall-Adapter.lua').read_text(encoding='utf-8'))
lua.execute('''
assert(adapter and adapter.SupportsGame())
game.GameId=1; game.PlaceId=1; assert(not adapter.SupportsGame())
game.GameId=4777817887; assert(adapter.SupportsGame()); game.PlaceId=13772394625
local s=adapter.Read(10); assert(s and s.TargetIsLocal and s.X==20 and s.VX==-100)
local first=s.Attack
targetChanged(); s=adapter.Read(10.01); assert(s.Attack~=first)
assert(adapter.Parry(s)); assert(#keys==1 and keys[1]==true)
delayed.fn(); assert(#keys==2 and keys[2]==false)
assert(adapter.Parry(s)); adapter.Release(); assert(keys[#keys]==false and delayed.cancelled)
s=adapter.Read(10.02); assert(s.Attack~=first)
typing=true; assert(adapter.Read(10.03).Ready==false); assert(adapter.Parry(s)==false); typing=false
ball.realBall=false; assert(adapter.Read(10.04)==nil); ball.realBall=true
ball.target="Other"; assert(adapter.Read(10.05)==nil); ball.target="Tester"
balls={ball,ball}; assert(adapter.Read(10.06)==nil); balls={ball}
humanoid.Health=0; assert(adapter.Read(10.07)==nil); humanoid.Health=100
folder=nil; assert(adapter.Read(10.08)==nil); folder={GetChildren=function() return balls end}
ball.AssemblyLinearVelocity=vec(0,0,0); ball.Position=vec(20,0,0)
adapter.Read(11); ball.Position=vec(19,0,0)
assert(math.abs(adapter.Read(11.01).VX+100)<0.001)
ball.zoomies={IsA=function(_,c) return c=="LinearVelocity" end,VectorVelocity=vec(-300,0,0)}
assert(adapter.Read(11.02).VX==-300)
rejectInput=true; assert(adapter.Parry(adapter.Read(11.03))==false)
assert(adapter.GetStatus():find("F"))
adapter.Release()
''')
main = (repo / 'MaDjugaHook.lua').read_text(encoding='utf-8')
# Run the actual registration blocks with fake loaders/widgets in both experiences.
load_start = main.index('local IsBladeBall =')
load_end = main.index('LoadModule("Misc"', load_start)
ui_start = main.index('if IsBladeBall and BladeBall then')
ui_end = main.index('local FunctionsTab', ui_start)
for game_id, place_id, expected in [(1, 1, 0), (4777817887, 123, 1), (1, 13772394625, 1)]:
    check = LuaRuntime()
    check.execute('''
    loaded, tabs=0,0
    function LoadModule() loaded=loaded+1 end
    widget={Set=function() end}
    section={AddLabel=function() end, AddToggle=function() return widget end,
        AddSlider=function() return widget end,AddButton=function() end}
    MainFrame={CreateTab=function(_,data) assert(data.Name=="Blade Ball"); tabs=tabs+1
        return {CreateSection=function() return section end} end}
    BladeBall={Settings={},Functions={}}
    ''')
    check.globals().game = check.table_from({'GameId':game_id, 'PlaceId':place_id})
    check.execute(main[load_start:load_end] + main[ui_start:ui_end])
    assert check.globals().tabs == expected
    assert check.globals().loaded == expected * 2
print('PASS: adapter schema, velocity, target epochs, chat pause, lifecycle, input failures; tab/module isolation in three game-ID cases')
