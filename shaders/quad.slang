// One textured, tinted rectangle per draw, read from push constants; no
// vertex buffer needed. Rectangles are in pixels from the top-left corner,
// +Y down; UVs are 0..1 from the texture's top-left. Clip space is +Y up
// (the renderer flips the viewport), and both triangles wind
// counter-clockwise as seen on screen so back-face culling keeps them.
// The vertex index uses SV_VulkanVertexID: SV_VertexID would need the
// DrawParameters capability.

// Must match `QuadConstants` in src/renderer/vulkan/Backend.zig. The vec4
// leads so std140 and std430 place every field at the same offset.
struct QuadConstants
{
    float4 color;
    float2 rect_min;
    float2 rect_size;
    float2 target_size;
    float2 uv_min;
    float2 uv_size;
    uint texture;
};

[[vk::push_constant]]
ConstantBuffer<QuadConstants> quad;

// Bindless: every texture, indexed by its handle's slot. Bindings must
// match src/renderer/vulkan/Textures.zig.
[[vk::binding(0, 0)]]
Texture2D textures[];
[[vk::binding(1, 0)]]
SamplerState texture_sampler;

static const float2 corners[6] = {
    float2(0.0, 0.0),
    float2(0.0, 1.0),
    float2(1.0, 1.0),
    float2(0.0, 0.0),
    float2(1.0, 1.0),
    float2(1.0, 0.0),
};

struct VertexOutput
{
    float4 position : SV_Position;
    float4 color : COLOR0;
    float2 uv : TEXCOORD0;
    nointerpolation uint texture : TEXCOORD1;
};

[shader("vertex")]
VertexOutput vertexMain(uint vertex_id: SV_VulkanVertexID)
{
    float2 corner = corners[vertex_id];
    float2 pixel = quad.rect_min + corner * quad.rect_size;
    float2 unit = pixel / quad.target_size;
    VertexOutput output;
    output.position = float4(unit.x * 2.0 - 1.0, 1.0 - unit.y * 2.0, 0.0, 1.0);
    output.color = quad.color;
    output.uv = quad.uv_min + corner * quad.uv_size;
    output.texture = quad.texture;
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    // NonUniformResourceIndex: once quads are batched, neighbouring pixels may pick different textures.
    Texture2D texture = textures[NonUniformResourceIndex(input.texture)];
    return texture.Sample(texture_sampler, input.uv) * input.color;
}
