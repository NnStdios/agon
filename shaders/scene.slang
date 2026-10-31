// What the 3D scene's shaders share: the vertex and scene layouts, colour
// decoding, and the fixed sun and sky light for whatever has no lightmap
// (models, and maps converted without one).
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

// Must match `Scene` in src/renderer/vulkan/MeshPass.zig.
public struct Scene
{
    public float4x4 view_projection;
};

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

// 1 where a 1 m grid line crosses the surface, antialiased to about a pixel.
public float gridLine(float3 world, float3 normal)
{
    float3 a = abs(normal);
    float2 uv = a.y >= a.x && a.y >= a.z ? world.xz : (a.x >= a.z ? world.zy : world.xy);
    float2 distance = abs(frac(uv - 0.5) - 0.5) / max(fwidth(uv), 1e-5);
    return 1.0 - saturate(min(distance.x, distance.y));
}
