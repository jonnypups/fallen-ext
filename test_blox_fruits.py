"""Controller/integration tests with fake Roblox instances; no live game execution."""
from pathlib import Path
import os
import re
import subprocess
import tempfile
from lupa import LuaRuntime

REPO = Path(__file__).resolve().parent
lua = LuaRuntime(unpack_returned_tuples=True)
lua.execute('''
clock=0
os.clock=function() return clock end
function signal()
    local s={handlers={}}
    function s:Connect(fn)
        local c={Connected=true}
        function c:Disconnect() self.Connected=false end
        self.handlers[#self.handlers+1]={fn=fn,c=c}
        return c
    end
    function s:Fire(...)
        for _,h in ipairs(self.handlers) do if h.c.Connected then h.fn(...) end end
    end
    return s
end
local vm={}
vm.__index=function(t,k)
    if k=="Magnitude" then return math.sqrt(t.X^2+t.Y^2+t.Z^2) end
    if k=="Unit" then local m=math.sqrt(t.X^2+t.Y^2+t.Z^2); return vec(t.X/m,t.Y/m,t.Z/m) end
end
function vec(x,y,z) return setmetatable({X=x,Y=y,Z=z},vm) end
vm.__add=function(a,b) return vec(a.X+b.X,a.Y+b.Y,a.Z+b.Z) end
vm.__sub=function(a,b) return vec(a.X-b.X,a.Y-b.Y,a.Z-b.Z) end
vm.__mul=function(a,b) return vec(a.X*b,a.Y*b,a.Z*b) end
Vector3={new=vec,zero=vec(0,0,0)}
UDim2={fromOffset=function() return {} end,fromScale=function() return {} end}
Color3={fromRGB=function() return {} end}
Enum={Font={Code="Code"},ActuatorRelativeTo={World="World"},VelocityConstraintMode={Vector="Vector"}}
math.clamp=function(x,lo,hi) return math.max(lo,math.min(hi,x)) end
local methods={}
local instanceMT={
    __index=function(t,k) if k=="Parent" then return rawget(t,"_parent") end return methods[k] end,
    __newindex=function(t,k,v)
        if k~="Parent" then rawset(t,k,v); return end
        local old=rawget(t,"_parent")
        if old then for i,x in ipairs(old.children) do if x==t then table.remove(old.children,i); break end end end
        rawset(t,"_parent",v)
        if v then v.children[#v.children+1]=t end
    end
}
function new(class,name,parent)
    local t=setmetatable({ClassName=class,Name=name or class,children={},_instance=true},instanceMT)
    if class=="Part" then t.Position=vec(0,0,0); t.AssemblyLinearVelocity=Vector3.zero; t.Anchored=false end
    if class=="Humanoid" then t.Health=100; t.Sit=false end
    t.Parent=parent
    return t
end
function methods:IsA(c) return self.ClassName==c or c=="Instance" or (c=="BasePart" and self.ClassName=="Part") end
function methods:GetChildren() local c={}; for i,x in ipairs(self.children) do c[i]=x end; return c end
function methods:GetDescendants()
    local out={}
    local function walk(t) for _,v in ipairs(t.children) do out[#out+1]=v; walk(v) end end
    walk(self); return out
end
function methods:FindFirstChild(name) for _,v in ipairs(self.children) do if v.Name==name then return v end end end
function methods:FindFirstChildOfClass(class) for _,v in ipairs(self.children) do if v:IsA(class) then return v end end end
function methods:IsDescendantOf(parent)
    local p=self.Parent
    while p do if p==parent then return true end p=p.Parent end
    return false
end
function methods:Destroy() self.Destroyed=true; self.Parent=nil; local children=self:GetChildren(); for _,v in ipairs(children) do v:Destroy() end end
function typeof(t) return type(t)=="table" and t._instance and "Instance" or type(t) end
Instance={new=function(class) return new(class) end}
world=new("Workspace")
world.DescendantAdded=signal(); world.DescendantRemoving=signal()
storage=new("ReplicatedStorage")
modules=new("Folder","Modules",storage); net=new("Folder","Net",modules)
modern=new("RemoteEvent","RE/RegisterHit",net)
legacy=new("RemoteEvent","RigControllerEvent",storage)
enemies=new("Folder","Enemies",world)
function character(name,position,parent)
    local c=new("Model",name,parent); new("Humanoid","Humanoid",c)
    local p=new("Part","HumanoidRootPart",c); p.Position=position
    return c,p
end
player=new("Player","Local"); player.Character,body=character("Local",vec(0,0,0),world)
backpack=new("Backpack","Backpack",player); new("PlayerGui","PlayerGui",player)
weapon=new("Tool","Katana",player.Character); weapon.ToolTip="Sword"
npcA,npcAPart=character("Near NPC",vec(10,0,0),enemies)
npcB,npcBPart=character("Edge NPC",vec(20,0,0),enemies)
dead=character("Dead NPC",vec(2,0,0),enemies); dead:FindFirstChildOfClass("Humanoid").Health=0
far=character("Far NPC",vec(200,0,0),enemies)
protected=character("ForceField NPC",vec(5,0,0),enemies); new("ForceField","ForceField",protected)
other=new("Player","Other"); other.Character,otherBody=character("Other",vec(15,0,0),world)
absent=new("Player","Respawning")
players={LocalPlayer=player,GetPlayers=function() return {player,other,absent} end}
run={Heartbeat=signal()}
input={GetFocusedTextBox=function() return typing and {} or nil end}
services={Players=players,Workspace=world,RunService=run,ReplicatedStorage=storage,UserInputService=input}
game={GameId=994732206,GetService=function(_,k) return services[k] end}
env={MaDjugaHook={Misc={Settings={FlyEnabled=false}},Aimbot={Functions={HasRemoteHook=function() return hookAvailable~=false end}}}}
function getgenv() return env end
function fruit(name,position,parent)
    local t=new("Tool",name,parent or world); t.ToolTip="Blox Fruit"
    local h=new("Part","Handle",t); h.Position=position
    return t,h
end
drop,handle=fruit("Rocket Fruit",vec(30,0,0))
held=fruit("Equipped Fruit",vec(1,0,0),player.Character)
stored=fruit("Backpack Fruit",vec(1,0,0),backpack)
function advance(dt) clock=clock+dt; run.Heartbeat:Fire(dt) end
''')
source = (REPO / 'MaDjugaHook-BloxFruits.lua').read_text(encoding='utf-8')
lua.execute(source)
lua.execute('''
state=env.MaDjugaHook.BloxFruits; f=state.Functions
assert(state and not state.Settings.SearchEnabled and not state.Settings.CollectEnabled and not state.Settings.AuraEnabled)
assert(f:IsFruit(drop)==handle and f:IsFruit(held)==nil and f:IsFruit(stored)==nil)
state.Settings.SearchEnabled=true; f:SyncState(); advance(0.3)
assert(#f:GetFruits(body.Position,clock)==1)
assert(player:FindFirstChildOfClass("PlayerGui"):FindFirstChild("MaDjugaHook_BloxFruits"))
newDrop,newHandle=fruit("Smoke Fruit",vec(100,0,0)); world.DescendantAdded:Fire(newDrop); advance(0.3)
assert(#f:GetFruits(body.Position,clock)==2)
newDrop.Parent=backpack; world.DescendantRemoving:Fire(newDrop); advance(0.3)
assert(#f:GetFruits(body.Position,clock)==1)
state.Settings.CollectEnabled=true; state.Settings.FlightSpeed=50; f:SyncState(); advance(0.02)
local flight=body:FindFirstChild("MaDjugaHook_FruitFlight")
assert(flight and flight.VectorVelocity.Magnitude<=50.001)
state.Settings.FlightSpeed=20; advance(0.02)
assert(flight.VectorVelocity.Magnitude<=20.001)
player.Character:FindFirstChildOfClass("Humanoid").Health=0; advance(0.1)
assert(not body:FindFirstChild("MaDjugaHook_FruitFlight"))
player.Character:FindFirstChildOfClass("Humanoid").Health=100; advance(0.1)
assert(body:FindFirstChild("MaDjugaHook_FruitFlight"))
state.Settings.FlightSpeed=250
for i=1,300 do
    advance(0.02)
    local movement=body:FindFirstChild("MaDjugaHook_FruitFlight")
    if movement then body.Position=body.Position+movement.VectorVelocity*0.02 end
    if (handle.Position-body.Position).Magnitude<=2 then break end
end
assert((handle.Position-body.Position).Magnitude<=3)
drop.Parent=backpack; world.DescendantRemoving:Fire(drop); advance(0.1)
assert(not body:FindFirstChild("MaDjugaHook_FruitFlight"))
drop.Parent=world; world.DescendantAdded:Fire(drop); advance(0.1)
assert(body:FindFirstChild("MaDjugaHook_FruitFlight"))
typing=true; advance(0.1); assert(not body:FindFirstChild("MaDjugaHook_FruitFlight")); typing=false
env.MaDjugaHook.Misc.Settings.FlyEnabled=true; advance(0.1); assert(not body:FindFirstChild("MaDjugaHook_FruitFlight"))
env.MaDjugaHook.Misc.Settings.FlyEnabled=false
advance(0.1)
advance(9) -- no physical progress: blocked route must be abandoned
assert(not body:FindFirstChild("MaDjugaHook_FruitFlight"))
state.Settings.SearchEnabled=false; state.Settings.CollectEnabled=false; f:SyncState()
assert(not body:FindFirstChild("MaDjugaHook_FruitFlight"))
assert(not player:FindFirstChildOfClass("PlayerGui"):FindFirstChild("MaDjugaHook_BloxFruits"))
for _,h in ipairs(run.Heartbeat.handlers) do assert(not h.c.Connected) end
body.Position=vec(0,0,0)
assert(#f:GetTargets(body.Position)==3) -- two NPCs and one player; dead/far/self/protected excluded
state.Settings.AffectNPCs=false; assert(#f:GetTargets(body.Position)==1)
state.Settings.AffectNPCs=true; state.Settings.AffectPlayers=false; assert(#f:GetTargets(body.Position)==2)
state.Settings.AffectPlayers=true
hookAvailable=false; assert(f:SetAura(true)==false and not state.Settings.AuraEnabled)
hookAvailable=true; assert(f:SetAura(true))
modern.Parent=nil; legacy.Parent=nil
assert(f:SetAura(true)==false and not state.Settings.AuraEnabled)
modern.Parent=net; legacy.Parent=storage; assert(f:SetAura(true))
opaque={token="unchanged"}
args=table.pack(npcAPart,{{npcB,npcBPart}},opaque,nil,"tail")
local expanded=f:ExpandHit(modern,"FireServer",args)
assert(expanded and expanded.n==5 and expanded[3]==opaque and expanded[4]==nil and expanded[5]=="tail")
assert(#args[2]==1 and #expanded[2]==2 and expanded[2][2][1]==other.Character)
local diagnostic=f:GetAuraStatus()
assert(diagnostic:find("Combat")==nil and diagnostic:find("Katana") and diagnostic:find("20"))
assert(diagnostic:find("исходных: 2") and diagnostic:find("добавлено: 1"))
state.Settings.AuraRadius=1
local outside=f:ExpandHit(modern,"FireServer",table.pack(npcAPart,{}))
assert(#outside[2]==0 and f:GetAuraStatus():find("целей в нём: 0") and f:GetAuraStatus():find("добавлено: 0"))
state.Settings.AuraRadius=20
assert(f:GetAuraStatus():find("При последнем запросе: радиус 1;") and f:GetAuraStatus():find("Радиус: 20;"))
assert(f:ExpandHit(new("RemoteEvent","RE/RegisterHit"),"FireServer",args)==nil)
assert(f:ExpandHit(modern,"InvokeServer",args)==nil)
assert(f:ExpandHit(modern,"FireServer",table.pack(npcAPart,{"unsupported"}))==nil)
assert(f:GetAuraStatus():find("Запросов: 3; распознано: 2"))
local old=f:ExpandHit(legacy,"FireServer",table.pack("hit",{npcAPart},3,"unchanged"))
assert(old and #old[2]==3 and old[3]==3 and old[4]=="unchanged")
weapon.ToolTip="Gun"; assert(f:ExpandHit(modern,"FireServer",args)==nil); weapon.ToolTip="Sword"
saved=f:GetSavedSettings(); assert(saved.CollectEnabled==nil and saved.SearchEnabled==nil and saved.AuraEnabled==nil)
f:ApplySettings({FlightSpeed=0/0,AuraRadius=math.huge,AffectPlayers=false,CollectEnabled=true})
assert(state.Settings.FlightSpeed==60 and state.Settings.AuraRadius==20 and not state.Settings.AffectPlayers and not state.Settings.CollectEnabled)
f:ResetSettings(); assert(not state.Settings.AuraEnabled and state.Settings.AffectPlayers)
''')
print('PASS: dropped-fruit filtering, streaming add/remove, markers, route, speed changes, collection cleanup, typing/manual-fly pause, NPC/player filters, hit schemas, settings')

# Exercise the exact Aimbot wrapper, with the original call replaced by a recording function.
aim = (REPO / 'MaDjugaHook-Aimbot.lua').read_text(encoding='utf-8')
start = aim.index('\tlocal Hook = function(Self, ...)')
end = aim.index('\n\tif type(newcclosure)', start)
lua.execute('''
getnamecallmethod=function() return "FireServer" end
local original=function(remote,...) recorded=table.pack(...); forwarded=(forwarded or 0)+1; return "a","b" end
function makeHook(SilentHookOriginal,Environment)
''' + aim[start:end] + '\nreturn Hook\nend\nhook=makeHook(original,{})')
lua.execute('''
f:SetAura(true)
local a,b=hook(modern,table.unpack(args,1,args.n))
assert(a=="a" and b=="b" and forwarded==1 and #recorded[2]==2 and recorded[3]==opaque and recorded.n==5)
f:SetAura(false); hook(modern,table.unpack(args,1,args.n)); assert(forwarded==2 and #recorded[2]==1)
f:SetAura(true)
local old=f.ExpandHit; f.ExpandHit=function() error("adapter failed") end
hook(modern,table.unpack(args,1,args.n)); assert(forwarded==3 and #recorded[2]==1); f.ExpandHit=old
state.Settings.SearchEnabled=true; f:SyncState(); advance(0.1)
f:Exit(); assert(env.MaDjugaHook.BloxFruits==nil and f:SetAura(true)==false)
for _,h in ipairs(run.Heartbeat.handlers) do assert(not h.c.Connected) end
''')
print('PASS: real hit-wrapper forwards once, preserves trailing arguments/return values, passes original through on disabled/error; unload disconnects')

main = (REPO / 'MaDjugaHook.lua').read_text(encoding='utf-8')
for key, path in [('Aimbot','MaDjugaHook-Aimbot.lua'), ('Configs','MaDjugaHook-Configs.lua'), ('BloxFruits','MaDjugaHook-BloxFruits.lua')]:
    embedded = re.search(r'MaDjugaHookModules\.' + key + r' = \[===\[\n(.*?)\n\]===\]', main, re.S).group(1)
    assert embedded.rstrip() == (REPO/path).read_text(encoding='utf-8').rstrip(), key
ui = re.search(r'local MainSource = \[===\[(.*?)\]===\]', main, re.S).group(1)
with tempfile.TemporaryDirectory() as temp:
    ui_path = Path(temp)/'main-ui.luau'
    ui_path.write_text(ui, encoding='utf-8')
    compiler = os.environ.get('LUAU_COMPILE', 'luau-compile.exe')
    for path in [REPO/'MaDjugaHook.lua',REPO/'MaDjugaHook-BloxFruits.lua',REPO/'MaDjugaHook-Aimbot.lua',REPO/'MaDjugaHook-Configs.lua',ui_path]:
        result = subprocess.run([compiler, str(path), '--null'],capture_output=True,text=True)
        assert result.returncode==0,(path,result.stderr)
        print('PASS: Luau compile:',path.name)
tab_start=ui.index('local BloxFruitsMain\n')
tab_end=ui.index('local VisualsTab',tab_start)
for supported in [False,True]:
    test=LuaRuntime()
    test.execute('tabs={}; MainFrame={CreateTab=function(_,t) tabs[#tabs+1]=t.Name; return {} end}')
    test.globals().IsBloxFruits=supported
    test.execute(ui[tab_start:tab_end])
    assert test.globals().tabs[1]==('Main' if supported else 'Аим')
assert 'if AimbotTab then BuildAimControls() end' in ui
isolated=LuaRuntime()
isolated.execute('game={GameId=1}; env={MaDjugaHook={}}; function getgenv() return env end')
isolated.execute(source)
assert isolated.globals().env.MaDjugaHook.BloxFruits is None
assert not re.search(r'blade.?ball',main,re.I)
print('PASS: embedded sources match, Main replaces aim only in Blox Fruits, module does nothing outside its universe, no Blade Ball integration')
