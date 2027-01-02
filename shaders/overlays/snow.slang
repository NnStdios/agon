// Snow on the ground: specks where it is thin, closing as it gets deeper.
// How much reaches a spot is in image 0, laid out like the baked light, and in image 1
// what presses into it (src/client/snow_shapes.zig), and in image 2 what is in the way of
// blasts (src/client/SnowBlasts.zig). Where it is deep, a surface of its own lies over this (`SnowSurface`). Frost is on what is too steep for it.

import ousia_spread;
import ousia_surface;
import ousia_torn;
import overlay_names;
import snow_look;

// Must match `Params` in src/client/SnowGround.zig.
struct Params
{
    // Per heat class, m.
    float depths[16];
    // Per heat class, 0 to 1.
    float frosts[16];
    // Per heat class, 0 to 1.
    float wets[16];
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
    // 1 to draw grain, ripples, and glints.
    uint grained;
    // `SnowCover.fallen` and `deepest`, m.
    float fallen;
    float deepest;
    // How many of the small ones get to walls.
    uint small_balls;
    // How much of the most snow the wind sticks to a wall facing it, as how long this is along its normal.
    float2 sticks;
    // `SnowSplats.clock`, s, and 1 while there are any.
    float splat_clock;
    uint has_splats;
    float3 frost_color;
    // `SnowCover.frosted`.
    float frosted;
    // How hard it rains, 0 to 1, and a clock for that, s.
    float raining;
    float rain_clock;
    uint2 padding;
};

// The rest must match src/client/SnowPrintTable.zig.
struct Print
{
    float3 position;
    float half_width;
    float half_length;
    float2 along;
    // `Params.fallen`, `frosted`, and `deepest` when it was made.
    float fallen;
    float frosted;
    float depth;
    float share;
    float rim;
    // Which one of image 1.
    uint shape;
    // 1 if it reaches up and down as far as to its sides, and walls, 2 if it lies along a wall, and 3 if it does and is
    // snow that was thrown there. Of that, `depth` is how thick it is, and `fallen` when it landed and `frosted` how
    // long it stays, by `Params.splat_clock`, and `share` how much of it has spread out from where it hit.
    uint ball;
    // 1 more than its place in image 2, or 0, and how large the cells there are, m.
    uint spread;
    float spread_cell;
    // How far over `position` its underside is at its back and its front end, m; along a wall how much of its length
    // goes level and how much up, unit length.
    float2 over;
    // Of two on a wall, the later has the greater.
    uint order;
    // How far its outline is torn, m, and how much it leaves behind where that is the most.
    float ragged;
    float leaves;
    uint3 padding;
};

// Small ones come first, then large ones, then those of `splats`.
static const uint small_buckets = 4096;
static const uint large_buckets = 2048;
static const float small_cell = 0.25;
static const float large_cell = 2.0;
static const uint stuck_buckets = 16384;
static const float stuck_cell = 0.5;
static const float rim_reach = 1.5;
// Must match `count` in src/client/snow_shapes.zig, and `Shape.side` in LooseGround.zig of Ousia.
static const float shapes = 26.0;
static const float shape_side = 128.0;
// How high rims pile up, of the depth round them.
static const float rise_max = 2.0;
// The most that sticks to one spot of what was thrown there, m, and how much steeper than it is its sides look.
static const float thrown_most = 0.03;
static const float thrown_steep = 1.2;
// It has gaps of its own, so all it does toward its edges is to thin out, up to this deep, m. It is as bright as other
// snow from the second on.
static const float thrown_closed = 0.005;
static const float thrown_bright = 0.016;
static const float thrown_dark = 0.66;
// Farther behind a surface than this, m, it is on the other side of a wall, or round an edge.
static const float thrown_behind = 0.03;
// It spreads out from where it hit: how soft the edge of that is, and how uneven, of its size, in cells of so many for each m.
static const float thrown_soft = 0.45;
static const float thrown_uneven = 0.5;
static const float thrown_uneven_cells = 23.0;
// Where several lie close to each other they grow together: how far out one reaches for that, of its size, and how thick
// that gets, of what both have there.
static const float joins_within = 1.3;
static const float joins_thick = 1.5;
// The most that `tornAside` moves an outline, of how ragged it is.
static const float torn_most = 2.1;
// How much darker a hole as deep as half its width is.
static const float narrow_shade = 0.5;

struct Prints
{
    // Of `list` and of `splats`: the middle of each, and how far from it at most it does anything, m; less than 0 for what does
    // nothing to walls. Apart from them, as it is all that is read of those that do not get to a pixel.
    float4 reaches[2048];
    float4 splat_reaches[2048];
    Print list[2048];
    // Of `ball` 3.
    Print splats[2048];
    // Where the prints of each bucket start in `places`, times 64, and how many it has.
    uint starts[small_buckets + large_buckets + stuck_buckets];
    // Eight in each: places in `list`, or in `splats`. As many as there are.
    uint4 places[1];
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
// How much sticks to a wall that the wind blows at, of what lies in the open, and at most, m:
// not enough to close all over. The share must match `stuck_share` in src/client/SnowReach.zig.
static const float stuck_share = 0.3;
static const float stuck_most = 0.013;
// How little sticks to a wall that faces away, and how far round it is as much as on one facing the wind. Must match
// `lee_share` and `wavers` in src/client/SnowReach.zig.
static const float lee_share = 0.7;
static const float wavers = 1.3;
// It comes in gusts, which leave less in some places than in others, so large, m.
static const float gust_size = 1.7;
static const float gust_least = 0.35;
// How deep it is where the last gaps close, m.
static const float closed_depth = 0.012;
// What fell on top hides that what is under it was packed, m. Must match `packed_under` in loose_ground.slang of Ousia.
static const float packed_under = 0.03;
// How soft the edges of its patches are, of `closed_depth`.
static const float edge = 0.12;

static const float3x3 turn = float3x3(0.36, 0.48, -0.8, -0.8, 0.6, 0.0, 0.48, 0.64, 0.6);

// What of snow and frost gets to a spot.
struct Reach
{
    // The share of what lies in the open.
    float snow;
    // Of the frost there can be.
    float frost;
    // Of the most that the wind sticks to walls.
    float stuck;
    uint heat_class;
};

// Must match `steepnessHolds` in src/client/SnowReach.zig, and the lower end `snowy_up` in src/sim/snow/ShotWay.zig.
float steepnessHolds(float up)
{
    return smoothstep(0.3, 0.74, up);
}

// Must match `windOn` in src/client/SnowReach.zig.
float windOn(float2 normal, float2 sticks)
{
    float strength = length(sticks);
    if (strength < 1e-4)
        return 0.0;
    float against = max(dot(normal, sticks) / strength, -1.0);
    return strength * lerp(lee_share, 1.0, min((against + 1.0) / wavers, 1.0));
}

// Must match `heldBy` in src/client/SnowReach.zig.
float heldBy(float blown)
{
    return 1.0 - exp(-1.5 * blown);
}

// The world has it in image 0, and what moves for all of it at once, `SnowGround.Coat.values`.
Reach reachAt(SurfaceInput input, Params p)
{
    Reach reach;
    if (input.values.z > 0.0)
    {
        float holds = steepnessHolds(input.normal.y);
        reach.snow = input.values.x * holds;
        // What looks down sees less of the open air.
        reach.frost = input.values.y * lerp(0.3, 1.0, saturate(1.0 + input.normal.y));
        reach.stuck = heldBy(input.values.w * windOn(input.normal.xz, p.sticks)) * (1.0 - holds);
        reach.heat_class = uint(input.values.z - 0.5);
        return reach;
    }
    float4 texel = readImage(input, 0, input.lightmap_uv);
    reach.snow = texel.r;
    reach.frost = texel.b;
    reach.stuck = texel.a;
    // At a texel's middle, as a class between two others is neither.
    float2 middle = (floor(input.lightmap_uv * p.texels) + 0.5) / p.texels;
    reach.heat_class = min(uint(readImageAt(input, 0, middle).g * 255.0 + 0.5), 15u);
    return reach;
}

// How deep it is, m: what lies there, and what the wind stuck to it.
float depthOf(Params p, Reach reach)
{
    float open = p.depths[reach.heat_class];
    return reach.snow * open + reach.stuck * min(stuck_share * open, stuck_most);
}

// What `depth` is once the patches are taken out that began without snow.
float pastBare(Params p, float depth, float3 at, float spacing)
{
    if (p.bare_depth <= 0.0 || depth <= 0.0)
        return depth;
    return max(depth - p.bare_depth * patchesAt(at, p.bare_share, p.bare_seed, spacing), 0.0);
}

// Must match `Buckets.of` in src/client/SnowPrintTable.zig.
uint bucketOf(float3 position, bool large)
{
    int2 at = int2(floor(position.xz / (large ? large_cell : small_cell)));
    uint mixed = (uint(at.x) * 0x9e3779b1u) ^ (uint(at.y) * 0x85ebca77u);
    uint number = mixed ^ (mixed >> 15);
    return large ? small_buckets + (number & (large_buckets - 1)) : number & (small_buckets - 1);
}

// As `bucketOf`, of what was thrown at walls. Must match `Buckets.ofStuck` there.
uint stuckBucketOf(float3 position)
{
    int3 at = int3(floor(position / stuck_cell));
    uint mixed = (uint(at.x) * 0x9e3779b1u) ^ (uint(at.y) * 0xc2b2ae35u) ^ (uint(at.z) * 0x85ebca77u);
    return small_buckets + large_buckets + ((mixed ^ (mixed >> 15)) & (stuck_buckets - 1));
}

// The prints of one bucket, one after the other.
struct Walk
{
    Prints* prints;
    uint next;
    uint end;
    // The eight that `next` is among.
    uint4 places;

    __init(Prints* prints, uint bucket)
    {
        uint start = prints.starts[bucket];
        this.prints = prints;
        next = start >> 6;
        end = next + (start & 63);
        places = uint4(0);
        if (next < end)
            places = loadAligned<16>(&prints.places[next >> 3]);
    }

    // Whether there is another one, and its place.
    [mutating]
    bool take(out uint index)
    {
        index = 0;
        if (next >= end)
            return false;
        index = (places[(next & 7) >> 1] >> ((next & 1) * 16)) & 0xffff;
        next++;
        if ((next & 7) == 0 && next < end)
            places = loadAligned<16>(&prints.places[next >> 3]);
        return true;
    }
};

// How much of its full depth a print of `shape` has at `at`, its half width and length
// being 1, and in y how much of its rim.
float2 profileOf(SurfaceInput input, uint shape, float2 at)
{
    // Not into the image beside it.
    float2 place = clamp((at / rim_reach + 1.0) * 0.5, 0.5 / shape_side, 1.0 - 0.5 / shape_side);
    return readImageAt(input, 1, float2((float(shape) + place.x) / shapes, place.y)).xy;
}

// How much narrower the ball `print` is `from` its middle, m, on a surface facing `normal`, by how far round it is to there.
float leftOfBall(SurfaceInput input, Print print, float3 from, float3 normal)
{
    if (print.spread == 0)
        return 1.0;
    // Over the surface, as what is in it has nothing to say.
    SpreadAt at = spreadAt(print.spread - 1, from / print.spread_cell + normal);
    return spreadLeft(at, readImageAt(input, 2, at.below).a, readImageAt(input, 2, at.above).a, length(from) / print.spread_cell);
}

// How much of the force of `print`, a ball, is left at snow `depth` deep, `from` its middle, m. Must match `SnowPrint.forceAt`.
float ballForce(Print print, float3 from, float depth)
{
    float off = from.y < 0.0 ? max(-from.y - depth, 0.0) : from.y;
    return print.half_width < 1e-3 ? 0.0 : pow(saturate(1.0 - off * off / (print.half_width * print.half_width)), 2.5);
}

// Where `from`, m from a ball's middle, is on a surface facing `normal`, its half width
// being 1 there: less wide the farther off the surface, or the snow `depth` deep on it,
// is. Far out where it does not reach.
float2 onBall(Print print, float3 from, float3 normal, bool level, float depth)
{
    float off = level ? (from.y < 0.0 ? max(-from.y - depth, 0.0) : from.y) : dot(from, normal);
    float wide = print.half_width < 1e-3 ? 0.0 : sqrt(saturate(1.0 - off * off / (print.half_width * print.half_width)));
    if (wide < 0.05)
        return float2(rim_reach);
    float2 at = float2(from.x * print.along.y - from.z * print.along.x, dot(from.xz, print.along));
    if (!level)
    {
        // What faces straight down has no side of its own.
        float3 side = abs(normal.y) > 0.99 ? float3(1.0, 0.0, 0.0) : normalize(float3(normal.z, 0.0, -normal.x));
        at = float2(dot(from, side), dot(from, cross(normal, side)));
    }
    return at / (print.half_width * wide);
}

// Whether a surface facing `normal`, or the snow `depth` deep on it, is near enough to the middle of a ball, `from` which
// this is, m, for it to get there: as `onBall`, but before its outline is torn and with nothing in its way.
bool mayReach(Print print, float3 from, float3 normal, bool level, float depth)
{
    float off = level ? (from.y < 0.0 ? max(-from.y - depth, 0.0) : from.y) : abs(dot(from, normal)) - torn_most * print.ragged;
    return off < print.half_width;
}

// Where `from`, m from the middle of `print`, which lies along a wall, is on a surface facing `normal`, its half width and
// length being 1. Far out where it does not reach.
float2 onWall(Print print, float3 from, float3 normal)
{
    float off = dot(from, normal) / print.half_width;
    if (abs(off) >= 1.0)
        return float2(rim_reach);
    float3 level = float3(print.along.x, 0.0, print.along.y);
    level = normalize(level - dot(level, normal) * normal + 1e-5);
    float3 up = cross(normal, level);
    up *= up.y < 0.0 ? -1.0 : 1.0;
    float3 length_ = level * print.over.x + up * print.over.y;
    float3 across = cross(normal, length_);
    return float2(dot(from, across) / print.half_width, dot(from, length_) / print.half_length);
}

// Whether so little is left of snow `depth` deep, `gone` of which was taken away, and of its frost, that nothing else shows there.
bool isBare(float gone, float depth, float bared)
{
    return gone >= 0.99 * depth && bared >= 0.99;
}

// What the prints of `bucket` do to snow `depth` deep, of which others left `around`:
// how much they take away in x, and how much of a rim there is in y, m; and in z how deep
// they are for their width, as light does not get into narrow holes. In w is how much fell
// into the deepest since, m, of what falls in the open `reaches` of it getting here.
// `bared` becomes the share of the frost they took off that is not back yet, where that is more.
float4 pressedBy(SurfaceInput input, Params p, uint bucket, Prints* prints, float depth, float around, float reaches, inout float bared)
{
    float4 most = float4(0.0);
    // By balls, which come first: no hole is dark in what they left.
    float blown = 0.0;
    // Nobody walks on walls.
    bool level = input.normal.y >= 0.3;
    // How far `torn_by`, m, tears outlines here, and how much is left here: most prints have the same.
    float torn_by = 0.0;
    float2 aside = float2(0.0);
    float torn_left = -1.0;
    Walk walk = Walk(prints, bucket);
    uint index;
    while (walk.take(index))
    {
        float4 reach = loadAligned<16>(&prints.reaches[index]);
        float3 from = input.position - reach.xyz;
        if (dot(from, from) > reach.w * reach.w || (!level && reach.w < 0.0))
            continue;
        Print print = loadAligned<16>(&prints.list[index]);
        if (print.ball == 1 && !mayReach(print, from, input.normal, level, depth))
            continue;
        if (print.ragged > 0.0)
        {
            if (print.ragged != torn_by)
                aside = tornAside(input.position, print.ragged);
            torn_by = print.ragged;
            from.xz += aside;
        }
        float2 at;
        // What is too low for a ball, m, and how much of its force gets there.
        float under = 0.0;
        float force = 1.0;
        if (print.ball == 2)
            at = onWall(print, from, input.normal);
        else if (print.ball != 0)
        {
            print.half_width *= leftOfBall(input, print, from, input.normal);
            at = onBall(print, from, input.normal, level, depth);
            if (level)
            {
                force = ballForce(print, from, depth);
                under = max(-from.y - sqrt(max(print.half_width * print.half_width - dot(from.xz, from.xz), 0.0)), 0.0);
            }
        }
        // The same place of the floors above and below is not pressed.
        else if (!level || abs(from.y) > max(1.8 * max(print.half_width, print.half_length), 0.5))
            continue;
        else
            at = float2(from.x * print.along.y - from.z * print.along.x, dot(from.xz, print.along)) / float2(print.half_width, print.half_length);
        if (any(abs(at) >= rim_reach))
            continue;
        // Snow that comes later makes it no deeper.
        float share = print.share * min(1.0, print.depth / max(p.deepest, 1e-4));
        float fresh = max(p.fallen - print.fallen, 0.0) * reaches;
        float goes = share * depth * force;
        if (print.leaves > 0.0)
        {
            if (torn_left < 0.0)
                torn_left = tornLeft(input.position);
            goes *= 1.0 - print.leaves * torn_left;
        }
        if (print.ball != 2 && any(print.over != 0.0))
            goes = min(goes, depth - (lerp(print.over.x, print.over.y, saturate(at.y * 0.5 + 0.5)) - from.y));
        float hole = max(goes - fresh, 0.0);
        float2 profile = profileOf(input, print.shape, at);
        float gone = min(hole * profile.x, max(depth - under, 0.0));
        // Feet take frost only as long as they are seen in the snow.
        float cold = print.ball != 0 ? 1.0 : saturate(hole / max(share * depth, 1e-5));
        bared = max(bared, print.share * profile.x * cold * force * saturate(1.0 - (p.frosted - print.frosted)) * step(under, depth));
        if (print.ball != 0)
            blown = max(blown, gone);
        float there = print.ball != 0 ? around : max(around - blown, 0.0);
        most.y = max(most.y, min(hole, there) * profile.y * print.rim);
        // Only the deepest is seen, not what was there before it or did not get as low.
        if (gone > most.x)
            most.xzw = float3(gone, min(hole, there) * profile.x / print.half_width, fresh);
        // Where blasts lie over each other one of the first has mostly taken all there is.
        if (isBare(most.x, depth, bared))
            break;
    }
    return most;
}

// How much of what was thrown at a wall is left there by what those of `bucket` knocked off after `order`, 0 to 1.
float leftOfThrown(SurfaceInput input, uint bucket, Prints* prints, uint order)
{
    float left = 1.0;
    Walk walk = Walk(prints, bucket);
    uint index;
    while (walk.take(index))
    {
        float4 reach = loadAligned<16>(&prints.reaches[index]);
        float3 from = input.position - reach.xyz;
        if (reach.w < 0.0 || dot(from, from) > reach.w * reach.w)
            continue;
        Print print = loadAligned<16>(&prints.list[index]);
        if (print.ball != 2 || print.order <= order)
            continue;
        float2 at = onWall(print, from, input.normal);
        if (all(abs(at) < rim_reach))
            left = min(left, 1.0 - print.share * profileOf(input, print.shape, at).x);
    }
    return left;
}

// How much of `print`, snow that was thrown, is there yet at `at`, its half width and length being 1: it spreads out from
// where it hit, on the way it came, until `print.share` is 1. `wobble`, -0.5 to 0.5, makes that uneven.
float spreadTo(Print print, float2 at, float wobble)
{
    // One that is long came in flat, and hit at its back.
    float back = min(0.5 * (print.half_length / print.half_width - 1.0), 0.8);
    float out_ = length(at + float2(0.0, back)) + thrown_uneven * wobble;
    float farthest = 1.1 * rim_reach + back + thrown_soft;
    return saturate((print.share * farthest - out_) / thrown_soft);
}

// How thick what was thrown here lies, m (src/client/SnowSplats.zig).
float thrownAt(SurfaceInput input, Params p)
{
    if (!snow_prints_on || p.has_splats == 0 || input.values.z > 0.0)
        return 0.0;
    Prints* prints = &pointToParams<Data>(input).prints;
    Walk walk = Walk(prints, stuckBucketOf(input.position));
    if (walk.next == walk.end)
        return 0.0;
    uint index;
    uint knocks = bucketOf(input.position, false);
    float thick = 0.0;
    float joined = 0.0;
    float largest = 0.0;
    float wobble = noise(mul(turn, input.position) * thrown_uneven_cells) - 0.5;
    while (walk.take(index))
    {
        float4 reach = loadAligned<16>(&prints.splat_reaches[index]);
        float3 from = input.position - reach.xyz;
        if (dot(from, input.normal) > thrown_behind || dot(from, from) > reach.w * reach.w)
            continue;
        Print print = loadAligned<16>(&prints.splats[index]);
        float2 at = onWall(print, from, input.normal);
        if (any(abs(at) >= rim_reach))
            continue;
        // It goes from its thin edges in, not all over at once.
        float gone = saturate((p.splat_clock - print.fallen) / print.frosted);
        float there = print.depth * max(profileOf(input, print.shape, at).x - gone, 0.0);
        float away = saturate(1.0 - dot(at, at) / (joins_within * joins_within));
        float near = print.depth * max(away - gone, 0.0);
        if (there + near <= 0.0)
            continue;
        float left = spreadTo(print, at, wobble);
        if (p.small_balls > 0 && left > 0.0)
            left *= leftOfThrown(input, knocks, prints, print.order);
        thick += there * left;
        joined += near * left;
        largest = max(largest, near * left);
    }
    // One alone stays as it is.
    thick += joins_thick * (joined - largest) * smoothstep(-0.25, 0.15, wobble);
    if (thick <= 0.0)
        return 0.0;
    // The image of its shape is too coarse for its finest grains.
    thick *= lerp(0.55, 1.3, noise(mul(turn, input.position) * 110.0));
    return thrown_most * (1.0 - exp(-thick / thrown_most));
}

// `normal` of a surface that `height`, m, is laid on, by how that changes from pixel to pixel.
float3 raisedBy(float3 normal, float3 position, float height)
{
    float3 right = ddx(position);
    float3 down = ddy(position);
    float3 across = cross(down, normal);
    float3 along = cross(normal, right);
    float turn = dot(right, across);
    if (abs(turn) < 1e-12)
        return normal;
    float3 rise = (ddx(height) * across + ddy(height) * along) / turn;
    return normalize(normal - rise);
}

// How much of snow `depth` deep is left by all that was pressed into it, over 1 at rims,
// in y how much of the light gets there, and in z how much fell on it since, m. `lying` is
// how much there really is, and `reaches` how much of what falls in the open gets here.
// `frost` becomes the share of that which is left.
float3 leftAt(SurfaceInput input, Params p, float depth, float lying, float reaches, out float frost)
{
    frost = 1.0;
    if (!snow_prints_on || depth <= 0.0)
        return float3(1.0, 1.0, 0.0);
    Prints* prints = &pointToParams<Data>(input).prints;
    float4 pressed = float4(0.0);
    float bared = 0.0;
    // Walls are most of what is seen, and only balls get to them, most of which are large.
    if (p.print_counts.y > 0)
        pressed = pressedBy(input, p, bucketOf(input.position, true), prints, depth, depth, reaches, bared);
    if (!isBare(pressed.x, depth, bared) && (input.normal.y >= 0.3 ? p.print_counts.x > 0 : p.small_balls > 0))
    {
        float4 small = pressedBy(input, p, bucketOf(input.position, false), prints, depth, depth - pressed.x, reaches, bared);
        pressed = float4(max(pressed.x, small.x), max(pressed.y, small.y), small.x > pressed.x ? small.zw : pressed.zw);
    }
    frost = saturate(1.0 - bared);
    // No rim stands in the hollow of another print.
    float rim = pressed.y / depth * (1.0 - saturate(pressed.x / (0.2 * depth)));
    // Nor where there is too little for one, which would only close the gaps of thin snow.
    rim *= saturate((lying - closed_depth) / (2.0 * closed_depth));
    float left = 1.0 - pressed.x / depth + rim;
    // What is shallow for its width is open to nearly all of the sky.
    float dark = narrow_shade * pressed.z * pressed.z / (1.0 + pressed.z);
    return float3(min(left, rise_max), 1.0 / (1.0 + dark), pressed.w);
}

// Whitens what is cold and outdoors: `frost` is how much of it there is, 0 to 1, and
// `upright` how much of that a wall gets on top, which no snow hides.
void applyFrost(inout Surface s, float3 color, float frost, float upright, float3 at, float dent)
{
    if (frost <= 0.0)
        return;
    // It takes to the edges and bumps of a normal map, and comes in patches, then all over.
    float2 broad = noisePair(at * 1.3);
    float2 fine = noisePair(at.zxy * 17.0);
    float2 needles = noisePair(at.yzx * float3(61.0, 143.0, 61.0));
    float gap = 0.15 + 0.35 * broad.x + 0.3 * fine.x + 0.2 * needles.x - 0.5 * dent - 0.05 * upright;
    float covered = frost * lerp(0.8, 0.88, upright) * smoothstep(gap - 0.3, gap + 0.3, 1.3 * frost) * (0.65 + 0.35 * needles.y);
    s.base_color = lerp(s.base_color, color, covered);
    s.roughness = lerp(s.roughness, 0.6, covered);
    s.metalness *= 1.0 - covered;
    s.coat_weight *= 1.0 - covered;
}

// Water makes what soaks it up darker by this, of its brightness, and lies in puddles about so large, m, over so much of
// level ground when there is the most.
static const float soaked_dark = 0.42;
static const float puddle_size = 2.3;
static const float puddle_share = 0.5;
// How much of the open air a spot has to see to get as wet as one in the open: less than so much stays dry.
static const float2 wet_open = float2(0.04, 0.3);
// Of what the ground gets, walls get this much where nothing runs down them.
static const float wall_wet = 0.5;
// Rings of drops: each spot so large, m, has one that runs for so long, s, then one elsewhere in it; how steep they are.
static const float ring_cell = 0.24;
static const float ring_seconds = 0.7;
static const float ring_steep = 0.5;

// How far rings of drops tilt level water at `at`, `clock` as `Params.rain_clock`; `count` is the share of spots that have one.
float2 ringsAt(float2 at, float clock, float count)
{
    float2 tilt = float2(0.0);
    for (uint layer = 0; layer < 2; layer++)
    {
        float2 place = at / ring_cell + float(layer) * float2(0.5, 0.37);
        float2 cell = floor(place);
        float3 chance = hash(int3(int2(cell), layer));
        float time = clock / ring_seconds + chance.x;
        // Where in its spot, another one each time.
        float3 now = hash(int3(int2(cell), 2 + layer + 7 * uint(time)));
        if (now.z > count)
            continue;
        float age = frac(time);
        // Its middle stays far enough from the spot's border that the whole ring is in it.
        float2 off = frac(place) - lerp(float2(0.35), float2(0.65), now.xy);
        float far = length(off);
        float behind = far - 0.34 * age;
        float wave = sin(behind * 70.0) * exp(-behind * behind * 700.0);
        tilt += off / max(far, 1e-3) * wave * (1.0 - age) * smoothstep(0.0, 0.1, age);
    }
    return tilt * ring_steep;
}

// Wets what is outdoors, the more of the open air it sees.
void applyWet(inout Surface s, Params p, float3 normal, Reach reach, float3 at, float dent, float pixel)
{
    float wet = p.wets[reach.heat_class];
    float open = reach.frost;
    if (wet <= 0.0 || open <= wet_open.x)
        return;
    float level = smoothstep(0.35, 0.8, normal.y);
    // It runs down walls in streaks, and soaks and dries in patches.
    // By where it is alone: by the way the wall faces, two that meet at a slight angle would not match.
    float2 aside = 0.3 * noisePair(at * float3(1.3, 0.9, 1.3));
    float3 run = at + float3(aside.x, 0.0, aside.y);
    float runs = 0.55 * noise(run * float3(3.1, 0.35, 3.1)) + 0.3 * noise(run.zyx * float3(9.0, 0.8, 9.0)) + 0.15 * noise(at * 13.0);
    float gets = smoothstep(wet_open.x, wet_open.y, open) * lerp(lerp(wall_wet, 1.0, smoothstep(0.3, 0.8, runs)), 1.0, level);
    float amount = wet * gets * saturate(1.0 + min(normal.y, 0.0));
    float2 patches = noisePair(at * 0.8);
    float gap = 0.45 * patches.x + 0.3 * noise(at.zxy * 3.7) + 0.15 * noise(at.yzx * 19.0) - 0.4 * dent;
    float soaked = smoothstep(gap - 0.2, gap + 0.2, amount * 1.15) * smoothstep(0.0, 0.1, amount);
    // Metal and what is smooth take in none; that only gets a film.
    float porous = (1.0 - s.metalness) * smoothstep(0.25, 0.6, s.roughness);
    float bright = dot(s.base_color, float3(0.2126, 0.7152, 0.0722));
    float3 dark = lerp(float3(bright), s.base_color, 1.25) * soaked_dark;
    s.base_color = lerp(s.base_color, max(dark, 0.0), soaked * porous);
    s.roughness = lerp(s.roughness, min(s.roughness, 0.3), soaked * 0.85);
    float flat_ = smoothstep(0.985, 0.998, normal.y);
    float lows = 0.65 * noise(at / puddle_size) + 0.35 * noise(at.zxy * 1.9) + 0.25 * dent;
    float rim = 1.0 - puddle_share * amount;
    float puddle = flat_ * smoothstep(0.4, 0.9, amount) * smoothstep(rim - 0.04 - pixel, rim + 0.04 + pixel, lows);
    s.normal = normalize(lerp(s.normal, normal, puddle));
    // Far off they are smaller than a pixel.
    float ringed = p.raining * soaked * level * smoothstep(0.1, 0.4, reach.snow) * (1.0 - smoothstep(0.006, 0.02, pixel));
    if (ringed > 0.0)
    {
        float2 rings = ringsAt(at.xz, p.rain_clock, p.raining) * ringed * lerp(0.35, 1.0, puddle);
        s.normal = normalize(s.normal + float3(rings.x, 0.0, rings.y));
    }
    s.roughness = lerp(s.roughness, 0.03, puddle);
    s.specular_weight = lerp(s.specular_weight, 1.0, puddle);
    s.ior = lerp(s.ior, 1.33, puddle);
    s.metalness *= 1.0 - puddle;
}

public struct Snow : IOverlay
{
    public static void apply(SurfaceInput input, inout Surface s)
    {
        Params p = readParams<Params>(input);
        Reach reach = reachAt(input, p);
        if (reach.stuck > 0.0)
            reach.stuck *= lerp(gust_least, 1.25, smoothstep(0.2, 0.8, noise(input.object_position / gust_size)));
        // Turned, as the cells of noise would else line up with floors and walls. The world has no other `object_position`.
        float3 at = mul(turn, input.object_position);
        float pixel = max(length(ddx(input.position)), length(ddy(input.position)));
        float depth = pastBare(p, depthOf(p, reach), input.object_position, pixel);
        // Frost comes back as fast everywhere, snow by how much of it gets there.
        float reaches = lerp(1.0, reach.snow, saturate(depth / frost_depth));
        float frosted;
        float3 left = leftAt(input, p, max(depth, frost_depth), depth, reaches, frosted);
        // As little light gets to the floor of a hole as to the snow in it.
        s.base_color *= left.y;
        // Snow gathers in the joints and dents of a normal map before it does on their sides.
        float dent = 1.0 - saturate(dot(s.normal, input.normal));
        float thrown = thrownAt(input, p);
        float3 raised = raisedBy(input.normal, input.position, thrown * thrown_steep);
        float lying = depth * left.x + thrown;
        float hides = smoothstep(0.0, thrown_closed, thrown);
        float filled = depth * left.x / closed_depth;
        if (filled < 1.0)
            applyWet(s, p, input.normal, reach, input.object_position, dent, pixel);
        if (filled < 1.0)
            applyFrost(s, p.frost_color, reach.frost * p.frosts[reach.heat_class] * frosted * (1.0 - hides), saturate(1.0 - 1.5 * abs(input.normal.y)), at, dent);
        if (filled < 0.05 && hides <= 0.0)
            return;

        // It has no gaps left where the surface over it starts.
        float covered = 1.0;
        float pressed = depth > closed_depth ? saturate(4.0 * (1.0 - left.x)) : 0.0;
        float fresh = min(left.z, depth * left.x);
        if (filled < 1.0)
        {
            float gap = 0.1 + 0.3 * noise(at * 0.9) + 0.3 * noise(at.yzx * 4.7) + 0.25 * noise(at.zxy * 23.0) + 0.8 * dent;
            covered = smoothstep(gap - edge, gap + edge, filled);
            // What was pressed is packed: no gaps, but thin enough for what is under it to show
            // through. What fell on it since comes in specks again.
            float packed = depth * left.x - fresh;
            float film = saturate((packed / closed_depth - 0.05) / 0.15) * (1.0 - exp(-(0.002 + packed) / packed_clear));
            film = max(film, smoothstep(gap - edge, gap + edge, fresh / closed_depth));
            covered = lerp(covered, film, pressed);
            covered = max(covered, smoothstep(0.6, 1.0, filled));
        }
        covered = max(covered, hides);
        if (covered <= 0.0)
            return;

        // It hides what is under it only once it is thick.
        float3 lies = normalize(lerp(s.normal, raised, saturate(filled + hides)));
        SnowLook look = { p.color, p.bumpiness, p.sparkle, p.grained != 0 };
        SnowGrid grid = snowGrid(input.normal);
        SnowSkin skin = snowSkin(look, grid, snowPlace(grid, input.object_position), lies, pixel, pressed * exp(-fresh / packed_under) * (1.0 - hides));
        s.normal = normalize(lerp(s.normal, skin.normal, covered));
        // Light goes through where it is thin, and does not get between its grains.
        float bright = lerp(1.0, lerp(thrown_dark, 1.0, saturate(thrown / thrown_bright)), thrown / max(lying, 1e-5));
        s.base_color = lerp(s.base_color, skin.color * left.y * bright, covered);
        s.roughness = lerp(s.roughness, skin.roughness, covered);
        s.metalness *= 1.0 - covered;
        s.specular_weight = lerp(s.specular_weight, skin.specular_weight, covered);
        s.emission *= 1.0 - covered;
        s.coat_weight *= 1.0 - covered;
    }
};
