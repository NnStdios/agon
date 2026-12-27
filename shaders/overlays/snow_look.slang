// How snow looks up close: the same where it is painted (`snow.slang`) and where
// it has a surface of its own (`surfaces/loose_snow.slang`), as the two meet.

import ousia_surface;

public struct SnowLook
{
    public float3 color;
    // How strong the wind's ripples and the grain are.
    public float bumpiness;
    public float sparkle;
    // Whether grain, ripples, and glints are drawn.
    public bool grained;
};

// A spot of snow that hides what is under it.
public struct SnowSkin
{
    public float3 color;
    public float3 normal;
    public float roughness;
    public float specular_weight;
};

// Along which two ways the pattern lies on a surface, unit length.
public struct SnowGrid
{
    public float3 across;
    public float3 along;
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

// That of a surface facing `normal`: seen from above on all one could stand on.
public SnowGrid snowGrid(float3 normal)
{
    if (abs(normal.y) > 0.5)
        return { float3(1.0, 0.0, 0.0), float3(0.0, 0.0, 1.0) };
    return { normalize(float3(normal.z, 0.0, -normal.x)), float3(0.0, 1.0, 0.0) };
}

// The spot of the pattern at `position` on what lies under the snow. It moves with
// the height, so that the steps of a ladder are not alike.
public float2 snowPlace(SnowGrid grid, float3 position)
{
    float2 at = float2(dot(position, grid.across), dot(position, grid.along));
    return grid.along.y == 0.0 ? at + position.y * float2(3.7, 5.3) : at;
}

// Snow at `at` of the pattern, lying as `normal` says, `packed` from 0, fresh, to 1; a
// pixel is `pixel` m wide there.
public SnowSkin snowSkin(SnowLook look, SnowGrid grid, float2 at, float3 normal, float pixel, float packed)
{
    SnowSkin s = { look.color * lerp(float3(1.0), packed_tint, packed), normal, lerp(0.8, 0.6, packed), 0.6 };
    if (!look.grained)
        return s;

    // Longer across the wind than along it, and bent, as nothing wind makes is straight.
    float2 bend = noisePairAt(float3(at * 0.45, 0.0), pixel * 0.45);
    float2 ripple_at = float2(dot(at, float2(0.31, 0.95)), dot(at, float2(-0.95, 0.31))) * float2(2.1, 9.0) + (bend - 0.5) * 7.0;
    float2 ripples = noisePairAt(float3(ripple_at, 0.0), pixel * 9.0);
    // Neither is read where a pixel holds so many that they are lost.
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
    s.normal = normalize(normal + look.bumpiness * (grid.across * tilt.x + grid.along * tilt.y));
    s.color *= 0.94 + 0.05 * grain.y + 0.05 * lumps.y;

    float cells = pixel * crystals;
    if (look.sparkle <= 0.0 || cells >= 2.0)
        return s;
    float2 place = at * crystals;
    int2 cell = int2(floor(place));
    float2 which = randomOf(cell);
    if (which.x >= shining)
        return s;
    // Each a tiny mirror facing its own way, so that others shine from every place;
    // not far off, or those facing away from the light would be dark specks.
    float2 facing = (randomOf(cell + 7919) - 0.5) * 0.7;
    float2 from_middle = frac(place) - 0.5;
    float glint = saturate(look.sparkle * (1.0 - smoothstep(0.25, 0.5, length(from_middle))) * (1.0 - smoothstep(1.0, 2.0, cells)) * loose);
    s.normal = normalize(lerp(s.normal, normalize(normal + grid.across * facing.x + grid.along * facing.y), glint));
    s.roughness = lerp(s.roughness, 0.22, glint);
    s.specular_weight = lerp(s.specular_weight, 1.0, glint);
    return s;
}
