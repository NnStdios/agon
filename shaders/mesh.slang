// Lit, flat-coloured meshes in world space (metres, +Y up), drawn with
// reverse depth. Vertices and the draw's transform and light are pulled
// through buffer device addresses rather than bound, so a draw needs only
// push constants.

import scene;

// Must match `DrawData` in src/renderer/vulkan/MeshPass.zig.
struct DrawData
{
    float4x4 model;
    // An ambient cube: +X, -X, +Y, -Y, +Z, -Z, rgb used.
    float4 ambient[6];
    // 0 lights the mesh with the fixed sun and sky instead.
    uint has_ambient;
};

// Must match `DrawConstants` in src/renderer/vulkan/MeshPass.zig.
struct DrawConstants
{
    DrawData* data;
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

// How much darker the 1 m grid lines are, so distances and speed can be judged.
static const float grid_strength = 0.18;

// The ambient cube's light on a surface facing `n` (unit length): each
// face weighted by the squared normal component pointing at it.
float3 ambientLight(DrawData* data, float3 n)
{
    float3 weights = n * n;
    uint3 faces = select(n >= 0.0, uint3(0, 2, 4), uint3(1, 3, 5));
    return weights.x * data.ambient[faces.x].rgb + weights.y * data.ambient[faces.y].rgb + weights.z * data.ambient[faces.z].rgb;
}

[shader("vertex")]
VertexOutput vertexMain(uint vertex_index : SV_VulkanVertexID)
{
    Vertex v = draw.vertices[vertex_index];
    float4 world = mul(float4(v.position, 1.0), draw.data.model);
    VertexOutput output;
    output.position = mul(world, draw.scene.view_projection);
    output.world = world.xyz;
    // Right for rotations and uniform scales, the only transforms meshes get so far.
    output.normal = mul(float4(v.normal, 0.0), draw.data.model).xyz;
    output.color = srgbToLinear(unpackColor(v.color).rgb);
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    float3 n = normalize(input.normal);
    float3 light = draw.data.has_ambient != 0 ? ambientLight(draw.data, n) : sceneLight(n);
    light += dynamicLight(draw.scene, input.world, n);
    float3 lit = input.color * light * (1.0 - grid_strength * gridLine(input.world, n));
    return float4(lit, 1.0);
}
