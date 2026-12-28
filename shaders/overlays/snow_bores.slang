// The holes shots left in deep snow, each a tunnel along the way of its shot, which is looked into
// per pixel (src/client/SnowBores.zig). Those near each other break into one, and where
// little snow is left over one it falls in. What falls later lies down in them, from the bottom up.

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
    // How much snow is over its middle, m, in the middle of each quarter of it from its end on.
    float4 roof;
};

struct BoreBucket
{
    // Two in each.
    uint bores[32];
};

static const uint bore_buckets = 1024;

// Must match `Table` in src/client/SnowBores.zig, as the next three its constants.
public struct Bores
{
    BoreBucket buckets[bore_buckets];
    Bore bores[1024];
};

static const float bore_cell = 0.25;
static const float closes = 0.6;
// How much faster than on open ground snow gathers in one, as wind drifts it in and its edges crumble,
// and how much of that where snow is over it. The next three must match src/client/SnowBores.zig, too.
static const float gathers = 2.0;
static const float gathers_under = 0.12;
// Of how much gathers, what does in the emptiest spot, and lumps of it to a metre.
static const float gathers_least = 0.6;
static const float gathered_lumps = 14.0;
// How steep one is, as the sine, for some and for all of the snow in it to slide to its end.
static const float2 slides_down = float2(0.5, 0.8);
// Over how much snow over it, m, less falls into it.
static const float shelters = 0.04;
// How shallow one that snow fell into is, m, not to be seen as one any more.
static const float shallow = 0.02;
// How much falling snow hides the crumbs round them, m.
static const float crumbs_hidden = 0.035;
// How far round it the snow is changed, of its half width.
static const float lip_ends = 4.0;
// The most that break into one at a pixel, the nearest.
static const uint near_most = 5;
// How much of a wall between two of them falls out, of their half width.
static const float breaks = 1.1;
// Less snow than this over one, of its half width, falls in, all of it at the first.
static const float2 roof_falls = float2(1.8, 3.6);
// How much wider what fell in is for each metre up.
static const float slumps = 0.35;
// How much wider they are where they go in and where they come out, and over how many half widths.
static const float mouth_flare = 0.3;
static const float exit_flare = 1.0;
static const float flare_ends = 2.0;
// How uneven their walls are, m, and lumps of that size to a metre.
static const float torn = 0.011;
static const float torn_lumps = 26.0;
// The same of wide ones, of how much wider than `narrow` m they are half, as whole pieces fall out of those.
static const float broken = 0.9;
static const float broken_lumps = 9.0;
static const float narrow = 0.025;
// What light there is however deep it goes.
static const float3 light_least = float3(0.2, 0.26, 0.33);
static const uint steps_most = 28;
// How much higher the snow may be than it was taken to be, m, and so how far past its ends one still goes
// on, by how steep the snow is there, at least and at most.
static const float uneven = 0.05;
static const float2 past_ends = float2(0.12, 0.5);
// How steep it is there at least, as height over length.
static const float ends_least = 0.15;
// Less level than this, as the cosine, one is as good as upright.
static const float upright = 0.3;
// Thinner than this, m, what is left between two of them does not stand.
static const float wall_least = 0.05;
// How far from the pixel, m, the snow over a hole is as much thinner than it was taken to be as there.
static const float corrects = 0.25;
// How far into them, m, their walls get smoother, as single lumps seen along a wall would hang in the air.
static const float smooths = 0.1;
// How fast light is lost on its way in, for each width: a tunnel through snow, traced with light
// bouncing about in it, loses red first.
static const float3 lost = float3(1.0, 0.72, 0.45);
// How thick snow is that a third of the light still comes through, m.
static const float glows_through = 0.05;
// How near two bores' walls are, m, to be lit alike there.
static const float blends = 0.012;

uint bucketOf(float3 position)
{
    int2 at = int2(floor(position.xz / bore_cell));
    uint mixed = (uint(at.x) * 0x9e3779b1u) ^ (uint(at.y) * 0x85ebca77u);
    return (mixed ^ (mixed >> 15)) & (bore_buckets - 1);
}

// Where a spot is as one bore sees it.
struct InBore
{
    // How far it is outside of the snow that is gone, m; below 0 inside.
    float off;
    // From the end on, m.
    float along;
    // Out of the middle, m.
    float3 aside;
    // How far up over its middle it is, m, and how high the snow is there.
    float up;
    float roof;
    // How much of the snow over it fell in, 0 to 1.
    float fell;
    // How wide it is there, m, and where nothing fell in.
    float width;
    float lower_width;
    // From its middle, or where the snow over it fell in from the upright through that, unit length.
    float3 away;
};

struct Hole
{
    float3 end;
    // Out of the snow, unit length.
    float3 out_;
    float length_;
    float half_width;
    bool is_open;
    float4 roof;
    // How much snow fell since it was made, m.
    float fresh;

    // Where `position` is with what gathered in it, `uneven` from 0 to 1 being how much of that is right there.
    InBore at(float3 position, float uneven)
    {
        InBore spot = dugAt(position);
        if (fresh <= 0.0)
            return spot;
        // The snow over it ends where it goes in and comes out.
        float ends = saturate((length_ - spot.along) / (0.125 * length_));
        if (is_open)
            ends = min(ends, saturate(spot.along / (0.125 * length_)));
        float sky = max(spot.fell, exp(-spot.roof * ends / shelters));
        float gathered = fresh * gathers * lerp(gathers_least, 2.0 - gathers_least, uneven);
        // How high over its lower wall it is, straight down, and over its end.
        float level = length(out_.xz);
        float beside2 = max(dot(spot.aside, spot.aside) - spot.up * spot.up, 0.0);
        float wide = 0.5 * spot.lower_width;
        float over_wall = spot.up + sqrt(max(wide * wide - beside2, 0.0)) - gathered * lerp(gathers_under, 1.0, sky) * level;
        float empty = over_wall;
        if (!is_open)
            empty = min(empty, position.y - end.y + half_width - gathered * lerp(gathers_under, 1.0, smoothstep(slides_down.x, slides_down.y, out_.y)));
        spot.off = max(spot.off, -empty);
        return spot;
    }

    // The same without what gathered.
    InBore dugAt(float3 position)
    {
        InBore spot;
        float3 from = position - end;
        spot.along = dot(from, out_);
        spot.aside = from - spot.along * out_;
        float4 share = saturate(1.0 - abs(clamp(spot.along / length_, 0.125, 0.875) * 4.0 - float4(0.5, 1.5, 2.5, 3.5)));
        spot.roof = dot(share, roof);
        float wide = half_width * (1.0 + mouth_flare * exp(-max(length_ - spot.along, 0.0) / (flare_ends * half_width)));
        if (is_open)
            wide += half_width * exit_flare * exp(-max(spot.along, 0.0) / (flare_ends * half_width));
        // Round at the end of one that does not come out.
        spot.width = 2.0 * wide;
        spot.lower_width = spot.width;
        spot.off = length(!is_open && spot.along < 0.0 ? from : spot.aside) - wide;
        spot.away = spot.aside;
        float3 up = float3(0.0, 1.0, 0.0) - out_.y * out_;
        float level = length(up);
        up /= max(level, 1e-3);
        spot.up = dot(spot.aside, up);
        spot.fell = level < upright ? 0.0 : 1.0 - smoothstep(roof_falls.x, roof_falls.y, spot.roof / half_width);
        if (spot.fell > 0.0 && spot.up > 0.0)
        {
            float beside = length(spot.aside - spot.up * up);
            float past = is_open ? 0.0 : max(-spot.along, 0.0);
            spot.off = min(spot.off, length(float2(beside, past)) - (wide + slumps * spot.up) * spot.fell);
            spot.width += 2.0 * slumps * spot.up * spot.fell;
            spot.away -= spot.fell * spot.up * up;
        }
        spot.away /= max(length(spot.away), 1e-4);
        // Out of the snow it ends, but only where that surely does.
        float beyond = max(spot.along - length_, is_open ? -spot.along : 0.0);
        float steep = (spot.along > 0.0 ? roof.w : roof.x) / (0.125 * length_);
        float reach = clamp(uneven / max(steep, 1e-3), past_ends.x, past_ends.y);
        spot.off += 2.0 * max(beyond - 0.5 * reach, 0.0);
        return spot;
    }

    // How much light gets to `spot`, `gone` m from where it is looked into at `mouth` m along it: from there,
    // through its other end, and from over it, where the snow fell in or is thin.
    float3 lightAt(InBore spot, float mouth, float gone)
    {
        float up = max(spot.roof - spot.up, 0.0);
        float3 dark = 1.0 - 1.0 / (1.0 + lost * min(abs(mouth - spot.along), gone) / spot.width);
        if (is_open)
            dark *= 1.0 - 1.0 / (1.0 + lost * max(min(spot.along, length_ - spot.along), 0.0) / spot.width);
        dark *= 1.0 - spot.fell / (1.0 + lost * up / spot.width);
        return 1.0 - dark * (1.0 - float3(0.3, 0.4, 0.45) * exp(-up / glows_through));
    }

    // How thick the snow over its middle is `along` it, m, below 0 past its ends out of the snow, and in y how much
    // thicker for each metre further along.
    float2 roofAt(float along)
    {
        float quarter = 0.25 * length_;
        float place = along / quarter - 0.5;
        if (place < 0.0)
        {
            if (!is_open)
                return float2(roof.x, 0.0);
            float steep = max(roof.x / (0.5 * quarter), along < 0.0 ? ends_least : 0.0);
            return float2(along * steep, steep);
        }
        if (place >= 3.0)
        {
            float past = along - length_;
            float steep = max(roof.w / (0.5 * quarter), past > 0.0 ? ends_least : 0.0);
            return float2(-past * steep, -steep);
        }
        uint first = uint(place);
        float thicker = roof[first + 1] - roof[first];
        return float2(roof[first] + (place - float(first)) * thicker, thicker / quarter);
    }

    // How far over its middle `position` is, straight up, and as `roofAt` for the snow there.
    float3 underAt(float3 position)
    {
        float3 from = position - end;
        float over = from.y - dot(from, out_) * out_.y;
        over /= max(1.0 - out_.y * out_.y, upright * upright);
        return float3(over, roofAt(dot(from, out_) - over * out_.y));
    }

    // Whether what looks along `look` from `surface`, on the snow, has come out of that at `position`, or is about to:
    // it is over where that ends, on its way farther off. A cut straight across its ends would let one look through snow that a flat one runs along under.
    bool isOut(float3 position, float3 look, float3 surface)
    {
        float level = length(out_.xz);
        if (level < upright)
        {
            float along = dot(position - end, out_);
            return dot(look, out_) > 0.0 ? along >= length_ : is_open && along <= 0.0;
        }
        float rises = (look.y - dot(look, out_) * out_.y) / (level * level);
        float3 under = underAt(position);
        float leaves = rises - under.z * (dot(look, out_) - rises * out_.y);
        float3 there = underAt(surface);
        float thick = under.y + min(there.x - there.y, 0.0) * exp(-distance(position, surface) / corrects);
        return leaves > 0.05 && under.x + leaves * wall_least > thick;
    }
};

// As the lesser of the two, but round where they meet, over `wide`.
float melt(float a, float b, float wide)
{
    float near = max(wide - abs(a - b), 0.0) / wide;
    return min(a, b) - near * near * wide * 0.25;
}

// Of a hole `half_width` m wide.
float unevenAt(float3 position, float half_width, float pixel)
{
    float large = noisePairAt(position.yzx * broken_lumps, pixel * broken_lumps).x - 0.5;
    float2 lumps = noisePairAt(position * torn_lumps, pixel * torn_lumps);
    float fine = noisePairAt(position.zxy * torn_lumps * 3.1, pixel * torn_lumps * 3.1).x;
    return torn * (2.0 * lumps.x - 1.0 + 0.7 * (fine - 0.5)) + broken * max(half_width - narrow, 0.0) * large;
}

// How much of what gathers in the holes lies at `position`, 0 to 1, the same all the way up.
float gatheredAt(float3 position, float pixel)
{
    return noisePairAt(float3(position.x, 0.37, position.z) * gathered_lumps, pixel * gathered_lumps).x;
}

// What is gone of the snow near a pixel.
struct Gone
{
    Hole holes[near_most];
    uint count;
    float pixel;
    float open;
    // Whether any has fallen into them.
    bool is_snowed_in;
    // Where the pixel is on the snow.
    float3 surface;
    // Whether its walls get smoother farther in.
    bool is_smoothed;

    float gatheredIn(float3 position)
    {
        return is_snowed_in ? gatheredAt(position, pixel) : 0.5;
    }

    // How far `position` is outside of it, m; `nearest` becomes which hole is nearest there, and `spot` where that sees it.
    float offAt(float3 position, out uint nearest, out InBore spot)
    {
        float gathered = gatheredIn(position);
        spot = holes[0].at(position, gathered);
        nearest = 0;
        float off = spot.off;
        float4 others[near_most];
        others[0] = float4(spot.away, spot.off);
        for (uint i = 1; i < count; i++)
        {
            InBore one = holes[i].at(position, gathered);
            others[i] = float4(one.away, one.off);
            off = melt(off, one.off, breaks * holes[i].half_width);
            if (one.off >= spot.off)
                continue;
            spot = one;
            nearest = i;
        }
        // A wall has the one hole on one side of it and the other on the other.
        for (uint i = 0; i < count; i++)
            if (i != nearest)
                off = min(off, 0.5 * (spot.off + others[i].w - wall_least * saturate(-2.0 * dot(spot.away, others[i].xyz))));
        float half_width = holes[nearest].half_width;
        float rough = is_smoothed ? exp(-distance(position, surface) / smooths) : 1.0;
        return off + unevenAt(position, half_width, pixel) * rough * open * smoothstep(0.0, 0.03, half_width);
    }

    // Which way its wall at `position` faces, unit length, where it is `off` outside.
    float3 facingAt(float3 position, float off)
    {
        uint nearest;
        InBore spot;
        float apart = max(0.004, pixel);
        float3 more = { offAt(position + float3(apart, 0.0, 0.0), nearest, spot), offAt(position + float3(0.0, apart, 0.0), nearest, spot), offAt(position + float3(0.0, 0.0, apart), nearest, spot) };
        return normalize(off - more + 1e-6);
    }
};

// Has `s`, the snow's top, show what of `table` goes into it there; a pixel is `pixel` m
// wide where that is longest, and `fallen` m of snow fell up to now.
public void boreInto(SurfaceInput input, Bores* table, float pixel, float fallen, inout Surface s)
{
    // Looked at along the ground it would be far too long.
    pixel = min(pixel, sqrt(length(cross(ddx(input.position), ddy(input.position)))));
    BoreBucket* bucket = &table.buckets[bucketOf(input.position)];
    Gone snow;
    snow.pixel = pixel;
    float offs[near_most];
    uint count = 0;
    // How much of the nearest there is, as none is drawn smaller than a pixel can show, but fainter.
    float faint = 1.0;
    snow.open = 1.0;
    snow.is_snowed_in = true;
    float gathered = gatheredAt(input.position, pixel);
    bool is_snowed_in = false;
    // How much of the crumbs round the nearest is still seen.
    float crumbs_left = 1.0;
    float nearest = 1e9;
    for (uint i = 0; i < 64; i++)
    {
        uint index = (bucket.bores[i >> 1] >> ((i & 1) * 16)) & 0xffff;
        if (index == 0xffff)
            break;
        Bore bore = table.bores[index];
        float fresh = max(fallen - bore.fallen, 0.0);
        // It sinks in on itself only late.
        float own_open = 1.0 - smoothstep(0.5 * closes, closes, fresh);
        float own = max(abs(bore.half_width) * own_open, 1e-4);
        Hole hole;
        hole.end = bore.end;
        hole.length_ = length(bore.back);
        hole.out_ = bore.back / hole.length_;
        hole.half_width = max(own, 0.6 * pixel);
        hole.is_open = bore.half_width < 0.0;
        hole.roof = bore.roof;
        hole.fresh = fresh;
        InBore spot = hole.at(input.position, gathered);
        if (spot.off > max(hole.half_width * (lip_ends - 1.0), wall_least))
            continue;
        if (spot.off < nearest)
        {
            nearest = spot.off;
            faint = own * own / (hole.half_width * hole.half_width);
            snow.open = own_open;
            crumbs_left = saturate(1.0 - fresh / crumbs_hidden);
        }
        uint place = count;
        if (count == near_most)
        {
            place = 0;
            for (uint k = 1; k < near_most; k++)
                if (offs[k] > offs[place])
                    place = k;
            if (offs[place] <= spot.off)
                continue;
        }
        else
            count++;
        is_snowed_in = is_snowed_in || fresh > 0.0;
        snow.holes[place] = hole;
        offs[place] = spot.off;
    }
    if (count == 0)
        return;
    // Its underside, seen from inside of a hole, is where that comes out.
    if (input.normal.y < 0.0)
        discard;

    snow.count = count;
    snow.is_snowed_in = is_snowed_in;
    snow.surface = input.position;
    snow.is_smoothed = true;

    float3 look = -input.view;
    float3 at = input.position;
    float gone = 0.0;
    uint first;
    InBore spot;
    float first_off = snow.offAt(at, first, spot);
    uint last = first;
    float off = first_off;
    bool is_out = false;
    for (uint step = 0; step < steps_most && off < -0.001; step++)
    {
        // Along the tunnel its walls are far off.
        Hole hole = snow.holes[last];
        float goes = max(-off / max(length(look - dot(look, hole.out_) * hole.out_), 0.2), 0.003);
        float before = off;
        off = snow.offAt(at + look * goes, last, spot);
        if (off > 0.0)
        {
            // Through what is too thin to stand, but not into a wall.
            uint past;
            InBore behind;
            float3 through = at + look * (goes + wall_least);
            float off_behind = snow.offAt(through, past, behind);
            if (off_behind < -0.001 || snow.holes[past].isOut(through, look, input.position))
            {
                goes += wall_least;
                off = min(off_behind, -0.0011);
                last = past;
                spot = behind;
            }
            else
                goes *= before / (before - off);
        }
        at += look * goes;
        gone += goes;
        if (snow.holes[last].isOut(at, look, input.position))
        {
            is_out = true;
            break;
        }
    }

    float half_width = snow.holes[first].half_width;
    float soft = max(0.75 * pixel, 0.0015);
    float inside = (1.0 - smoothstep(-soft, soft, first_off)) * faint;
    // One nearly full is only a dent, whose edges snow lies over.
    if (is_snowed_in && !is_out)
        inside *= smoothstep(0.0, shallow, gone);
    // None so small that it is only a share of a pixel.
    if (is_out && inside > 0.5)
        discard;

    // Crumbs that were thrown out of it, and the edge that sinks in.
    float round_ = first_off / half_width;
    float edge = (1.0 - smoothstep(0.0, 0.5, round_)) * faint * crumbs_left;
    float strewn = smoothstep(0.1, 0.6, round_) * (1.0 - smoothstep(0.8, lip_ends - 1.0, round_)) * faint * crumbs_left;
    if (first_off > -soft)
    {
        InBore rim = snow.holes[first].dugAt(input.position);
        float3 away = rim.aside / max(length(rim.aside), 1e-4);
        float2 crumbs = noisePairAt(input.position * 63.0, pixel * 63.0) - 0.5;
        float3 side = normalize(cross(away, s.normal) + 1e-4);
        s.normal = normalize(s.normal - 0.55 * edge * away + strewn * (1.5 * crumbs.x * away + 1.5 * crumbs.y * side + 0.12 * away));
        s.base_color *= 1.0 - 0.1 * edge - 0.12 * strewn * saturate(2.0 * crumbs.x);
    }
    if (inside <= 0.0)
        return;

    float3 light = float3(0.0);
    float weights = 0.0;
    for (uint i = 0; i < count; i++)
    {
        InBore one = snow.holes[i].at(at, snow.gatheredIn(at));
        float weight = exp(-max(one.off - spot.off, 0.0) / blends);
        light += weight * snow.holes[i].lightAt(one, dot(input.position - snow.holes[i].end, snow.holes[i].out_), gone);
        weights += weight;
    }
    light = lerp(light_least, float3(1.0), light / weights);
    s.base_color = lerp(s.base_color, s.base_color * light, inside);
    // Its other walls light it, too, from the way in.
    snow.is_smoothed = false;
    float3 facing = snow.facingAt(at, snow.offAt(at, last, spot));
    s.normal = normalize(lerp(s.normal, normalize(0.6 * facing + 0.3 * snow.holes[last].out_ + 0.5 * input.normal), inside));
    s.specular_weight *= 1.0 - inside * (1.0 - light.y);
}
