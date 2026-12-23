# Why image skies look overblown

Research, 2026-12-23. Nothing was changed. Numbers come from a script that ports our decoder, bloom, and tone curve and reads the files in the user's `skies/` folder; the game itself was not run.

## Answer

**Added later the same day, from checking 12.7a in the running game:** a bug did affect the lighting, though not how the sky itself is drawn. The live sky's light on the world was always zero, for images and the atmosphere alike, because of a descriptor visibility mistake in Ousia (fixed in `52fa190`, which Agon's pin does not have yet). So "about right at 1" below is what the light should be, not what the game showed until then, and any brightness judged before the fix, 0.25 included, was judged without skylight. Judge it again before choosing an option.

- **No bug found between the `.hdr` file and the screen.** Decoding, light measurement, and sRGB encoding are right, and each happens once.
- **The cause is scale.** An `.hdr` file's 1.0 is whatever its photographer's exposure made it, and we draw it as 1.0 on screen. Most of these files put much of their sky near or over 1: a night sky is as bright as a noon one. Our own atmosphere draws its noon sky at about 0.09 on average; the images average 0.5 to 2.0, 5 to 20 times brighter.
- **The tone curve makes it worse, but is not the cause.** It is made for scenes that are already well exposed, with only small highlights over 1. It leaves everything under 0.8 alone and squeezes everything above into the last 24 of 255 steps, so clouds and glows over 1 lose their shape.
- **Bloom enlarges the blobs.** It is off by default but on in the user's config.
- **The images' light on the world is about right at 1.** A white floor under them gets 0.57 to 1.45, against 0.73 under our default noon sky. `sv_sky_image_brightness 0.25` fixes the look but also makes the world's skylight four times darker.

**Recommendation: option 2.** Draw the image dimmer than it lights the world, with the drawn brightness picked per image when it loads.

## The path of a pixel

| Stage | Where | Finding |
|---|---|---|
| RGBE to float | Ousia `sky_image.zig`, `fromRgbe` | Right: mantissa * 2^(exponent - 136), as stb_image. |
| `EXPOSURE`, `COLORCORR` | `decodeRadiance` | Ignored. None of the 8 files has either, so not the cause. A file that has them would be read at the wrong scale. |
| `PRIMARIES` | `decodeRadiance` | Ignored; Rec. 709 assumed. Only `teufelsberg_lookout` has the line, and it is all zeros (written by Photoshop), so ignoring it is right. |
| Old run-length encoding | `Reader.scanline` | Not supported, and would decode as wrong pixels rather than an error. All 8 files use the new encoding. |
| Half floats | `toHalfFloats` | Clamped to 65504 per level. Only the moon in `qwantani_moon_noon` passes it (113152). Not visible. |
| Tint | Agon `sky_cvars.zig`, `MapSky.zig`; `imageLight` in `sky.slang` | `sv_sky_image_brightness` is a plain multiplier, applied once, to the drawn image and its light alike. |
| Light on the world | `computeLight` in `sky.slang` | Right: an even sky of brightness L gives a white surface L. Read from a small mip level, so small suns count fairly. |
| Exposure | - | There is none: no exposure setting and no auto exposure. This is the missing piece other engines have. |
| Bloom | `bloom_down.slang`, `passes.zig` | Takes only light over 1, at strength 0.5. With 1.0 in the middle of the sky's range, large areas glow. |
| Tone curve | `tone_map.slang` | Khronos PBR Neutral without its dark end, as its comment says. Matches the reference formula. |
| sRGB | `Swapchain.zig`, `chooseFormat` | Encoded once, by the `b8g8r8a8_srgb` swapchain. If a device does not offer that format we take its first one, which could be left unencoded (too dark, not too bright). Not seen here. |

One setting can double the light: `sv_sky_sun` is on by default and adds a sun of strength 3 in front of an image that already holds its own. The user's config has it off.

What our curve does to a grey, as the 8-bit value shown:

| Light | 0.18 | 0.4 | 0.6 | 0.8 | 1 | 2 | 4 | 8 | 16 |
|---|---|---|---|---|---|---|---|---|---|
| Ours | 118 | 170 | 203 | 231 | 243 | 252 | 254 | 254 | 255 |
| AgX (three.js version) | 128 | 165 | 182 | 194 | 202 | 224 | 239 | 248 | 254 |
| ACES (three.js version) | 127 | 184 | 206 | 219 | 226 | 242 | 250 | 253 | 255 |

## The user's files

All are 4096x2048. Luminance, weighted by solid angle over the whole sphere (for the last two files that includes a room or building). "Floor" is what a white floor under the open sky would show.

| File | Mean | Median | p90 | p99 | p99.9 | Max | Floor |
|---|---|---|---|---|---|---|---|
| citrus_orchard_road_puresky | 0.85 | 0.66 | 1.55 | 3.54 | 5.74 | 162 | 1.30 |
| mud_road_puresky | 0.37 | 0.31 | 0.65 | 0.75 | 0.78 | 0.8 | 0.57 |
| qwantani_moon_noon_puresky | 0.58 | 0.15 | 0.36 | 0.57 | 1.25 | 107212 | 1.45 |
| qwantani_night_puresky | 0.71 | 0.43 | 1.16 | 7.23 | 17.2 | 555 | 0.64 |
| snow_field_2 | 0.71 | 0.69 | 0.92 | 1.25 | 2.03 | 3.9 | 0.83 |
| snow_field | 0.74 | 0.70 | 0.95 | 1.73 | 2.13 | 4.1 | 0.81 |
| teufelsberg_lookout | 1.22 | 0.16 | 2.59 | 12.4 | 86.9 | 222 | 0.76 |
| ushaka_sea_world_aquarium | 0.99 | 0.09 | 0.40 | 32.6 | 87.0 | 2461 | 0.62 |

Share of the whole sphere through our curve, without bloom. "Near white" is every channel at 240 of 255 or more. "Squeezed" is any channel over 0.8, where the curve starts to flatten detail.

| File | Near white at 1 | at 0.25 | Squeezed at 1 | at 0.25 |
|---|---|---|---|---|
| citrus_orchard_road_puresky | 7.94% | 0.02% | 50.1% | 2.6% |
| mud_road_puresky | 0% | 0% | 4.8% | 0% |
| qwantani_moon_noon_puresky | 0.02% | 0.01% | 0.6% | 0.03% |
| qwantani_night_puresky | 3.35% | 0% | 17.1% | 3.3% |
| snow_field_2 | 1.09% | 0% | 23.4% | 0.03% |
| snow_field | 0.21% | 0% | 19.6% | 0.01% |
| teufelsberg_lookout | 2.90% | 1.09% | 22.7% | 11.5% |
| ushaka_sea_world_aquarium | 1.32% | 0.10% | 7.1% | 3.2% |

The whole sphere hides how bad one view gets. Looking at the brightest part of each file (106 degree field of view), near white:

| File | At 1 | At 1 with bloom | At 0.25 | At 0.25 with bloom |
|---|---|---|---|---|
| citrus_orchard_road_puresky | 29.0% | 37.3% | 0.08% | 0.08% |
| qwantani_night_puresky | 17.1% | 26.1% | 0% | 0% |
| teufelsberg_lookout | 9.9% | 15.3% | 4.7% | 5.9% |
| qwantani_moon_noon_puresky | 0.07% | 1.5% | 0.02% | 0.9% |

In `qwantani_night`, most of the lower sky toward its glow is one pale cyan patch at 1. At 0.25 the glow has a shape and the stars show. It is the only Milky Way image in the folder now; if the user meant other galaxy files, they were not measured.

Our own atmosphere on the same scale, from a port of `sky.slang` with the default sun (elevation 55 degrees, strength 3): the sky averages 0.09, its brightest part away from the sun is about 0.3, and a white floor gets 0.06 from the sky and 0.67 from the sun. An image puts all of that light into the sky itself, which is why it can light the world correctly and still look too bright.

## Other engines

| Engine | Sky intensity | Drawn sky apart from its light |
|---|---|---|
| Unity HDRP | A mode per sky: exposure (EV100), a plain multiplier, or **lux**, where the multiplier is the desired lux / the lux measured from the image's upper half [1] | Not in the page read |
| Unreal | HDRI Backdrop: one intensity in cd/m^2 for the image and its light [2]. Auto exposure then maps the average brightness to middle grey; a manual mode fixes it [3] | Sky Light has its own intensity scale, and "Visible in Real Time Sky Captures" lets the lighting capture use another sky dome than the view [4] |
| Godot | Multipliers on the sky material and on the background, plus a tone mapping exposure and white point; it advises a white of at least 6 for photorealistic light [5] [6] | Not in the pages read |
| Blender | World strength, a plain multiplier. View transforms are a separate choice | Yes, by mixing two backgrounds on "Is Camera Ray" [7] |
| Source 2 | Not confirmed: Valve's wiki refused the reader. A search result says the `light_environment` entity has its own sky light scale, `skytexturescale`, while `env_sky` has only a tint | Suggested by that, not verified |

None of the pages read treats an `.hdr` file's 1.0 as the final screen brightness without a control for it. HDRP's lux mode is the only automatic normalisation found.

## Tone curves and bright colours

- **Khronos PBR Neutral** (ours) keeps base colours exact and moves only the brightest toward white [8]. Blender's manual says it is for well-exposed scenes whose HDR values are "mostly restricted to small specular highlights" [9]. A sky over 1 is outside that.
- **AgX** covers 16.5 stops and desaturates highly exposed colours, as film does [9]. Godot calls it better than its other curves at keeping hue as colours brighten, and its slowest [6].
- **ACES** has high contrast and also desaturates brights [6]. Unreal's version turns bright emissive colours white on purpose [10].
- **Tony McMapface** compresses like Reinhard, keeps hue apart from one deliberate shift, adds no contrast, and ships as a lookup table [11].

AgX and ACES do not rescue these skies at brightness 1. In test images they turned the coloured blobs into smoother, greyer ones: the citrus sky lost most of its blue, and the night glow stayed white. Near white in the upper half of the sky:

| File | Ours | AgX | ACES |
|---|---|---|---|
| citrus_orchard_road_puresky | 11.6% | 0.1% | 14.4% |
| qwantani_night_puresky | 5.9% | 2.0% | 7.0% |
| teufelsberg_lookout | 3.9% | 9.5% | 17.3% |

## What is what

- **Bug:** none that explains this. The unread `EXPOSURE` line and old run-length encoding are small gaps that do not affect these files.
- **The files' scale:** the main cause, together with our having no step that sets it.
- **The curve:** a contributor. It has little room above 0.8. Bloom adds to it when on.

## Options

**1. Change the default of `sv_sky_image_brightness` to 0.25.**
- Changes: one default and its row in `doc/CVARS.md`.
- The files: near white falls to 0.1% or less, except `teufelsberg_lookout` (1.1%). `mud_road` was never overblown and becomes a dark grey (median 185 to 98 of 255).
- Lighting: the world gets four times less skylight. The white floor falls to 0.14 to 0.36, against 0.73 under our default sky, so maps lit only by an image become dark.
- Readability: worst of the options; players in shade get hard to see.

**2. Draw the image dimmer than it lights the world, picked per image. (Recommended)**
- Changes: on load, measure the brightness that 90% of the image's upper half is under, and draw the image scaled so this lands at 0.5, kept between 0.25 and 1. The light keeps today's scale. `sv_sky_image_brightness` stays a multiplier on both.
- Cost: moderate. Ousia: the measurement in `sky_image.zig`, a drawn scale in `Sky.Image`, `SkyPass`, and `sky.slang`. Agon: pass it through `SkyImages` and `MapSky`. Each client can work it out from the file, so the network format need not change. A cvar to turn it off or tune it would need a name.
- The files, drawn at: citrus 0.25, teufelsberg 0.25, night 0.34, snow_field 0.40, snow_field_2 0.48, mud_road 0.63, moon_noon 0.86, aquarium 1. Near white in the upper half is then under 0.1%, except where a room looks out on bright windows or lamps (teufelsberg 1.6%, aquarium 2.4%).
- Lighting: unchanged.
- Readability: best. The world stays as bright as now, and the sky behind players is calmer.
- Downsides: not physical, as a white wall can look brighter than the sky lighting it. Reflections must pick one of the two: the drawn brightness matches what is seen, the light's brightness matches the shading. The 0.5 target and the 0.25 floor are judgement calls to tune by eye.

**3. Normalise the image and its light together, as HDRP's lux mode does.**
- Changes: scale each image so a white floor gets a set amount of light.
- Cost: small to moderate; the measurement, one cvar, and nothing in the shaders.
- The files: a target of 0.2 gives scales of 0.14 to 0.35, close to the user's 0.25, with near white at 0.3% or less except teufelsberg (1.6%).
- Lighting: every image lights the world equally, which is good for fairness between skies, but as dark as option 1. A target of 0.73, to match our default sky, gives 0.50 to 1.28 and leaves most of the problem.
- Downsides: only works well with an exposure setting to brighten the world back, and that brightens the sky too.

**4. Change the tone curve.**
- Changes: start our curve earlier (0.5 in place of 0.8), or use AgX.
- Cost: small; one shader.
- The files at 1: starting at 0.5 cuts near white in the upper half from 11.6% to 2.0% (citrus) and 5.9% to 0.6% (night), but the sky stays pale. AgX greys it.
- Lighting: every surface over the new start changes too, not only skies, and AgX changes all colours. The promise that colours under 0.8 come out exactly as authored is lost.
- Readability: less contrast in bright areas. A possible later addition to option 2, not a replacement.

## Questions for the user

1. When 0.25 looked good, was the darker world part of it, or only the sky? If the darker world was wanted, option 3 fits better.
2. Should reflections show the drawn brightness or the light's? The drawn one is suggested, so mirrors match the sky.
3. Which files were the galaxies, if not `qwantani_night`?

## Limits

- The numbers model our shaders; no game screenshot was compared with them.
- AgX and ACES were tested in three.js's versions, not Blender's or Unreal's. Tony McMapface was read about, not run.
- How Poly Haven sets the overall brightness of its files was not found. Its standards ask for unclipped, linear files with a colour chart, and do not give a target brightness [12].

## Sources

Read, at least the parts cited:

1. https://docs.unity3d.com/Packages/com.unity.render-pipelines.high-definition@17.0/manual/hdri-sky-volume-override-reference.html
2. https://dev.epicgames.com/documentation/en-us/unreal-engine/hdri-backdrop-visualization-tool-in-unreal-engine
3. https://dev.epicgames.com/documentation/en-us/unreal-engine/auto-exposure-in-unreal-engine
4. https://dev.epicgames.com/documentation/en-us/unreal-engine/sky-lights-in-unreal-engine
5. https://docs.godotengine.org/en/stable/classes/class_panoramaskymaterial.html
6. https://raw.githubusercontent.com/godotengine/godot/master/doc/classes/Environment.xml
7. https://sources.debian.org/src/blender-doc/4.3-1/manual/render/cycles/world_settings.rst
8. https://raw.githubusercontent.com/KhronosGroup/ToneMapping/main/PBR_Neutral/README.md
9. https://docs.blender.org/manual/en/latest/render/color_management/displays_views.html
10. https://dev.epicgames.com/documentation/en-us/unreal-engine/color-grading-and-the-filmic-tonemapper-in-unreal-engine
11. https://raw.githubusercontent.com/h3r2tic/tony-mc-mapface/main/README.md
12. https://docs.polyhaven.com/en/technical-standards/hdris

The AgX and ACES code tested: https://raw.githubusercontent.com/mrdoob/three.js/dev/src/renderers/shaders/ShaderChunk/tonemapping_pars_fragment.glsl.js

Seen only as a search result: https://developer.valvesoftware.com/wiki/Light_environment_(Source_2)
