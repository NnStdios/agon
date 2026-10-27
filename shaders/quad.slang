// One solid-colour rectangle per draw, read from push constants; no vertex
// buffer needed. Rectangles are in pixels from the top-left corner, +Y down.
// Clip space is +Y up (the renderer flips the viewport), and both triangles
// wind counter-clockwise as seen on screen so back-face culling keeps them.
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
};

[[vk::push_constant]]
ConstantBuffer<QuadConstants> quad;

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
};

[shader("vertex")]
VertexOutput vertexMain(uint vertex_id: SV_VulkanVertexID)
{
    float2 pixel = quad.rect_min + corners[vertex_id] * quad.rect_size;
    float2 unit = pixel / quad.target_size;
    VertexOutput output;
    output.position = float4(unit.x * 2.0 - 1.0, 1.0 - unit.y * 2.0, 0.0, 1.0);
    output.color = quad.color;
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    return input.color;
}
