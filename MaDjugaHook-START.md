# MaDjugaHook startup

Run the online loader in the executor:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/jonnypups/fallen-ext/main/MaDjugaHook-loader.lua", true))()
```

No local files are needed. This loader starts the full MaDjugaHook bundle.
`loader.lua` is a separate loader for Fallen Extended / Fallen Survival;
it does not load MaDjugaHook or the Rivals fixes.

The launch status appears at the top left. A successful launch opens the menu
immediately and shows `Loaded. Menu opened; Insert / Right Shift / MENU button.`
The menu is parented to PlayerGui and rendered above ESP. Use the persistent
button at the top right, Insert, or Right Shift to show or hide it, including
when the script is started during a round. Errors remain visible with the failing
module or UI-library provider. If an operation is still pending after 20
seconds, the status names the stage it is waiting for. The watchdog does not
cancel the running operation. Retrying while a launch is still running is
blocked to avoid two overlapping initializations.

If no launch status or notification appears at all, this does not establish a
failure inside MaDjugaHook: the outer `HttpGet`/`loadstring` or executor may not
have started the loader. To separate those cases, execute:

```lua
print("MaDjugaHook: executor ran this line")
```

Both bundles try Potassium's documented `getobjects` for the UI asset before
falling back to `game:GetObjects`. The UI still depends on Roblox asset
`7657867786` being accessible and containing readable source.

Rivals Smart selection now prefers a valid head within the configured FOV and
distance limits. Sticky targeting refreshes the selected hitbox, shot offsets
use the part center, and shot orientation is applied once. Silent Aim still
uses the Aimbot's chosen part; set its `LockPart` to `Head` for head targeting.

Fire-rate changes also handle semi-automatic weapons whose
`InputSpammingEnabled.StartShooting` is `false`, enabling held-input repetition
while the multiplier exceeds 1. Returning to 1, resetting, or exiting restores
the original boolean. Equipped guns with a separate `_shoot_cooldown` timer
are clamped to the scaled baseline after a successful local shot; rejected
shots and other players' items are unchanged. Weapon entries added after the
initial library resolve are picked up by the existing one-second refresh.
Server-side rate limits and actual damage registration are not verified.

Validation: Luau compilation of standalone files and embedded chunks;
13 mocked startup cases covering UI-provider fallback, compile/runtime errors,
mirror fallback, invalid responses and incomplete initialization. Additional
mocked checks cover menu visibility and hotkeys, pistol/rifle/burst cooldowns,
late-added weapons, restoration and repeated application. No live Potassium
or in-game hit-registration test has been performed.
