# Playing in a VR headset

What the headset changes, the controls, and the choices behind it that are still open to change. How the engine shows a game in a headset is in Ousia's `doc/VR.md`.

## Trying it

It needs a build of its own, so that nobody else has to install OpenXR (`openxr` on Arch, `libopenxr-dev` on Debian and Ubuntu):

1. Start the headset's software, such as WiVRn, and connect the headset.
2. `zig build run -Dvr -Doptimize=fast`, with `--fork=../ousia` until the pin has Ousia's `app_vr` layer. `-- --flat` after it leaves the headset alone.

Without a headset that build plays in its window. The headset has to be connected before the game starts.

## Controls

The weapon is in the right hand, or in the left one with `vr_left_handed`, which mirrors everything.

| Weapon hand | | Free hand | |
|---|---|---|---|
| Grip | take a weapon from the body, and hold it | Grip | walk quietly |
| Trigger | fire; click in menus | Trigger | use |
| Stick to a side | turn | Stick | move |
| Stick up, down | scroll in menus | | |
| Stick click | nothing | Stick click | crouch |
| A | jump | X | nothing |
| B | reload | Y, menu | menu |

`vr_bind <button> <console line>` in `autoexec.cfg` changes any of them; `vr_bind` alone lists them. The keyboard and mouse keep working: the mouse turns the player too.

Weapons hang on the body: the rifle at the hip of the weapon hand, the pistol at the shoulder over it, and at the other side the knife at the hip and grenades a little before and over that. Nothing hangs in front, where you reach for what lies on the ground. Close a fist at one to take it. To put it back, hold it still at its place and open the fist. `vr_belt false` keeps one always in hand; bind `vr_next_weapon` then.

Open the fist anywhere else, or while it moves, and the weapon falls or flies as the hand moved: about `vr_throw_speed_multiplier` times as fast in a throw (`vr_throw_speed_exponent` has light throws and hard ones differ more, or less), and no faster than the hand when you put something down. It lies there with the rounds it has left until somebody takes it. It goes the way the hand moved when it was last about as fast as at its best, evened out over `vr_throw_smoothing_seconds`, so an arm that is out and slows down as the fingers open does not turn the throw. To pick one up, hold the empty hand at it, which the controller tells you by a short tick, and close the fist. What flies or falls is caught alike, by a fist that closes up to an eighth of a second early or a little late.

A grenade is held like the rest, by the grip; the trigger finger may close too, but does nothing. Close the other hand on it, by its grip or trigger, which pulls the pin and shakes both controllers. You can hold it like that as long as you like: its lever only comes off when you let go, and it goes off 1.5 s later, in the air, on the ground, or in the hand that picked it up. With its pin in it is only dropped, and lies about for 20 s, or goes back to its place on the belt. While you hold one, the other hand's grip and trigger pull pins and do nothing else.

A torch sits on the shoulder across from the pistol: pull the trigger of an empty hand at it. It shines where you look. The belt faces where the head does, and stays where it is while you look down at it.

Crouching by about 35 cm for real crouches in the game, and jumping for real jumps. When the game thinks you stand while you sit, or the other way round, or the floor is off, stand or sit as you mean to play and recenter in the headset's own way, which also puts the belt and the UI ahead of you; the command `vr_recenter` does the same, for a button of your choice (`vr_bind free_stick vr_recenter`). The UI comes ahead again once you turned well away from it; a menu opens where you look, and stays there. While something on it is typed into, keys appear on it to point at (`Keyboard.zig`), as the window gets those of the real keyboard only while it has focus.

Health and rounds are beside the wrist of the weapon hand (`vr_status_place`), tilted up to you, and on its outside so that they are never in the way of aiming. For two seconds after the headset is put on it is wherever you look. When a real jump has to be too high or standing up jumps, change `vr_jump_speed_min`.

## How it works

- Servers know nothing of headsets but for what a hand does with things. A player there has one eye, over the middle of their box, and one way they look, along which shots go. A hand that holds what fires says where its muzzle is (`HandUse.Kind.aims`), and the look goes along the barrel: the server has the shot start there, if an arm gets there past walls and no farther than 1.7 m from the eye (`World.aimOrigin`). Where the muzzle is from the grip is the weapon's to say (`muzzle_ahead_metres`, `muzzle_up_metres` in `weapons.zon`). With empty hands or a grenade, the look goes from the eye to what the hand points at, for using things (`Vr.aim`). A red mark shows what the shot would hit, recoil included.
- That look is only sent while a button other than jump, crouch, and walk is held, and 32 ticks longer. Otherwise the player looks where the head does, which is what strafe jumps and ladders go by. Moving is turned to match either way (`Vr.command`), so walking goes where the head looks while the weapon points elsewhere.
- What a fist lets go of (`Swing.zig`) goes out as `InputCommand.hand` (`sim/HandUse.zig`): whether its pin was pulled, where the hand was from the eye, how it was turned, and how it moved. So does that it holds something with its pin out, and that it closes round something. Fingers open late, so the fastest moment of the last 0.16 s counts. The server holds it to `sv_throw_speed_max` and to this side of walls (`World.release`): a hand is where the client says if an arm gets there straight, or bent over, under, or round an edge (`World.handPosition`), so things can be put on a crate and behind its edge, but not through a wall. What comes of it is the modules': `weapons` and `grenades` make the bodies, keep the fuses, and hand things back. The hand learns that it got something from `WeaponState.taken`. While a fist closes, the server asks every tick what is in its reach, now and since a little before the player saw it (`World.bodyAtHand`), as they see bodies a little in the past.
- What was just thrown is flown by the client itself until the server's body shows up, and then becomes that one over a third of a second (`ThrownFlights.zig`), so nothing vanishes between hand and flight.
- The belt hangs from the neck, not from the eyes, so that nodding at it does not move it; it turns after the head within half a second, but not from under a hand that is at it (`Belt.zig`).
- The real head moves around the simulated eye (`Body.zig`). It can lean `vr_lean_distance_max` away; farther, the player's place in the room comes along. It is kept out of walls. Leaning changes what you see and where you shoot from, not where you can be hit.
- How high you stand is taken from the first look into the headset and rises with you over two seconds, so putting it on, or sitting down and recentering, is enough. Recentering in the headset's own way turns the room under the player; the game turns it back, so that they look where they did (`Body.recenterRoom`). While nobody looks into the headset, the game is played in its window with the mouse.
- `src/client/main.zig` talks to `vr/Vr.zig`, or to `vr/NoVr.zig` without `-Dvr`, which leaves the game as it was. `Sight` holds what a frame needs of the player's place: the view, the ears, and the weapon.

## Choices to review

- **A build option, off by default.** On by default every build would need the `openxr` package. The headset's settings, at the end of the Video tab, only exist with it.
- **Shots start at the muzzle** since 2026-12-29, as the human missed snow right before their pistol. The cost is that an arm held round a corner shoots round it, unseen by who is hit; servers cannot tell it from a real one.
- **The red mark** (`vr_aim_mark`) replaces the crosshair. It is an advantage over iron sights, as the crosshair is; a server cannot tell.
- **Turning smoothly,** 180 degrees a second, as the human liked best (2026-12-27). `vr_turn_speed 0` turns in steps of `vr_turn_degrees`, which makes fewer people sick.
- **The edges stay bright while moving**, since it hides the sides in a shooter. Raise `vr_narrow_sight` to 0.5 or more if moving makes you sick; the HUD is never darkened.
- **The eyes are as high as the game's,** 1.33 m over the feet as in CS, not as high as yours, so that what you see is what others see of you.
- **Walking about the room does not move the player,** it only leans. Moving them would need the server to trust where the client says it is.
- **Recoil kicks the weapon, not the view.**

## Known limits

- The air acceleration rule takes the turn of the look for the turn of the wish direction (`doc/MOVEMENT.md`). While firing in a headset the look follows the weapon, so waving it in mid-air then changes a strafe jump slightly. Fixing that too needs a separate movement yaw in `InputCommand`.
- `technique_play` turns the whole room, which is unpleasant to watch in a headset.
