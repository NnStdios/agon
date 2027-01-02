//! What each settings tab shows: the cvars in order, under headings, and
//! the size presets offered for the window and the content resolution.
//! Plain data and pure functions; `Settings` draws them.

const std = @import("std");
const sim = @import("sim");

/// The settings screen's tabs, in the order they are shown.
pub const Tab = enum { video, mouse, controls, movement, network, sky, other, all };

/// Each tab's title, indexed by `Tab`.
pub const tab_labels: []const []const u8 = &.{ "Video", "Mouse", "Controls", "Movement", "Network", "Sky", "Other", "All cvars" };

/// A width and height, in the units of the cvars they set.
pub const Size = struct {
    width: u32,
    height: u32,
};

/// One size a preset drop-down offers.
pub const Preset = struct {
    size: Size,
    label: []const u8,
};

/// A drop-down that sets a pair of size cvars to one of `presets`.
pub const SizePresets = struct {
    title: []const u8,
    description: []const u8,
    width_cvar: []const u8,
    height_cvar: []const u8,
    presets: []const Preset,
    /// Label of the entry that sets both cvars to 0, or null when there is none.
    follow_label: ?[]const u8 = null,
    /// Leaves out presets larger than the desktop.
    fit_desktop: bool = false,
};

/// One line of a tab.
pub const Item = union(enum) {
    heading: []const u8,
    /// A cvar's row, by name.
    cvar: []const u8,
    size: SizePresets,
    /// A toggle that flips the sign of `mouse_pitch_degrees_per_count`.
    invert_pitch,
    /// A drop-down of the skies there are, setting `sv_sky_image`.
    sky_image,
};

fn preset(comptime width: u32, comptime height: u32, comptime aspect: []const u8) Preset {
    return .{
        .size = .{ .width = width, .height = height },
        .label = std.fmt.comptimePrint("{d}x{d} ({s})", .{ width, height, aspect }),
    };
}

/// Common desktop window sizes, smallest first.
const window_presets = [_]Preset{
    preset(1024, 768, "4:3"),
    preset(1280, 720, "16:9"),
    preset(1280, 800, "16:10"),
    preset(1280, 960, "4:3"),
    preset(1366, 768, "16:9"),
    preset(1440, 900, "16:10"),
    preset(1600, 900, "16:9"),
    preset(1680, 1050, "16:10"),
    preset(1920, 1080, "16:9"),
    preset(1920, 1200, "16:10"),
    preset(2560, 1440, "16:9"),
    preset(2560, 1600, "16:10"),
    preset(3200, 1800, "16:9"),
    preset(3840, 2160, "16:9"),
};

/// 16:9 sizes, then the 4:3 ones people stretch to fill a 16:9 screen.
const content_presets = [_]Preset{
    preset(1280, 720, "16:9"),
    preset(1600, 900, "16:9"),
    preset(1920, 1080, "16:9"),
    preset(2560, 1440, "16:9"),
    preset(3840, 2160, "16:9"),
    preset(640, 480, "4:3"),
    preset(800, 600, "4:3"),
    preset(1024, 768, "4:3"),
    preset(1280, 960, "4:3"),
    preset(1440, 1080, "4:3"),
};

/// The window size used while windowed.
pub const window_size: SizePresets = .{
    .title = "Window size",
    .description = "Size of the window while windowed; sizes larger than the desktop are left out",
    .width_cvar = "window_width",
    .height_cvar = "window_height",
    .presets = &window_presets,
    .fit_desktop = true,
};

/// The size the game is laid out and drawn in.
pub const content_resolution: SizePresets = .{
    .title = "Content resolution",
    .description = "Size the game is laid out in; 4:3 sizes with the stretch scale mode give stretched play",
    .width_cvar = "content_width",
    .height_cvar = "content_height",
    .presets = &content_presets,
    .follow_label = "follow the window",
};

const video = [_]Item{
    .{ .cvar = "window_mode" },
    .{ .size = window_size },
    .{ .size = content_resolution },
    .{ .cvar = "content_scale_mode" },
    .{ .cvar = "content_scale_resolution" },
    .{ .cvar = "content_scale_filter" },
    .{ .cvar = "render_vsync" },
    .{ .cvar = "render_dynamic_lights_max" },
    .{ .cvar = "render_sun_shadows" },
    .{ .cvar = "render_sun_shadow_size" },
    .{ .cvar = "render_sun_shadow_filter" },
    .{ .cvar = "render_light_shadows" },
    .{ .cvar = "render_light_shadows_max" },
    .{ .cvar = "render_ray_traced_light_shadows" },
    .{ .cvar = "render_light_shadow_size" },
    .{ .cvar = "render_light_shadow_filter" },
    .{ .cvar = "render_particles_max" },
    .{ .cvar = "render_weather" },
    .{ .cvar = "render_lightning_brightness" },
    .{ .cvar = "render_snow" },
    .{ .cvar = "render_icicles" },
    .{ .cvar = "render_snow_print_seconds" },
    .{ .cvar = "render_snow_splat_seconds" },
    .{ .cvar = "render_snow_splat_ease" },
    .{ .cvar = "render_snow_splat_gentle_seconds_min" },
    .{ .cvar = "render_snow_splat_gentle_seconds_max" },
    .{ .cvar = "render_snow_surface" },
    .{ .cvar = "render_snow_surface_fine" },
    .{ .cvar = "render_snow_surface_cell_centimeters" },
    .{ .cvar = "render_snow_surface_slides" },
    .{ .cvar = "render_snow_surface_shadows" },
    .{ .cvar = "render_snow_surface_shadows_fine" },
    .{ .cvar = "render_snow_surface_shadow_tiles_max" },
    .{ .cvar = "render_snow_surface_grain" },
    .{ .cvar = "render_tone_mapping" },
    .{ .cvar = "render_bloom" },
    .{ .cvar = "render_bloom_strength" },
    .{ .cvar = "render_reflection_probes" },
    .{ .cvar = "render_reflection_probe_size" },
    .{ .cvar = "render_reflection_probe_bounces" },
    .{ .cvar = "render_ray_traced_reflections" },
    .{ .cvar = "render_ray_traced_reflections_map" },
    .{ .cvar = "render_ray_traced_reflections_roughness_max" },
    .{ .cvar = "render_ray_traced_reflections_bounces" },
    .{ .cvar = "render_ray_traced_reflections_distance_max" },
    .{ .cvar = "render_glass_refraction" },
    .{ .cvar = "render_ray_traced_glass" },
    .{ .cvar = "render_glass_spectrum_samples" },
    .{ .cvar = "render_glass_detail" },
    .{ .cvar = "render_glass_detail_distance_multiplier" },
    .{ .cvar = "render_glass_dispersion_drop" },
    .{ .cvar = "render_glass_dispersion_drop_distance" },
    .{ .cvar = "render_glass_dispersion_drop_fade_distance" },
    .{ .cvar = "render_glass_trace_drop" },
    .{ .cvar = "render_glass_trace_drop_distance" },
    .{ .cvar = "render_glass_trace_drop_fade_distance" },
    .{ .cvar = "render_glass_layers_drop" },
    .{ .cvar = "render_glass_layers_drop_distance" },
    .{ .cvar = "render_glass_layers_drop_fade_distance" },
    .{ .cvar = "render_glass_refraction_drop" },
    .{ .cvar = "render_glass_refraction_drop_distance" },
    .{ .cvar = "render_glass_refraction_drop_fade_distance" },
    .{ .cvar = "render_relief_shadows" },
    .{ .cvar = "render_subsurface_blur" },
    .{ .cvar = "render_subsurface_blur_samples" },
    .{ .cvar = "render_subsurface_transmission" },
    .{ .cvar = "render_ground_fog" },
    .{ .cvar = "render_ground_fog_steps" },
    .{ .cvar = "render_ground_fog_half_resolution" },
    .{ .cvar = "render_transparent_layers_max" },
    .{ .cvar = "render_effect_lights" },
    .{ .cvar = "render_warm_up" },
} ++ headset;

const headset = if (@import("build_options").vr) [_]Item{
    .{ .heading = "Headset" },
    .{ .cvar = "vr_resolution_scale" },
    .{ .cvar = "vr_lens_mask" },
    .{ .cvar = "vr_coarse_shading" },
    .{ .cvar = "vr_refresh_rate" },
    .{ .cvar = "vr_ui_distance" },
    .{ .cvar = "vr_ui_width" },
    .{ .cvar = "vr_left_handed" },
    .{ .cvar = "vr_belt" },
    .{ .cvar = "vr_turn_degrees" },
    .{ .cvar = "vr_turn_speed" },
    .{ .cvar = "vr_narrow_sight" },
    .{ .cvar = "vr_move_with_hand" },
    .{ .cvar = "vr_lean_distance_max" },
    .{ .cvar = "vr_jump_speed_min" },
    .{ .cvar = "vr_throw_speed_multiplier" },
    .{ .cvar = "vr_throw_speed_exponent" },
    .{ .cvar = "vr_throw_smoothing_seconds" },
    .{ .cvar = "vr_status_place" },
    .{ .cvar = "vr_aim_mark" },
} else [_]Item{};

const mouse = [_]Item{
    .{ .cvar = "mouse_sensitivity" },
    .{ .cvar = "mouse_yaw_degrees_per_count" },
    .{ .cvar = "mouse_pitch_degrees_per_count" },
    .invert_pitch,
    .{ .cvar = "mouse_capture" },
};

fn movementGroup(comptime title: []const u8, comptime fields: []const sim.MovementParams.Field) [fields.len + 1]Item {
    var group: [fields.len + 1]Item = undefined;
    group[0] = .{ .heading = title };
    for (fields, group[1..]) |field, *item| item.* = .{ .cvar = sim.MovementParams.cvar_prefix ++ @tagName(field) };
    return group;
}

const movement = movementGroup("Speed", &.{ .ground_speed, .move_speed_max, .velocity_max, .walk_speed_multiplier, .crouch_speed_multiplier, .crouch_air_speed_multiplier }) ++
    movementGroup("Acceleration and friction", &.{ .ground_acceleration, .air_acceleration, .air_input_speed_max, .ground_friction, .ground_friction_speed_min, .edge_friction_multiplier, .edge_friction_drop_min }) ++
    movementGroup("Movers", &.{ .mover_carry_multiplier, .mover_velocity_kept_multiplier, .mover_use_distance_max }) ++
    movementGroup("Jumping and bunnyhop", &.{ .gravity, .jump_speed, .jump_crouched_extra_height, .auto_bunnyhop, .bunnyhop_cap_multiplier, .bunnyhop_cap_kept_multiplier, .jump_early_window_seconds, .jump_off_edge_window_seconds }) ++
    movementGroup("Ladders", &.{ .ladder_speed, .ladder_jump_speed }) ++
    movementGroup("Landing", &.{ .landing_slowdown_min, .landing_slowdown_max, .landing_slowdown_fall_speed_min, .landing_slowdown_fall_speed_max, .landing_slowdown_recovery_seconds, .landing_grace_seconds, .edge_soft_landing_window_seconds }) ++
    movementGroup("Crouching", &.{ .crouch_down_seconds, .crouch_air_down_seconds, .crouch_up_seconds, .crouch_speed_blend, .crouch_tap_height, .crouch_tap_grace_seconds, .crouch_cooldown_seconds, .crouch_early_window_seconds, .crouch_soft_landing, .crouch_soft_landing_window_seconds }) ++
    movementGroup("Player size", &.{ .player_width, .player_height_standing, .player_height_crouched, .eye_height_standing, .eye_height_crouched }) ++
    movementGroup("Steps and slopes", &.{ .step_height_max, .slope_degrees_max }) ++
    movementGroup("View", &.{.look_pitch_degrees_max});

const network = [_]Item{
    .{ .heading = "Smoothing" },
    .{ .cvar = "net_interpolation_delay_min_milliseconds" },
    .{ .cvar = "net_interpolation_jitter_multiplier" },
    .{ .cvar = "net_prediction_smoothing_seconds" },
    .{ .cvar = "net_prediction_snap_distance" },
    .{ .cvar = "net_input_lead_extra_milliseconds" },
    .{ .heading = "Connection" },
    .{ .cvar = "net_timeout_seconds" },
    .{ .cvar = "net_send_interval_max_milliseconds" },
    .{ .cvar = "net_disconnect_copies" },
    .{ .cvar = "net_connect_request_interval_milliseconds" },
    .{ .cvar = "net_connect_timeout_seconds" },
    .{ .heading = "Fake network (needs sv_cheats)" },
    .{ .cvar = "net_fake_loss" },
    .{ .cvar = "net_fake_duplicate" },
    .{ .cvar = "net_fake_latency_milliseconds" },
    .{ .cvar = "net_fake_jitter_milliseconds" },
};

const sky = [_]Item{
    .{ .cvar = "sv_sky_override" },
    .{ .heading = "Image" },
    .sky_image,
    .{ .cvar = "sv_sky_image_yaw_degrees" },
    .{ .cvar = "sv_sky_image_pitch_degrees" },
    .{ .cvar = "sv_sky_image_roll_degrees" },
    .{ .cvar = "sv_sky_image_brightness" },
    .{ .cvar = "sv_sky_image_mipmaps" },
    .{ .cvar = "sv_sky_image_remove_sun" },
    .{ .heading = "Sun" },
    .{ .cvar = "sv_sky_sun" },
    .{ .cvar = "sv_sky_sun_shadows" },
    .{ .cvar = "sv_sky_sun_follow_image" },
    .{ .cvar = "sv_sky_sun_elevation_degrees" },
    .{ .cvar = "sv_sky_sun_azimuth_degrees" },
    .{ .cvar = "sv_sky_sun_strength" },
    .{ .cvar = "sv_sky_sun_color_red" },
    .{ .cvar = "sv_sky_sun_color_green" },
    .{ .cvar = "sv_sky_sun_color_blue" },
    .{ .heading = "Atmosphere (when there is no image)" },
    .{ .cvar = "sv_sky_air_color_red" },
    .{ .cvar = "sv_sky_air_color_green" },
    .{ .cvar = "sv_sky_air_color_blue" },
    .{ .cvar = "sv_sky_haze" },
    .{ .cvar = "sv_sky_ground_color_red" },
    .{ .cvar = "sv_sky_ground_color_green" },
    .{ .cvar = "sv_sky_ground_color_blue" },
    .{ .heading = "Weather" },
    .{ .cvar = "sv_weather_override" },
    .{ .cvar = "sv_weather_temperature" },
    .{ .cvar = "sv_weather_precipitation" },
    .{ .cvar = "sv_weather_precipitation_amount" },
    .{ .cvar = "sv_weather_clouds" },
    .{ .cvar = "sv_weather_haze" },
    .{ .cvar = "sv_weather_lightning" },
    .{ .cvar = "sv_weather_wind_speed" },
    .{ .cvar = "sv_weather_wind_gustiness" },
    .{ .cvar = "sv_weather_wind_azimuth_degrees" },
    .{ .heading = "Snow on the ground" },
    .{ .cvar = "sv_snow_override" },
    .{ .cvar = "sv_snow_depth_start" },
    .{ .cvar = "sv_snow_depth_min" },
    .{ .cvar = "sv_snow_depth_max" },
    .{ .cvar = "sv_snow_fill_seconds" },
    .{ .cvar = "sv_snow_melt_seconds" },
    .{ .cvar = "sv_snow_temperature_follow_seconds" },
    .{ .cvar = "sv_snow_sun_warmth" },
    .{ .cvar = "sv_snow_dry_seconds" },
    .{ .cvar = "sv_snow_slide_seconds" },
    .{ .cvar = "sv_snow_slide_shot_chance" },
    .{ .cvar = "sv_snow_slide_chain_chance" },
    .{ .cvar = "sv_snow_slide_chain_seconds_max" },
    .{ .cvar = "sv_snow_slide_raggedness_min" },
    .{ .cvar = "sv_snow_slide_raggedness_max" },
    .{ .cvar = "sv_snow_footprints" },
    .{ .cvar = "sv_snow_footprint_depth" },
    .{ .cvar = "sv_snow_footstep_height" },
    .{ .cvar = "sv_snow_print_fill" },
    .{ .cvar = "sv_snow_frost" },
    .{ .cvar = "sv_snow_frost_seconds" },
    .{ .cvar = "sv_snow_bare_share" },
    .{ .cvar = "sv_snow_overhang" },
    .{ .cvar = "sv_snow_waviness_min" },
    .{ .cvar = "sv_snow_waviness_max" },
    .{ .cvar = "sv_snow_bumpiness" },
    .{ .cvar = "sv_snow_sparkle" },
    .{ .cvar = "sv_snow_color_red" },
    .{ .cvar = "sv_snow_color_green" },
    .{ .cvar = "sv_snow_color_blue" },
    .{ .cvar = "sv_snow_frost_color_red" },
    .{ .cvar = "sv_snow_frost_color_green" },
    .{ .cvar = "sv_snow_frost_color_blue" },
};

const other = [_]Item{
    .{ .cvar = "sv_tick_rate" },
    .{ .cvar = "sv_cheats" },
    .{ .cvar = "sv_ground_fog" },
    .{ .cvar = "sv_infinite_ammo" },
    .{ .cvar = "sv_throw_speed_max" },
    .{ .cvar = "sv_drop_speed" },
    .{ .cvar = "sv_drop_speed_max" },
    .{ .cvar = "sv_map" },
    .{ .cvar = "sv_modules" },
    .{ .cvar = "sv_script_instructions_per_tick_max" },
    .{ .cvar = "sv_script_memory_max_megabytes" },
    .{ .cvar = "audio_volume" },
    .{ .cvar = "audio_volume_effects" },
    .{ .cvar = "audio_volume_weather" },
    .{ .cvar = "audio_volume_music" },
    .{ .cvar = "audio_volume_voice" },
    .{ .cvar = "audio_volume_ui" },
    .{ .cvar = "audio_limiter" },
    .{ .cvar = "audio_limiter_ceiling" },
    .{ .cvar = "audio_ducking_depth" },
    .{ .cvar = "audio_output_mode" },
    .{ .cvar = "audio_hrtf" },
    .{ .cvar = "audio_occlusion" },
    .{ .cvar = "audio_occlusion_rate_hz" },
    .{ .cvar = "audio_reverb" },
    .{ .cvar = "audio_reverb_volume" },
    .{ .cvar = "audio_reverb_covered_share" },
    .{ .cvar = "audio_pathing" },
    .{ .cvar = "audio_period_frames" },
    .{ .cvar = "console_log_level" },
    .{ .cvar = "hud_stats" },
    .{ .cvar = "technique_time_multiplier" },
    .{ .cvar = "hud_frame_profile" },
    .{ .cvar = "render_debug_light" },
    .{ .cvar = "render_debug_light_shape" },
    .{ .cvar = "render_debug_light_strength" },
    .{ .cvar = "render_debug_light_reach" },
    .{ .cvar = "render_debug_light_cone_degrees" },
    .{ .cvar = "render_debug_light_color_red" },
    .{ .cvar = "render_debug_light_color_green" },
    .{ .cvar = "render_debug_light_color_blue" },
    .{ .cvar = "render_debug_floor_outlines" },
    .{ .cvar = "render_debug_effects" },
    .{ .cvar = "render_debug_particles" },
    .{ .cvar = "render_debug_particles_collide" },
};

/// The lines a tab shows; empty for the tabs `Settings` builds itself
/// (controls, and every cvar).
pub fn items(tab: Tab) []const Item {
    return switch (tab) {
        .video => &video,
        .mouse => &mouse,
        .movement => &movement,
        .network => &network,
        .sky => &sky,
        .other => &other,
        .controls, .all => &.{},
    };
}

/// Whether `item` shows or sets the cvar `name`.
pub fn itemCovers(item: Item, name: []const u8) bool {
    return switch (item) {
        .heading => false,
        .cvar => |cvar| std.mem.eql(u8, cvar, name),
        .size => |presets| std.mem.eql(u8, presets.width_cvar, name) or std.mem.eql(u8, presets.height_cvar, name),
        .invert_pitch => std.mem.eql(u8, name, "mouse_pitch_degrees_per_count"),
        .sky_image => std.mem.eql(u8, name, "sv_sky_image"),
    };
}

/// Most entries a size drop-down has: every preset, the follow entry, and a custom one.
pub const entries_max = @as(usize, @max(window_presets.len, content_presets.len)) + 2;

/// The entries a size drop-down offers now, and which one is selected.
pub const Entries = struct {
    /// Entry i's size; null is the follow entry (both cvars 0).
    sizes: [entries_max]?Size = undefined,
    labels: [entries_max][]const u8 = undefined,
    len: usize = 0,
    selected: usize = 0,

    fn add(offered: *Entries, size: ?Size, text: []const u8) void {
        offered.sizes[offered.len] = size;
        offered.labels[offered.len] = text;
        offered.len += 1;
    }
};

/// The follow entry when there is one, then the presets that fit `desktop`
/// (all of them when it is unknown or fitting is off), then `custom_label`
/// for `current` when it matches none of them. `current` null means the
/// cvars are 0 (follow the window).
pub fn entries(presets: *const SizePresets, desktop: ?Size, current: ?Size, custom_label: []const u8) Entries {
    var result: Entries = .{};
    var matched = false;
    if (presets.follow_label) |follow| {
        result.add(null, follow);
        if (current == null) matched = true;
    }
    for (presets.presets) |entry| {
        if (presets.fit_desktop) if (desktop) |limit| {
            if (entry.size.width > limit.width or entry.size.height > limit.height) continue;
        };
        if (current != null and std.meta.eql(current.?, entry.size)) {
            result.selected = result.len;
            matched = true;
        }
        result.add(entry.size, entry.label);
    }
    if (!matched) {
        result.selected = result.len;
        result.add(current, custom_label);
    }
    return result;
}

/// A readable label for the cvar `name`, written into `buffer`: `sv_` left
/// off, underscores as spaces, the first letter capitalised. Cut short when
/// `buffer` is too small.
pub fn label(name: []const u8, buffer: []u8) []const u8 {
    const bare = if (std.mem.startsWith(u8, name, sim.MovementParams.cvar_prefix)) name[sim.MovementParams.cvar_prefix.len..] else name;
    const len = @min(bare.len, buffer.len);
    for (bare[0..len], buffer[0..len]) |c, *out| out.* = if (c == '_') ' ' else c;
    if (len > 0) buffer[0] = std.ascii.toUpper(buffer[0]);
    return buffer[0..len];
}

const testing = std.testing;

test "labels drop sv_, space the words, and capitalise the first" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("Landing slowdown fall speed min", label("sv_landing_slowdown_fall_speed_min", &buffer));
    try testing.expectEqualStrings("Mouse sensitivity", label("mouse_sensitivity", &buffer));
    try testing.expectEqualStrings("", label("sv_", &buffer));
    var small: [5]u8 = undefined;
    try testing.expectEqualStrings("Windo", label("window_mode", &small));
}

test "every movement parameter is in exactly one movement group" {
    inline for (comptime std.enums.values(sim.MovementParams.Field)) |field| {
        var count: usize = 0;
        for (items(.movement)) |item| {
            if (itemCovers(item, sim.MovementParams.cvar_prefix ++ @tagName(field))) count += 1;
        }
        testing.expectEqual(1, count) catch |err| {
            std.debug.print("{t} is in {d} groups\n", .{ field, count });
            return err;
        };
    }
}

test "window presets leave out sizes larger than the desktop and select the current one" {
    const desktop: Size = .{ .width = 1920, .height = 1080 };
    const found = entries(&window_size, desktop, .{ .width = 1600, .height = 900 }, "custom");
    for (found.sizes[0..found.len]) |size| {
        try testing.expect(size.?.width <= desktop.width and size.?.height <= desktop.height);
    }
    try testing.expectEqualStrings("1920x1080 (16:9)", found.labels[found.len - 1]);
    try testing.expectEqualStrings("1600x900 (16:9)", found.labels[found.selected]);
    const unknown_desktop = entries(&window_size, null, .{ .width = 1600, .height = 900 }, "custom");
    try testing.expectEqual(window_presets.len, unknown_desktop.len);
}

test "a size that matches no preset is offered as a custom entry and selected" {
    const found = entries(&window_size, .{ .width = 1920, .height = 1080 }, .{ .width = 1000, .height = 700 }, "custom 1000x700");
    try testing.expectEqual(found.len - 1, found.selected);
    try testing.expectEqualStrings("custom 1000x700", found.labels[found.selected]);
    try testing.expectEqual(Size{ .width = 1000, .height = 700 }, found.sizes[found.selected].?);
}

test "content presets start with following the window, selected when the cvars are 0" {
    const following = entries(&content_resolution, null, null, "custom");
    try testing.expectEqual(content_presets.len + 1, following.len);
    try testing.expectEqual(0, following.selected);
    try testing.expectEqual(null, following.sizes[0]);
    const stretched = entries(&content_resolution, null, .{ .width = 1024, .height = 768 }, "custom");
    try testing.expectEqualStrings("1024x768 (4:3)", stretched.labels[stretched.selected]);
}
