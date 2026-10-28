const std = @import("std");
const Transport = @import("Transport.zig");
const Address = Transport.Address;
const RoundTripTime = @import("RoundTripTime.zig");
const sequence = @import("sequence.zig");
const Timestamp = std.Io.Timestamp;
const Duration = std.Io.Duration;

/// One side of an unreliable packet stream with a single peer: numbers each
/// packet it sends, tells the peer which of its packets arrived, learns which
/// of its own arrived, measures the round trip, and drops duplicate and
/// too-old packets. It never resends. The caller receives from the transport
/// and passes each datagram from this peer to `receive`, so one socket can
/// serve many channels. Allocates nothing. Not thread-safe.
pub const Channel = @This();

transport: Transport,
remote: Address,
next_sequence: u16 = 0,
sent: sequence.SequenceBuffer(SentPacket, window) = .empty,
received: sequence.SequenceBuffer(void, window) = .empty,
/// When the newest packet in `received` arrived, to report the ack delay.
newest_received_at: Timestamp = .zero,
rtt: RoundTripTime = .empty,
newly_acked: [ack_count]u16 = undefined,
newly_acked_len: usize = 0,

/// Packets remembered in each direction: a packet arriving this far behind
/// the newest is dropped as too old. Two seconds at 128 Hz.
pub const window = 256;

/// Packets each packet acks: the newest received and the 32 before it.
pub const ack_count = 33;

/// Largest payload `send` takes, bytes.
pub const max_payload_size = Transport.max_packet_size - Header.size;

/// The wire header in front of every payload, little-endian.
pub const Header = struct {
    sequence: u16,
    /// The newest sequence received from the peer; ignored unless `has_acks`.
    ack: u16,
    /// Bit `i` set: sequence `ack - 1 - i` was received too.
    ack_bits: u32,
    /// How long the sender held `ack` before sending this, in `ack_delay_unit`s.
    ack_delay: u16,
    /// False until the sender has received anything.
    has_acks: bool,

    pub const size = 11;

    /// Ack delay resolution: 8 microseconds, so the field reaches about half a second.
    pub const ack_delay_unit_ns = 8 * std.time.ns_per_us;

    const flag_has_acks: u8 = 1;

    pub fn write(header: Header, out: *[size]u8) void {
        std.mem.writeInt(u16, out[0..2], header.sequence, .little);
        std.mem.writeInt(u16, out[2..4], header.ack, .little);
        std.mem.writeInt(u32, out[4..8], header.ack_bits, .little);
        std.mem.writeInt(u16, out[8..10], header.ack_delay, .little);
        out[10] = if (header.has_acks) flag_has_acks else 0;
    }

    /// Null when `bytes` is too short or sets flags this version does not know.
    pub fn read(bytes: []const u8) ?Header {
        if (bytes.len < size) return null;
        const flags = bytes[10];
        if (flags & ~flag_has_acks != 0) return null;
        return .{
            .sequence = std.mem.readInt(u16, bytes[0..2], .little),
            .ack = std.mem.readInt(u16, bytes[2..4], .little),
            .ack_bits = std.mem.readInt(u32, bytes[4..8], .little),
            .ack_delay = std.mem.readInt(u16, bytes[8..10], .little),
            .has_acks = flags & flag_has_acks != 0,
        };
    }
};

const SentPacket = struct {
    sent_at: Timestamp,
    acked: bool,
};

/// A packet `receive` accepted.
pub const Received = struct {
    sequence: u16,
    /// Points into the bytes passed to `receive`.
    payload: []const u8,
    /// Sequences of our packets this one acked for the first time, oldest
    /// first; valid until the next `receive`.
    newly_acked: []const u16,
};

pub fn init(transport: Transport, remote: Address) Channel {
    return .{ .transport = transport, .remote = remote };
}

/// Sends `payload` to the peer as the next packet and returns its sequence,
/// so the caller can remember what went in it. An empty payload carries only
/// acks. A packet the transport drops still uses its sequence, as any loss
/// would; that is not an error.
pub fn send(channel: *Channel, now: Timestamp, payload: []const u8) Transport.SendError!u16 {
    if (payload.len > max_payload_size) return error.PacketTooLarge;
    const packet_sequence = channel.next_sequence;
    var packet: [Transport.max_packet_size]u8 = undefined;
    channel.nextHeader(now, packet_sequence).write(packet[0..Header.size]);
    @memcpy(packet[Header.size..][0..payload.len], payload);

    channel.sent.insert(packet_sequence).?.* = .{ .sent_at = now, .acked = false };
    channel.next_sequence +%= 1;
    channel.transport.send(channel.remote, packet[0 .. Header.size + payload.len]) catch |err| switch (err) {
        error.PacketDropped => {},
        else => return err,
    };
    return packet_sequence;
}

fn nextHeader(channel: *Channel, now: Timestamp, packet_sequence: u16) Header {
    const newest = channel.received.newest orelse
        return .{ .sequence = packet_sequence, .ack = 0, .ack_bits = 0, .ack_delay = 0, .has_acks = false };
    var ack_bits: u32 = 0;
    for (0..ack_count - 1) |i| {
        if (channel.received.contains(newest -% 1 -% @as(u16, @intCast(i)))) ack_bits |= @as(u32, 1) << @intCast(i);
    }
    const held_ns = channel.newest_received_at.durationTo(now).nanoseconds;
    const delay_units = @divTrunc(@max(held_ns, 0), Header.ack_delay_unit_ns);
    return .{
        .sequence = packet_sequence,
        .ack = newest,
        .ack_bits = ack_bits,
        .ack_delay = std.math.lossyCast(u16, delay_units),
        .has_acks = true,
    };
}

/// Takes in a datagram from the peer that arrived at `now`. Returns null,
/// changing nothing, for a malformed packet, a duplicate, or one `window` or
/// more behind the newest. A late packet inside the window is accepted once.
pub fn receive(channel: *Channel, now: Timestamp, bytes: []const u8) ?Received {
    const packet_header = Header.read(bytes) orelse return null;
    if (channel.received.contains(packet_header.sequence)) return null;
    _ = channel.received.insert(packet_header.sequence) orelse return null;
    if (channel.received.newest == packet_header.sequence) channel.newest_received_at = now;

    channel.newly_acked_len = 0;
    if (packet_header.has_acks) channel.processAcks(now, packet_header);
    return .{
        .sequence = packet_header.sequence,
        .payload = bytes[Header.size..],
        .newly_acked = channel.newly_acked[0..channel.newly_acked_len],
    };
}

fn processAcks(channel: *Channel, now: Timestamp, packet_header: Header) void {
    var i: usize = ack_count;
    while (i > 0) {
        i -= 1;
        const acked = i == 0 or packet_header.ack_bits & (@as(u32, 1) << @intCast(i - 1)) != 0;
        if (!acked) continue;
        const acked_sequence = packet_header.ack -% @as(u16, @intCast(i));
        const sent = channel.sent.get(acked_sequence) orelse continue;
        if (sent.acked) continue;
        sent.acked = true;
        channel.newly_acked[channel.newly_acked_len] = acked_sequence;
        channel.newly_acked_len += 1;
        if (i == 0) {
            const ack_delay: Duration = .{ .nanoseconds = @as(i96, packet_header.ack_delay) * Header.ack_delay_unit_ns };
            channel.rtt.addSample(sent.sent_at.durationTo(now), ack_delay);
        }
    }
}

/// Whether the peer has acked our packet `packet_sequence`. False once the
/// packet is `window` or more behind our newest.
pub fn isAcked(channel: *Channel, packet_sequence: u16) bool {
    const sent = channel.sent.get(packet_sequence) orelse return false;
    return sent.acked;
}

const testing = std.testing;
const LoopbackTransport = @import("LoopbackTransport.zig");
const LossyTransport = @import("LossyTransport.zig");

fn atMilliseconds(milliseconds: i64) Timestamp {
    return .fromNanoseconds(@as(i96, milliseconds) * std.time.ns_per_ms);
}

test "a header survives writing and reading, and unknown flags or short packets are refused" {
    const original: Header = .{ .sequence = 65535, .ack = 7, .ack_bits = 0x8000_0001, .ack_delay = 1234, .has_acks = true };
    var bytes: [Header.size]u8 = undefined;
    original.write(&bytes);
    try testing.expectEqual(original, Header.read(&bytes).?);

    try testing.expectEqual(null, Header.read(bytes[0 .. Header.size - 1]));
    bytes[10] |= 0x80;
    try testing.expectEqual(null, Header.read(&bytes));
}

/// Two channels joined over loopback, each side sending through a lossy wrapper.
const Link = struct {
    network: LoopbackTransport,
    ends: [2]*LoopbackTransport.Endpoint,
    lossy: [2]LossyTransport,
    channels: [2]Channel,
    buffer: [Transport.max_packet_size]u8 = undefined,

    fn init(link: *Link, options: LossyTransport.Options) !void {
        link.network = .init(testing.allocator);
        errdefer link.network.deinit();
        for (&link.ends) |*end| end.* = try link.network.open();
        for (&link.lossy, link.ends, 0..) |*lossy, end, side| {
            var side_options = options;
            side_options.seed +%= side;
            lossy.* = try .init(testing.allocator, end.transport(), side_options);
        }
        link.channels[0] = .init(link.lossy[0].transport(), link.ends[1].address);
        link.channels[1] = .init(link.lossy[1].transport(), link.ends[0].address);
    }

    fn deinit(link: *Link) void {
        for (&link.lossy) |*lossy| lossy.deinit();
        link.network.deinit();
    }

    /// Moves both directions' time to `now`, delivering what is due.
    fn advance(link: *Link, now: Timestamp) void {
        for (&link.lossy) |*lossy| lossy.update(now);
    }

    /// Hands each packet waiting for side `side` to its channel, and what the channel accepts to `on_receive`.
    fn deliver(link: *Link, now: Timestamp, side: usize, context: anytype, on_receive: fn (@TypeOf(context), Received) void) !void {
        while (try link.ends[side].transport().receive(&link.buffer)) |datagram| {
            if (link.channels[side].receive(now, datagram.data)) |received| on_receive(context, received);
        }
    }
};

const AckTally = struct {
    /// Sequences of side 0's packets that side 1 accepted.
    received_by_peer: std.StaticBitSet(65536) = .empty,
    /// Sequences side 0 was told were acked.
    acked: std.StaticBitSet(65536) = .empty,
    acked_twice: bool = false,

    fn onPeerReceive(tally: *AckTally, received: Received) void {
        std.debug.assert(!tally.received_by_peer.isSet(received.sequence));
        tally.received_by_peer.set(received.sequence);
    }

    fn onReceive(tally: *AckTally, received: Received) void {
        for (received.newly_acked) |acked| {
            if (tally.acked.isSet(acked)) tally.acked_twice = true;
            tally.acked.set(acked);
        }
    }
};

test "under loss, reordering, and duplication, exactly the packets that arrived are acked, once, across the sequence wrap" {
    var link: Link = undefined;
    try link.init(.{
        .loss_chance = 0.3,
        .duplicate_chance = 0.1,
        .latency = .fromMilliseconds(40),
        .jitter = .fromMilliseconds(20),
        .seed = 7,
    });
    defer link.deinit();
    link.channels[0].next_sequence = 64_000;
    const tally = try testing.allocator.create(AckTally);
    defer testing.allocator.destroy(tally);
    tally.* = .{};

    const tick_ms = 8;
    const packet_count = 3000;
    var now_ms: i64 = 0;
    for (0..packet_count + 100) |tick| {
        const now = atMilliseconds(now_ms);
        link.advance(now);
        try link.deliver(now, 1, tally, AckTally.onPeerReceive);
        try link.deliver(now, 0, tally, AckTally.onReceive);
        if (tick < packet_count) _ = try link.channels[0].send(now, "data");
        _ = try link.channels[1].send(now, "");
        now_ms += tick_ms;
    }

    try testing.expect(!tally.acked_twice);
    var received_count: usize = 0;
    for (0..packet_count) |i| {
        const sent_sequence: u16 = @truncate(64_000 + i);
        try testing.expectEqual(tally.received_by_peer.isSet(sent_sequence), tally.acked.isSet(sent_sequence));
        if (tally.received_by_peer.isSet(sent_sequence)) received_count += 1;
    }
    try testing.expect(received_count > packet_count / 2 and received_count < packet_count);
    try testing.expectEqual(tally.received_by_peer.count(), tally.acked.count());
}

const Capture = struct {
    packets: [400][Transport.max_packet_size]u8 = undefined,
    lens: [400]usize = undefined,

    fn bytes(capture: *const Capture, index: usize) []const u8 {
        return capture.packets[index][0..capture.lens[index]];
    }
};

test "duplicates and packets a full window behind are dropped, and a late packet inside the window is accepted once" {
    var network: LoopbackTransport = .init(testing.allocator);
    defer network.deinit();
    const sender_end = try network.open();
    const receiver_end = try network.open();
    var sender: Channel = .init(sender_end.transport(), receiver_end.address);
    var receiver: Channel = .init(receiver_end.transport(), sender_end.address);
    const capture = try testing.allocator.create(Capture);
    defer testing.allocator.destroy(capture);
    var buffer: [Transport.max_packet_size]u8 = undefined;

    for (0..400) |i| {
        _ = try sender.send(.zero, std.mem.asBytes(&@as(u16, @intCast(i))));
        const datagram = (try receiver_end.transport().receive(&buffer)).?;
        @memcpy(capture.packets[i][0..datagram.data.len], datagram.data);
        capture.lens[i] = datagram.data.len;
    }

    try testing.expectEqual(0, receiver.receive(.zero, capture.bytes(0)).?.sequence);
    try testing.expectEqual(2, receiver.receive(.zero, capture.bytes(2)).?.sequence);
    const late = receiver.receive(.zero, capture.bytes(1)).?;
    try testing.expectEqual(1, late.sequence);
    try testing.expectEqualSlices(u8, std.mem.asBytes(&@as(u16, 1)), late.payload);
    try testing.expectEqual(null, receiver.receive(.zero, capture.bytes(1)));
    try testing.expectEqual(null, receiver.receive(.zero, capture.bytes(2)));

    try testing.expectEqual(300, receiver.receive(.zero, capture.bytes(300)).?.sequence);
    try testing.expectEqual(null, receiver.receive(.zero, capture.bytes(300 - window)));
    try testing.expectEqual(300 - window + 1, receiver.receive(.zero, capture.bytes(300 - window + 1)).?.sequence);
    try testing.expectEqual(null, receiver.receive(.zero, capture.bytes(0)[0 .. Header.size - 1]));
}

test "acks name the newest packet and the 32 before it" {
    var network: LoopbackTransport = .init(testing.allocator);
    defer network.deinit();
    const a_end = try network.open();
    const b_end = try network.open();
    var a: Channel = .init(a_end.transport(), b_end.address);
    var b: Channel = .init(b_end.transport(), a_end.address);
    var buffer: [Transport.max_packet_size]u8 = undefined;

    for (0..40) |i| {
        _ = try a.send(.zero, "");
        const datagram = (try b_end.transport().receive(&buffer)).?;
        if (i != 20) _ = b.receive(.zero, datagram.data);
    }
    _ = try b.send(.zero, "");
    const reply = a.receive(.zero, (try a_end.transport().receive(&buffer)).?.data).?;

    try testing.expectEqual(ack_count - 1, reply.newly_acked.len);
    try testing.expectEqual(7, reply.newly_acked[0]);
    try testing.expectEqual(39, reply.newly_acked[reply.newly_acked.len - 1]);
    try testing.expect(!a.isAcked(20));
    try testing.expect(!a.isAcked(6));
    try testing.expect(a.isAcked(21));
}

const Ignore = struct {
    fn onReceive(_: void, _: Received) void {}
};

test "the round trip comes out as the network latency even when the peer sends rarely" {
    var link: Link = undefined;
    try link.init(.{ .latency = .fromMilliseconds(30) });
    defer link.deinit();

    var now_ms: i64 = 0;
    while (now_ms < 3000) : (now_ms += 1) {
        const now = atMilliseconds(now_ms);
        link.advance(now);
        try link.deliver(now, 1, {}, Ignore.onReceive);
        try link.deliver(now, 0, {}, Ignore.onReceive);
        if (@mod(now_ms, 8) == 0) _ = try link.channels[0].send(now, "");
        if (@mod(now_ms, 50) == 0) _ = try link.channels[1].send(now, "");
    }

    const rtt = link.channels[0].rtt;
    try testing.expect(rtt.sample_count > 50);
    try testing.expect(@abs(rtt.latest.nanoseconds - 60 * std.time.ns_per_ms) < 20 * std.time.ns_per_us);
    try testing.expect(@abs(rtt.smoothed.nanoseconds - 60 * std.time.ns_per_ms) < 100 * std.time.ns_per_us);
}

test "a payload too large for one packet is refused without using a sequence" {
    var network: LoopbackTransport = .init(testing.allocator);
    defer network.deinit();
    const end = try network.open();
    var channel: Channel = .init(end.transport(), end.address);
    const too_large: [max_payload_size + 1]u8 = @splat(0);
    try testing.expectError(error.PacketTooLarge, channel.send(.zero, &too_large));
    try testing.expectEqual(0, try channel.send(.zero, &@as([max_payload_size]u8, @splat(1))));
}
