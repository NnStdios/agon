// Lit, flat-coloured meshes in world space (metres, +Y up), drawn with
// reverse depth. Vertices are pulled through a buffer device address
// rather than bound as vertex input, so a draw needs only push constants.
//
// Matrices compile row-major (zslang's default), matching `Mat4`'s memory
// order, and points are row vectors: `mul(p, M)` is `Mat4.transformPoint`.

// Must match `Mesh.Vertex` in src/renderer/Mesh.zig.
struct Vertex
{
    float3 position;
    // sRGB-encoded RGBA, R in the low byte.
    uint color;
    float3 normal;
    uint padding;
};

// Must match `Scene` in src/renderer/vulkan/MeshPass.zig.
struct Scene
{
    float4x4 view_projection;
};

// Must match `DrawConstants` in src/renderer/vulkan/MeshPass.zig.
struct DrawConstants
{
    float4x4 model;
    Vertex* vertices;
    Scene* scene;
};

[[vk::push_constant]]
ConstantBuffer<DrawConstants> draw;

struct VertexOutput
{
    float4 position : SV_Position;
    float3 world : POSITION0;
    float3 normal : NORMAL0;
    float3 color : COLOR0;
};

static const float3 sun_direction = normalize(float3(0.45, 0.8, -0.35));
static const float3 sun_color = float3(1.0, 0.95, 0.85);
static const float3 sky_ambient = float3(0.32, 0.36, 0.45);
static const float3 ground_ambient = float3(0.16, 0.14, 0.12);
// How much darker the 1 m grid lines are, so distances and speed can be judged.
static const float grid_strength = 0.18;

float3 srgbToLinear(float3 c)
{
    return select(c <= 0.04045, c / 12.92, pow((c + 0.055) / 1.055, 2.4));
}

float4 unpackColor(uint packed)
{
    return float4(packed & 0xff, (packed >> 8) & 0xff, (packed >> 16) & 0xff, packed >> 24) / 255.0;
}

[shader("vertex")]
VertexOutput vertexMain(uint vertex_index : SV_VulkanVertexID)
{
    Vertex v = draw.vertices[vertex_index];
    float4 world = mul(float4(v.position, 1.0), draw.model);
    VertexOutput output;
    output.position = mul(world, draw.scene.view_projection);
    output.world = world.xyz;
    // Right for rotations and uniform scales, the only transforms meshes get so far.
    output.normal = mul(float4(v.normal, 0.0), draw.model).xyz;
    output.color = srgbToLinear(unpackColor(v.color).rgb);
    return output;
}

// 1 where a 1 m grid line crosses the surface, antialiased to about a pixel.
float gridLine(float3 world, float3 normal)
{
    float3 a = abs(normal);
    float2 uv = a.y >= a.x && a.y >= a.z ? world.xz : (a.x >= a.z ? world.zy : world.xy);
    float2 distance = abs(frac(uv - 0.5) - 0.5) / max(fwidth(uv), 1e-5);
    return 1.0 - saturate(min(distance.x, distance.y));
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    float3 n = normalize(input.normal);
    float3 ambient = lerp(ground_ambient, sky_ambient, n.y * 0.5 + 0.5);
    float3 light = ambient + sun_color * saturate(dot(n, sun_direction));
    float3 lit = input.color * light * (1.0 - grid_strength * gridLine(input.world, n));
    return float4(lit, 1.0);
}
