// The holes shots left in deep snow, each a round tunnel along the way of its shot, which is
// looked into per pixel (src/client/SnowBores.zig).

import ousia_noise;
import ousia_surface;

struct Bore
{
    // Where it ends, or comes out of the snow again.
    float3 end;
    // Below 0 for one that comes out again.
    float half_width;
    // From there to where it goes in.
    float3 back;
    // `fallen` when it was made.
    float fallen;
};

struct BoreBucket
{
    // Two in each.
    uint bores[8];
};

static const uint bore_buckets = 1024;

// Must match `Table` in src/client/SnowBores.zig, as the next two its constants.
public struct Bores
{
    BoreBucket buckets[bore_buckets];
    Bore bores[1024];
};

static const float bore_cell = 0.25;
static const float closes = 0.035;
static const float lip_ends = 2.6;
// How far out the funnel is that it breaks open at the top, of its half width.
static const float funnel_ends = 1.45;
// How deep into it, in its widths, half of the light is gone, and what is left at its end.
static const float dark_depth = 1.1;
static const float dark_least = 0.07;
// How far past where one comes out, m, the snow may still be, being uneven.
static const float past_end = 0.12;
// Light that went far through snow is blue.
static const float3 deep_tint = float3(0.42, 0.66, 1.0);

uint bucketOf(float3 position)
{
    int2 at = int2(floor(position.xz / bore_cell));
    uint mixed = (uint(at.x) * 0x9e3779b1u) ^ (uint(at.y) * 0x85ebca77u);
    return (mixed ^ (mixed >> 15)) & (bore_buckets - 1);
}

// Has `s`, the snow's top, show what of `table` goes into it there; a pixel is `pixel` m
// wide, and `fallen` m of snow fell up to now.
public void boreInto(SurfaceInput input, Bores* table, float pixel, float fallen, inout Surface s)
{
    BoreBucket* bucket = &table.buckets[bucketOf(input.position)];
    float3 color = s.base_color;
    float3 normal = s.normal;
    // Of the nearest one, how far off its middle this is.
    float nearest = 1e9;
    for (uint i = 0; i < 16; i++)
    {
        uint index = (bucket.bores[i >> 1] >> ((i & 1) * 16)) & 0xffff;
        if (index == 0xffff)
            break;
        Bore bore = table.bores[index];
        float3 from = input.position - bore.end;
        float length_ = length(bore.back);
        float3 out_ = bore.back / length_;
        bool is_open = bore.half_width < 0.0;
        float bored = abs(bore.half_width);
        float along = dot(from, out_);
        float3 aside = from - along * out_;
        float off = length(aside);
        float open = 1.0 - saturate((fallen - bore.fallen) / closes);
        // No smaller than what a pixel can show, but then fainter.
        float half_width = max(bored * open, 1e-4);
        float shown = max(half_width, 0.6 * pixel);
        float faint = half_width * half_width / (shown * shown);
        if (along < -shown - (is_open ? past_end : 0.0) || off > shown * lip_ends || off / shown >= nearest)
            continue;
        nearest = off / shown;
        // Torn, not cut: seen where a pixel does not hold it all.
        // By where it is round the middle as the shot left it, so that it stays as the hole closes.
        float ragged = (noise(aside * (1.4 / bored) + 61.0 * bore.end) - 0.5) * 0.35 * (1.0 - smoothstep(0.2, 0.4, pixel / shown));
        float at = off / shown * (1.0 + ragged);
        float3 away = aside / max(off, 1e-5);
        float soft = max(0.75 * pixel / shown, 0.04);
        float inside = (1.0 - smoothstep(1.0 - soft, 1.0 + soft, at)) * faint;
        // Down into it at its edge, and up to the lip it threw up round that.
        float funnel = smoothstep(0.8, 1.1, at) * (1.0 - smoothstep(1.2, funnel_ends, at));
        float lip = smoothstep(funnel_ends, 1.75, at) * (1.0 - smoothstep(1.9, lip_ends, at));
        s.normal = normalize(normal + faint * open * (0.55 * lip - 0.9 * funnel) * away);
        s.base_color = color * lerp(1.0, 0.86, funnel * faint);
        if (inside <= 0.0)
            continue;

        // Where the look goes on to inside of the tunnel.
        float3 look = -input.view;
        float along_look = dot(look, out_);
        float3 aside_look = look - along_look * out_;
        float a = max(dot(aside_look, aside_look), 1e-6);
        float b = dot(aside, aside_look);
        float c = min(dot(aside, aside) - shown * shown, 0.0);
        float far = (sqrt(max(b * b - a * c, 0.0)) - b) / a;
        float reached = along + along_look * far;
        // Out at the other end; none so small that it is only a share of a pixel.
        if (is_open && inside > 0.5 && (along_look < 0.0 ? reached <= 0.0 : reached >= length_))
            discard;
        // Not past its end.
        if (!is_open && along_look < 0.0)
            far = min(far, max(along, 0.0) / -along_look);
        float deep = max(-along_look * far, 0.0) / (2.0 * shown);
        // Light comes in at both.
        if (is_open)
            deep = max(min(reached, length_ - reached), 0.0) / (2.0 * shown);
        float3 wall = aside + far * aside_look;
        float light = max(1.0 / (1.0 + deep * deep / (dark_depth * dark_depth)), dark_least);
        s.base_color = lerp(s.base_color, color * light * pow(deep_tint, float3(saturate(deep * 0.5))), inside);
        s.normal = normalize(lerp(s.normal, normalize(-wall / shown + 0.35 * out_ + 0.25 * normal), inside));
        s.specular_weight *= 1.0 - inside * (1.0 - light);
    }
}
