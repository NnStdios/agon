// A fixed triangle with a colour per corner; no vertex buffer needed.
// Positions are in clip space with +Y up (the renderer flips the viewport),
// wound counter-clockwise as seen on screen. The vertex index uses
// SV_VulkanVertexID: SV_VertexID would need the DrawParameters capability.

static const float2 positions[3] = {
    float2(0.0, 0.5),
    float2(-0.5, -0.5),
    float2(0.5, -0.5),
};

static const float3 colors[3] = {
    float3(1.0, 0.2, 0.2),
    float3(0.2, 1.0, 0.2),
    float3(0.2, 0.4, 1.0),
};

struct VertexOutput
{
    float4 position : SV_Position;
    float3 color : COLOR0;
};

[shader("vertex")]
VertexOutput vertexMain(uint vertex_id: SV_VulkanVertexID)
{
    VertexOutput output;
    output.position = float4(positions[vertex_id], 0.0, 1.0);
    output.color = colors[vertex_id];
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    return float4(input.color, 1.0);
}
