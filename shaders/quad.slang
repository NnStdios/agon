// Batched 2D quads: textured, tinted triangles in content pixels (top-left
// origin, +Y down), from one vertex buffer per frame. A quad with corner
// radii or border widths is cut to that shape by a signed distance field,
// with an edge about one window pixel wide. The projection maps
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
    [[vk::location(4)]] float2 local : TEXCOORD2;
    [[vk::location(5)]] float2 half_size : TEXCOORD3;
    [[vk::location(6)]] float4 corner_radius : TEXCOORD4;
    [[vk::location(7)]] float4 border : TEXCOORD5;
    [[vk::location(8)]] float corner_power : TEXCOORD6;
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
    float2 local : TEXCOORD2;
    nointerpolation float2 half_size : TEXCOORD3;
    // Top-left, top-right, bottom-right, bottom-left.
    nointerpolation float4 corner_radius : TEXCOORD4;
    // Left, right, top, bottom; all zero fills the shape.
    nointerpolation float4 border : TEXCOORD5;
    // 2 is a circular corner, higher squarer (a superellipse).
    nointerpolation float corner_power : TEXCOORD6;
};

[shader("vertex")]
VertexOutput vertexMain(VertexInput input)
{
    VertexOutput output;
    output.position = mul(float4(input.position, 0.0, 1.0), quad.projection);
    output.color = input.color;
    output.uv = input.uv;
    output.texture = input.texture;
    output.local = input.local;
    output.half_size = input.half_size;
    output.corner_radius = input.corner_radius;
    output.border = input.border;
    output.corner_power = input.corner_power;
    return output;
}

// Length of `v` (both parts >= 0) in the p-norm; 2 is the usual length.
float powerLength(float2 v, float power)
{
    return pow(pow(v.x, power) + pow(v.y, power), 1.0 / power);
}

// Distance from `p` (relative to the box's centre, +Y down) to the edge of
// a box with rounded corners; negative inside. Corners other than circular
// give an approximate distance, close enough for a one-pixel edge.
float roundedBoxDistance(float2 p, float2 half_size, float4 corner_radius, float power)
{
    float r = p.x < 0.0 ? (p.y < 0.0 ? corner_radius.x : corner_radius.w)
                        : (p.y < 0.0 ? corner_radius.y : corner_radius.z);
    float2 q = abs(p) - half_size + r;
    return min(max(q.x, q.y), 0.0) + powerLength(max(q, 0.0), power) - r;
}

// How much of a pixel `distance` content pixels from an edge is inside it.
float coverage(float distance, float pixel)
{
    return saturate(0.5 - distance / pixel);
}

float shapeCoverage(VertexOutput input, float pixel)
{
    float outer = coverage(roundedBoxDistance(input.local, input.half_size, input.corner_radius, input.corner_power), pixel);
    float4 b = input.border;
    if (all(b == 0.0))
        return outer;
    float2 inner_half = input.half_size - float2(b.x + b.y, b.z + b.w) * 0.5;
    if (any(inner_half <= 0.0))
        return outer;
    float2 inner_centre = float2(b.x - b.y, b.z - b.w) * 0.5;
    float4 thickest = float4(max(b.x, b.z), max(b.y, b.z), max(b.y, b.w), max(b.x, b.w));
    float4 inner_radius = min(max(input.corner_radius - thickest, 0.0), min(inner_half.x, inner_half.y));
    float hole = coverage(roundedBoxDistance(input.local - inner_centre, inner_half, inner_radius, input.corner_power), pixel);
    return outer * (1.0 - hole);
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    // NonUniformResourceIndex: neighbouring pixels in one draw may pick different textures.
    Texture2D texture = textures[NonUniformResourceIndex(input.texture)];
    float4 color = texture.Sample(texture_sampler, input.uv) * input.color;
    // Derivatives before the branch: content pixels per window pixel.
    float pixel = max(fwidth(input.local.x), 1e-6);
    if (any(input.corner_radius > 0.0) || any(input.border > 0.0))
        color.a *= shapeCoverage(input, pixel);
    return color;
}
