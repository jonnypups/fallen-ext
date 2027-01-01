# MaDjugaHook startup

The one-second watcher now checks whether the gun module and installed handler
are still current. Replacement handlers get generation-bound closures; captured
old hooks pass through without recursively redirecting another shot. Teleport
callback errors stop and restore its runtime instead of leaving Active stuck.
Transient AutoFire errors back off for 0.5 seconds and retry without clearing
the user's enabled setting. These mechanisms do not confirm server damage.

The full bundle's Wallbang watermark row reports «готов», «нет цели»,
«подготовка», «пакет подготовлен» or a recovery status. A prepared packet is
not a confirmed hit. Mocked hook-replacement/unload checks pass; live client
testing is still needed to identify intermittent server-side rejection.

AutoFire no longer adds a fixed 0.12-second click interval on top of the
equipped weapon's cooldown. Guns with a cached timer use that readiness check
and a bounded input throttle; without a cached timer, ShootCooldown remains
the fallback interval. Teleport preparation has a shared readiness deadline,
so faster input does not skip warmup or enqueue repeated preparation clicks.

Misc toggle, speed and bind changes trigger autosave while playing. Unload
saves the complete snapshot before removing Misc. Normal teleport/removal
events also attempt a final flush. Filesystem support is still required;
an abrupt process termination cannot be guaranteed to execute an exit callback.

Latest changes: Misc is titled «Разное». Teleport-based wall shots are restored
by default. Old saved no-teleport settings migrate once to the restored profile.
The 0.10-second preparation now precedes the original shot-generation call,
so its timestamps are created after warmup. A successful shot schedules release
after 0.12 seconds, for roughly 0.22 seconds including the initial preparation.
Payload origin follows the relocated root plus the standing/crouched eye offset;
target CFrame is sampled once, and the same target is revalidated after waiting.
This shortens the relocation window but does not guarantee invisibility,
melee immunity or live-server hit registration. The optional no-teleport toggle
is explicitly labeled as potentially disabling wall shots.

Optional AutoFire clicks only for a living local gun user with ammo, confirmed
executor focus, a closed menu and an obstructed target. It requires readable
dueler/entity/equipped-item state. ForceField, invincibility visuals, active
katana deflect and any carried Riot Shield prevent automatic input. Unknown
states prevent input too. Holodome-specific deployed geometry and other new
defensive mechanics are not validated; this is not a universal protection
detector. AutoFire is off by default and supports the restored teleport path. No live-client verification has been performed.

Run the online loader in the executor:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/jonnypups/fallen-ext/main/MaDjugaHook-loader.lua", true))()
```

No local files are needed. This loader starts the full MaDjugaHook bundle.
`loader.lua` is a separate loader for Fallen Extended / Fallen Survival;
it does not load MaDjugaHook or the Rivals fixes.

The launch status appears at the top center and is destroyed immediately when
initialization completes. A successful launch opens the menu immediately.
The menu is parented to PlayerGui and rendered above ESP. Use Insert or Right
Shift to show or hide it, including when started during a round. The extra
floating menu button has been removed. The window is 680 by 600 pixels, clamped
to the current viewport. Application labels use Russian with automatic Roblox
translation disabled; product names and Misc / Speed / Fly remain unchanged.
Errors remain visible with the failing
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

The Misc tab is loaded in every game, independently of Rivals. Speed adjusts
Humanoid.WalkSpeed and horizontal AssemblyLinearVelocity before simulation,
preserving vertical velocity and yielding to Fly, anchored parts and seats.
It restores the previous WalkSpeed baseline when disabled. Fly uses
an Attachment and LinearVelocity, with WASD, Space up and Ctrl down. Death,
character replacement, reset and unload release the owned physics objects.
Noclip disables collision on the current character's BaseParts before simulation.
Original collision values, including false, are restored on disable, death,
character replacement, reset and unload. All three controls have an ellipsis
button beside their toggle; its popup assigns or clears the saved key. Speed
and Fly also have speed sliders. The watermark uses a translucent charcoal
panel with a subtle outline and rows for active Aim, Speed, Fly, Noclip,
Wallbang and ESP. It remains draggable and can hide the header or active rows.
This client implementation cannot guarantee movement changes in games that
enforce their own server-side movement rules.

Roblox's standard mouse input does not deliver native M4/M5 presses. To use
the side-button presets, remap M4 to F13 and M5 to F14 in the mouse software.
Capture converts those keys into the MouseButton4 / MouseButton5 aliases, and
the Aimbot and Misc controls resolve them back to F13 / F14. This is a remapping
bridge, not native side-button detection.

The sounds file browser has its own ScreenGui above the menu and is independent
of the watermark. It lists the user's MP3 / OGG / WAV files under the executor's
workspace/MaDjugaHook/sounds and can copy that relative path. Windows Explorer
is opened only when the executor provides openfolder. Otherwise the in-game
file list opens and a notification explains that Explorer is unavailable.
No third-party audio is downloaded by these changes.

Validation: Luau compilation of standalone files and embedded chunks;
13 mocked startup cases covering UI-provider fallback, compile/runtime errors,
mirror fallback, invalid responses and incomplete initialization. Additional
mocked checks cover menu visibility and hotkeys, pistol/rifle/burst cooldowns,
late-added weapons, restoration and repeated application. No live Potassium
or in-game hit-registration test has been performed. Additional checks cover
Misc teardown, movement settings, character lifecycle, remapped keys, immediate
loader status destruction and the sounds browser's layering/path-copy behavior.

Shot-order regression checks cover warmup-before-original, origin selection, return arity, stale target, rejected shot and cooldown pass-through. These are mocked checks; live damage registration remains unverified.
