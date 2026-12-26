// Snow on the ground: specks where it is thin, closing as it gets deeper.
// How much reaches a spot is in image 0, laid out like the baked light. Where it
// is deeper than its gaps, it lifts the floor.

import ousia_surface;
import overlay_names;

// Must match `Params` in src/client/SnowGround.zig.
struct Params
{
    // Per heat class, m.
    float depths[16];
    float3 color;
    float bumpiness;
    // The size of image 0.
    float2 texels;
    // How many small and how many large ones `Prints` has.
    uint2 print_counts;
    float sparkle;
    float padding[3];
};

// The rest must match src/client/SnowPrintTable.zig.
struct Print
{
    float3 position;
    float half_width;
    float half_length;
    float2 along;
    float filled;
    float share;
    float rim;
    uint shape;
    uint padding;
};

struct Bucket
{
    // Two in each.
    uint prints[4];
};

static const uint small_buckets = 4096;
static const uint large_buckets = 512;
static const float small_cell = 0.25;
static const float large_cell = 2.0;
static const float rim_reach = 1.5;
static const uint sole = 1;
// How high rims pile up, of the depth round them. Must match `rise_max` in src/client/SnowGround.zig.
static const float rise_max = 2.0;
// How much darker a hole as deep as half its width is.
static const float narrow_shade = 0.7;

struct Prints
{
    Print list[2048];
    Bucket small[small_buckets];
    Bucket large[large_buckets];
};

struct Data
{
    Params params;
    Prints prints;
};

// How deep it is where the last gaps close, m.
static const float closed_depth = 0.012;
// How far from a ledge a floor still knows it, m: the alpha of its vertex colour at 1.
// Must match `ledge_reach` in src/client/SnowFloors.zig.
static const float ledge_reach = 2.0;
// How soft the edges of its patches are, of `closed_depth`.
static const float edge = 0.12;
// Glints are this many to a metre, and only those this near a crystal's middle shine.
static const float crystals = 90.0;

static const float3x3 turn = float3x3(0.36, 0.48, -0.8, -0.8, 0.6, 0.0, 0.48, 0.64, 0.6);

// How deep it is at a spot of which `reach` is what image 0 has, m.
float depthAt(SurfaceInput input, Params p, float reach)
{
    // At a texel's middle, as a class between two others is neither.
    float2 texel = (floor(input.lightmap_uv * p.texels) + 0.5) / p.texels;
    uint heat_class = min(uint(readImageAt(input, 0, texel).g * 255.0 + 0.5), 15u);
    return reach * p.depths[heat_class];
}

uint bucketOf(float3 position, float cell)
{
    int2 at = int2(floor(position.xz / cell));
    uint mixed = (uint(at.x) * 0x9e3779b1u) ^ (uint(at.y) * 0x85ebca77u);
    return mixed ^ (mixed >> 15);
}

// How much of its full depth a print has at `at`, its half width and length being 1,
// and in y how much of its rim.
float2 profileOf(uint shape, float2 at, float3 position, bool large)
{
    if (shape == sole)
    {
        // The ball of the foot is wider than its heel, and its arch narrower than both.
        float width = 0.82 + 0.14 * at.y - 0.22 * exp(-12.0 * (at.y + 0.25) * (at.y + 0.25));
        float from_middle = length(float2(at.x / width, max(abs(at.y) - 0.55, 0.0) / 0.45));
        float tread = 0.12 * smoothstep(-0.3, 0.3, sin(at.y * 26.0));
        return float2((1.0 - smoothstep(0.78, 1.0, from_middle)) * (1.0 - tread), smoothstep(0.85, 1.05, from_middle) * (1.0 - smoothstep(1.05, rim_reach, from_middle)));
    }
    // Ragged, as nothing that blows or melts snow away leaves a circle. All ends before `rim_reach`.
    float2 ragged = float2(0.0);
    if (large)
        ragged = noisePairAt(position * 3.1, 0.0) + 0.5 * noisePairAt(position.zxy * 9.7, 0.0) - 0.75;
    float from_middle = length(at) * (1.0 + 0.3 * ragged.x);
    return float2(1.0 - smoothstep(0.5, 0.95, from_middle), smoothstep(0.72, 0.92, from_middle) * (1.0 - smoothstep(0.92, 1.15, from_middle)) * (1.0 + 1.5 * ragged.y));
}

// What the prints of `bucket` do to snow `depth` deep at `position`: how much they take
// away in x, and how much of a rim there is in y, m; and in z how deep they are for
// their width, as light does not get into narrow holes. Those smaller than `least` are left out.
float3 pressedBy(Bucket* bucket, Prints* prints, float3 position, float depth, float least, bool large)
{
    float3 most = float3(0.0);
    for (uint i = 0; i < 8; i++)
    {
        uint index = (bucket.prints[i >> 1] >> ((i & 1) * 16)) & 0xffff;
        if (index == 0xffff)
            break;
        Print print = prints.list[index];
        float3 from = position - print.position;
        // The same place of the floors above and below is not pressed.
        if (print.half_width < least || abs(from.y) > max(print.half_width, 0.5))
            continue;
        float2 at = float2(from.x * print.along.y - from.z * print.along.x, dot(from.xz, print.along)) / float2(print.half_width, print.half_length);
        if (dot(at, at) >= rim_reach * rim_reach)
            continue;
        float hole = max(print.share * depth - print.filled, 0.0);
        float2 profile = profileOf(print.shape, at, position, large);
        most = max(most, hole * float3(profile.x, profile.y * print.rim, profile.x / print.half_width));
    }
    return most;
}

// How much of snow `depth` deep is left by all that was pressed into it, over 1 at rims,
// and in y how much of the light gets there.
float2 leftAt(SurfaceInput input, Params p, float depth, float least)
{
    // Walls have too little for any to show, and are most of what is seen.
    if (!snow_prints_on || depth <= 0.0 || abs(input.normal.y) < 0.5)
        return float2(1.0);
    Prints* prints = &pointToParams<Data>(input).prints;
    float3 pressed = float3(0.0);
    if (p.print_counts.x > 0)
        pressed = pressedBy(&prints.small[bucketOf(input.position, small_cell) & (small_buckets - 1)], prints, input.position, depth, least, false);
    if (p.print_counts.y > 0)
        pressed = max(pressed, pressedBy(&prints.large[bucketOf(input.position, large_cell) & (large_buckets - 1)], prints, input.position, depth, least, true));
    // No rim stands in the hollow of another print.
    float left = 1.0 - pressed.x / depth + pressed.y / depth * (1.0 - saturate(pressed.x / (0.2 * depth)));
    return float2(min(left, rise_max), 1.0 / (1.0 + narrow_shade * pressed.z));
}

// The share of `bulk`, m, by which it is deeper than its gaps, that it rises over the
// floor: uneven, and round at ledges. `broad` and `middling` are noises.
float riseOf(SurfaceInput input, Params p, float bulk, float broad, float middling)
{
    float from_ledge = input.vertex_color.a * ledge_reach / (0.02 + 1.3 * bulk);
    float past = 1.0 - saturate(from_ledge);
    return max(1.0 - p.bumpiness * (0.45 * broad + 0.2 * middling), 0.0) * sqrt(1.0 - past * past);
}

// `normal` tilted as something `bulk` high, of which `rise` is there, goes up and down
// between pixels. Not as `bulk` does, which the image has in steps too coarse to shade by.
float3 tiltedBy(float3 normal, float3 position, float bulk, float rise)
{
    float3 right = ddx(position);
    float3 down = ddy(position);
    float3 across = cross(down, normal);
    float3 along = cross(normal, right);
    float size = dot(right, across);
    float3 slope = sign(size) * bulk * (ddx(rise) * across + ddy(rise) * along);
    return normalize(abs(size) * normal - slope + 1e-12 * normal);
}

public struct Snow : IOverlay
{
    public static override float raise(SurfaceInput input, float spacing)
    {
        Params p = readParams<Params>(input);
        float depth = depthAt(input, p, readImageAt(input, 0, input.lightmap_uv).r);
        if (depth <= closed_depth)
            return 0.0;
        depth *= leftAt(input, p, depth, spacing).x;
        if (depth <= closed_depth)
            return 0.0;
        float3 at = mul(turn, input.position);
        float bulk = depth - closed_depth;
        return bulk * riseOf(input, p, bulk, noisePairAt(at * 0.9, spacing * 0.9).x, noisePairAt(at.yzx * 4.7, spacing * 4.7).x);
    }

    public static void apply(SurfaceInput input, inout Surface s)
    {
        Params p = readParams<Params>(input);
        float reach = readImage(input, 0, input.lightmap_uv).r;
        if (reach <= 0.0)
            return;
        float depth = depthAt(input, p, reach);
        float2 left = leftAt(input, p, depth, 0.0);
        float filled = depth * left.x / closed_depth;
        if (filled < 0.05)
            return;

        // Turned, as the cells of noise would else line up with floors and walls.
        float3 at = mul(turn, input.position);
        float pixel = max(length(ddx(input.position)), length(ddy(input.position)));
        float2 broad = noisePair(at * 0.9);
        float2 middling = noisePair(at.yzx * 4.7);
        float2 fine = noisePair(at.zxy * 23.0);
        // Snow gathers in the joints and dents of a normal map before it does on their sides.
        float dent = 1.0 - saturate(dot(s.normal, input.normal));
        float gap = 0.1 + 0.3 * broad.x + 0.3 * middling.x + 0.25 * fine.x + 0.8 * dent;
        float covered = smoothstep(gap - edge, gap + edge, filled);
        if (covered <= 0.0)
            return;

        // It hides what is under it only once it is thick.
        float3 normal = lerp(s.normal, input.normal, saturate(filled * 0.6));
        float2 tilt = p.bumpiness * ((broad - 0.5) * 0.12 + (middling - 0.5) * 0.18 + (fine - 0.5) * 0.12);
        float roughness = 0.75;
        // Farther off, crystals are smaller than pixels.
        if (p.sparkle > 0.0 && pixel < 1.0 / crystals)
        {
            float2 crystal = noisePair(at * crystals);
            float glint = p.sparkle * smoothstep(0.8, 0.9, crystal.x);
            tilt += glint * (crystal.y - 0.5) * float2(1.6, -1.2);
            roughness -= 0.45 * saturate(glint);
        }
        // Across the surface, whichever way it faces.
        float3 across = normalize(abs(input.normal.y) > 0.5 ? float3(input.normal.y, -input.normal.x, 0.0) : float3(input.normal.z, 0.0, -input.normal.x));
        normal = normalize(normal + across * tilt.x + cross(input.normal, across) * tilt.y);
        float bulk = max(depth - closed_depth, 0.0);
        normal = tiltedBy(normal, input.position, bulk, riseOf(input, p, bulk, broad.x, middling.x) * left.x);

        s.normal = normalize(lerp(s.normal, normal, covered));
        s.base_color = lerp(s.base_color, p.color * (0.92 + 0.08 * middling.y) * left.y, covered);
        s.roughness = lerp(s.roughness, roughness, covered);
        s.metalness *= 1.0 - covered;
        s.specular_weight = lerp(s.specular_weight, 0.6, covered);
        s.emission *= 1.0 - covered;
        s.coat_weight *= 1.0 - covered;
    }
};
