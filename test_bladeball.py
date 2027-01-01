from pathlib import Path
import re
import subprocess
import tempfile
from lupa import LuaRuntime

repo = Path(__file__).resolve().parent
source = (repo / 'MaDjugaHook-BladeBall.lua').read_text(encoding='utf-8')
lua = LuaRuntime(unpack_returned_tuples=True)
lua.execute('''
env = { MaDjugaHook = {} }
function getgenv() return env end
clock = 10
os.clock = function() return clock end
connected, disconnected, calls = 0, 0, 0
game = { GetService = function() return { Heartbeat = { Connect = function(_, fn)
    tick = fn; connected = connected + 1
    return { Disconnect = function() disconnected = disconnected + 1 end }
end } } end }
''')
lua.execute(source)
lua.execute('''
local c = env.MaDjugaHook.BladeBall
local f = c.Functions
assert(c.Settings.Enabled == false)
assert(f:SetEnabled(true) == false and connected == 0)
assert(f:BindAdapter({}) == false)
sample = { X=20, Y=0, Z=0, VX=-100, VY=0, VZ=0, Timestamp=10,
    Alive=true, TargetIsLocal=true, Ready=true, Ball="ball", Attack=1, Character="a" }
assert(f:ShouldParry(sample, 10))
sample.X=100; assert(not f:ShouldParry(sample, 10)); sample.X=20
sample.VX=100; assert(not f:ShouldParry(sample, 10)); sample.VX=-100
sample.Y=30; assert(not f:ShouldParry(sample, 10)); sample.Y=0
sample.Timestamp=9; assert(not f:ShouldParry(sample, 10)); sample.Timestamp=10
sample.Timestamp=11; assert(not f:ShouldParry(sample, 10)); sample.Timestamp=10
sample.X=0/0; assert(not f:ShouldParry(sample, 10)); sample.X=20
sample.VX=math.huge; assert(not f:ShouldParry(sample, 10)); sample.VX=-100
for _, key in ipairs({"Alive", "TargetIsLocal", "Ready"}) do
    sample[key]=false; assert(not f:ShouldParry(sample, 10)); sample[key]=true
end
c.Settings.Radius=-1; assert(not f:ShouldParry(sample, 10)); c.Settings.Radius=8
local a = { SupportsGame=function() return true end,
    Read=function(now) sample.Timestamp=now; return sample end,
    Parry=function() calls=calls+1; return true end }
assert(f:BindAdapter(a)); assert(f:SetEnabled(true)); assert(f:SetEnabled(true)); assert(connected == 1)
tick(); tick(); assert(calls == 1)
clock=11; tick(); assert(calls == 1) -- same attack remains consumed
sample.Attack=2; tick(); assert(calls == 2)
sample.Attack=3; tick(); assert(calls == 2) -- cooldown
clock=12; sample.TargetIsLocal=false; tick(); assert(calls == 2)
sample.TargetIsLocal=true; sample.Alive=false; tick(); assert(calls == 2)
sample.Alive=true; sample.Character="b"; tick(); assert(calls == 3)
f:SetEnabled(false); assert(disconnected == 1); tick(); assert(calls == 3)
assert(f:SetEnabled(true)); clock=13; tick(); assert(calls == 3)
sample.Attack=4; a.Parry=function() error("dispatch failed") end
f:BindAdapter(a); f:SetEnabled(true); tick()
assert(not c.Settings.Enabled)
a.Read=function() error("read failed") end
f:BindAdapter(a); f:SetEnabled(true); tick(); assert(not c.Settings.Enabled)
a.Read=function() f:BindAdapter(nil); return sample end
f:BindAdapter(a); f:SetEnabled(true); tick(); assert(not c.Settings.Enabled)
f:Exit(); assert(f:BindAdapter(a) == false); assert(f:SetEnabled(true) == false)
''')
print('PASS: decision, invalid input, targeting, death/respawn, cooldown, deduplication, lifecycle, errors, reentrant unbind')
main = (repo / 'MaDjugaHook.lua').read_text(encoding='utf-8')
embedded = re.search(r'MaDjugaHookModules.BladeBall = \[===\[\n(.*?)\n\]===\]', main, re.S).group(1)
assert embedded == source
compile_lua = lua.eval('function(s) local f,e=load(s); return f ~= nil,e end')
for name, text in [('outer script', main), ('Blade Ball module', source)]:
    ok, err = compile_lua(text)
    assert ok, (name, err)
    print('PASS: Lua syntax:', name)
temporary = tempfile.TemporaryDirectory()
ui_path = Path(temporary.name) / 'main-ui-check.luau'
ui_path.write_text(re.search(r'local MainSource = \[===\[(.*?)\]===\]', main, re.S).group(1), encoding='utf-8')
for path in [repo / 'MaDjugaHook.lua', repo / 'MaDjugaHook-BladeBall.lua', repo / 'MaDjugaHook-BladeBall-Adapter.lua', ui_path]:
    result = subprocess.run(['luau-compile.exe', str(path)], capture_output=True, text=True)
    assert result.returncode == 0, (path, result.stderr)
    print('PASS: Luau compile:', path.name)
assert main.count('Name = "Blade Ball"') == 1
assert main.count('LoadModule("BladeBall"') == 1
print('PASS: embedded module matches standalone module; tab and module registered once')

adapter_source = (repo / 'MaDjugaHook-BladeBall-Adapter.lua').read_text(encoding='utf-8')
adapter_embedded = re.search(r'MaDjugaHookModules.BladeBallAdapter = \[===\[\n(.*?)\n\]===\]', main, re.S).group(1)
assert adapter_embedded == adapter_source
print('PASS: embedded adapter matches standalone module')
temporary.cleanup()
