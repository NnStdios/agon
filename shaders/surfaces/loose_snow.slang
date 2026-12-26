// The surface of snow lying as loose ground (src/client/SnowSurface.zig): how
// it looks between the heights that were worked out, which are centimetres apart.

import ousia_surface;

// Must match `Params` in src/client/SnowSurface.zig.
struct Params
{
    float3 color;
    // How strong the wind's ripples and the grain are.
    float bumpiness;
    float sparkle;
    // 1 to draw grain, ripples, and glints.
    uint grained;
    float2 padding;
};

// How much darker and bluer snow pressed hard is.
static const float3 packed_tint = float3(0.8, 0.86, 0.93);
static const float lumps_per_meter = 31.0;
static const float grains_per_meter = 210.0;
// Crystals that glint are this many to a metre.
static const float crystals = 180.0;
// Of them, the share that can shine.
static const float shining = 0.035;

// Two random numbers for each whole `cell`.
float2 randomOf(int2 cell)
{
    uint2 v = uint2(cell) * 1664525u + 1013904223u;
    v.x += v.y * 1664525u;
    v.y += v.x * 1664525u;
    v ^= v >> 16u;
    v.x += v.y * 1664525u;
    v.y += v.x * 1664525u;
    v ^= v >> 16u;
    return float2(v & 0xffff) / 65535.0;
}

public Surface surface(SurfaceInput input)
{
    Params p = readParams<Params>(input);
    Surface s = defaultSurface(input);
    float packed = input.loose.packed;
    s.base_color = p.color * lerp(float3(1.0), packed_tint, packed);
    s.roughness = lerp(0.8, 0.6, packed);
    s.specular_weight = 0.6;
    if (p.grained == 0)
        return s;

    // Moved with the floor's height, so that the steps of a ladder are not alike; not with
    // the snow's, or all of it would crawl as more falls.
    float2 at = input.position.xz + (input.position.y - input.loose.depth) * float2(3.7, 5.3);
    // Longer across the wind than along it, and bent, as nothing wind makes is straight.
    float2 bend = noisePair(at * 0.45);
    float2 ripple_at = float2(dot(at, float2(0.31, 0.95)), dot(at, float2(-0.95, 0.31))) * float2(2.1, 9.0) + (bend - 0.5) * 7.0;
    float2 ripples = noisePair(ripple_at);
    // Neither is read where a pixel holds so many that they are lost.
    float pixel = max(length(ddx(input.position)), length(ddy(input.position)));
    float2 lumps = float2(0.5);
    if (pixel * lumps_per_meter < 1.5)
        lumps = noisePairAt(float3(at.yx * lumps_per_meter, 0.0), pixel * lumps_per_meter);
    // Two sizes, each turned its own way, so that no rows of cells show.
    float2 grain = float2(0.5);
    if (pixel * grains_per_meter < 1.5)
    {
        float2 coarse_at = float2(0.8 * at.x - 0.6 * at.y, 0.6 * at.x + 0.8 * at.y) * grains_per_meter;
        float2 fine_at = float2(0.38 * at.x + 0.92 * at.y, 0.92 * at.x - 0.38 * at.y) * grains_per_meter * 2.3;
        grain = 0.5 * (noisePairAt(float3(coarse_at, 0.0), pixel * grains_per_meter) + noisePairAt(float3(fine_at, 0.0), pixel * grains_per_meter * 2.3));
    }
    float loose = 1.0 - packed;
    float2 tilt = float2(0.31, 0.95) * (ripples.x - 0.5) * 0.05 + (ripples - 0.5) * 0.16 * loose + (lumps - 0.5) * lerp(0.17, 0.1, packed) + (grain - 0.5) * lerp(0.55, 0.3, packed);
    s.normal = normalize(input.normal + p.bumpiness * float3(tilt.x, 0.0, tilt.y));
    s.base_color *= 0.94 + 0.05 * grain.y + 0.05 * lumps.y;

    float cells = pixel * crystals;
    if (p.sparkle > 0.0 && cells < 2.0)
    {
        float2 place = at * crystals;
        int2 cell = int2(floor(place));
        float2 which = randomOf(cell);
        if (which.x < shining)
        {
            // Each a tiny mirror facing its own way, so that others shine from every place;
            // not far off, or those facing away from the light would be dark specks.
            float2 facing = randomOf(cell + 7919) - 0.5;
            float2 from_middle = frac(place) - 0.5;
            float glint = saturate(p.sparkle * (1.0 - smoothstep(0.25, 0.5, length(from_middle))) * (1.0 - smoothstep(1.0, 2.0, cells)) * loose);
            s.normal = normalize(lerp(s.normal, normalize(input.normal + float3(facing.x, 0.0, facing.y) * 0.7), glint));
            s.roughness = lerp(s.roughness, 0.22, glint);
            s.specular_weight = lerp(s.specular_weight, 1.0, glint);
        }
    }
    return s;
}
