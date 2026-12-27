// The surface of snow lying as loose ground (src/client/SnowSurface.zig).

import ousia_surface;
import snow_bores;
import snow_look;

// Must match `Params` in src/client/SnowSurface.zig.
struct Params
{
    float3 color;
    float bumpiness;
    float sparkle;
    // 1 to draw grain, ripples, and glints.
    uint grained;
    // How many holes of shots there are in `Data`.
    uint bore_count;
    // `SnowGround.fallen`, m.
    float fallen;
};

struct Data
{
    Params params;
    Bores bores;
};

public Surface surface(SurfaceInput input)
{
    Params p = readParams<Params>(input);
    Surface s = defaultSurface(input);
    // Seen from above however steep it lies, and by the floor's height, not the
    // snow's, or all of it would crawl as more falls.
    SnowGrid grid = snowGrid(float3(0.0, 1.0, 0.0));
    float3 on_floor = float3(input.position.x, input.position.y - input.loose.depth, input.position.z);
    float pixel = max(length(ddx(input.position)), length(ddy(input.position)));
    SnowLook look = { p.color, p.bumpiness, p.sparkle, p.grained != 0 };
    SnowSkin skin = snowSkin(look, grid, snowPlace(grid, on_floor), input.normal, pixel, input.loose.packed);
    s.base_color = skin.color;
    s.normal = skin.normal;
    s.roughness = skin.roughness;
    s.specular_weight = skin.specular_weight;
    if (p.bore_count > 0)
        boreInto(input, &pointToParams<Data>(input).bores, pixel, p.fallen, s);
    return s;
}
