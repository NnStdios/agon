//! The built-in lightmap baker: for every texel of a map's lightmap atlas,
//! the light reaching that spot of the world, traced on the CPU. Direct
//! light from the map's lights casts soft shadows; then light from the sky
//! and light bounced off other surfaces (tinted by their colour) are
//! gathered with rays. Texel values are the light a white surface there
//! would give off, so a surface shows as its colour times the lightmap.
//! Results are the same on every run, whatever the thread count.

const std = @import("std");
const core = @import("core");
const Bvh = @import("Bvh.zig");
const lightmap_uv = @import("lightmap_uv.zig");
const srgbToLinear = @import("mipmaps.zig").srgbToLinear;
const format = core.map_format;
const Map = format.Map;
const Vec3 = core.math.Vec3;
const Vec2 = core.math.Vec2;
const Rgb = [3]f32;

/// What the bake reads.
pub const Input = struct {
    /// Its vertices' `lightmap_uv`s must cover `atlas` (see `lightmap_uv`).
    map: *const Map,
    atlas: lightmap_uv.Atlas,
    /// Per material, its linear colour averaged over its texture.
    material_colors: []const Rgb,
    /// Linear light from the sky, where rays leave the map; black indoors.
    sky_color: Rgb = @splat(0),
};

/// How the baker trades time for quality. Defaults suit a CS-sized map.
pub const Params = struct {
    /// Times light bounces off surfaces; 0 is direct light and sky only.
    bounces: u8 = 2,
    /// Rays per texel per bounce gathering sky and bounced light; fewer is
    /// noisier.
    gather_rays: u16 = 256,
    /// Shadow rays per texel per light; 1 gives hard shadows.
    shadow_rays: u16 = 16,
    /// Radius of point and spot lights for soft shadows, m.
    light_radius: f32 = 0.1,
    /// Angular diameter of directional lights for soft shadows, degrees
    /// (the real sun is about 0.5).
    sun_angle_degrees: f32 = 1,
    /// How far rays start off their surface, so they do not hit it, m.
    surface_offset: f32 = 0.005,
    /// A texel whose gather rays hit more than this share of back faces is
    /// inside geometry; its value comes from its neighbours instead.
    inside_share_max: f32 = 0.1,
    /// Times neighbours are spread into texels no triangle covers, so
    /// filtering at chart edges never reads black.
    dilation_steps: u8 = 4,
};

/// A baked lightmap: linear RGB per texel, alpha 1, rows top first.
pub const Image = struct {
    width: u32,
    height: u32,
    /// Owned by the image; free with `deinit`.
    texels: [][4]f32,

    pub fn deinit(image: *Image, allocator: std.mem.Allocator) void {
        allocator.free(image.texels);
        image.* = undefined;
    }
};

pub const Error = error{ OutOfMemory, TooManyTriangles } || std.Thread.SpawnError;

/// Bakes the lightmap of `input`. The result is allocated with `allocator`.
pub fn bake(allocator: std.mem.Allocator, input: Input, params: Params) Error!Image {
    var scene: Scene = try .init(allocator, input);
    defer scene.deinit(allocator);
    const texel_count = @as(usize, input.atlas.width) * input.atlas.height;

    var direct = try Layer.init(allocator, texel_count);
    defer direct.deinit(allocator);
    var total = try Layer.init(allocator, texel_count);
    defer total.deinit(allocator);
    var previous = try Layer.init(allocator, texel_count);
    defer previous.deinit(allocator);

    const inside = try allocator.alloc(bool, scene.samples.len);
    defer allocator.free(inside);
    @memset(inside, false);

    var job: Job = .{ .scene = &scene, .params = params, .direct = &direct, .previous = &previous, .total = &total, .inside = inside };
    try job.run(.direct);
    try dilate(allocator, &direct, scene.covered, input.atlas, params.dilation_steps);
    @memcpy(previous.texels, direct.texels);
    for (0..@max(params.bounces, 1)) |bounce| {
        job.bounce = @intCast(bounce);
        try job.run(.gather);
        if (bounce == 0) {
            for (scene.samples, inside) |sample, is_inside| if (is_inside) scene.covered.unset(sample.texel);
        }
        try dilate(allocator, &total, scene.covered, input.atlas, params.dilation_steps);
        @memcpy(previous.texels, total.texels);
    }

    const texels = try allocator.alloc([4]f32, texel_count);
    for (texels, total.texels) |*out, value| out.* = .{ value[0], value[1], value[2], 1 };
    return .{ .width = input.atlas.width, .height = input.atlas.height, .texels = texels };
}

/// One spot on the world a texel's centre falls on.
const Sample = struct {
    texel: u32,
    position: Vec3,
    /// Interpolated from the vertices, unit length.
    normal: Vec3,
    /// The triangle's own normal, unit length; rays start off this side.
    face_normal: Vec3,
};

/// The map as rays see it: the triangles, their colours, and where each
/// texel lies.
const Scene = struct {
    input: Input,
    bvh: Bvh,
    /// Per triangle, as `Bvh` numbers them.
    triangles: [][3]u32,
    triangle_colors: []Rgb,
    /// Per vertex, its colour as linear RGB.
    vertex_colors: []Rgb,
    face_normals: []Vec3,
    samples: []Sample,
    /// Per texel, whether a triangle covers its centre.
    covered: std.bit_set.Dynamic,

    fn init(allocator: std.mem.Allocator, input: Input) Error!Scene {
        const map = input.map;
        const triangles = try allocator.dupe([3]u32, std.mem.bytesAsSlice([3]u32, std.mem.sliceAsBytes(map.indices)));
        errdefer allocator.free(triangles);
        const triangle_colors = try allocator.alloc(Rgb, triangles.len);
        errdefer allocator.free(triangle_colors);
        @memset(triangle_colors, @splat(1));
        for (map.surfaces) |surface| {
            if (surface.material == format.none) continue;
            const first = surface.first_index / 3;
            @memset(triangle_colors[first..][0 .. surface.index_count / 3], input.material_colors[surface.material]);
        }
        const vertex_colors = try allocator.alloc(Rgb, map.vertices.len);
        errdefer allocator.free(vertex_colors);
        for (vertex_colors, map.vertices) |*linear, v| {
            for (linear, v.color[0..3]) |*channel, byte| channel.* = srgbToLinear(@as(f32, @floatFromInt(byte)) / 255);
        }
        const face_normals = try allocator.alloc(Vec3, triangles.len);
        errdefer allocator.free(face_normals);
        const positions = try allocator.alloc(Vec3, map.vertices.len);
        defer allocator.free(positions);
        for (positions, map.vertices) |*p, v| p.* = v.position;
        for (face_normals, triangles) |*n, t| n.* = faceNormal(positions[t[0]], positions[t[1]], positions[t[2]]);
        var bvh: Bvh = try .init(allocator, positions, triangles);
        errdefer bvh.deinit(allocator);
        var covered: std.bit_set.Dynamic = try .initEmpty(allocator, @as(usize, input.atlas.width) * input.atlas.height);
        errdefer covered.deinit(allocator);
        const samples = try rasterize(allocator, map, triangles, face_normals, input.atlas, &covered);
        return .{
            .input = input,
            .bvh = bvh,
            .triangles = triangles,
            .triangle_colors = triangle_colors,
            .vertex_colors = vertex_colors,
            .face_normals = face_normals,
            .samples = samples,
            .covered = covered,
        };
    }

    fn deinit(scene: *Scene, allocator: std.mem.Allocator) void {
        scene.bvh.deinit(allocator);
        allocator.free(scene.triangles);
        allocator.free(scene.triangle_colors);
        allocator.free(scene.vertex_colors);
        allocator.free(scene.face_normals);
        allocator.free(scene.samples);
        scene.covered.deinit(allocator);
    }

    /// Where a ray hit: its triangle's corner weights at the hit point.
    fn weights(scene: *const Scene, triangle: u32, point: Vec3) [3]f32 {
        const t = scene.triangles[triangle];
        const v = scene.input.map.vertices;
        return barycentric(v[t[0]].position, v[t[1]].position, v[t[2]].position, point);
    }

    /// The colour and lightmap UV of `triangle` at the corner weights `w`.
    fn surfaceAt(scene: *const Scene, triangle: u32, w: [3]f32) struct { color: Rgb, uv: Vec2 } {
        const t = scene.triangles[triangle];
        const v = scene.input.map.vertices;
        var color = scene.triangle_colors[triangle];
        var vertex_color: Rgb = @splat(0);
        var uv: Vec2 = .zero;
        for (t, w) |index, weight| {
            for (&vertex_color, scene.vertex_colors[index]) |*out, linear| out.* += linear * weight;
            uv.x += v[index].lightmap_uv.x * weight;
            uv.y += v[index].lightmap_uv.y * weight;
        }
        for (&color, vertex_color) |*channel, tint| channel.* *= tint;
        return .{ .color = color, .uv = uv };
    }
};

/// One RGB value per texel.
const Layer = struct {
    texels: []Rgb,

    fn init(allocator: std.mem.Allocator, count: usize) error{OutOfMemory}!Layer {
        const texels = try allocator.alloc(Rgb, count);
        @memset(texels, @splat(0));
        return .{ .texels = texels };
    }

    fn deinit(layer: *Layer, allocator: std.mem.Allocator) void {
        allocator.free(layer.texels);
    }

    /// Bilinearly filtered value at `uv` (0 to 1 across the atlas).
    fn sample(layer: Layer, atlas: lightmap_uv.Atlas, uv: Vec2) Rgb {
        const x = std.math.clamp(uv.x * @as(f32, @floatFromInt(atlas.width)) - 0.5, 0, @as(f32, @floatFromInt(atlas.width - 1)));
        const y = std.math.clamp(uv.y * @as(f32, @floatFromInt(atlas.height)) - 0.5, 0, @as(f32, @floatFromInt(atlas.height - 1)));
        const x0: u32 = @intFromFloat(x);
        const y0: u32 = @intFromFloat(y);
        const x1 = @min(x0 + 1, atlas.width - 1);
        const y1 = @min(y0 + 1, atlas.height - 1);
        const fx = x - @as(f32, @floatFromInt(x0));
        const fy = y - @as(f32, @floatFromInt(y0));
        var result: Rgb = @splat(0);
        const corners = [4]struct { u32, u32, f32 }{
            .{ x0, y0, (1 - fx) * (1 - fy) }, .{ x1, y0, fx * (1 - fy) },
            .{ x0, y1, (1 - fx) * fy },       .{ x1, y1, fx * fy },
        };
        for (corners) |corner| {
            const value = layer.texels[@as(usize, corner[1]) * atlas.width + corner[0]];
            for (&result, value) |*r, v| r.* += v * corner[2];
        }
        return result;
    }
};

/// One pass over every sample, split across threads.
const Job = struct {
    scene: *Scene,
    params: Params,
    direct: *Layer,
    /// The light after the previous bounce, which gather rays pick up.
    previous: *Layer,
    total: *Layer,
    /// Per sample, whether the first gather found it inside geometry; such
    /// samples are left to dilation from then on.
    inside: []bool,
    bounce: u8 = 0,
    next: std.atomic.Value(usize) = .init(0),
    pass: Pass = .direct,

    const Pass = enum { direct, gather };
    /// Samples a thread takes at a time.
    const chunk = 256;

    fn run(job: *Job, pass: Pass) Error!void {
        job.pass = pass;
        job.next.store(0, .monotonic);
        const thread_count = std.Thread.getCpuCount() catch 1;
        var threads: [256]std.Thread = undefined;
        const spawned = @min(thread_count, threads.len) - 1;
        var started: usize = 0;
        defer for (threads[0..started]) |thread| thread.join();
        while (started < spawned) : (started += 1) {
            threads[started] = try std.Thread.spawn(.{}, work, .{job});
        }
        work(job);
    }

    fn work(job: *Job) void {
        const samples = job.scene.samples;
        while (true) {
            const first = job.next.fetchAdd(chunk, .monotonic);
            if (first >= samples.len) return;
            for (samples[first..@min(first + chunk, samples.len)], first..) |sample, i| {
                var prng: std.Random.DefaultPrng = .init(seed(i, job.pass, job.bounce));
                const random = prng.random();
                switch (job.pass) {
                    .direct => job.direct.texels[sample.texel] = directLight(job.scene, job.params, sample, random),
                    .gather => job.gatherSample(i, sample, random),
                }
            }
        }
    }

    fn gatherSample(job: *Job, index: usize, sample: Sample, random: std.Random) void {
        if (job.inside[index]) return;
        const gathered = gather(job.scene, job.params, job.previous.*, sample, job.bounce, random);
        const direct = job.direct.texels[sample.texel];
        if (gathered.inside) {
            job.inside[index] = true;
            return;
        }
        for (&job.total.texels[sample.texel], direct, gathered.light) |*out, d, g| out.* = d + g;
    }
};

fn seed(sample: usize, pass: Job.Pass, bounce: u8) u64 {
    return std.hash.Wyhash.hash(@backingInt(pass) + @as(u64, bounce) * 2, std.mem.asBytes(&@as(u64, sample)));
}

/// Light from the map's lights reaching `sample`, divided by pi, so a white
/// surface there gives off this much.
fn directLight(scene: *const Scene, params: Params, sample: Sample, random: std.Random) Rgb {
    var light: Rgb = @splat(0);
    const origin = sample.position.add(sample.face_normal.scale(params.surface_offset));
    for (scene.input.map.lights) |l| {
        if (l.mode != .baked) continue;
        const irradiance = switch (l.kind) {
            .point, .spot => pointIrradiance(scene, params, l, sample.normal, origin, random),
            .directional => sunIrradiance(scene, params, l, sample.normal, origin, random),
        };
        for (&light, l.color) |*out, c| out.* += c * irradiance / std.math.pi;
    }
    return light;
}

/// Irradiance from a point or spot light, W/m^2, shadowed.
fn pointIrradiance(scene: *const Scene, params: Params, light: format.Light, normal: Vec3, origin: Vec3, random: std.Random) f32 {
    const to_light = light.position.sub(origin);
    const distance = to_light.length();
    if (distance < 1e-4) return 0;
    const direction = to_light.scale(1 / distance);
    const cosine = normal.dot(direction);
    if (cosine <= 0) return 0;
    var falloff = 1 / (distance * distance);
    if (light.range > 0) {
        const ratio = distance / light.range;
        falloff *= std.math.pow(f32, std.math.clamp(1 - ratio * ratio * ratio * ratio, 0, 1), 2);
    }
    if (light.kind == .spot) falloff *= spotFactor(light, direction.neg());
    if (falloff == 0) return 0;
    const visible = visibility(scene, params, origin, random, .{ .point = .{ .centre = light.position, .radius = params.light_radius } });
    return light.intensity * cosine * falloff * visible;
}

/// KHR_lights_punctual's cone falloff, for `direction` from the light.
fn spotFactor(light: format.Light, direction: Vec3) f32 {
    const cos_outer = @cos(light.cone_outer);
    const cos_inner = @cos(light.cone_inner);
    const scale = 1 / @max(1e-3, cos_inner - cos_outer);
    const t = std.math.clamp((light.direction.dot(direction) - cos_outer) * scale, 0, 1);
    return t * t;
}

/// Irradiance from a directional light, W/m^2, shadowed.
fn sunIrradiance(scene: *const Scene, params: Params, light: format.Light, normal: Vec3, origin: Vec3, random: std.Random) f32 {
    const towards = light.direction.neg();
    const cosine = normal.dot(towards);
    if (cosine <= 0) return 0;
    const half_angle = params.sun_angle_degrees * std.math.pi / 360;
    const visible = visibility(scene, params, origin, random, .{ .sun = .{ .towards = towards, .half_angle = half_angle } });
    return light.intensity * cosine * visible;
}

const Emitter = union(enum) {
    point: struct { centre: Vec3, radius: f32 },
    sun: struct { towards: Vec3, half_angle: f32 },
};

/// Share of shadow rays from `origin` that reach the emitter.
fn visibility(scene: *const Scene, params: Params, origin: Vec3, random: std.Random, emitter: Emitter) f32 {
    const rays = @max(params.shadow_rays, 1);
    var unblocked: u32 = 0;
    for (0..rays) |_| {
        switch (emitter) {
            .point => |p| {
                const target = p.centre.add(randomInBall(random).scale(p.radius));
                const to = target.sub(origin);
                const distance = to.length();
                if (distance < 1e-4) {
                    unblocked += 1;
                    continue;
                }
                if (!scene.bvh.occluded(origin, to.scale(1 / distance), distance)) unblocked += 1;
            },
            .sun => |s| {
                const direction = randomInCone(random, s.towards, s.half_angle);
                if (!scene.bvh.occluded(origin, direction, far)) unblocked += 1;
            },
        }
    }
    return @as(f32, @floatFromInt(unblocked)) / @as(f32, @floatFromInt(rays));
}

/// Longer than any map; rays that travel this far reach the sky.
const far = 1e5;

/// Light from the sky and from `previous` on the surfaces rays hit, as it
/// reaches `sample` (divided by pi like `directLight`), and whether the
/// sample lies inside geometry.
fn gather(scene: *const Scene, params: Params, previous: Layer, sample: Sample, bounce: u8, random: std.Random) struct { light: Rgb, inside: bool } {
    const origin = sample.position.add(sample.face_normal.scale(params.surface_offset));
    const rays = @max(params.gather_rays, 1);
    var sum: Rgb = @splat(0);
    var back_faces: u32 = 0;
    for (0..rays) |_| {
        const direction = cosineDirection(random, sample.normal);
        if (direction.dot(sample.face_normal) <= 0) continue;
        const hit = scene.bvh.intersect(origin, direction, far) orelse {
            for (&sum, scene.input.sky_color) |*s, sky| s.* += sky;
            continue;
        };
        if (direction.dot(scene.face_normals[hit.triangle]) > 0) {
            back_faces += 1;
            continue;
        }
        if (params.bounces == 0) continue;
        const point = origin.add(direction.scale(hit.t));
        const surface = scene.surfaceAt(hit.triangle, scene.weights(hit.triangle, point));
        const incoming = previous.sample(scene.input.atlas, surface.uv);
        for (&sum, surface.color, incoming) |*s, c, l| s.* += c * l;
    }
    const count: f32 = @floatFromInt(rays);
    const inside = bounce == 0 and @as(f32, @floatFromInt(back_faces)) > params.inside_share_max * count;
    // Cosine-weighted rays: the average is already the irradiance over pi.
    return .{ .light = .{ sum[0] / count, sum[1] / count, sum[2] / count }, .inside = inside };
}

/// Every texel whose centre a triangle covers, in texel order, marked in `covered`.
fn rasterize(allocator: std.mem.Allocator, map: *const Map, triangles: []const [3]u32, face_normals: []const Vec3, atlas: lightmap_uv.Atlas, covered: *std.bit_set.Dynamic) error{OutOfMemory}![]Sample {
    var samples: std.ArrayList(Sample) = .empty;
    errdefer samples.deinit(allocator);
    const size: Vec2 = .{ .x = @floatFromInt(atlas.width), .y = @floatFromInt(atlas.height) };
    for (triangles, face_normals) |triangle, face_normal| {
        var corners: [3]Vec2 = undefined;
        for (&corners, triangle) |*c, index| {
            const uv = map.vertices[index].lightmap_uv;
            c.* = .{ .x = uv.x * size.x, .y = uv.y * size.y };
        }
        const min_x = texelIndex(@min(corners[0].x, corners[1].x, corners[2].x), atlas.width);
        const max_x = texelIndex(@max(corners[0].x, corners[1].x, corners[2].x), atlas.width);
        const min_y = texelIndex(@min(corners[0].y, corners[1].y, corners[2].y), atlas.height);
        const max_y = texelIndex(@max(corners[0].y, corners[1].y, corners[2].y), atlas.height);
        for (min_y..max_y + 1) |y| {
            for (min_x..max_x + 1) |x| {
                const texel = y * atlas.width + x;
                if (covered.isSet(texel)) continue;
                const centre: Vec2 = .{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 };
                const w = barycentric2d(corners, centre) orelse continue;
                covered.set(texel);
                var position: Vec3 = .zero;
                var normal: Vec3 = .zero;
                for (triangle, w) |index, weight| {
                    position = position.add(map.vertices[index].position.scale(weight));
                    normal = normal.add(map.vertices[index].normal.scale(weight));
                }
                const shading = if (normal.lengthSq() > 1e-12) normal.normalized() else face_normal;
                try samples.append(allocator, .{ .texel = @intCast(texel), .position = position, .normal = shading, .face_normal = face_normal });
            }
        }
    }
    std.mem.sortUnstable(Sample, samples.items, {}, struct {
        fn lessThan(_: void, a: Sample, b: Sample) bool {
            return a.texel < b.texel;
        }
    }.lessThan);
    return samples.toOwnedSlice(allocator);
}

fn texelIndex(coordinate: f32, size: u32) usize {
    return @intFromFloat(std.math.clamp(@floor(coordinate), 0, @as(f32, @floatFromInt(size - 1))));
}

/// Fills texels no triangle covers from the average of their filled
/// neighbours, `steps` rings outward; texels with no filled neighbour by
/// then stay as they are.
fn dilate(allocator: std.mem.Allocator, layer: *Layer, covered: std.bit_set.Dynamic, atlas: lightmap_uv.Atlas, steps: u8) error{OutOfMemory}!void {
    var filled = try covered.clone(allocator);
    defer filled.deinit(allocator);
    var next = try filled.clone(allocator);
    defer next.deinit(allocator);
    const width: i64 = atlas.width;
    const height: i64 = atlas.height;
    for (0..steps) |_| {
        for (0..atlas.height) |yu| {
            for (0..atlas.width) |xu| {
                const texel = yu * atlas.width + xu;
                if (filled.isSet(texel)) continue;
                var sum: Rgb = @splat(0);
                var count: f32 = 0;
                const x: i64 = @intCast(xu);
                const y: i64 = @intCast(yu);
                var dy: i64 = -1;
                while (dy <= 1) : (dy += 1) {
                    var dx: i64 = -1;
                    while (dx <= 1) : (dx += 1) {
                        const nx = x + dx;
                        const ny = y + dy;
                        if (nx < 0 or ny < 0 or nx >= width or ny >= height) continue;
                        const neighbour: usize = @intCast(ny * width + nx);
                        if (!filled.isSet(neighbour)) continue;
                        for (&sum, layer.texels[neighbour]) |*s, v| s.* += v;
                        count += 1;
                    }
                }
                if (count == 0) continue;
                layer.texels[texel] = .{ sum[0] / count, sum[1] / count, sum[2] / count };
                next.set(texel);
            }
        }
        filled.setUnion(next);
    }
}

fn faceNormal(a: Vec3, b: Vec3, c: Vec3) Vec3 {
    const n = b.sub(a).cross(c.sub(a));
    return if (n.lengthSq() > 0) n.normalized() else .{ .x = 0, .y = 1, .z = 0 };
}

/// Corner weights of `p` (on the triangle's plane) in triangle `a b c`.
fn barycentric(a: Vec3, b: Vec3, c: Vec3, p: Vec3) [3]f32 {
    const e0 = b.sub(a);
    const e1 = c.sub(a);
    const e2 = p.sub(a);
    const d00 = e0.dot(e0);
    const d01 = e0.dot(e1);
    const d11 = e1.dot(e1);
    const d20 = e2.dot(e0);
    const d21 = e2.dot(e1);
    const denominator = d00 * d11 - d01 * d01;
    if (@abs(denominator) < 1e-20) return .{ 1, 0, 0 };
    const v = (d11 * d20 - d01 * d21) / denominator;
    const w = (d00 * d21 - d01 * d20) / denominator;
    return .{ 1 - v - w, v, w };
}

/// Corner weights of `p` in the 2D triangle `corners`, or null when `p`
/// lies outside it (edges count as inside).
fn barycentric2d(corners: [3]Vec2, p: Vec2) ?[3]f32 {
    const a = corners[0];
    const b = corners[1];
    const c = corners[2];
    const area = (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
    if (@abs(area) < 1e-12) return null;
    const w0 = ((b.x - p.x) * (c.y - p.y) - (c.x - p.x) * (b.y - p.y)) / area;
    const w1 = ((c.x - p.x) * (a.y - p.y) - (a.x - p.x) * (c.y - p.y)) / area;
    const w2 = 1 - w0 - w1;
    const tolerance = -1e-6;
    if (w0 < tolerance or w1 < tolerance or w2 < tolerance) return null;
    return .{ w0, w1, w2 };
}

/// Two unit vectors at right angles to `n` and each other.
fn tangents(n: Vec3) [2]Vec3 {
    const helper: Vec3 = if (@abs(n.x) < 0.9) .{ .x = 1, .y = 0, .z = 0 } else .{ .x = 0, .y = 1, .z = 0 };
    const t = n.cross(helper).normalized();
    return .{ t, n.cross(t) };
}

/// A direction around `n`, more likely the closer it is to `n` (cosine weighted).
fn cosineDirection(random: std.Random, n: Vec3) Vec3 {
    const r = @sqrt(random.float(f32));
    const angle = 2 * std.math.pi * random.float(f32);
    const t = tangents(n);
    const up = @sqrt(@max(0, 1 - r * r));
    return t[0].scale(r * @cos(angle)).add(t[1].scale(r * @sin(angle))).add(n.scale(up)).normalized();
}

/// A uniformly random direction within `half_angle` radians of `axis`.
fn randomInCone(random: std.Random, axis: Vec3, half_angle: f32) Vec3 {
    if (half_angle <= 0) return axis;
    const cos_max = @cos(half_angle);
    const cos_theta = 1 - random.float(f32) * (1 - cos_max);
    const sin_theta = @sqrt(@max(0, 1 - cos_theta * cos_theta));
    const angle = 2 * std.math.pi * random.float(f32);
    const t = tangents(axis);
    return t[0].scale(sin_theta * @cos(angle)).add(t[1].scale(sin_theta * @sin(angle))).add(axis.scale(cos_theta)).normalized();
}

/// A uniformly random point in the unit ball.
fn randomInBall(random: std.Random) Vec3 {
    while (true) {
        const p: Vec3 = .{ .x = random.float(f32) * 2 - 1, .y = random.float(f32) * 2 - 1, .z = random.float(f32) * 2 - 1 };
        if (p.lengthSq() <= 1) return p;
    }
}

const testing = std.testing;

/// Square quads at `heights`, `size` m wide, centred on the origin, charted
/// onto an atlas: the one at height 0 faces up (+Y), the others down at it.
fn testScene(allocator: std.mem.Allocator, size: f32, heights: []const f32) !lightmap_uv.Charted {
    var vertices: std.ArrayList(format.Vertex) = .empty;
    defer vertices.deinit(allocator);
    var indices: std.ArrayList(u32) = .empty;
    defer indices.deinit(allocator);
    const h = size / 2;
    for (heights) |y| {
        const first: u32 = @intCast(vertices.items.len);
        const facing: f32 = if (y == 0) 1 else -1;
        for ([_][2]f32{ .{ -h, -h }, .{ -h, h }, .{ h, h }, .{ h, -h } }) |c| {
            try vertices.append(allocator, .{ .position = .{ .x = c[0], .y = y, .z = c[1] }, .normal = .{ .x = 0, .y = facing, .z = 0 }, .uv = .zero });
        }
        if (y == 0) {
            try indices.appendSlice(allocator, &.{ first, first + 1, first + 2, first, first + 2, first + 3 });
        } else {
            try indices.appendSlice(allocator, &.{ first, first + 2, first + 1, first, first + 3, first + 2 });
        }
    }
    return lightmap_uv.generate(allocator, .{ .vertices = vertices.items, .indices = indices.items }, .{ .texel_size = size / 8, .padding = 2 });
}

/// The brightest and dimmest red values of texels a triangle covers.
fn coveredRange(allocator: std.mem.Allocator, charted: lightmap_uv.Charted, image: Image, triangles: []const [3]u32) ![2]f32 {
    var covered: std.bit_set.Dynamic = try .initEmpty(allocator, image.texels.len);
    defer covered.deinit(allocator);
    const normals = try allocator.alloc(Vec3, triangles.len);
    defer allocator.free(normals);
    @memset(normals, .{ .x = 0, .y = 1, .z = 0 });
    const samples = try rasterize(allocator, &.{ .vertices = charted.vertices, .indices = charted.indices }, triangles, normals, charted.atlas, &covered);
    defer allocator.free(samples);
    try testing.expect(samples.len > 0);
    var range: [2]f32 = .{ 0, std.math.inf(f32) };
    for (samples) |sample| {
        const red = image.texels[sample.texel][0];
        range = .{ @max(range[0], red), @min(range[1], red) };
    }
    return range;
}

fn triangleSlice(charted: lightmap_uv.Charted) []const [3]u32 {
    return std.mem.bytesAsSlice([3]u32, std.mem.sliceAsBytes(charted.indices));
}

const hard_light: Params = .{ .bounces = 0, .shadow_rays = 1, .light_radius = 0, .gather_rays = 16 };

test "a point light falls off with the square of distance" {
    const allocator = testing.allocator;
    var charted = try testScene(allocator, 0.5, &.{0});
    defer charted.deinit(allocator);
    const intensity: f32 = 10;
    const height: f32 = 10;
    const map: Map = .{
        .vertices = charted.vertices,
        .indices = charted.indices,
        .lights = &.{.{ .kind = .point, .position = .{ .x = 0, .y = height, .z = 0 }, .intensity = intensity }},
    };
    var image = try bake(allocator, .{ .map = &map, .atlas = charted.atlas, .material_colors = &.{} }, hard_light);
    defer image.deinit(allocator);
    const range = try coveredRange(allocator, charted, image, triangleSlice(charted));
    const expected = intensity / (height * height) / std.math.pi;
    try testing.expectApproxEqRel(expected, range[0], 0.01);
    try testing.expectApproxEqRel(expected, range[1], 0.01);
}

test "a quad between a light and the floor shadows it" {
    const allocator = testing.allocator;
    var charted = try testScene(allocator, 0.5, &.{ 0, 5 });
    defer charted.deinit(allocator);
    const map: Map = .{
        .vertices = charted.vertices,
        .indices = charted.indices,
        .lights = &.{.{ .kind = .point, .position = .{ .x = 0, .y = 10, .z = 0 }, .intensity = 10 }},
    };
    var image = try bake(allocator, .{ .map = &map, .atlas = charted.atlas, .material_colors = &.{} }, hard_light);
    defer image.deinit(allocator);
    const floor = triangleSlice(charted)[0..2];
    const range = try coveredRange(allocator, charted, image, floor);
    try testing.expectEqual(@as(f32, 0), range[0]);
}

test "an open floor sees the whole sky" {
    const allocator = testing.allocator;
    var charted = try testScene(allocator, 1, &.{0});
    defer charted.deinit(allocator);
    const map: Map = .{ .vertices = charted.vertices, .indices = charted.indices };
    var image = try bake(allocator, .{ .map = &map, .atlas = charted.atlas, .material_colors = &.{}, .sky_color = .{ 0.5, 0.25, 1 } }, hard_light);
    defer image.deinit(allocator);
    const range = try coveredRange(allocator, charted, image, triangleSlice(charted));
    try testing.expectApproxEqAbs(@as(f32, 0.5), range[0], 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), range[1], 1e-5);
}

test "bounced light takes the colour of the surface it bounces off" {
    const allocator = testing.allocator;
    // A floor under a lit, red-tinted ceiling facing down at it.
    var charted = try testScene(allocator, 2, &.{ 0, 1 });
    defer charted.deinit(allocator);
    const map: Map = .{
        .vertices = charted.vertices,
        .indices = charted.indices,
        .surfaces = &.{ .{ .first_index = 0, .index_count = 6, .material = 0 }, .{ .first_index = 6, .index_count = 6, .material = 1 } },
        .lights = &.{.{ .kind = .point, .position = .{ .x = 0, .y = 0.5, .z = 0 }, .intensity = 1 }},
    };
    const colors = [_]Rgb{ .{ 1, 1, 1 }, .{ 1, 0, 0 } };
    var image = try bake(allocator, .{ .map = &map, .atlas = charted.atlas, .material_colors = &colors }, .{ .bounces = 1, .shadow_rays = 1, .light_radius = 0 });
    defer image.deinit(allocator);
    var direct_only = try bake(allocator, .{ .map = &map, .atlas = charted.atlas, .material_colors = &colors }, .{ .bounces = 0, .shadow_rays = 1, .light_radius = 0 });
    defer direct_only.deinit(allocator);
    var covered: std.bit_set.Dynamic = try .initEmpty(allocator, image.texels.len);
    defer covered.deinit(allocator);
    const normals = [_]Vec3{ .{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 } };
    const samples = try rasterize(allocator, &map, triangleSlice(charted)[0..2], &normals, charted.atlas, &covered);
    defer allocator.free(samples);
    for (samples) |sample| {
        const lit = image.texels[sample.texel];
        const direct = direct_only.texels[sample.texel];
        try testing.expect(lit[0] > direct[0] * 1.05);
        try testing.expectApproxEqAbs(direct[1], lit[1], 1e-6);
    }
}
