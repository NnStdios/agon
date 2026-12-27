// Snow on the ground: specks where it is thin, closing as it gets deeper.
// How much reaches a spot is in image 0, laid out like the baked light. Where it is
// deep, a surface of its own lies over this (`SnowSurface`). Frost is on what is too steep for it.

import ousia_surface;
import overlay_names;

// Must match `Params` in src/client/SnowGround.zig.
struct Params
{
    // Per heat class, m.
    float depths[16];
    // Per heat class, 0 to 1.
    float frosts[16];
    float3 color;
    float bumpiness;
    // The size of image 0.
    float2 texels;
    // How many small and how many large ones `Prints` has.
    uint2 print_counts;
    float sparkle;
    // The share of the ground where `bare_depth`, m, less lies than elsewhere.
    float bare_share;
    float bare_depth;
    float bare_seed;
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
static const uint groove = 2;
static const uint blast = 3;
// How high rims pile up, of the depth round them.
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

// Packed snow this thick lets most of the colour under it through, m.
static const float packed_clear = 0.009;
// How deep the snow is taken to be that frost is scraped off with, m.
static const float frost_depth = 0.03;
static const float3 frost_color = float3(0.74, 0.81, 0.9);
// How deep it is where the last gaps close, m.
static const float closed_depth = 0.012;
// How soft the edges of its patches are, of `closed_depth`.
static const float edge = 0.12;
// Glints are this many to a metre, and only those this near a crystal's middle shine.
static const float crystals = 90.0;

static const float3x3 turn = float3x3(0.36, 0.48, -0.8, -0.8, 0.6, 0.0, 0.48, 0.64, 0.6);

uint heatClassAt(SurfaceInput input, Params p)
{
    // At a texel's middle, as a class between two others is neither.
    float2 texel = (floor(input.lightmap_uv * p.texels) + 0.5) / p.texels;
    return min(uint(readImageAt(input, 0, texel).g * 255.0 + 0.5), 15u);
}

float frostAt(SurfaceInput input, Params p)
{
    return p.frosts[heatClassAt(input, p)];
}

// How deep it is at a spot of which `reach` is what image 0 has, m.
float depthAt(SurfaceInput input, Params p, float reach)
{
    if (reach <= 0.0)
        return 0.0;
    uint heat_class = heatClassAt(input, p);
    return reach * p.depths[heat_class];
}

// What `depth` is once the patches are taken out that began without snow.
float pastBare(Params p, float depth, float3 at, float spacing)
{
    if (p.bare_depth <= 0.0 || depth <= 0.0)
        return depth;
    return max(depth - p.bare_depth * patchesAt(at, p.bare_share, p.bare_seed, spacing), 0.0);
}

uint bucketOf(float3 position, float cell)
{
    int2 at = int2(floor(position.xz / cell));
    uint mixed = (uint(at.x) * 0x9e3779b1u) ^ (uint(at.y) * 0x85ebca77u);
    return mixed ^ (mixed >> 15);
}

// Goes out from the middle of a blast: `along` is the way out, unit length, and `seed`
// its own. 0 to 1, for how far that way it threw snow, and how much of it.
float2 raysOf(float2 along, float seed)
{
    return 0.6 * noisePairAt(float3(along * 1.7, seed), 0.0) + 0.4 * noisePairAt(float3(along * 5.3, seed + 7.0), 0.0);
}

// How much of its full depth a print has at `at`, its half width and length being 1,
// and in y how much of its rim. All ends before `rim_reach`. `on` is where that is on the surface, m.
float2 profileOf(Print print, float2 at, float2 on)
{
    if (print.shape == sole)
    {
        // The ball of the foot is wider than its heel, and its arch narrower than both.
        float width = 0.82 + 0.14 * at.y - 0.22 * exp(-12.0 * (at.y + 0.25) * (at.y + 0.25));
        float from_middle = length(float2(at.x / width, max(abs(at.y) - 0.55, 0.0) / 0.45));
        float tread = 0.05 * smoothstep(-0.3, 0.3, sin(at.y * 26.0));
        return float2((1.0 - smoothstep(0.78, 1.0, from_middle)) * (1.0 - tread), smoothstep(0.85, 1.05, from_middle) * (1.0 - smoothstep(1.05, rim_reach, from_middle)));
    }
    if (print.shape == groove)
    {
        // As wide all along, round at its ends.
        float straight = 1.0 - min(print.half_width / print.half_length, 1.0);
        float from_line = length(float2(at.x, max(abs(at.y) - straight, 0.0) * print.half_length / print.half_width));
        return float2(1.0 - smoothstep(0.3, 1.0, from_line), smoothstep(0.75, 1.05, from_line) * (1.0 - smoothstep(1.05, rim_reach, from_line)));
    }
    float from_middle = length(at);
    if (print.shape == blast)
    {
        // No two ways out of it alike, as nothing that blows snow away leaves a circle.
        float2 rays = raysOf(at / max(from_middle, 1e-3), print.position.x * 13.0 + print.position.z * 5.0);
        float2 clods = noisePairAt(float3(on * 6.3, 0.0), 0.0);
        float ends = 0.5 + 0.55 * rays.x + 0.12 * (clods.x - 0.5);
        float past = from_middle - ends;
        float thrown = smoothstep(-0.12, 0.06, past) * exp(-max(past, 0.0) * lerp(9.0, 2.5, rays.y)) * (0.25 + 1.1 * rays.y + 0.7 * clods.y);
        return float2(1.0 - smoothstep(-0.32, 0.0, past), thrown * (1.0 - smoothstep(1.15, 1.45, from_middle)));
    }
    return float2(1.0 - smoothstep(0.5, 0.95, from_middle), smoothstep(0.72, 0.92, from_middle) * (1.0 - smoothstep(0.92, 1.3, from_middle)));
}

// Where `from`, m from a blast's middle, is on a surface facing `normal`, its half width
// being 1 there: it is a ball, and less wide the farther off the surface is. Far out where it does not reach.
float2 onBall(Print print, float3 from, float3 normal, bool level)
{
    float off = level ? from.y : dot(from, normal);
    float wide = sqrt(saturate(1.0 - off * off / (print.half_width * print.half_width)));
    if (wide < 0.05)
        return float2(rim_reach);
    float2 at = float2(from.x * print.along.y - from.z * print.along.x, dot(from.xz, print.along));
    if (!level)
    {
        float3 side = normalize(float3(normal.z, 0.0, -normal.x));
        at = float2(dot(from, side), dot(from, cross(normal, side)));
    }
    return at / (print.half_width * wide);
}

// What the prints of `bucket` do to snow `depth` deep at `position`: how much they take
// away in x, and how much of a rim there is in y, m; and in z how deep they are for
// their width, as light does not get into narrow holes.
float3 pressedBy(Bucket* bucket, Prints* prints, float3 position, float3 normal, float depth)
{
    float3 most = float3(0.0);
    // Nobody walks on walls.
    bool level = normal.y >= 0.3;
    for (uint i = 0; i < 8; i++)
    {
        uint index = (bucket.prints[i >> 1] >> ((i & 1) * 16)) & 0xffff;
        if (index == 0xffff)
            break;
        Print print = prints.list[index];
        float3 from = position - print.position;
        float2 at;
        if (print.shape == blast)
            at = onBall(print, from, normal, level);
        // The same place of the floors above and below is not pressed.
        else if (!level || abs(from.y) > max(1.8 * max(print.half_width, print.half_length), 0.5))
            continue;
        else
            at = float2(from.x * print.along.y - from.z * print.along.x, dot(from.xz, print.along)) / float2(print.half_width, print.half_length);
        if (dot(at, at) >= rim_reach * rim_reach)
            continue;
        float hole = max(print.share * depth - print.filled, 0.0);
        float2 profile = profileOf(print, at, level ? position.xz : at * print.half_width);
        most = max(most, hole * float3(profile.x, profile.y * print.rim, profile.x / print.half_width));
    }
    return most;
}

// How much of snow `depth` deep is left by all that was pressed into it, over 1 at rims,
// and in y how much of the light gets there. `lying` is how much there really is.
float2 leftAt(SurfaceInput input, Params p, float depth, float lying)
{
    if (!snow_prints_on || depth <= 0.0)
        return float2(1.0);
    Prints* prints = &pointToParams<Data>(input).prints;
    float3 pressed = float3(0.0);
    // Walls are most of what is seen, and only blasts get to them, which are large.
    if (p.print_counts.x > 0 && input.normal.y >= 0.3)
        pressed = pressedBy(&prints.small[bucketOf(input.position, small_cell) & (small_buckets - 1)], prints, input.position, input.normal, depth);
    if (p.print_counts.y > 0)
        pressed = max(pressed, pressedBy(&prints.large[bucketOf(input.position, large_cell) & (large_buckets - 1)], prints, input.position, input.normal, depth));
    // No rim stands in the hollow of another print.
    float rim = pressed.y / depth * (1.0 - saturate(pressed.x / (0.2 * depth)));
    // Nor where there is too little for one, which would only close the gaps of thin snow.
    rim *= saturate((lying - closed_depth) / (2.0 * closed_depth));
    float left = 1.0 - pressed.x / depth + rim;
    return float2(min(left, rise_max), 1.0 / (1.0 + narrow_shade * pressed.z));
}

// Whitens what is cold and outdoors: `frost` is how much of it there is, 0 to 1.
void applyFrost(inout Surface s, float frost, float3 at, float dent)
{
    if (frost <= 0.0)
        return;
    // It takes to the edges and bumps of a normal map, and comes in patches, then all over.
    float2 broad = noisePair(at * 1.3);
    float2 fine = noisePair(at.zxy * 17.0);
    float2 needles = noisePair(at.yzx * float3(61.0, 143.0, 61.0));
    float gap = 0.15 + 0.35 * broad.x + 0.3 * fine.x + 0.2 * needles.x - 0.5 * dent;
    float covered = frost * 0.8 * smoothstep(gap - 0.3, gap + 0.3, 1.3 * frost) * (0.65 + 0.35 * needles.y);
    s.base_color = lerp(s.base_color, frost_color, covered);
    s.roughness = lerp(s.roughness, 0.6, covered);
    s.metalness *= 1.0 - covered;
    s.coat_weight *= 1.0 - covered;
}

public struct Snow : IOverlay
{
    public static void apply(SurfaceInput input, inout Surface s)
    {
        Params p = readParams<Params>(input);
        float4 texel = readImage(input, 0, input.lightmap_uv);
        // Turned, as the cells of noise would else line up with floors and walls.
        float3 at = mul(turn, input.position);
        float pixel = max(length(ddx(input.position)), length(ddy(input.position)));
        float depth = pastBare(p, depthAt(input, p, texel.r), input.position, pixel);
        float2 left = leftAt(input, p, max(depth, frost_depth), depth);
        // Snow gathers in the joints and dents of a normal map before it does on their sides.
        float dent = 1.0 - saturate(dot(s.normal, input.normal));
        float filled = depth * left.x / closed_depth;
        if (filled < 2.0)
            applyFrost(s, texel.b * frostAt(input, p) * saturate(left.x), at, dent);
        if (filled < 0.05)
            return;

        float2 broad = noisePair(at * 0.9);
        float2 middling = noisePair(at.yzx * 4.7);
        float2 fine = noisePair(at.zxy * 23.0);
        float gap = 0.1 + 0.3 * broad.x + 0.3 * middling.x + 0.25 * fine.x + 0.8 * dent;
        float covered = smoothstep(gap - edge, gap + edge, filled);
        // What was pressed is packed: no gaps, but thin enough for what is under it to show through.
        float pressed = depth > closed_depth ? saturate(4.0 * (1.0 - left.x)) : 0.0;
        covered = lerp(covered, 1.0 - exp(-(0.002 + depth * left.x) / packed_clear), pressed);
        if (covered <= 0.0)
            return;

        // It hides what is under it only once it is thick.
        float3 normal = lerp(s.normal, input.normal, saturate(filled * 0.6));
        float2 tilt = p.bumpiness * ((broad - 0.5) * 0.12 + (middling - 0.5) * 0.18 + (fine - 0.5) * 0.12) * (1.0 - 0.7 * pressed);
        float roughness = 0.75;
        float glint = 0.0;
        // Farther off, crystals are smaller than pixels.
        if (p.sparkle > 0.0 && pixel < 1.0 / crystals)
        {
            float2 crystal = noisePair(at * crystals);
            glint = saturate(p.sparkle * smoothstep(0.8, 0.9, crystal.x) * (1.0 - smoothstep(0.4, 1.0, pixel * crystals)));
            tilt += glint * (crystal.y - 0.5) * float2(0.7, -0.5);
            roughness -= 0.45 * glint;
        }
        // Across the surface, whichever way it faces.
        float3 across = normalize(abs(input.normal.y) > 0.5 ? float3(input.normal.y, -input.normal.x, 0.0) : float3(input.normal.z, 0.0, -input.normal.x));
        normal = normalize(normal + across * tilt.x + cross(input.normal, across) * tilt.y);

        s.normal = normalize(lerp(s.normal, normal, covered));
        // Glints are to shine, not to be dark spots where they face away from the light.
        s.base_color = lerp(s.base_color, min(p.color * (0.92 + 0.08 * middling.y) * left.y * (1.0 + 0.25 * glint), 1.0), covered);
        s.roughness = lerp(s.roughness, roughness, covered);
        s.metalness *= 1.0 - covered;
        s.specular_weight = lerp(s.specular_weight, 0.6, covered);
        s.emission *= 1.0 - covered;
        s.coat_weight *= 1.0 - covered;
    }
};
