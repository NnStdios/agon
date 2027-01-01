// The surface of snow lying as loose ground (src/client/SnowSurface.zig).

import ousia_surface;
import snow_look;

// Must match `Params` in src/client/SnowSurface.zig.
struct Params
{
    float3 color;
    float bumpiness;
    float sparkle;
    // 1 to draw grain, ripples, and glints.
    uint grained;
};

// Where its normal points up by less than the second it gets the pattern from its sides, too, and by less than the first only
// that: from above, it is drawn out long on what is steep.
static const float2 from_sides = float2(0.35, 0.6);

// `s` and as much of `other` as `share` says.
SnowSkin blended(SnowSkin s, SnowSkin other, float share)
{
    return { lerp(s.color, other.color, share), lerp(s.normal, other.normal, share), lerp(s.roughness, other.roughness, share), lerp(s.specular_weight, other.specular_weight, share) };
}

public Surface surface(SurfaceInput input)
{
    Params p = readParams<Params>(input);
    Surface s = defaultSurface(input);
    // Seen from above, and by the floor's height, not the
    // snow's, or all of it would crawl as more falls.
    SnowGrid grid = snowGrid(float3(0.0, 1.0, 0.0));
    float3 on_floor = float3(input.position.x, input.position.y - input.loose.depth, input.position.z);
    float pixel = max(length(ddx(input.position)), length(ddy(input.position)));
    SnowLook look = { p.color, p.bumpiness, p.sparkle, p.grained != 0 };
    SnowSkin skin = snowSkin(look, grid, snowPlace(grid, on_floor), input.normal, pixel, input.loose.packed);
    float steep = 1.0 - smoothstep(from_sides.x, from_sides.y, abs(input.normal.y));
    if (steep > 0.0)
    {
        SnowGrid along_x = { float3(1.0, 0.0, 0.0), float3(0.0, 1.0, 0.0) };
        SnowGrid along_z = { float3(0.0, 0.0, 1.0), float3(0.0, 1.0, 0.0) };
        float share = smoothstep(0.3, 0.7, input.normal.x * input.normal.x / max(dot(input.normal.xz, input.normal.xz), 1e-6));
        SnowSkin side = skin;
        if (share < 1.0)
            side = snowSkin(look, along_x, snowPlace(along_x, input.position), input.normal, pixel, input.loose.packed);
        if (share > 0.0)
            side = blended(side, snowSkin(look, along_z, snowPlace(along_z, input.position), input.normal, pixel, input.loose.packed), share);
        skin = blended(skin, side, steep);
        skin.normal = normalize(skin.normal);
    }
    s.base_color = skin.color;
    s.normal = skin.normal;
    s.roughness = skin.roughness;
    s.specular_weight = skin.specular_weight;
    return s;
}
