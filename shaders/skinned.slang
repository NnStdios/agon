// Skinned meshes: each vertex moved by up to four joint matrices, then lit
// like the mesh pass. Everything is pulled through buffer device addresses.

import scene;

struct Joint
{
    float4x4 matrix;
};

// Must match `DrawConstants` in src/renderer/vulkan/SkinnedPass.zig.
struct DrawConstants
{
    DrawData* data;
    Vertex* vertices;
    SkinWeights* skin;
    Joint* joints;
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

uint4 unpackHalves(uint2 packed)
{
    return uint4(packed.x & 0xffff, packed.x >> 16, packed.y & 0xffff, packed.y >> 16);
}

float4x4 skinMatrix(SkinWeights skin)
{
    uint4 joints = unpackHalves(skin.joints);
    float4 weights = float4(unpackHalves(skin.weights)) / 65535.0;
    return draw.joints[joints.x].matrix * weights.x
        + draw.joints[joints.y].matrix * weights.y
        + draw.joints[joints.z].matrix * weights.z
        + draw.joints[joints.w].matrix * weights.w;
}

[shader("vertex")]
VertexOutput vertexMain(uint vertex_index : SV_VulkanVertexID)
{
    Vertex v = draw.vertices[vertex_index];
    float4x4 skin = skinMatrix(draw.skin[vertex_index]);
    float4 world = mul(mul(float4(v.position, 1.0), skin), draw.data.model);
    VertexOutput output;
    output.position = mul(world, draw.scene.view_projection);
    output.world = world.xyz;
    // Right for rotations and uniform scales, as in the mesh shader.
    output.normal = mul(mul(float4(v.normal, 0.0), skin), draw.data.model).xyz;
    output.color = srgbToLinear(unpackColor(v.color).rgb);
    return output;
}

[shader("fragment")]
float4 fragmentMain(VertexOutput input) : SV_Target
{
    float3 light = modelLight(draw.data, draw.scene, input.world, normalize(input.normal));
    return float4(input.color * light, 1.0);
}
