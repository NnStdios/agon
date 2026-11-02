//! Short-lived cosmetic sprites, such as sparks and smoke: a fixed pool of
//! plain structs, not ECS entities. They live only on the client and
//! nothing reads them back, so their randomness cannot affect simulation.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const DrawList = renderer.DrawList;
const Vec3 = core.math.Vec3;

/// Owns the pool; free with `deinit`. Playing and updating allocate
/// nothing. Main thread only.
pub const Particles = @This();

/// The largest pool the `render_particles_max` cvar can ask for.
pub const capacity_max = 16384;

/// A value picked evenly between two ends.
pub const Range = struct {
    min: f32,
    max: f32,

    /// The same value every time.
    pub fn exactly(value: f32) Range {
        return .{ .min = value, .max = value };
    }

    fn pick(range: Range, random: std.Random) f32 {
        return range.min + (range.max - range.min) * random.float(f32);
    }
};

/// One burst of alike particles, flying out every way from the effect's
/// origin. An effect is a list of these, so game code can define its own.
pub const Emitter = struct {
    count: u32,
    /// Must stay alive while its particles do; null draws solid colour.
    texture: ?renderer.Texture,
    blend: DrawList.Sprite.Blend,
    /// Must be over 0.
    lifetime_seconds: Range,
    /// m/s.
    speed: Range = .exactly(0),
    /// How far from the origin each one starts, m.
    start_radius: Range = .exactly(0),
    /// Width and height at birth and at death, m.
    size_start: Range,
    size_end: Range,
    color_start: DrawList.Color,
    color_end: DrawList.Color,
    /// m/s^2 pulling down; negative floats up.
    gravity: f32 = 0,
    /// How fast air slows it: speed falls by e every `1 / drag` seconds.
    drag: f32 = 0,
    /// Radians per second, either way.
    spin: Range = .exactly(0),
};

/// One live particle.
const Particle = struct {
    position: Vec3,
    velocity: Vec3,
    age_seconds: f32 = 0,
    lifetime_seconds: f32,
    size_start: f32,
    size_end: f32,
    color_start: DrawList.Color,
    color_end: DrawList.Color,
    gravity: f32,
    drag: f32,
    rotation: f32,
    spin: f32,
    texture: ?renderer.Texture,
    blend: DrawList.Sprite.Blend,

    fn step(particle: *Particle, seconds: f32) void {
        particle.age_seconds += seconds;
        particle.velocity.y -= particle.gravity * seconds;
        particle.velocity = particle.velocity.scale(@exp(-particle.drag * seconds));
        particle.position = particle.position.add(particle.velocity.scale(seconds));
        particle.rotation += particle.spin * seconds;
    }

    fn sprite(particle: Particle) DrawList.Sprite {
        const fraction = particle.age_seconds / particle.lifetime_seconds;
        const size = std.math.lerp(particle.size_start, particle.size_end, fraction);
        var color: DrawList.Color = undefined;
        for (&color, particle.color_start, particle.color_end) |*out, start, end| out.* = std.math.lerp(start, end, fraction);
        return .{
            .position = particle.position,
            .size = .{ size, size },
            .rotation = particle.rotation,
            .color = color,
            .texture = particle.texture,
            .blend = particle.blend,
        };
    }
};

gpa: std.mem.Allocator,
prng: std.Random.DefaultPrng,
/// Fixed at `init`; `alive` indexes its first entries.
pool: []Particle,
alive: u32 = 0,
/// Most particles alive at once, up to the pool's size. Past it new ones
/// are dropped; lowering it lets those already alive finish.
limit: u32,

/// A pool of `capacity` particles, all of them usable until `limit` is
/// lowered. `seed` starts the visual randomness.
pub fn init(gpa: std.mem.Allocator, capacity: u32, seed: u64) std.mem.Allocator.Error!Particles {
    return .{
        .gpa = gpa,
        .prng = .init(seed),
        .pool = try gpa.alloc(Particle, capacity),
        .limit = capacity,
    };
}

/// Frees the pool.
pub fn deinit(particles: *Particles) void {
    particles.gpa.free(particles.pool);
}

/// Removes every live particle at once.
pub fn clear(particles: *Particles) void {
    particles.alive = 0;
}

/// Starts every emitter of `effect` at `origin`; particles past the limit
/// are dropped.
pub fn play(particles: *Particles, effect: []const Emitter, origin: Vec3) void {
    for (effect) |emitter| {
        std.debug.assert(emitter.lifetime_seconds.min > 0);
        for (0..emitter.count) |_| {
            if (particles.alive >= @min(particles.limit, particles.pool.len)) return;
            particles.pool[particles.alive] = particles.spawn(emitter, origin);
            particles.alive += 1;
        }
    }
}

fn spawn(particles: *Particles, emitter: Emitter, origin: Vec3) Particle {
    const random = particles.prng.random();
    const direction = randomDirection(random);
    const start = direction.scale(emitter.start_radius.pick(random));
    const spin = emitter.spin.pick(random);
    return .{
        .position = origin.add(start),
        .velocity = direction.scale(emitter.speed.pick(random)),
        .lifetime_seconds = emitter.lifetime_seconds.pick(random),
        .size_start = emitter.size_start.pick(random),
        .size_end = emitter.size_end.pick(random),
        .color_start = emitter.color_start,
        .color_end = emitter.color_end,
        .gravity = emitter.gravity,
        .drag = emitter.drag,
        .rotation = random.float(f32) * std.math.tau,
        .spin = if (random.boolean()) spin else -spin,
        .texture = emitter.texture,
        .blend = emitter.blend,
    };
}

/// A unit vector, every direction equally likely.
fn randomDirection(random: std.Random) Vec3 {
    const y = random.float(f32) * 2 - 1;
    const angle = random.float(f32) * std.math.tau;
    const ring = @sqrt(1 - y * y);
    return .{ .x = ring * @cos(angle), .y = y, .z = ring * @sin(angle) };
}

/// Moves every particle `seconds` forward and removes those past their
/// lifetime, which changes the others' order.
pub fn update(particles: *Particles, seconds: f32) void {
    var i: u32 = 0;
    while (i < particles.alive) {
        const particle = &particles.pool[i];
        particle.step(seconds);
        if (particle.age_seconds >= particle.lifetime_seconds) {
            particles.alive -= 1;
            particle.* = particles.pool[particles.alive];
        } else {
            i += 1;
        }
    }
}

/// Adds every live particle to `list` as a sprite.
pub fn draw(particles: *const Particles, list: *DrawList) std.mem.Allocator.Error!void {
    for (particles.pool[0..particles.alive]) |particle| try list.drawSprite(particle.sprite());
}

const testing = std.testing;
const test_origin: Vec3 = .{ .x = 1, .y = 2, .z = 3 };

fn testEmitter(count: u32, lifetime_seconds: f32) Emitter {
    return .{
        .count = count,
        .texture = null,
        .blend = .additive,
        .lifetime_seconds = .exactly(lifetime_seconds),
        .size_start = .exactly(1),
        .size_end = .exactly(3),
        .color_start = .{ 1, 0, 0, 1 },
        .color_end = .{ 0, 0, 1, 0 },
    };
}

test "a particle dies at its lifetime, and the survivors all stay" {
    var particles = try Particles.init(testing.allocator, 8, 1);
    defer particles.deinit();
    particles.play(&.{ testEmitter(1, 0.5), testEmitter(1, 2), testEmitter(1, 0.5), testEmitter(1, 2) }, test_origin);
    try testing.expectEqual(4, particles.alive);

    particles.update(0.25);
    try testing.expectEqual(4, particles.alive);
    particles.update(0.25);
    try testing.expectEqual(2, particles.alive);
    for (particles.pool[0..particles.alive]) |particle| try testing.expectEqual(2, particle.lifetime_seconds);
    particles.update(2);
    try testing.expectEqual(0, particles.alive);
}

test "one step past the end removes the whole pool, the last slot included" {
    var particles = try Particles.init(testing.allocator, 4, 1);
    defer particles.deinit();
    particles.play(&.{testEmitter(4, 0.1)}, test_origin);
    particles.update(1);
    try testing.expectEqual(0, particles.alive);
}

test "a full pool drops new particles and takes them again once there is room" {
    var particles = try Particles.init(testing.allocator, 3, 1);
    defer particles.deinit();
    particles.play(&.{ testEmitter(2, 0.5), testEmitter(5, 2) }, test_origin);
    try testing.expectEqual(3, particles.alive);

    particles.update(1);
    try testing.expectEqual(1, particles.alive);
    particles.play(&.{testEmitter(5, 2)}, test_origin);
    try testing.expectEqual(3, particles.alive);
}

test "a lowered limit drops new particles and leaves live ones" {
    var particles = try Particles.init(testing.allocator, 8, 1);
    defer particles.deinit();
    particles.play(&.{testEmitter(6, 1)}, test_origin);
    particles.limit = 2;
    particles.play(&.{testEmitter(1, 1)}, test_origin);
    try testing.expectEqual(6, particles.alive);
}

test "size and colour move from their start to their end over the lifetime" {
    var particles = try Particles.init(testing.allocator, 1, 1);
    defer particles.deinit();
    particles.play(&.{testEmitter(1, 2)}, test_origin);

    const born = particles.pool[0].sprite();
    try testing.expectEqual(1, born.size[0]);
    try testing.expectEqual(DrawList.Color{ 1, 0, 0, 1 }, born.color);

    particles.update(1);
    const halfway = particles.pool[0].sprite();
    try testing.expectApproxEqAbs(2, halfway.size[1], 1e-5);
    try testing.expectApproxEqAbs(0.5, halfway.color[0], 1e-5);
    try testing.expectApproxEqAbs(0.5, halfway.color[2], 1e-5);
    try testing.expectApproxEqAbs(0.5, halfway.color[3], 1e-5);
}

test "gravity pulls down, drag slows, and many small steps match one large one" {
    var emitter = testEmitter(1, 100);
    emitter.drag = 2;
    emitter.gravity = 0;
    emitter.speed = .exactly(4);
    var particles = try Particles.init(testing.allocator, 1, 1);
    defer particles.deinit();
    particles.play(&.{emitter}, test_origin);
    particles.update(1);
    try testing.expectApproxEqAbs(4 * @exp(@as(f32, -2)), particles.pool[0].velocity.length(), 1e-4);

    var coarse = Particle{ .position = test_origin, .velocity = .{ .x = 0, .y = 4, .z = 0 }, .lifetime_seconds = 9, .size_start = 1, .size_end = 1, .color_start = @splat(1), .color_end = @splat(1), .gravity = 0, .drag = 3, .rotation = 0, .spin = 0, .texture = null, .blend = .alpha };
    var fine = coarse;
    coarse.step(0.1);
    for (0..10) |_| fine.step(0.01);
    try testing.expectApproxEqAbs(coarse.velocity.y, fine.velocity.y, 1e-4);

    var falling = coarse;
    falling.velocity = .{ .x = 0, .y = 0, .z = 0 };
    falling.drag = 0;
    falling.gravity = 10;
    falling.step(0.5);
    try testing.expectApproxEqAbs(-5, falling.velocity.y, 1e-5);
}

test "particles fly out from the origin at their speed, every way" {
    var emitter = testEmitter(200, 10);
    emitter.speed = .exactly(1);
    emitter.start_radius = .exactly(0.5);
    var particles = try Particles.init(testing.allocator, 200, 1);
    defer particles.deinit();
    particles.play(&.{emitter}, test_origin);

    var mean: Vec3 = .{ .x = 0, .y = 0, .z = 0 };
    for (particles.pool[0..particles.alive]) |particle| {
        try testing.expectApproxEqAbs(1, particle.velocity.length(), 1e-4);
        try testing.expectApproxEqAbs(0.5, particle.position.sub(test_origin).length(), 1e-4);
        mean = mean.add(particle.velocity.scale(1.0 / 200.0));
    }
    try testing.expect(mean.length() < 0.2);
}
