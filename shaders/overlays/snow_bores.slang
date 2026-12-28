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
    // How deep the snow was in the open then, m.
    float depth;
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
static const uint near_most = 12;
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
// How far apart, m, it is asked how high the snow is, on the way into them.
static const float asks_each = 0.1;
// How far before where it goes in and past where it comes out it is still taken to be, m: the shot came through
// there, too, and how high the snow is says where it ends.
static const float goes_on = 1.0;
// How far one looks into them for others, m.
static const float looks_in = 1.5;
// Less level than this, as the cosine, one is as good as upright.
static const float upright = 0.3;
// Thinner than this, m, what is left between two of them does not stand.
static const float wall_least = 0.05;
// How far from the pixel, m, the snow is as much higher or lower than it is taken to be as there.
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
    // How far up over its middle it is, m, and how much snow was over that there when it was made.
    float up;
    float roof;
    // How much of the snow over it fell in, 0 to 1.
    float fell;
    // How wide it is there, m, and where nothing fell in.
    float width;
    float lower_width;
    // From its middle, or where the snow over it fell in from the upright through that, unit length.
    float3 away;
    // Into the wall that is nearest there, about unit length.
    float3 into;
};

struct Hole
{
    float3 end;
    // Out of the snow, unit length.
    float3 out_;
    float length_;
    float half_width;
    bool is_open;
    // How much snow fell since it was made, m, and how much deeper that is in the open.
    float fresh;
    float deeper;

    // Where `position` is, in snow that is `top` there, with what gathered in it, `uneven` from 0 to 1 being how
    // much of that is right there.
    InBore at(float3 position, LooseTop top, float uneven)
    {
        InBore spot = dugAt(position, top);
        if (fresh <= 0.0)
            return spot;
        float sky = max(spot.fell, exp(-spot.roof / shelters));
        float gathered = fresh * gathers * lerp(gathers_least, 2.0 - gathers_least, uneven);
        // How high over its lower wall it is, straight down, and over its end.
        float level = length(out_.xz);
        float beside2 = max(dot(spot.aside, spot.aside) - spot.up * spot.up, 0.0);
        float wide = 0.5 * spot.lower_width;
        float over_wall = spot.up + sqrt(max(wide * wide - beside2, 0.0)) - gathered * lerp(gathers_under, 1.0, sky) * level;
        float empty = over_wall;
        if (!is_open)
            empty = min(empty, position.y - end.y + half_width - gathered * lerp(gathers_under, 1.0, smoothstep(slides_down.x, slides_down.y, out_.y)));
        if (-empty > spot.off)
        {
            spot.off = -empty;
            spot.into = float3(0.0, -1.0, 0.0);
        }
        return spot;
    }

    // The same without what gathered.
    InBore dugAt(float3 position, LooseTop top)
    {
        InBore spot;
        float3 from = position - end;
        spot.along = dot(from, out_);
        spot.aside = from - spot.along * out_;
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
        spot.roof = max(top.top - deeper * top.share - position.y + spot.up / max(level, upright), 0.0);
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
        spot.into = !is_open && spot.along < 0.0 ? normalize(from + 1e-5) : spot.away;
        float beyond = max(spot.along - length_, is_open ? -spot.along : 0.0);
        spot.off += 2.0 * max(beyond - goes_on, 0.0);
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

    // How far `position` is from its walls, m, at least: as a plain round tunnel, which all else only makes wider.
    float leastRoom(float3 position)
    {
        float3 from = position - end;
        float along = dot(from, out_);
        float room = half_width - length(from - along * out_);
        return is_open ? room : min(room, along + half_width);
    }

    // No farther outside than this `position` is, m, on the surface: a guess that costs little, for most to be left out by it.
    float leastOff(float3 position)
    {
        float3 from = position - end;
        float along = dot(from, out_);
        float3 aside = from - along * out_;
        float wide = half_width * (1.0 + (is_open ? exit_flare : mouth_flare));
        float beyond = max(along - length_, is_open ? -along : 0.0);
        float off = length(aside) - wide + 2.0 * max(beyond - goes_on, 0.0);
        // What lies over it fell in at most this far up.
        float level2 = max(1.0 - out_.y * out_.y, 1e-6);
        float up = (aside.y) / level2;
        if (level2 < upright * upright || up <= 0.0 || up > roof_falls.y * half_width + deeper)
            return off;
        float beside = sqrt(max(dot(aside, aside) - up * up * level2, 0.0));
        return min(off, beside - wide - slumps * up);
    }

    // How near it gets to what looks along `look` from `from`, m, from its wall on.
    float nearLook(float3 from, float3 look)
    {
        float3 apart = from - end;
        float turned = dot(look, out_);
        float along = dot(apart, out_);
        float t = clamp((turned * along - dot(look, apart)) / max(1.0 - turned * turned, 1e-3), 0.0, looks_in);
        along = clamp(along + t * turned, is_open ? -goes_on : 0.0, length_ + goes_on);
        t = clamp(dot(end + along * out_ - from, look), 0.0, looks_in);
        return distance(from + t * look, end + along * out_) - half_width * (1.0 + (is_open ? exit_flare : mouth_flare));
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

// The most of `unevenAt`, m.
float unevenMost(float half_width)
{
    return torn * 1.35 + broken * max(half_width - narrow, 0.0) * 0.5;
}

// How much of what gathers in the holes lies at `position`, 0 to 1, the same all the way up.
float gatheredAt(float3 position, float pixel)
{
    return noisePairAt(float3(position.x, 0.37, position.z) * gathered_lumps, pixel * gathered_lumps).x;
}

// How much of `bore` has not sunk in on itself yet, which it does only late.
float openOf(Bore bore, float fallen)
{
    return 1.0 - smoothstep(0.5 * closes, closes, max(fallen - bore.fallen, 0.0));
}

// `bore` as it is once `fallen` m of snow fell and `deep` m lie in the open, never smaller than a pixel of `pixel` m shows.
Hole holeOf(Bore bore, float pixel, float fallen, float deep)
{
    Hole hole;
    hole.end = bore.end;
    hole.length_ = length(bore.back);
    hole.out_ = bore.back / hole.length_;
    hole.half_width = max(max(abs(bore.half_width) * openOf(bore, fallen), 1e-4), 0.6 * pixel);
    hole.is_open = bore.half_width < 0.0;
    hole.fresh = max(fallen - bore.fallen, 0.0);
    hole.deeper = max(deep - bore.depth, 0.0);
    return hole;
}

// What is gone of the snow near a pixel.
struct Gone
{
    // Which of `table` they are, two in each. Not the holes themselves: all of this is copied for every question
    // asked of it, which made pixels with holes many times as slow.
    Bores* table;
    uint which[(near_most + 1) / 2];
    uint count;
    float fallen;
    float deep;
    float pixel;
    float open;
    // Whether any has fallen into them.
    bool is_snowed_in;
    // Where the pixel is on the snow, and how much higher that is than it is taken to be, m.
    float3 surface;
    float higher;
    // Whether its walls get smoother farther in.
    bool is_smoothed;

    Hole hole(uint i)
    {
        return holeOf(table.bores[(which[i >> 1] >> ((i & 1) * 16)) & 0xffff], pixel, fallen, deep);
    }

    [mutating]
    void setHole(uint i, uint index)
    {
        uint shift = (i & 1) * 16;
        which[i >> 1] = (which[i >> 1] & ~(0xffffu << shift)) | (index << shift);
    }

    float gatheredIn(float3 position)
    {
        return is_snowed_in ? gatheredAt(position, pixel) : 0.5;
    }

    // The snow at `position`, and whether that is out of it.
    LooseTop topAt(SurfaceInput input, float3 position)
    {
        LooseTop top = looseTopAt(input, position.xz);
        top.top += higher * exp(-distance(position, surface) / corrects);
        return top;
    }

    // The same on a straight line between two spots that far apart, `share` of the way from one on.
    static LooseTop between(LooseTop from, LooseTop to, float share)
    {
        LooseTop top = from;
        top.floor = lerp(from.floor, to.floor, share);
        top.top = lerp(from.top, to.top, share);
        top.share = lerp(from.share, to.share, share);
        return top;
    }

    // How far `position`, where the snow is `top`, is outside of it, m; `nearest` becomes which hole is nearest there, and `spot` where that sees it.
    float offAt(float3 position, LooseTop top, out uint nearest, out InBore spot)
    {
        float gathered = gatheredIn(position);
        Hole one_hole = hole(0);
        spot = one_hole.at(position, top, gathered);
        nearest = 0;
        float half_width = one_hole.half_width;
        float off = spot.off;
        // Those near enough to matter, and which of them is the nearest.
        float4 others[near_most];
        others[0] = float4(spot.away, spot.off);
        uint found = 1;
        uint own = 0;
        for (uint i = 1; i < count; i++)
        {
            one_hole = hole(i);
            if (one_hole.leastOff(position) > max(spot.off, 0.0) + max(breaks * one_hole.half_width, wall_least))
                continue;
            InBore one = one_hole.at(position, top, gathered);
            others[found] = float4(one.away, one.off);
            found++;
            off = melt(off, one.off, breaks * one_hole.half_width);
            if (one.off >= spot.off)
                continue;
            spot = one;
            nearest = i;
            own = found - 1;
            half_width = one_hole.half_width;
        }
        // A wall has the one hole on one side of it and the other on the other.
        for (uint i = 0; i < found; i++)
            if (i != own)
                off = min(off, 0.5 * (spot.off + others[i].w - wall_least * saturate(-2.0 * dot(spot.away, others[i].xyz))));
        float rough = (is_smoothed ? exp(-distance(position, surface) / smooths) : 1.0) * open * smoothstep(0.0, 0.03, half_width);
        // Far from any wall it does not matter how uneven that is, but that it may be as much nearer.
        float most = rough * unevenMost(half_width);
        if (off < -2.0 * most)
            return off + most;
        return off + unevenAt(position, half_width, pixel) * rough;
    }

    // As `offAt`, but well inside of the hole `within` only by that one, as what others open there changes nothing.
    float offWithin(float3 position, LooseTop top, inout uint within, inout InBore spot)
    {
        Hole own = hole(within);
        float room = is_snowed_in ? 0.0 : own.leastRoom(position) - 2.0 * unevenMost(own.half_width) * open;
        return room > 0.004 ? -room : offAt(position, top, within, spot);
    }

    // How much its wall at `position` is turned by how uneven that is.
    float3 roughAt(float3 position, float half_width)
    {
        float apart = max(0.004, pixel);
        float here = unevenAt(position, half_width, pixel);
        float3 there = { unevenAt(position + float3(apart, 0.0, 0.0), half_width, pixel), unevenAt(position + float3(0.0, apart, 0.0), half_width, pixel), unevenAt(position + float3(0.0, 0.0, apart), half_width, pixel) };
        return (there - here) / apart * open * smoothstep(0.0, 0.03, half_width);
    }
};

bool isOut(float3 position, LooseTop top)
{
    return !top.is_there || position.y > top.top;
}

// Has `s`, the snow's top, show what of `table` goes into it there; a pixel is `pixel` m
// wide where that is longest, and `fallen` m of snow fell up to now.
public void boreInto(SurfaceInput input, Bores* table, float pixel, float fallen, inout Surface s)
{
    // Looked at along the ground it would be far too long.
    pixel = min(pixel, sqrt(length(cross(ddx(input.position), ddy(input.position)))));
    BoreBucket* bucket = &table.buckets[bucketOf(input.position)];
    if ((bucket.bores[0] & 0xffff) == 0xffff)
        return;
    Gone snow;
    snow.pixel = pixel;
    snow.table = table;
    snow.fallen = fallen;
    snow.deep = input.loose.open;
    snow.which = {};
    float offs[near_most];
    uint count = 0;
    // How much of the nearest there is, as none is drawn smaller than a pixel can show, but fainter.
    float faint = 1.0;
    snow.open = 1.0;
    bool is_snowed_in = false;
    // How much of the crumbs round the nearest is still seen.
    float crumbs_left = 1.0;
    float nearest = 1e9;
    // Whether the surface is changed at all, not only what is deep under it.
    bool is_near = false;
    float3 look = -input.view;
    for (uint i = 0; i < 64; i++)
    {
        uint index = (bucket.bores[i >> 1] >> ((i & 1) * 16)) & 0xffff;
        if (index == 0xffff)
            break;
        Bore bore = table.bores[index];
        Hole hole = holeOf(bore, pixel, fallen, input.loose.open);
        float off = hole.leastOff(input.position);
        // Its lip is seen round it, but looked into it matters only as far as a wall beside it falls.
        if (off > hole.half_width * (lip_ends - 1.0) && hole.nearLook(input.position, look) > wall_least)
            continue;
        is_near = is_near || off <= hole.half_width * (lip_ends - 1.0);
        float near = min(off, hole.nearLook(input.position, look));
        if (off < nearest)
        {
            nearest = off;
            snow.open = openOf(bore, fallen);
            float drawn = bore.half_width * snow.open / hole.half_width;
            faint = min(drawn * drawn, 1.0);
            crumbs_left = saturate(1.0 - hole.fresh / crumbs_hidden);
        }
        uint place = count;
        if (count == near_most)
        {
            place = 0;
            for (uint k = 1; k < near_most; k++)
                if (offs[k] > offs[place])
                    place = k;
            if (offs[place] <= near)
                continue;
        }
        else
            count++;
        is_snowed_in = is_snowed_in || hole.fresh > 0.0;
        snow.setHole(place, index);
        offs[place] = near;
    }
    if (!is_near)
        return;
    // Its underside, seen from inside of a hole, is where that comes out.
    if (input.normal.y < 0.0)
        discard;

    snow.count = count;
    snow.is_snowed_in = is_snowed_in;
    snow.surface = input.position;
    snow.is_smoothed = true;
    LooseTop top = looseTopAt(input, input.position.xz);
    snow.higher = input.position.y - top.top;
    top.top = input.position.y;

    float3 at = input.position;
    float gone = 0.0;
    uint first;
    InBore spot;
    float first_off = snow.offAt(at, top, first, spot);
    uint last = first;
    float off = first_off;
    bool is_out = false;
    // How high the snow is costs a lot, so it is asked for only so often, and in between taken from both ends.
    float asked = 0.0;
    LooseTop top_from = top;
    LooseTop top_to = top;
    if (off < -0.001)
        top_to = snow.topAt(input, at + look * asks_each);
    for (uint step = 0; step < steps_most && off < -0.001; step++)
    {
        // Along the tunnel its walls are far off.
        Hole hole = snow.hole(last);
        float goes = max(-off / max(length(look - dot(look, hole.out_) * hole.out_), 0.2), 0.003);
        float before = off;
        goes = min(goes, asked + asks_each - gone);
        // Right where it ends has to be known for sure.
        if (top_from.is_there != top_to.is_there)
            top = snow.topAt(input, at + look * goes);
        else
            top = Gone.between(top_from, top_to, (gone + goes - asked) / asks_each);
        off = snow.offWithin(at + look * goes, top, last, spot);
        if (off > 0.0)
        {
            // Through what is too thin to stand, but not into a wall, nor what leans on a crate.
            uint past;
            InBore behind;
            float3 through = at + look * (goes + wall_least);
            LooseTop top_behind = snow.topAt(input, through);
            float off_behind = snow.offAt(through, top_behind, past, behind);
            if (top_behind.is_there && (off_behind < -0.001 || isOut(through, top_behind)))
            {
                top = top_behind;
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
        if (isOut(at, top))
        {
            is_out = true;
            break;
        }
        if (gone > asked + asks_each - 1e-3)
        {
            top_from = top;
            asked = gone;
            top_to = snow.topAt(input, at + look * asks_each);
        }
    }

    Hole first_hole = snow.hole(first);
    float half_width = first_hole.half_width;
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
        InBore rim = first_hole.dugAt(input.position, looseTopAt(input, input.position.xz));
        float3 away = rim.aside / max(length(rim.aside), 1e-4);
        float2 crumbs = noisePairAt(input.position * 63.0, pixel * 63.0) - 0.5;
        float3 side = normalize(cross(away, s.normal) + 1e-4);
        s.normal = normalize(s.normal - 0.55 * edge * away + strewn * (1.5 * crumbs.x * away + 1.5 * crumbs.y * side + 0.12 * away));
        s.base_color *= 1.0 - 0.1 * edge - 0.12 * strewn * saturate(2.0 * crumbs.x);
    }
    if (inside <= 0.0)
        return;

    // At its end the holes there are looked at once, and what the walls are like taken from all that are as near.
    float gathered = snow.gatheredIn(at);
    float3 light = float3(0.0);
    float3 into = float3(0.0);
    float weights = 0.0;
    for (uint i = 0; i < count; i++)
    {
        Hole hole = snow.hole(i);
        if (i != last && hole.leastOff(at) > max(spot.off, 0.0) + 4.0 * blends)
            continue;
        InBore one = hole.at(at, top, gathered);
        float weight = exp(-max(one.off - spot.off, 0.0) / blends);
        light += weight * hole.lightAt(one, dot(input.position - hole.end, hole.out_), gone);
        into += weight * one.into;
        weights += weight;
    }
    light = lerp(light_least, float3(1.0), light / weights);
    s.base_color = lerp(s.base_color, s.base_color * light, inside);
    // Its other walls light it, too, from the way in.
    Hole last_hole = snow.hole(last);
    float3 facing = -normalize(into / weights + snow.roughAt(at, last_hole.half_width) + 1e-6);
    s.normal = normalize(lerp(s.normal, normalize(0.6 * facing + 0.3 * last_hole.out_ + 0.5 * input.normal), inside));
    s.specular_weight *= 1.0 - inside * (1.0 - light.y);
}
