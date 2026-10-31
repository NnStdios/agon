// What the 3D scene's shaders share: the vertex and scene layouts, colour
// decoding, clustered dynamic lights, and the fixed sun and sky light for
// whatever has no baked light (maps converted without lighting, and models
// on them).
//
// Matrices compile row-major (zslang's default), matching `Mat4`'s memory
// order, and points are row vectors: `mul(p, M)` is `Mat4.transformPoint`.

// Must match `Mesh.Vertex` in src/renderer/Mesh.zig.
public struct Vertex
{
    public float3 position;
    // sRGB-encoded RGBA, R in the low byte.
    public uint color;
    public float3 normal;
    public uint padding;
    public float2 uv;
    public float2 lightmap_uv;
};

// Must match `Mesh.SkinWeights` in src/renderer/Mesh.zig: four u16s in each
// vector, the first in the low half of `x`.
public struct SkinWeights
{
    public uint2 joints;
    public uint2 weights;
};

// Must match `MeshPass.DrawData` in src/renderer/vulkan/MeshPass.zig.
public struct DrawData
{
    public float4x4 model;
    // An ambient cube: +X, -X, +Y, -Y, +Z, -Z, rgb used.
    public float4 ambient[6];
    // 0 lights the mesh with the fixed sun and sky instead.
    public uint has_ambient;
};

// Must match `DynamicLights.GpuLight` in src/renderer/DynamicLights.zig.
public struct Light
{
    public float3 position;
    public float range;
    // Colour times intensity over pi.
    public float3 color;
    public float spot_scale;
    public float3 direction;
    public float spot_offset;
};

// Must match `DynamicLights.ClusterRange`.
public struct ClusterRange
{
    public uint offset;
    public uint count;
};

// Must match `Scene` in src/renderer/vulkan/SceneConstants.zig.
public struct Scene
{
    public float4x4 view_projection;
    // World to view space (+Z forward), for finding a point's light cluster.
    public float4x4 view;
    public Light* lights;
    public ClusterRange* clusters;
    // Indices into `lights`, grouped by cluster.
    public uint* light_indices;
    // The projection's x and y scale: normalised device xy is view xy * scale / z.
    public float2 projection_scale;
    // A depth's slice is floor(log2(depth) * slice_scale + slice_bias).
    public float slice_scale;
    public float slice_bias;
};

// Must match `DynamicLights.tiles_x`, `tiles_y`, and `slices`.
static const uint tiles_x = 16;
static const uint tiles_y = 9;
static const uint slices = 24;

static const float3 sun_direction = normalize(float3(0.45, 0.8, -0.35));
static const float3 sun_color = float3(1.0, 0.95, 0.85);
static const float3 sky_ambient = float3(0.32, 0.36, 0.45);
static const float3 ground_ambient = float3(0.16, 0.14, 0.12);

public float3 srgbToLinear(float3 c)
{
    return select(c <= 0.04045, c / 12.92, pow((c + 0.055) / 1.055, 2.4));
}

public float4 unpackColor(uint packed)
{
    return float4(packed & 0xff, (packed >> 8) & 0xff, (packed >> 16) & 0xff, packed >> 24) / 255.0;
}

// The light reaching a surface facing `n` (unit length).
public float3 sceneLight(float3 n)
{
    float3 ambient = lerp(ground_ambient, sky_ambient, n.y * 0.5 + 0.5);
    return ambient + sun_color * saturate(dot(n, sun_direction));
}

uint tileOf(float ndc, uint count)
{
    return uint(clamp(floor((ndc + 1.0) * 0.5 * count), 0.0, float(count - 1)));
}

// Must match `DynamicLights.clusterOf`.
uint clusterOf(Scene* scene, float3 view)
{
    float2 ndc = view.xy * scene.projection_scale / view.z;
    uint slice = uint(clamp(floor(log2(view.z) * scene.slice_scale + scene.slice_bias), 0.0, float(slices - 1)));
    return (slice * tiles_y + tileOf(ndc.y, tiles_y)) * tiles_x + tileOf(ndc.x, tiles_x);
}

// Light from the scene's dynamic lights reaching `world` on a surface facing
// `n` (unit length), with the same falloff and cone as baked lights, over pi.
public float3 dynamicLight(Scene* scene, float3 world, float3 n)
{
    float3 view = mul(float4(world, 1.0), scene.view).xyz;
    ClusterRange range = scene.clusters[clusterOf(scene, view)];
    float3 sum = float3(0.0);
    for (uint i = 0; i < range.count; i++)
    {
        Light light = scene.lights[scene.light_indices[range.offset + i]];
        float3 to_light = light.position - world;
        float distance_sq = dot(to_light, to_light);
        float range_sq = light.range * light.range;
        if (distance_sq >= range_sq)
            continue;
        float3 direction = to_light * rsqrt(max(distance_sq, 1e-8));
        float cosine = dot(n, direction);
        if (cosine <= 0.0)
            continue;
        float ratio_sq = distance_sq / range_sq;
        float window = saturate(1.0 - ratio_sq * ratio_sq);
        float spot = saturate(dot(light.direction, -direction) * light.spot_scale + light.spot_offset);
        // The 1 cm floor keeps a surface touching the light finite.
        sum += light.color * (cosine * window * window * spot * spot / max(distance_sq, min_light_distance_sq));
    }
    return sum;
}

static const float min_light_distance_sq = 1e-4;

// The ambient cube's light on a surface facing `n` (unit length): each
// face weighted by the squared normal component pointing at it.
float3 ambientLight(DrawData* data, float3 n)
{
    float3 weights = n * n;
    uint3 faces = select(n >= 0.0, uint3(0, 2, 4), uint3(1, 3, 5));
    return weights.x * data.ambient[faces.x].rgb + weights.y * data.ambient[faces.y].rgb + weights.z * data.ambient[faces.z].rgb;
}

// All the light on a model's surface at `world` facing `n` (unit length).
public float3 modelLight(DrawData* data, Scene* scene, float3 world, float3 n)
{
    float3 light = data.has_ambient != 0 ? ambientLight(data, n) : sceneLight(n);
    return light + dynamicLight(scene, world, n);
}

// 1 where a 1 m grid line crosses the surface, antialiased to about a pixel.
public float gridLine(float3 world, float3 normal)
{
    float3 a = abs(normal);
    float2 uv = a.y >= a.x && a.y >= a.z ? world.xz : (a.x >= a.z ? world.zy : world.xy);
    float2 distance = abs(frac(uv - 0.5) - 0.5) / max(fwidth(uv), 1e-5);
    return 1.0 - saturate(min(distance.x, distance.y));
}
