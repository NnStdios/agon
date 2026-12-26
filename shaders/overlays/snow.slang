// Snow on the ground: specks where it is thin, closing as it gets deeper.
// How much reaches a spot is in image 0, laid out like the baked light.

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
// How soft the edges of its patches are, of `closed_depth`.
static const float edge = 0.12;
// Glints are this many to a metre, and only those this near a crystal's middle shine.
static const float crystals = 90.0;

static const float3x3 turn = float3x3(0.36, 0.48, -0.8, -0.8, 0.6, 0.0, 0.48, 0.64, 0.6);

public struct Snow : IOverlay
{
    public static void apply(SurfaceInput input, inout Surface s)
    {
        Params p = readParams<Params>(input);
        float reach = readImage(input, 0, input.lightmap_uv).r;
        if (reach <= 0.0)
            return;
        // At a texel's middle, as a class between two others is neither.
        float2 texel = (floor(input.lightmap_uv * p.texels) + 0.5) / p.texels;
        uint heat_class = min(uint(readImage(input, 0, texel).g * 255.0 + 0.5), 15u);
        float filled = reach * p.depths[heat_class] / closed_depth;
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

        s.normal = normalize(lerp(s.normal, normal, covered));
        s.base_color = lerp(s.base_color, p.color * (0.92 + 0.08 * middling.y), covered);
        s.roughness = lerp(s.roughness, roughness, covered);
        s.metalness *= 1.0 - covered;
        s.specular_weight = lerp(s.specular_weight, 0.6, covered);
        s.emission *= 1.0 - covered;
        s.coat_weight *= 1.0 - covered;
    }
};
