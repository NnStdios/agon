# Host API

Everything a module's scripts can ask of the engine. Scripts run on the server only.

The canonical definition is `functions` in `src/modules/host_api.zig`: every script runtime (Lua now, others later) binds its functions from that one table, so the languages cannot drift apart. This page mirrors it for module authors; when the table changes, update this page in the same commit. A module states the API version it was written against in its manifest's `engine_api_version` (currently `1`, `ModuleManager.engine_api_version`) and loads only when that matches the engine's.

## Value types

| Type | Meaning |
|------|---------|
| `boolean` | `true` or `false`. |
| `integer` | A 64-bit signed integer. |
| `number` | A 64-bit float. |
| `string` | Text. |
| `entity` | An opaque handle to an entity. Stays safe to pass after the entity is destroyed: it is then "stale" and functions treat it as gone. |
| `vec3` | A point or direction `x, y, z`, in metres or m/s. Y is up. |
| `callback` | A script function the engine calls later (event handlers, timers). |
| `any` | (results only) a `boolean`, `integer`, `number`, or `string`, whichever the value is. |

Any function may return nil where its description says so. Calling a function with the wrong number or types of arguments, or in a way it refuses, raises a script error with a readable message; it never crashes the server.

## Lua

Lua modules are Lua 5.5. The functions below are in the global table `agon`, so `log_info` is `agon.log_info("hello")`. An `entity` is an integer (compare with `==`, use as a table key, never do arithmetic on it), a `vec3` is a table `{ x = 1, y = 2, z = 3 }`, and a `callback` is a Lua function. Arguments are not converted: a string `"3"` is not a number, and an `integer` parameter takes a whole number only. A script error is reported as `agon.<function>: <reason>`, with the script line when called from Lua code, and can be caught with `pcall`. Only text scripts load, never precompiled Lua bytecode.

## Functions

| Function | Parameters | Returns | What it does |
|----------|------------|---------|--------------|
| `log_info` | `message: string` | - | Logs a message, tagged with the module id. |
| `log_warn` | `message: string` | - | Logs a warning, tagged with the module id. |
| `cvar_get` | `name: string` | `any` | The current value of the named cvar. An unknown name is an error. |
| `entity_create` | - | `entity` | A new entity with no components. |
| `entity_destroy` | `entity: entity` | - | Destroys an entity and its components. A stale entity is left alone; a player's entity is refused (the engine removes it when the player leaves). |
| `entity_alive` | `entity: entity` | `boolean` | Whether the entity exists. |
| `entity_position` | `entity: entity` | `vec3` or nil | Where the entity's feet are, in metres; nil if it has no position or is stale. |
| `entity_set_position` | `entity: entity`, `position: vec3` | - | Moves the entity's feet to a point, giving it a position if it has none. A stale entity is an error. |
| `entity_velocity` | `entity: entity` | `vec3` or nil | The entity's velocity, in m/s; nil if it has no position or is stale. |
| `entity_set_velocity` | `entity: entity`, `velocity: vec3` | - | Sets the entity's velocity, giving it a position if it has none. A stale entity is an error. |
| `event_subscribe` | `event: string`, `handler: callback` | - | Calls the handler every time the named event happens, from the next one on. An unknown event is an error. |
| `timer_start` | `delay_seconds: number`, `handler: callback` | `integer` | Calls the handler once, on the first tick at least `delay_seconds` from now (and never on the current tick); returns the timer's id. The delay must be from 0 to 86400 (a day). |
| `timer_cancel` | `timer: integer` | - | Stops one of this module's timers before it fires. A fired or cancelled timer, or another module's, is left alone. |

Positions and velocities are those of the `player_state` component, the only component scripts can touch so far. Players' entities have one; an entity a script creates gets one the first time it is given a position or velocity.

## Events

| Event | Arguments | When |
|-------|-----------|------|
| `tick` | - | Once per server tick, after the timers due on that tick. |

Handlers run in the order they subscribed. A handler that raises an error is logged and skipped; the other handlers still run.

## Limits

Each runtime enforces `ScriptRuntime.Limits` on every module: an instruction budget per tick, refilled at the start of each tick (default 1,000,000), and a memory cap (default 16 MiB). A module that runs out of either gets a script error in the callback that hit the limit.
