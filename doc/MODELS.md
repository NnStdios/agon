# Making models

Ousia's `doc/MODELS.md` is the guide: export settings, materials, and what survives the export. This file is what Agon adds. Add each source to `model_sources` in `build.zig`. `assets/dev/test_crate.py` builds a model using every material input. `assets/dev/test_relief.py` builds the two brick walls behind the test level's spawn, one with `relief_shadows` and one without: turn around, type `render_debug_light 1`, and walk along them.

## First-person weapon models

A weapon names the model its holder sees with `model` in `weapons.zon` (`doc/HOST_API.md`). Build it pointing along -Y in Blender, which is forward in the game, at its real size in metres, with the top of the grip at the origin: that point is held at a fixed place in the view, and the model tips around it when the weapon is lowered. `assets/dev/view_models.py` builds the placeholder ones.

## Physics body models

A kind of physics body names the model drawn at it with `model` in `bodies.zon` (`doc/HOST_API.md`). Build it at its real size in metres with its centre at the origin: the body turns about that point as it rolls and tumbles. Make it the size of the body's `radius_metres`, or it will sink into the floor or float above it. `assets/dev/grenade.py` builds the placeholder grenade, which the grenade weapon also uses as its first-person model.
