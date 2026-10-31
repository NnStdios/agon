// The static world: one mesh in world space drawn surface by surface,
// each with a texture (bindless, by slot) and a colour from push
// constants. Untextured surfaces show the 1 m grid instead.

import scene;

// Must match `DrawConstants` in src/renderer/vulkan/WorldPass.zig.
struct DrawConstants
{
    Vertex* vertices;
    Scene* scene;
    // Linear RGBA multiplier.
    float4 color;
    // Slot in `textures`; 0 is white, meaning untextured.
    uint texture;
};

[[vk::push_constant]]
ConstantBuffer<DrawConstants> draw;

// Bindings must match src/renderer/vulkan/Textures.zig.
[[vk::binding(0, 0)]]
Texture2D textures[];
[[vk::binding(2, 0)]]
SamplerState repeat_sampler;

struct VertexOutput
{
    float4 position : SV_Position;
    float3 world : POSITION0;
    float3 normal : NORMAL0;
    float4 color : COLOR0;
    float2 uv : TEXCOORD0;
    nointerpolation uint texture : TEXCOORD1;
};

// How much darker the 1 m grid lines are on untextured surfaces.
static const float grid_strength = 0.18;

[shader("vertex")]
VertexOutput vertexMain(uint vertex_index : SV_VulkanVertexID)
{
    Vertex v = draw.vertices[vertex_index];
    VertexOutput output;
    output.position = mul(float4(v.position, 1.0), draw.scene.view_projection);
    output.world = v.position;
    output.normal = v.normal;
    float4 vertex_color = unpackColor(v.color);
    output.color = float4(srgbToLinear(vertex_color.rgb), vertex_color.a) * draw.color;
    output.uv = v.uv;
    output.texture = draw.texture;
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    float3 n = normalize(input.normal);
    float3 albedo = textures[NonUniformResourceIndex(input.texture)].Sample(repeat_sampler, input.uv).rgb * input.color.rgb;
    float grid = input.texture == 0 ? grid_strength * gridLine(input.world, n) : 0.0;
    return float4(albedo * sceneLight(n) * (1.0 - grid), 1.0);
}
