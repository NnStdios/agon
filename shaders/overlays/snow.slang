// Snow on the ground: specks where it is thin, closing as it gets deeper.
// How much reaches a spot is in image 0, laid out like the baked light. Where it
// is deeper than its gaps, it lifts the floor.

import ousia_surface;

// Must match `Params` in src/client/SnowGround.zig.
struct Params
{
    // Per heat class, m.
    float depths[16];
    float3 color;
    float bumpiness;
    // The size of image 0.
    float2 texels;
    float sparkle;
    float padding;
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
        float filled = depth / closed_depth;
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
        normal = tiltedBy(normal, input.position, bulk, riseOf(input, p, bulk, broad.x, middling.x));

        s.normal = normalize(lerp(s.normal, normal, covered));
        s.base_color = lerp(s.base_color, p.color * (0.92 + 0.08 * middling.y), covered);
        s.roughness = lerp(s.roughness, roughness, covered);
        s.metalness *= 1.0 - covered;
        s.specular_weight = lerp(s.specular_weight, 0.6, covered);
        s.emission *= 1.0 - covered;
        s.coat_weight *= 1.0 - covered;
    }
};
