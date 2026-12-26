//! What is placed in the map besides its geometry, for scripts to read.

const core = @import("core");

const format = core.map_format;

/// The map's entities, by their index in it. Borrows the map.
pub const MapEntities = @This();

items: []const format.Entity = &.{},
/// `Map.strings`, which the entities' texts point into.
strings: []const u8 = &.{},

pub fn class(entities: MapEntities, index: usize) []const u8 {
    return entities.text(entities.items[index].class);
}

/// Its custom properties as a JSON object, empty when it has none.
pub fn properties(entities: MapEntities, index: usize) []const u8 {
    return entities.text(entities.items[index].properties);
}

fn text(entities: MapEntities, str: format.Str) []const u8 {
    return entities.strings[str.offset..][0..str.len];
}
