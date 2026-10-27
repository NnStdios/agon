// Batched 2D quads: textured, tinted triangles in content pixels (top-left
// origin, +Y down), from one vertex buffer per frame. The projection maps
// pixels to clip space with +Y up (the renderer flips the viewport).
//
// Matrices compile row-major (zslang's default), matching `Mat4`'s memory
// order, and points are row vectors: `mul(p, M)` is `Mat4.transformPoint`.

// Must match `Vertex` in src/renderer/Batcher2d.zig.
struct VertexInput
{
    [[vk::location(0)]] float2 position : POSITION;
    [[vk::location(1)]] float2 uv : TEXCOORD0;
    [[vk::location(2)]] float4 color : COLOR0;
    [[vk::location(3)]] uint texture : TEXCOORD1;
};

// Must match `QuadConstants` in src/renderer/vulkan/Backend.zig.
struct QuadConstants
{
    float4x4 projection;
};

[[vk::push_constant]]
ConstantBuffer<QuadConstants> quad;

// Bindless: every texture, indexed by its handle's slot. Bindings must
// match src/renderer/vulkan/Textures.zig.
[[vk::binding(0, 0)]]
Texture2D textures[];
[[vk::binding(1, 0)]]
SamplerState texture_sampler;

struct VertexOutput
{
    float4 position : SV_Position;
    float4 color : COLOR0;
    float2 uv : TEXCOORD0;
    nointerpolation uint texture : TEXCOORD1;
};

[shader("vertex")]
VertexOutput vertexMain(VertexInput input)
{
    VertexOutput output;
    output.position = mul(float4(input.position, 0.0, 1.0), quad.projection);
    output.color = input.color;
    output.uv = input.uv;
    output.texture = input.texture;
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    // NonUniformResourceIndex: neighbouring pixels in one draw may pick different textures.
    Texture2D texture = textures[NonUniformResourceIndex(input.texture)];
    return texture.Sample(texture_sampler, input.uv) * input.color;
}
