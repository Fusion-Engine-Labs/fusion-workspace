# Implementation checklist

Play sessions, the SDK gameplay surface, and build-on-Play, in the order to type them.

**What you get at the end**

- Play runs the game in a throwaway copy of the scene. Stop destroys that world, so nothing the game created survives.
- Game code can spawn and despawn entities, add and remove components, read and write any entity by handle, see mouse input and key edges, hook `start`/`stop`, and log to the editor.
- Play builds the game with `zig build`, loads the result, and starts. Build while playing restarts on the new code. Compile errors land in the Console panel.
- `create` scaffolds a project that opens and plays as-is.

**How this was checked**

Every snippet below was copied out of a scratch copy of the four repos in which the whole change builds and passes on Zig 0.17.1: SDK 55 tests, runtime 109 tests plus 2 against the real sandbox DLL, sandbox 6, editor 62. A temporary end-to-end test also scaffolded a project, opened it, built it through the editor's build manager, played it headlessly, rebuilt while playing, and stopped. Nothing was clicked in the editor window; goal 22 has the manual pass.

**Not in this plan**

- `Runtime(comptime game)` stays generic. Removing it belongs with the standalone player.
- The SDK cannot yet turn a `SceneEntityId` field into an `Entity`.
- Mouse position reaches the game in editor-window pixels, not viewport pixels.
- Windows library loading.

**Before you start**

- [ ] Commit the editor's uncommitted 0.17 changes on `dynamic-game` so this work starts from a clean tree.
- [ ] Confirm the four repos sit side by side: `fusion-sdk/`, `fusion-runtime/`, `fusion-editor/`, `sandbox-game/`. Goal 1 depends on that layout.
- [ ] The workspace stops compiling partway through. Each repo section says where it breaks and where it recovers; do not hunt for a mistake inside those spans.

---

## 1. Point the runtime and the sandbox at the local SDK

- [ ] **Location:** `fusion-runtime/build.zig.zon` and `sandbox-game/build.zig.zon` — the `.fusion_sdk` dependency in each.
- [ ] **Change:** Replace the pinned URL and hash with a path to the sibling checkout while this work is in progress.
- [ ] **Why:** The ABI changes in goals 2–4. A pinned SDK would keep both consumers compiling against the old one, and nothing would tell you.
- [ ] **In both files, replace this:**

```zig
        .fusion_sdk = .{
            .url = "git+https://github.com/Fusion-Engine-Labs/fusion-sdk.git#e7311847a91536d10c47c52f150f4cb56076fc01",
            .hash = "fusion_sdk-0.0.0-tQKBDrgeAQCP_SN2sKcjLpTQwJKudIBE8Giw4PFasBeT",
        },
```

- [ ] **With:**

```zig
        .fusion_sdk = .{
            .path = "../fusion-sdk",
        },
```

- [ ] **In `fusion-runtime/build.zig.zon` only, replace** `.minimum_zig_version = "0.16.0",` **with:**

```zig
    .minimum_zig_version = "0.17.0",
```

- [ ] **Why:** The runtime already uses 0.17-only builtins such as `@backingInt`; the manifest was never updated.
- [ ] **Verify:** `cd fusion-runtime && zig build test` still passes. Nothing has changed in the SDK yet, so this only proves the path dependency resolves.

---

# SDK (`fusion-sdk`)

The SDK does not compile between goals 2 and 4.

## 2. Define ABI version 4

- [ ] **Location:** `fusion-sdk/src/mouse.zig` — new file.
- [ ] **Change:** Move the mouse button enum into the SDK so the host and the game share one definition, the way they already share `Key`.
- [ ] **Add this file:**

```zig
//! Mouse button codes.

/// A mouse button. Values match GLFW button codes.
pub const MouseButton = enum(u8) {
    Left = 0,
    Right = 1,
    Middle = 2,
    Button3 = 3,
    Button4 = 4,
    Button5 = 5,
    Button6 = 6,
    Button7 = 7,
};
```

- [ ] **Location:** `fusion-sdk/src/abi.zig` — replace the complete file.
- [ ] **Change:** Bump `version` to 4. Add `Entity`, `LogLevel`, input edges and mouse state on `Frame`, seven new `Host` functions, and `start`/`stop` on `Game`. `Host.next` now writes an `Entity` instead of a `u64`.
- [ ] **Why:** Every breaking change goes in one bump, so a stale game library fails once at load with a clear version mismatch instead of misbehaving.
- [ ] **Decision:** Pressed and released edges get their own arrays rather than bit flags in `keys`. Existing code that tests `keys[i] != 0` keeps meaning "held".
- [ ] **Decision:** `LogLevel` is non-exhaustive. A game built with a newer SDK may send a level this host does not know, and switching on an unlisted value of an exhaustive enum is illegal behaviour.
- [ ] **Replacement:**

```zig
//! The C ABI between the host engine and a game library.
//!
//! The game exports `entry_symbol`, which returns its `Game` table. The host
//! calls into that table and passes a `Host` table back for ECS access.
//! Pointers passed to a callback are only valid during that callback.

const Key = @import("key.zig").Key;
const MouseButton = @import("mouse.zig").MouseButton;

/// Bumped on any breaking ABI change. The host rejects mismatched games.
pub const version: u32 = 4;
/// Largest encoded component, in bytes.
pub const max_component_size = 4096;
/// Largest registration descriptor, in bytes.
pub const max_descriptor_size = 64 * 1024;
/// Most components a single query can name.
pub const max_query_terms = 16;
/// Longest message `Host.log` keeps, in bytes. Longer messages are truncated.
pub const max_log_message = 1024;

/// Length of `Frame.keys`.
pub const key_count = @backingInt(Key.Menu) + 1;
/// Length of `Frame.mouse_buttons`.
pub const mouse_button_count = @backingInt(MouseButton.Button7) + 1;

/// Result of every host and game callback.
pub const Status = enum(u32) {
    ok,
    failed,
    incompatible,
    invalid_argument,
    /// Also means "no more rows" from `Host.next`, and "entity is dead or
    /// lacks the component" from `Host.get` and `Host.set`.
    not_found,
};

/// A host entity handle. Only valid for the play session that issued it;
/// never store one in a component that is saved to a scene.
pub const Entity = enum(u64) {
    none = 0,
    _,
};

/// Severity of a `Host.log` message. Hosts treat unknown values as `info`.
pub const LogLevel = enum(u32) {
    err,
    warn,
    info,
    debug,
    _,
};

/// A borrowed byte slice that can cross the C ABI.
pub const Bytes = extern struct {
    ptr: [*]const u8,
    len: usize,
    pub fn from(bytes: []const u8) Bytes {
        return .{ .ptr = bytes.ptr, .len = bytes.len };
    }

    pub fn slice(self: Bytes) []const u8 {
        return self.ptr[0..self.len];
    }
};

/// Query state owned by the game and advanced by the host. `read` and `write`
/// address the row most recently returned by `next`.
pub const Cursor = extern struct {
    count: u32,
    ids: [max_query_terms]u32,
    archetype: u32 = 0,
    chunk: u32 = 0,
    /// One past the row most recently returned by `next`.
    row: u32 = 0,
    /// Host cache for the current archetype: each term's column and change-tick slot.
    columns: [max_query_terms]u32 = @splat(0),
    ticks: [max_query_terms]u32 = @splat(0),
};

/// Input for one fixed update.
pub const Frame = extern struct {
    /// Simulation time step, in seconds.
    seconds: f32 = 0,
    /// Cursor position in window pixels, origin top-left.
    mouse_position: [2]f32 = .{ 0, 0 },
    /// Cursor movement since the previous fixed update.
    mouse_delta: [2]f32 = .{ 0, 0 },
    /// Scroll wheel movement since the previous fixed update.
    mouse_scroll: [2]f32 = .{ 0, 0 },
    /// Nonzero while held, indexed by `Key` value. Prefer `isKeyDown`.
    keys: [key_count]u8 = @splat(0),
    /// Nonzero on the update a key went down. Prefer `wasKeyPressed`.
    keys_pressed: [key_count]u8 = @splat(0),
    /// Nonzero on the update a key went up. Prefer `wasKeyReleased`.
    keys_released: [key_count]u8 = @splat(0),
    /// Nonzero while held, indexed by `MouseButton` value. Prefer `isMouseDown`.
    mouse_buttons: [mouse_button_count]u8 = @splat(0),
    /// Nonzero on the update a button went down. Prefer `wasMousePressed`.
    mouse_pressed: [mouse_button_count]u8 = @splat(0),
    /// Nonzero on the update a button went up. Prefer `wasMouseReleased`.
    mouse_released: [mouse_button_count]u8 = @splat(0),

    /// True while `key` is held.
    pub fn isKeyDown(self: *const Frame, key: Key) bool {
        return self.keys[@backingInt(key)] != 0;
    }

    /// True only on the update `key` went down.
    pub fn wasKeyPressed(self: *const Frame, key: Key) bool {
        return self.keys_pressed[@backingInt(key)] != 0;
    }

    /// True only on the update `key` went up.
    pub fn wasKeyReleased(self: *const Frame, key: Key) bool {
        return self.keys_released[@backingInt(key)] != 0;
    }

    /// True while `button` is held.
    pub fn isMouseDown(self: *const Frame, button: MouseButton) bool {
        return self.mouse_buttons[@backingInt(button)] != 0;
    }

    /// True only on the update `button` went down.
    pub fn wasMousePressed(self: *const Frame, button: MouseButton) bool {
        return self.mouse_pressed[@backingInt(button)] != 0;
    }

    /// True only on the update `button` went up.
    pub fn wasMouseReleased(self: *const Frame, button: MouseButton) bool {
        return self.mouse_released[@backingInt(button)] != 0;
    }
};

/// Functions the host provides to the game. `World` wraps these.
pub const Host = extern struct {
    context: *anyopaque,
    register_component: *const fn (*anyopaque, Bytes) callconv(.c) Status,
    resolve: *const fn (*anyopaque, *const [16]u8, u64, u32) callconv(.c) u32,
    next: *const fn (*anyopaque, *Cursor, *Entity) callconv(.c) Status,
    read: *const fn (*anyopaque, *const Cursor, u32, [*]u8, usize) callconv(.c) Status,
    write: *const fn (*anyopaque, *const Cursor, u32, Bytes) callconv(.c) Status,
    /// Reserves an entity. It has no components, and matches no query, until
    /// the current callback returns and its queued `add` calls are applied.
    spawn: *const fn (*anyopaque, *Entity) callconv(.c) Status,
    /// Queues the entity for removal when the current callback returns.
    despawn: *const fn (*anyopaque, Entity) callconv(.c) Status,
    /// Queues adding (or overwriting) a component when the current callback returns.
    add: *const fn (*anyopaque, Entity, u32, Bytes) callconv(.c) Status,
    /// Queues removing a component when the current callback returns.
    remove: *const fn (*anyopaque, Entity, u32) callconv(.c) Status,
    /// Copies one entity's component out immediately.
    get: *const fn (*anyopaque, Entity, u32, [*]u8, usize) callconv(.c) Status,
    /// Overwrites one entity's existing component immediately.
    set: *const fn (*anyopaque, Entity, u32, Bytes) callconv(.c) Status,
    /// Writes a line to the host log (the editor console).
    log: *const fn (*anyopaque, LogLevel, Bytes) callconv(.c) void,
};

/// Functions the game provides to the host. Build one with `game`.
pub const Game = extern struct {
    version: u32 = version,
    size: u32 = @sizeOf(Game),
    /// Called once per world after load, before any other callback.
    register_components: *const fn (*const Host) callconv(.c) Status,
    /// Called once when a play session begins, after its scene has spawned.
    start: *const fn (*const Host) callconv(.c) Status,
    /// Called every fixed simulation step.
    fixed_update: *const fn (*const Host, *const Frame) callconv(.c) Status,
    /// Called once when a play session ends, before its world is destroyed.
    stop: *const fn (*const Host) callconv(.c) Status,
};

/// Name of the exported function returning the `Game` table.
pub const entry_symbol = "fusion_get_game";
/// Type of the `entry_symbol` function.
pub const GetGame = *const fn () callconv(.c) *const Game;

test "ABI bytes cursor and input preserve their contract" {
    const std = @import("std");
    const raw = "host bytes";
    try std.testing.expectEqualStrings(raw, Bytes.from(raw).slice());

    const cursor = Cursor{ .count = 1, .ids = @splat(0) };
    try std.testing.expectEqual(@as(u32, 0), cursor.row);
    try std.testing.expectEqual(@as(u32, 0), cursor.columns[0]);
    try std.testing.expectEqual(@as(u32, 0), cursor.ticks[0]);

    var frame = Frame{};
    try std.testing.expect(!frame.isKeyDown(.Space));
    frame.keys[@backingInt(Key.Space)] = 2;
    try std.testing.expect(frame.isKeyDown(.Space));
    try std.testing.expect(!frame.wasKeyPressed(.Space));
    frame.keys_pressed[@backingInt(Key.Space)] = 1;
    try std.testing.expect(frame.wasKeyPressed(.Space));
    try std.testing.expect(!frame.wasKeyReleased(.Space));
    frame.keys_released[@backingInt(Key.Space)] = 1;
    try std.testing.expect(frame.wasKeyReleased(.Space));

    try std.testing.expect(!frame.isMouseDown(.Right));
    frame.mouse_buttons[@backingInt(MouseButton.Right)] = 1;
    frame.mouse_pressed[@backingInt(MouseButton.Right)] = 1;
    try std.testing.expect(frame.isMouseDown(.Right));
    try std.testing.expect(frame.wasMousePressed(.Right));
    try std.testing.expect(!frame.wasMouseReleased(.Right));
    try std.testing.expect(!frame.isMouseDown(.Left));

    try std.testing.expectEqual(Key.Space, Key.fromGLFW(32));
    try std.testing.expectEqual(Key.Unknown, Key.fromGLFW(-1));
    try std.testing.expectEqual(Key.Unknown, Key.fromGLFW(33));
    try std.testing.expectEqual(Key.Menu, Key.fromGLFW(348));
    try std.testing.expectEqual(@as(usize, 349), key_count);
    try std.testing.expectEqual(@as(usize, 8), mouse_button_count);
    try std.testing.expectEqual(@as(u64, 0), @backingInt(Entity.none));
}
```

- [ ] **Verify:** `zig build test` fails to compile in `root.zig` and `root_test.zig`. That is expected until goal 4.

## 3. Give `World` the gameplay surface and replace `game`

- [ ] **Location:** `fusion-sdk/src/root.zig` — everything from the first line down to, but not including, the `test {` block.
- [ ] **Change:** Add `World.spawn`, `despawn`, `add`, `remove`, `get`, `set`, `log`, and `Row.despawn`. Replace `game(components, update)` with `game(GameSpec)`, whose `start`, `update`, and `stop` are all optional. Callback errors go to `Host.log` instead of `std.debug.print`.
- [ ] **Why:** One options struct lets a game add lifecycle hooks without another signature change. Logging through the host is what puts game errors in the editor Console.
- [ ] **Decision:** `spawn` takes a tuple of typed component values and turns it into one `Host.spawn` plus one `Host.add` per element. The host needs no bundle call, and the ABI stays byte-oriented.
- [ ] **Decision:** `set` fails with `error.ComponentNotFound` rather than adding the component. An immediate write must never change an entity's structure while a query is iterating.
- [ ] **Replace that whole region with:**

````zig
//! Fusion SDK: write gameplay code as a native library the Fusion engine loads.
//!
//! A game is a set of callbacks plus the component types it owns:
//!
//! ```zig
//! const sdk = @import("fusion_sdk");
//!
//! const Movement = struct {
//!     speed: f32 = 1,
//!
//!     pub const schema_meta = sdk.scene_schema.SchemaMeta{
//!         .id = "0f6d3a52-1c1e-4c8e-9a51-2b7f0d6e4a10", // any fixed UUID
//!         .name = "my_game.movement",
//!         .version = 1,
//!         .fields = &.{.{ .name = "speed", .number = 1 }},
//!     };
//! };
//!
//! const module = sdk.game(.{
//!     .components = &.{Movement},
//!     .update = update,
//! });
//! comptime {
//!     sdk.exportGame(&module);
//! }
//!
//! fn update(world: sdk.World, frame: *const sdk.Frame) !void {
//!     var query = try world.query(.{
//!         .read = &.{Movement},
//!         .write = &.{sdk.components.TransformComponent},
//!     });
//!     while (try query.each()) |row| {
//!         const movement = try row.read(Movement);
//!         var transform = try row.read(sdk.components.TransformComponent);
//!         transform.position.x += movement.speed * frame.seconds;
//!         try row.write(sdk.components.TransformComponent, transform);
//!     }
//! }
//! ```
//!
//! Start with `game`, `World`, and `Query`. The other modules describe the
//! host boundary and are rarely needed directly.

const std = @import("std");

/// Component descriptors sent to the host at registration.
pub const descriptor = @import("descriptor.zig");
/// Built-in engine components.
pub const components = @import("components.zig");
/// Editor/serialization schemas derived from `schema_meta`.
pub const schema = @import("schema.zig");
/// Byte encoding used to copy components across the boundary.
pub const wire = @import("wire.zig");
/// Vectors, matrices, and quaternions.
pub const math = @import("math.zig");
/// C ABI shared by the host and the game library.
pub const abi = @import("abi.zig");

/// Keyboard key codes.
pub const Key = @import("key.zig").Key;
/// Mouse button codes.
pub const MouseButton = @import("mouse.zig").MouseButton;
/// Per-tick input passed to `update`.
pub const Frame = abi.Frame;
/// A host entity handle, valid for the current play session only.
pub const Entity = abi.Entity;
pub const Vec3 = math.Vec3;
pub const Quat = math.Quat;

/// Types needed to declare a component's `schema_meta`.
pub const scene_schema = struct {
    pub const SchemaMeta = @import("zimp").scene.SchemaMeta;
};

/// Access to the host's ECS during a callback. Only valid for that callback.
pub const World = struct {
    host: *const abi.Host,

    /// Registers component `T` with the host. `game` calls this for you.
    pub fn register(self: World, comptime T: type) !void {
        const json = try std.json.Stringify.valueAlloc(std.heap.page_allocator, descriptor.describe(T), .{});
        defer std.heap.page_allocator.free(json);

        try check(self.host.register_component(self.host.context, abi.Bytes.from(json)));
    }

    fn resolve(self: World, comptime T: type) !u32 {
        const desc = comptime schema.deriveSchema(T);

        const id = self.host.resolve(self.host.context, &desc.id.uuid.bytes, wire.layout(T), comptime wire.size(T));
        if (id == 0) {
            return error.IncompatibleComponent;
        }
        return id;
    }

    /// Starts a query over every entity that has all `spec` components.
    /// Fails with `error.IncompatibleComponent` if the host's copy of a
    /// component has a different layout.
    pub fn query(self: World, comptime spec: QuerySpec) !Query(spec) {
        const types = spec.read ++ spec.write;
        var q: Query(spec) = .{
            .world = self,
            .cursor = .{ .count = types.len, .ids = @splat(0) },
        };

        inline for (types, 0..) |T, i| {
            q.cursor.ids[i] = try self.resolve(T);
        }
        return q;
    }

    /// Creates an entity carrying `values`, a tuple of component values such
    /// as `.{ TransformComponent{}, Bullet{ .speed = 4 } }`.
    ///
    /// The handle is valid immediately, but the entity only gains its
    /// components, and so only shows up in queries and `get`, after the
    /// current callback returns.
    pub fn spawn(self: World, values: anytype) !Entity {
        var entity: Entity = .none;
        try check(self.host.spawn(self.host.context, &entity));

        inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |name| {
            try self.add(entity, @field(values, name));
        }
        return entity;
    }

    /// Removes `entity` after the current callback returns. Safe to call
    /// while iterating a query, and a no-op if the entity is already gone.
    pub fn despawn(self: World, entity: Entity) !void {
        try check(self.host.despawn(self.host.context, entity));
    }

    /// Adds `value` to `entity`, or overwrites the component if it already
    /// has one, after the current callback returns.
    pub fn add(self: World, entity: Entity, value: anytype) !void {
        const T = @TypeOf(value);
        var bytes: [wire.size(T)]u8 = undefined;
        wire.encode(T, value, &bytes);
        try check(self.host.add(self.host.context, entity, try self.resolve(T), abi.Bytes.from(&bytes)));
    }

    /// Removes component `T` from `entity` after the current callback returns.
    pub fn remove(self: World, entity: Entity, comptime T: type) !void {
        try check(self.host.remove(self.host.context, entity, try self.resolve(T)));
    }

    /// Returns a copy of `entity`'s `T`, or `null` if the entity is gone or
    /// has no `T`.
    pub fn get(self: World, entity: Entity, comptime T: type) !?T {
        var bytes: [wire.size(T)]u8 = undefined;
        const status = self.host.get(self.host.context, entity, try self.resolve(T), &bytes, bytes.len);
        if (status == .not_found) {
            return null;
        }

        try check(status);
        return try wire.decode(T, &bytes);
    }

    /// Overwrites `entity`'s existing component immediately. Fails with
    /// `error.ComponentNotFound` if the entity is gone or lacks the
    /// component; use `add` to attach a new one.
    pub fn set(self: World, entity: Entity, value: anytype) !void {
        const T = @TypeOf(value);
        var bytes: [wire.size(T)]u8 = undefined;
        wire.encode(T, value, &bytes);
        const status = self.host.set(self.host.context, entity, try self.resolve(T), abi.Bytes.from(&bytes));
        if (status == .not_found) {
            return error.ComponentNotFound;
        }
        try check(status);
    }

    /// Writes a formatted line to the host log, which the editor shows in
    /// its Console. Messages longer than `abi.max_log_message` are truncated.
    pub fn log(self: World, level: abi.LogLevel, comptime format: []const u8, args: anytype) void {
        var buffer: [abi.max_log_message]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        writer.print(format, args) catch {};
        self.host.log(self.host.context, level, abi.Bytes.from(writer.buffered()));
    }
};

/// Components a query reads and writes. Entities must have all of them.
pub const QuerySpec = struct {
    /// Readable components.
    read: []const type = &.{},
    /// Readable and writable components.
    write: []const type = &.{},
};

/// An iterator over matching entities. Create one with `World.query`.
pub fn Query(comptime spec: QuerySpec) type {
    const types = spec.read ++ spec.write;
    if (types.len == 0 or types.len > abi.max_query_terms) {
        @compileError(std.fmt.comptimePrint("query needs 1..{d} component types", .{abi.max_query_terms}));
    }

    return struct {
        world: World,
        cursor: abi.Cursor,

        /// Advances to the next matching entity, or returns `null` when done.
        /// The previous `Row` becomes invalid.
        pub fn each(self: *@This()) !?Row {
            var entity: Entity = .none;
            const result = self.world.host.next(self.world.host.context, &self.cursor, &entity);
            if (result == .not_found) {
                return null;
            }

            try check(result);
            return .{ .query = self, .entity = entity };
        }

        fn index(comptime T: type) usize {
            inline for (types, 0..) |Type, i| {
                if (Type == T) return i;
            }
            @compileError("component is not in the query");
        }

        /// One matching entity. Valid until the next `each`.
        pub const Row = struct {
            query: *Query(spec),
            /// Host entity handle.
            entity: Entity,

            /// Returns a copy of component `T`. Changes need `write` to take effect.
            pub fn read(self: Row, comptime T: type) !T {
                var bytes: [wire.size(T)]u8 = undefined;
                const host = self.query.world.host;
                try check(host.read(host.context, &self.query.cursor, comptime index(T), &bytes, bytes.len));

                return wire.decode(T, &bytes);
            }

            /// Stores `value` as this entity's `T`. `T` must be in `spec.write`.
            pub fn write(self: Row, comptime T: type, value: T) !void {
                comptime for (spec.write) |Type| {
                    if (Type == T) break;
                } else @compileError("component is not writable in this query");

                var bytes: [wire.size(T)]u8 = undefined;
                wire.encode(T, value, &bytes);
                const host = self.query.world.host;
                try check(host.write(host.context, &self.query.cursor, comptime index(T), abi.Bytes.from(&bytes)));
            }

            /// Removes this entity after the current callback returns. The
            /// query keeps iterating normally.
            pub fn despawn(self: Row) !void {
                try self.query.world.despawn(self.entity);
            }
        };
    };
}

fn check(status: abi.Status) !void {
    if (status != .ok) {
        return error.HostOperationFailed;
    }
}

/// What a game is made of. Every field is optional.
pub const GameSpec = struct {
    /// Component types the game owns. Built-in components need no entry.
    components: []const type = &.{},
    /// Runs once when a play session begins, after the scene has spawned.
    /// The library stays loaded between sessions, so reset any globals here.
    start: ?fn (World) anyerror!void = null,
    /// Runs every fixed simulation step.
    update: ?fn (World, *const Frame) anyerror!void = null,
    /// Runs once when a play session ends, before its world is destroyed.
    stop: ?fn (World) anyerror!void = null,
};

/// Builds the game table from `spec`. An error returned by a callback is
/// logged to the host and reported as a failure, which ends the play session.
pub fn game(comptime spec: GameSpec) abi.Game {
    const Impl = struct {
        fn register(host: *const abi.Host) callconv(.c) abi.Status {
            const world: World = .{ .host = host };
            inline for (spec.components) |T| world.register(T) catch |err| {
                world.log(.err, "registering {s}: {s}", .{ @typeName(T), @errorName(err) });
                return .failed;
            };
            return .ok;
        }

        fn start(host: *const abi.Host) callconv(.c) abi.Status {
            const world: World = .{ .host = host };
            if (spec.start) |callback| callback(world) catch |err| {
                world.log(.err, "game start: {s}", .{@errorName(err)});
                return .failed;
            };
            return .ok;
        }

        fn tick(host: *const abi.Host, frame: *const Frame) callconv(.c) abi.Status {
            const world: World = .{ .host = host };
            if (spec.update) |callback| callback(world, frame) catch |err| {
                world.log(.err, "game update: {s}", .{@errorName(err)});
                return .failed;
            };
            return .ok;
        }

        fn stop(host: *const abi.Host) callconv(.c) abi.Status {
            const world: World = .{ .host = host };
            if (spec.stop) |callback| callback(world) catch |err| {
                world.log(.err, "game stop: {s}", .{@errorName(err)});
                return .failed;
            };
            return .ok;
        }
    };
    return .{
        .register_components = Impl.register,
        .start = Impl.start,
        .fixed_update = Impl.tick,
        .stop = Impl.stop,
    };
}

/// Exports `module` as the library entry point. Call from a `comptime` block.
pub fn exportGame(comptime module: *const abi.Game) void {
    const Entry = struct {
        fn get() callconv(.c) *const abi.Game {
            return module;
        }
    };
    @export(&Entry.get, .{ .name = abi.entry_symbol });
}
````

- [ ] **In the `test {` block directly below, replace this line:**

```zig
    inline for (.{ descriptor, components, schema, wire, math, abi, @import("key.zig") }) |file| {
```

- [ ] **With:**

```zig
    inline for (.{ descriptor, components, schema, wire, math, abi, @import("key.zig"), @import("mouse.zig") }) |file| {
```

- [ ] **Verify:** Only `root_test.zig` still fails to compile.

## 4. Rewrite the SDK tests around the new host table

- [ ] **Location:** `fusion-sdk/src/root_test.zig` — replace the complete file.
- [ ] **Change:** `MockHost` implements all thirteen host functions and records structural calls. New tests cover `spawn`, point access, `log` truncation, lifecycle forwarding, and an empty `GameSpec`.
- [ ] **Why:** The mock is the only place the SDK's side of each call is checked without a real host.
- [ ] **Replacement:**

```zig
const std = @import("std");
const sdk = @import("root.zig");
const abi = sdk.abi;
const wire = sdk.wire;

const Position = struct {
    x: i32 = 7,
    pub const schema_meta = sdk.scene_schema.SchemaMeta{
        .id = "11111111-1111-4111-8111-111111111111",
        .name = "test.position",
        .version = 1,
        .fields = &.{.{ .name = "x", .number = 1 }},
    };
};

const Velocity = struct {
    x: f32 = 1.5,
    pub const schema_meta = sdk.scene_schema.SchemaMeta{
        .id = "22222222-2222-4222-8222-222222222222",
        .name = "test.velocity",
        .version = 1,
        .fields = &.{.{ .name = "x", .number = 1 }},
    };
};

const MockHost = struct {
    const Op = enum { spawn, despawn, add, remove, set };

    register_status: abi.Status = .ok,
    next_status: abi.Status = .ok,
    read_status: abi.Status = .ok,
    write_status: abi.Status = .ok,
    spawn_status: abi.Status = .ok,
    get_status: abi.Status = .ok,
    set_status: abi.Status = .ok,
    resolve_ids: [2]u32 = .{ 11, 22 },
    resolve_calls: usize = 0,
    register_calls: usize = 0,
    next_calls: usize = 0,
    read_index: u32 = 999,
    write_index: u32 = 999,
    read_bytes: [4]u8 = .{ 7, 0, 0, 0 },
    written_bytes: [4]u8 = undefined,
    registered_name: bool = false,
    seen_layouts: [2]u64 = .{ 0, 0 },
    seen_sizes: [2]u32 = .{ 0, 0 },
    seen_ids: [2][16]u8 = undefined,
    ops: [8]Op = undefined,
    op_entities: [8]abi.Entity = undefined,
    op_ids: [8]u32 = @splat(0),
    op_count: usize = 0,
    log_level: ?abi.LogLevel = null,
    log_text: [64]u8 = undefined,
    log_len: usize = 0,

    fn table(self: *MockHost) abi.Host {
        return .{
            .context = self,
            .register_component = register,
            .resolve = resolve,
            .next = next,
            .read = read,
            .write = write,
            .spawn = spawn,
            .despawn = despawn,
            .add = add,
            .remove = remove,
            .get = get,
            .set = set,
            .log = log,
        };
    }

    fn selfFrom(context: *anyopaque) *MockHost {
        return @ptrCast(@alignCast(context));
    }

    fn record(self: *MockHost, op: Op, entity: abi.Entity, id: u32) void {
        self.ops[self.op_count] = op;
        self.op_entities[self.op_count] = entity;
        self.op_ids[self.op_count] = id;
        self.op_count += 1;
    }

    fn register(context: *anyopaque, bytes: abi.Bytes) callconv(.c) abi.Status {
        const self = selfFrom(context);
        self.register_calls += 1;
        self.registered_name = std.mem.indexOf(u8, bytes.slice(), "test.position") != null;
        return self.register_status;
    }

    fn resolve(context: *anyopaque, id: *const [16]u8, layout: u64, size: u32) callconv(.c) u32 {
        const self = selfFrom(context);
        const index = self.resolve_calls % 2;
        self.resolve_calls += 1;
        self.seen_layouts[index] = layout;
        self.seen_sizes[index] = size;
        self.seen_ids[index] = id.*;
        return self.resolve_ids[index];
    }

    fn next(context: *anyopaque, cursor: *abi.Cursor, entity: *abi.Entity) callconv(.c) abi.Status {
        const self = selfFrom(context);
        self.next_calls += 1;
        if (self.next_status != .ok) return self.next_status;
        if (self.next_calls > 1) return .not_found;
        cursor.row = 1;
        entity.* = @fromBackingInt(42);
        return .ok;
    }

    fn read(context: *anyopaque, _: *const abi.Cursor, index: u32, out: [*]u8, len: usize) callconv(.c) abi.Status {
        const self = selfFrom(context);
        self.read_index = index;
        if (self.read_status != .ok) return self.read_status;
        std.debug.assert(len == self.read_bytes.len);
        @memcpy(out[0..len], &self.read_bytes);
        return .ok;
    }

    fn write(context: *anyopaque, _: *const abi.Cursor, index: u32, bytes: abi.Bytes) callconv(.c) abi.Status {
        const self = selfFrom(context);
        self.write_index = index;
        std.debug.assert(bytes.len == self.written_bytes.len);
        @memcpy(&self.written_bytes, bytes.slice());
        return self.write_status;
    }

    fn spawn(context: *anyopaque, entity: *abi.Entity) callconv(.c) abi.Status {
        const self = selfFrom(context);
        if (self.spawn_status != .ok) return self.spawn_status;
        entity.* = @fromBackingInt(77);
        self.record(.spawn, entity.*, 0);
        return .ok;
    }

    fn despawn(context: *anyopaque, entity: abi.Entity) callconv(.c) abi.Status {
        selfFrom(context).record(.despawn, entity, 0);
        return .ok;
    }

    fn add(context: *anyopaque, entity: abi.Entity, id: u32, bytes: abi.Bytes) callconv(.c) abi.Status {
        const self = selfFrom(context);
        self.record(.add, entity, id);
        std.debug.assert(bytes.len == self.written_bytes.len);
        @memcpy(&self.written_bytes, bytes.slice());
        return .ok;
    }

    fn remove(context: *anyopaque, entity: abi.Entity, id: u32) callconv(.c) abi.Status {
        selfFrom(context).record(.remove, entity, id);
        return .ok;
    }

    fn get(context: *anyopaque, _: abi.Entity, _: u32, out: [*]u8, len: usize) callconv(.c) abi.Status {
        const self = selfFrom(context);
        if (self.get_status != .ok) return self.get_status;
        std.debug.assert(len == self.read_bytes.len);
        @memcpy(out[0..len], &self.read_bytes);
        return .ok;
    }

    fn set(context: *anyopaque, entity: abi.Entity, id: u32, bytes: abi.Bytes) callconv(.c) abi.Status {
        const self = selfFrom(context);
        if (self.set_status != .ok) return self.set_status;
        self.record(.set, entity, id);
        std.debug.assert(bytes.len == self.written_bytes.len);
        @memcpy(&self.written_bytes, bytes.slice());
        return .ok;
    }

    fn log(context: *anyopaque, level: abi.LogLevel, bytes: abi.Bytes) callconv(.c) void {
        const self = selfFrom(context);
        self.log_level = level;
        self.log_len = @min(bytes.len, self.log_text.len);
        @memcpy(self.log_text[0..self.log_len], bytes.slice()[0..self.log_len]);
    }

    fn logged(self: *const MockHost) []const u8 {
        return self.log_text[0..self.log_len];
    }
};

var lifecycle_calls: [2]usize = .{ 0, 0 };

fn start(_: sdk.World) !void {
    lifecycle_calls[0] += 1;
}

fn update(_: sdk.World, frame: *const sdk.Frame) !void {
    if (frame.seconds < 0) return error.BadFrame;
}

fn stop(_: sdk.World) !void {
    lifecycle_calls[1] += 1;
}

const module = sdk.game(.{
    .components = &.{Position},
    .start = start,
    .update = update,
    .stop = stop,
});
comptime {
    sdk.exportGame(&module);
}
extern fn fusion_get_game() callconv(.c) *const abi.Game;

test "World registers a JSON descriptor and reports host failure" {
    const described = comptime sdk.descriptor.describe(Position);
    try std.testing.expectEqual(wire.layout(Position), described.layout);
    try std.testing.expectEqual(@as(i32, 7), (try wire.decode(Position, described.defaults)).x);
    const empty = comptime sdk.descriptor.describe(sdk.components.ActiveCamera);
    try std.testing.expectEqual(@as(usize, 0), empty.defaults.len);
    try std.testing.expectEqual(@as(usize, 0), empty.schema.fields.len);
    var mock = MockHost{};
    const host = mock.table();
    const world = sdk.World{ .host = &host };
    try world.register(Position);
    try std.testing.expectEqual(@as(usize, 1), mock.register_calls);
    try std.testing.expect(mock.registered_name);

    mock.register_status = .failed;
    try std.testing.expectError(error.HostOperationFailed, world.register(Position));
    try std.testing.expectEqual(@as(usize, 2), mock.register_calls);
}

test "query resolves every term and iterates host rows" {
    var mock = MockHost{};
    const host = mock.table();
    const world = sdk.World{ .host = &host };
    var query = try world.query(.{ .read = &.{Position}, .write = &.{Velocity} });
    try std.testing.expectEqual(@as(usize, 2), mock.resolve_calls);
    try std.testing.expectEqual(@as(u32, 2), query.cursor.count);
    try std.testing.expectEqual(@as(u32, 11), query.cursor.ids[0]);
    try std.testing.expectEqual(@as(u32, 22), query.cursor.ids[1]);
    try std.testing.expectEqual(wire.layout(Position), mock.seen_layouts[0]);
    try std.testing.expectEqual(wire.layout(Velocity), mock.seen_layouts[1]);
    try std.testing.expectEqual(@as(u32, @intCast(wire.size(Position))), mock.seen_sizes[0]);
    try std.testing.expectEqual(@as(u32, @intCast(wire.size(Velocity))), mock.seen_sizes[1]);
    try std.testing.expectEqual(sdk.schema.deriveSchema(Position).id.uuid.bytes, mock.seen_ids[0]);
    try std.testing.expectEqual(sdk.schema.deriveSchema(Velocity).id.uuid.bytes, mock.seen_ids[1]);

    const row = (try query.each()).?;
    try std.testing.expectEqual(@as(u64, 42), @backingInt(row.entity));
    try std.testing.expectEqual(@as(i32, 7), (try row.read(Position)).x);
    try std.testing.expectEqual(@as(u32, 0), mock.read_index);
    try row.write(Velocity, .{ .x = 2.5 });
    try std.testing.expectEqual(@as(u32, 1), mock.write_index);
    try std.testing.expectEqual(@as(f32, 2.5), (try wire.decode(Velocity, &mock.written_bytes)).x);

    try row.despawn();
    try std.testing.expectEqual(MockHost.Op.despawn, mock.ops[0]);
    try std.testing.expectEqual(row.entity, mock.op_entities[0]);
    try std.testing.expect((try query.each()) == null);
}

test "query and row propagate host and wire errors" {
    var mock = MockHost{};
    const host = mock.table();
    const world = sdk.World{ .host = &host };

    mock.resolve_ids[0] = 0;
    try std.testing.expectError(error.IncompatibleComponent, world.query(.{ .read = &.{Position} }));
    mock.resolve_ids[0] = 11;
    mock.resolve_calls = 0;

    var query = try world.query(.{ .read = &.{Position}, .write = &.{Velocity} });
    mock.next_status = .failed;
    try std.testing.expectError(error.HostOperationFailed, query.each());
    mock.next_status = .ok;
    mock.next_calls = 0;
    const row = (try query.each()).?;

    mock.read_status = .invalid_argument;
    try std.testing.expectError(error.HostOperationFailed, row.read(Position));
    mock.read_status = .ok;
    mock.write_status = .failed;
    try std.testing.expectError(error.HostOperationFailed, row.write(Velocity, .{ .x = 3 }));
}

test "spawn reserves an entity and queues one add per component" {
    var mock = MockHost{};
    const host = mock.table();
    const world = sdk.World{ .host = &host };

    const entity = try world.spawn(.{ Position{ .x = 3 }, Velocity{ .x = 4.5 } });
    try std.testing.expectEqual(@as(u64, 77), @backingInt(entity));
    try std.testing.expectEqual(@as(usize, 3), mock.op_count);
    try std.testing.expectEqualSlices(MockHost.Op, &.{ .spawn, .add, .add }, mock.ops[0..3]);
    try std.testing.expectEqual(@as(u32, 11), mock.op_ids[1]);
    try std.testing.expectEqual(@as(u32, 22), mock.op_ids[2]);
    try std.testing.expectEqual(entity, mock.op_entities[2]);
    try std.testing.expectEqual(@as(f32, 4.5), (try wire.decode(Velocity, &mock.written_bytes)).x);

    mock.op_count = 0;
    const empty = try world.spawn(.{});
    try std.testing.expectEqual(entity, empty);
    try std.testing.expectEqual(@as(usize, 1), mock.op_count);

    mock.spawn_status = .failed;
    try std.testing.expectError(error.HostOperationFailed, world.spawn(.{Position{}}));
}

test "point access reads, overwrites and removes one entity's components" {
    var mock = MockHost{};
    const host = mock.table();
    const world = sdk.World{ .host = &host };
    const entity: sdk.Entity = @fromBackingInt(9);

    try std.testing.expectEqual(@as(i32, 7), (try world.get(entity, Position)).?.x);
    mock.get_status = .not_found;
    try std.testing.expect((try world.get(entity, Position)) == null);
    mock.get_status = .invalid_argument;
    try std.testing.expectError(error.HostOperationFailed, world.get(entity, Position));

    try world.set(entity, Position{ .x = -2 });
    try std.testing.expectEqual(MockHost.Op.set, mock.ops[0]);
    try std.testing.expectEqual(@as(i32, -2), (try wire.decode(Position, &mock.written_bytes)).x);
    mock.set_status = .not_found;
    try std.testing.expectError(error.ComponentNotFound, world.set(entity, Position{}));

    try world.add(entity, Position{ .x = 5 });
    try world.remove(entity, Position);
    try world.despawn(entity);
    try std.testing.expectEqualSlices(MockHost.Op, &.{ .set, .add, .remove, .despawn }, mock.ops[0..mock.op_count]);
    for (mock.op_entities[0..mock.op_count]) |seen| try std.testing.expectEqual(entity, seen);
}

test "log formats into the host and truncates long messages" {
    var mock = MockHost{};
    const host = mock.table();
    const world = sdk.World{ .host = &host };

    world.log(.warn, "score {d}", .{12});
    try std.testing.expectEqual(abi.LogLevel.warn, mock.log_level.?);
    try std.testing.expectEqualStrings("score 12", mock.logged());

    const long: [abi.max_log_message + 50]u8 = @splat('x');
    world.log(.info, "{s}", .{&long});
    try std.testing.expectEqual(abi.LogLevel.info, mock.log_level.?);
    try std.testing.expectEqual(mock.log_text.len, mock.log_len);
}

test "game table forwards registration, lifecycle and update results" {
    try std.testing.expectEqual(&module, fusion_get_game());
    try std.testing.expectEqual(abi.version, module.version);
    try std.testing.expectEqual(@as(u32, @sizeOf(abi.Game)), module.size);

    var mock = MockHost{};
    const host = mock.table();
    try std.testing.expectEqual(abi.Status.ok, module.register_components(&host));
    try std.testing.expectEqual(@as(usize, 1), mock.register_calls);
    mock.register_status = .failed;
    try std.testing.expectEqual(abi.Status.failed, module.register_components(&host));
    try std.testing.expectEqual(abi.LogLevel.err, mock.log_level.?);
    try std.testing.expect(std.mem.endsWith(u8, mock.logged(), "HostOperationFailed"));

    lifecycle_calls = .{ 0, 0 };
    try std.testing.expectEqual(abi.Status.ok, module.start(&host));
    try std.testing.expectEqual(abi.Status.ok, module.fixed_update(&host, &.{ .seconds = 0.1 }));
    try std.testing.expectEqual(abi.Status.failed, module.fixed_update(&host, &.{ .seconds = -1 }));
    try std.testing.expectEqualStrings("game update: BadFrame", mock.logged());
    try std.testing.expectEqual(abi.Status.ok, module.stop(&host));
    try std.testing.expectEqual([2]usize{ 1, 1 }, lifecycle_calls);
}

test "an empty game spec still produces a complete table" {
    const empty = comptime sdk.game(.{});
    var mock = MockHost{};
    const host = mock.table();
    try std.testing.expectEqual(abi.Status.ok, empty.register_components(&host));
    try std.testing.expectEqual(abi.Status.ok, empty.start(&host));
    try std.testing.expectEqual(abi.Status.ok, empty.fixed_update(&host, &.{}));
    try std.testing.expectEqual(abi.Status.ok, empty.stop(&host));
    try std.testing.expectEqual(@as(usize, 0), mock.register_calls);
}
```

- [ ] **Verify:** `cd fusion-sdk && zig build test --summary all` reports 55 passing tests and prints nothing else. The old `game registration: HostOperationFailed` and `game update: BadFrame` lines on stderr are gone, because those errors now go to the mock's `log`.

---

# Runtime (`fusion-runtime`)

The runtime does not compile between goals 5 and 10. The editor does not compile from goal 10 until goal 20.

## 5. Use the SDK's mouse button type

- [ ] **Location:** `fusion-runtime/src/core/event.zig` — the `MouseButton` declaration near the top.
- [ ] **Delete this:**

```zig
pub const MouseButton = enum(u8) {
    Left = 0,
    Right = 1,
    Middle = 2,
    Button3 = 3,
    Button4 = 4,
    Button5 = 5,
    Button6 = 6,
    Button7 = 7,
};

```

- [ ] **Add this directly above the existing `pub const Key = @import("fusion_sdk").Key;` line:**

```zig
pub const MouseButton = @import("fusion_sdk").MouseButton;
```

- [ ] **Location:** `fusion-runtime/src/core/input.zig` — the `mouse_button_count` constant.
- [ ] **Replace** `pub const mouse_button_count = @backingInt(event.MouseButton.Button7) + 1;` **with:**

```zig
pub const mouse_button_count = @import("fusion_sdk").abi.mouse_button_count;
```

- [ ] **Why:** `Frame.mouse_buttons` and `Input.mouse_button_down` are copied element for element in goal 7. Deriving both lengths from one constant makes a mismatch a compile error.
- [ ] **Verify:** Nothing to run yet; `game_host.zig` no longer matches the ABI.

## 6. Rewrite the host: commands, point access, logging

- [ ] **Location:** `fusion-runtime/src/core/game_host.zig` — replace the complete file.
- [ ] **Change:** The `registering: bool` flag becomes `commands: ?*zcs.CommandBuffer`, with two constructors, `forRegistration` and `forCallback`. `spawn`, `despawn`, `add`, and `remove` queue into that command buffer. `get` and `set` act immediately. `log` forwards to a `.game` log scope. `read` and `write` now share `load` and `store` with `get` and `set`.
- [ ] **Why:** `zcs.CommandBuffer` already does what a structural barrier needs. `spawn` reserves an entity that belongs to no archetype, so no query can see it. `flush` never replays applied commands. A scope that unwinds on error despawns whatever was reserved. Reusing it means no change to zcs and no second command format.
- [ ] **Decision:** Built-in components are queued in their native layout and game components as wire bytes, because that is how each is stored. `add` decodes built-ins before queuing so a malformed value is rejected at the call, not at the flush.
- [ ] **Decision:** `logMessage` does nothing under test. Zig's test runner fails any test that logs an error, and several tests exercise exactly that path.
- [ ] **Replacement:**

```zig
const builtin = @import("builtin");
const std = @import("std");
const zcs = @import("zcs");
const sdk = @import("fusion_sdk");
const abi = sdk.abi;

const DynamicComponent = @import("../scene/dynamic_component.zig");
const ComponentTypeId = @import("zimp").id.types.ComponentTypeId;
const SchemaRegistry = @import("../scene/schema_registry.zig");
const log = @import("log.zig");

const Self = @This();

const game_log = std.log.scoped(.game);
const builtin_types = sdk.components.builtin_types;

world: *zcs.World,
schemas: *SchemaRegistry,
/// Where structural changes wait until the game callback returns. Null while
/// the game is registering components, when nothing else is allowed.
commands: ?*zcs.CommandBuffer,
builtin_ids: [builtin_types.len]u32,

/// A host for `Game.register_components`.
pub fn forRegistration(world: *zcs.World, schemas: *SchemaRegistry) Self {
    return init(world, schemas, null);
}

/// A host for `Game.start`, `Game.fixed_update` and `Game.stop`. The caller
/// flushes `commands` when the callback succeeds and discards it otherwise.
pub fn forCallback(world: *zcs.World, schemas: *SchemaRegistry, commands: *zcs.CommandBuffer) Self {
    return init(world, schemas, commands);
}

fn init(world: *zcs.World, schemas: *SchemaRegistry, commands: ?*zcs.CommandBuffer) Self {
    var self: Self = .{ .world = world, .schemas = schemas, .commands = commands, .builtin_ids = undefined };
    inline for (builtin_types, &self.builtin_ids) |T, *out| {
        out.* = if (world.componentId(T)) |native| @backingInt(native) else 0;
    }
    return self;
}

pub fn api(self: *Self) abi.Host {
    return .{
        .context = self,
        .register_component = register,
        .resolve = resolve,
        .next = next,
        .read = read,
        .write = write,
        .spawn = spawn,
        .despawn = despawn,
        .add = add,
        .remove = remove,
        .get = get,
        .set = set,
        .log = logMessage,
    };
}

fn from(ctx: *anyopaque) *Self {
    return @ptrCast(@alignCast(ctx));
}

fn toEntity(entity: abi.Entity) zcs.EntityID {
    return zcs.EntityID.fromRaw(@backingInt(entity));
}

fn toComponent(id: u32) zcs.ComponentId {
    return @fromBackingInt(id);
}

fn register(ctx: *anyopaque, json: abi.Bytes) callconv(.c) abi.Status {
    const self = from(ctx);
    if (self.commands != null) {
        return .invalid_argument;
    }

    self.schemas.registerDynamic(self.world, json.slice()) catch |err| {
        log.err("game component registration: {s}", .{@errorName(err)});
        return .failed;
    };
    return .ok;
}

fn resolve(ctx: *anyopaque, uuid: *const [16]u8, layout: u64, size: u32) callconv(.c) u32 {
    const self = from(ctx);
    const codec = self.schemas.get(ComponentTypeId.fromBytes(uuid.*)) orelse return 0;
    switch (codec.impl) {
        .dynamic => |d| {
            if (layout != d.parsed.value.layout or size != d.parsed.value.defaults.len) {
                return 0;
            }
            return @backingInt(d.id);
        },
        .static => inline for (builtin_types, self.builtin_ids) |T, native| {
            if (codec.schema.id.eql(comptime sdk.schema.deriveSchema(T).id)) {
                if (layout != sdk.wire.layout(T) or size != sdk.wire.size(T)) {
                    return 0;
                }
                return native;
            }
        },
    }
    return 0;
}

fn validId(self: *Self, id: u32) bool {
    return id > 0 and id <= self.world.registry.count();
}

fn findDynamic(self: *Self, id: u32) ?*DynamicComponent {
    for (self.schemas.dynamic.items) |d| {
        if (id == @backingInt(d.id)) return d;
    }
    return null;
}

/// Marks a term that is a tag: it lives in the archetype mask but has no data column.
const no_column = std.math.maxInt(u32);

fn next(ctx: *anyopaque, cursor: *abi.Cursor, entity: *abi.Entity) callconv(.c) abi.Status {
    const self = from(ctx);
    if (self.commands == null or cursor.count == 0 or cursor.count > abi.max_query_terms) return .invalid_argument;
    const ids = cursor.ids[0..cursor.count];
    while (cursor.archetype < self.world.archetypes.items.len) : ({
        cursor.archetype += 1;
        cursor.chunk = 0;
        cursor.row = 0;
    }) {
        const arch = self.world.archetypes.items[cursor.archetype];
        if (cursor.chunk == 0 and cursor.row == 0) {
            for (ids) |id| {
                if (!self.validId(id)) {
                    return .invalid_argument;
                }
            }

            const matches = for (ids) |id| {
                if (!arch.has(toComponent(id))) {
                    break false;
                }
            } else true;

            if (!matches) {
                continue;
            }

            for (ids, cursor.columns[0..ids.len], cursor.ticks[0..ids.len]) |id, *column, *tick| {
                column.* = no_column;
                for (arch.columns.items, 0..) |c, i| {
                    if (c.id == toComponent(id)) {
                        column.* = @intCast(i);
                    }
                }
                tick.* = @intCast(arch.tickIndex(toComponent(id)).?);
            }
        }
        while (cursor.chunk < arch.chunks.items.len) : ({
            cursor.chunk += 1;
            cursor.row = 0;
        }) {
            const entities = zcs.Archetype.entityColumn(arch.chunks.items[cursor.chunk]);
            if (cursor.row < entities.len) {
                entity.* = @fromBackingInt(entities[cursor.row].toRaw());
                cursor.row += 1;
                return .ok;
            }
        }
    }
    return .not_found;
}

const Cell = struct { id: u32, bytes: []u8, arch: *zcs.Archetype, chunk: u32, tick: usize };

fn current(self: *Self, cursor: *const abi.Cursor, term: u32) ?Cell {
    if (self.commands == null or cursor.count > abi.max_query_terms or term >= cursor.count or cursor.row == 0) {
        return null;
    }

    if (cursor.archetype >= self.world.archetypes.items.len) {
        return null;
    }

    const arch = self.world.archetypes.items[cursor.archetype];
    if (cursor.chunk >= arch.chunks.items.len) {
        return null;
    }

    const chunk = arch.chunks.items[cursor.chunk];
    const row = cursor.row - 1;
    if (row >= chunk.count) return null;
    // The cursor is game-owned, so check its cached slots still name this term.
    const id = cursor.ids[term];
    const tick = cursor.ticks[term];
    if (tick >= arch.change_ids.items.len or @backingInt(arch.change_ids.items[tick]) != id) return null;
    const column = cursor.columns[term];
    const bytes: []u8 = if (column == no_column) &.{} else blk: {
        if (column >= arch.columns.items.len or @backingInt(arch.columns.items[column].id) != id) return null;
        break :blk zcs.Archetype.cell(chunk, @intCast(row), arch.columns.items[column]);
    };
    return .{ .id = id, .bytes = bytes, .arch = arch, .chunk = cursor.chunk, .tick = tick };
}

/// Copies a stored component out to `out` in wire format.
fn load(self: *Self, id: u32, stored: []const u8, out: []u8) abi.Status {
    inline for (builtin_types, self.builtin_ids) |T, native| {
        if (id == native) {
            if (out.len != sdk.wire.size(T)) return .incompatible;
            if (comptime @sizeOf(T) != 0) {
                sdk.wire.encode(T, @as(*const T, @ptrCast(@alignCast(stored.ptr))).*, out);
            }
            return .ok;
        }
    }
    if (self.findDynamic(id) == null) return .not_found;
    if (out.len != stored.len) return .incompatible;
    @memcpy(out, stored);
    return .ok;
}

/// Overwrites a stored component in place from wire format, so it never changes structure.
fn store(self: *Self, id: u32, stored: []u8, value: []const u8) abi.Status {
    inline for (builtin_types, self.builtin_ids) |T, native| {
        if (id == native) {
            const decoded = sdk.wire.decode(T, value) catch return .invalid_argument;
            if (comptime @sizeOf(T) != 0) @as(*T, @ptrCast(@alignCast(stored.ptr))).* = decoded;
            return .ok;
        }
    }
    const d = self.findDynamic(id) orelse return .not_found;
    d.validateBytes(value) catch return .invalid_argument;
    @memcpy(stored, value);
    return .ok;
}

fn read(ctx: *anyopaque, cursor: *const abi.Cursor, term: u32, ptr: [*]u8, len: usize) callconv(.c) abi.Status {
    const self = from(ctx);
    if (len > abi.max_component_size) return .invalid_argument;
    const cell = self.current(cursor, term) orelse return .invalid_argument;
    return self.load(cell.id, cell.bytes, ptr[0..len]);
}

fn write(ctx: *anyopaque, cursor: *const abi.Cursor, term: u32, value: abi.Bytes) callconv(.c) abi.Status {
    const self = from(ctx);
    if (value.len > abi.max_component_size) return .invalid_argument;
    const cell = self.current(cursor, term) orelse return .invalid_argument;
    const status = self.store(cell.id, cell.bytes, value.slice());
    if (status == .ok) self.world.stampAt(cell.arch, cell.chunk, cell.tick);
    return status;
}

fn spawn(ctx: *anyopaque, entity: *abi.Entity) callconv(.c) abi.Status {
    const commands = from(ctx).commands orelse return .invalid_argument;
    const spawned = commands.spawn() catch return .failed;
    entity.* = @fromBackingInt(spawned.toRaw());
    return .ok;
}

fn despawn(ctx: *anyopaque, entity: abi.Entity) callconv(.c) abi.Status {
    const commands = from(ctx).commands orelse return .invalid_argument;
    commands.despawn(toEntity(entity)) catch return .failed;
    return .ok;
}

fn add(ctx: *anyopaque, entity: abi.Entity, id: u32, value: abi.Bytes) callconv(.c) abi.Status {
    const self = from(ctx);
    const commands = self.commands orelse return .invalid_argument;
    if (value.len > abi.max_component_size or !self.validId(id)) return .invalid_argument;

    // Built-ins are stored in their native layout, game components as wire bytes.
    inline for (builtin_types, self.builtin_ids) |T, native| {
        if (id == native) {
            const decoded = sdk.wire.decode(T, value.slice()) catch return .invalid_argument;
            commands.add(toEntity(entity), toComponent(id), std.mem.asBytes(&decoded)) catch return .failed;
            return .ok;
        }
    }
    const d = self.findDynamic(id) orelse return .not_found;
    d.validateBytes(value.slice()) catch return .invalid_argument;
    commands.add(toEntity(entity), toComponent(id), value.slice()) catch return .failed;
    return .ok;
}

fn remove(ctx: *anyopaque, entity: abi.Entity, id: u32) callconv(.c) abi.Status {
    const self = from(ctx);
    const commands = self.commands orelse return .invalid_argument;
    if (!self.validId(id)) return .invalid_argument;
    commands.remove(toEntity(entity), toComponent(id)) catch return .failed;
    return .ok;
}

fn get(ctx: *anyopaque, entity: abi.Entity, id: u32, ptr: [*]u8, len: usize) callconv(.c) abi.Status {
    const self = from(ctx);
    if (self.commands == null or len > abi.max_component_size or !self.validId(id)) return .invalid_argument;
    const stored = self.world.get(toEntity(entity), toComponent(id)) orelse return .not_found;
    return self.load(id, stored, ptr[0..len]);
}

fn set(ctx: *anyopaque, entity: abi.Entity, id: u32, value: abi.Bytes) callconv(.c) abi.Status {
    const self = from(ctx);
    if (self.commands == null or value.len > abi.max_component_size or !self.validId(id)) return .invalid_argument;
    const target = toEntity(entity);
    const stored = self.world.get(target, toComponent(id)) orelse return .not_found;
    const status = self.store(id, stored, value.slice());
    if (status == .ok) {
        const location = self.world.locations.items[target.index];
        self.world.stamp(location.archetype.?, location.chunk_idx, toComponent(id));
    }
    return status;
}

fn logMessage(_: *anyopaque, level: abi.LogLevel, message: abi.Bytes) callconv(.c) void {
    // The test runner fails any test that logs an error, and a game reporting
    // one is exactly what several tests exercise.
    if (comptime builtin.is_test) return;

    const text = message.slice()[0..@min(message.len, abi.max_log_message)];
    switch (level) {
        .err => game_log.err("{s}", .{text}),
        .warn => game_log.warn("{s}", .{text}),
        .debug => game_log.debug("{s}", .{text}),
        .info, _ => game_log.info("{s}", .{text}),
    }
}

const TestTag = struct {
    value: u32 = 0,

    pub const schema_meta = sdk.scene_schema.SchemaMeta{
        .id = "5d0e3c11-7a44-4f0a-9d53-2f1c6a8b9e40",
        .name = "test.host.tag",
        .version = 1,
        .fields = &.{.{ .name = "value", .number = 1 }},
    };
};

const TestHost = struct {
    schemas: SchemaRegistry,
    world: zcs.World,
    commands: zcs.CommandBuffer,

    /// Initialized in place: the command buffer points at `world`.
    fn init(self: *TestHost) !void {
        self.schemas = SchemaRegistry.init(std.testing.allocator);
        errdefer self.schemas.deinit();
        self.world = zcs.World.init(std.testing.allocator);
        errdefer self.world.deinit();
        try @import("../ecs/world.zig").registerEngineComponents(&self.world, &self.schemas);
        self.commands = zcs.CommandBuffer.init(&self.world);
    }

    fn deinit(self: *TestHost) void {
        self.commands.deinit();
        self.world.deinit();
        self.schemas.deinit();
    }

    fn registerGameComponent(self: *TestHost, comptime T: type) !u32 {
        var host = forRegistration(&self.world, &self.schemas);
        const table = host.api();
        const json = try std.json.Stringify.valueAlloc(std.testing.allocator, sdk.descriptor.describe(T), .{});
        defer std.testing.allocator.free(json);
        try std.testing.expectEqual(abi.Status.ok, table.register_component(&host, abi.Bytes.from(json)));
        const schema = comptime sdk.schema.deriveSchema(T);
        return table.resolve(&host, &schema.id.uuid.bytes, sdk.wire.layout(T), comptime sdk.wire.size(T));
    }
};

fn transformId(host: *Self) u32 {
    const T = sdk.components.TransformComponent;
    const schema = comptime sdk.schema.deriveSchema(T);
    return host.api().resolve(host, &schema.id.uuid.bytes, sdk.wire.layout(T), comptime sdk.wire.size(T));
}

test "host validates layouts and sizes and writes only the queried row" {
    var fixture: TestHost = undefined;
    try fixture.init();
    defer fixture.deinit();
    const world = &fixture.world;
    var host = forCallback(world, &fixture.schemas, &fixture.commands);
    const table = host.api();
    const T = sdk.components.TransformComponent;
    const schema = comptime sdk.schema.deriveSchema(T);
    const id = transformId(&host);
    try std.testing.expect(id != 0);
    try std.testing.expectEqual(@as(u32, 0), table.resolve(&host, &schema.id.uuid.bytes, sdk.wire.layout(T) ^ 1, comptime sdk.wire.size(T)));
    const entity = try world.spawnWith(.{T{}});
    _ = try world.spawn();
    var bytes: [sdk.wire.size(T)]u8 = undefined;
    sdk.wire.encode(T, .{ .position = sdk.Vec3.new(1, 2, 3) }, &bytes);
    var cursor: abi.Cursor = .{ .count = 1, .ids = @splat(0) };
    cursor.ids[0] = id;
    try std.testing.expectEqual(abi.Status.invalid_argument, table.write(&host, &cursor, 0, abi.Bytes.from(&bytes)));
    var found: abi.Entity = .none;
    try std.testing.expectEqual(abi.Status.ok, table.next(&host, &cursor, &found));
    try std.testing.expectEqual(entity.toRaw(), @backingInt(found));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.write(&host, &cursor, 0, abi.Bytes.from(bytes[0..1])));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.write(&host, &cursor, 1, abi.Bytes.from(&bytes)));
    try std.testing.expectEqual(abi.Status.ok, table.write(&host, &cursor, 0, abi.Bytes.from(&bytes)));
    try std.testing.expectEqual(@as(f32, 2), world.getComponent(entity, T).?.position.y);
    try std.testing.expectEqual(abi.Status.incompatible, table.read(&host, &cursor, 0, &bytes, 1));
    try std.testing.expectEqual(abi.Status.not_found, table.next(&host, &cursor, &found));
}

test "a registering host only accepts component registration" {
    var fixture: TestHost = undefined;
    try fixture.init();
    defer fixture.deinit();
    var host = forRegistration(&fixture.world, &fixture.schemas);
    const table = host.api();

    var entity: abi.Entity = .none;
    var cursor: abi.Cursor = .{ .count = 1, .ids = @splat(1) };
    var bytes: [4]u8 = undefined;
    try std.testing.expectEqual(abi.Status.invalid_argument, table.spawn(&host, &entity));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.despawn(&host, entity));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.add(&host, entity, 1, abi.Bytes.from(&bytes)));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.remove(&host, entity, 1));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.get(&host, entity, 1, &bytes, bytes.len));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.set(&host, entity, 1, abi.Bytes.from(&bytes)));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.next(&host, &cursor, &entity));

    var callback_host = forCallback(&fixture.world, &fixture.schemas, &fixture.commands);
    try std.testing.expectEqual(abi.Status.invalid_argument, callback_host.api().register_component(&callback_host, abi.Bytes.from("{}")));
}

test "structural commands wait for the flush and apply in order" {
    var fixture: TestHost = undefined;
    try fixture.init();
    defer fixture.deinit();
    const world = &fixture.world;
    const tag_id = try fixture.registerGameComponent(TestTag);
    try std.testing.expect(tag_id != 0);

    var host = forCallback(world, &fixture.schemas, &fixture.commands);
    const table = host.api();
    const T = sdk.components.TransformComponent;
    const transform_id = transformId(&host);

    var transform_bytes: [sdk.wire.size(T)]u8 = undefined;
    sdk.wire.encode(T, .{ .position = sdk.Vec3.new(4, 5, 6) }, &transform_bytes);
    var tag_bytes: [sdk.wire.size(TestTag)]u8 = undefined;
    sdk.wire.encode(TestTag, .{ .value = 9 }, &tag_bytes);

    var spawned: abi.Entity = .none;
    try std.testing.expectEqual(abi.Status.ok, table.spawn(&host, &spawned));
    try std.testing.expect(spawned != .none);
    try std.testing.expectEqual(abi.Status.ok, table.add(&host, spawned, transform_id, abi.Bytes.from(&transform_bytes)));
    try std.testing.expectEqual(abi.Status.ok, table.add(&host, spawned, tag_id, abi.Bytes.from(&tag_bytes)));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.add(&host, spawned, transform_id, abi.Bytes.from(transform_bytes[0..3])));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.add(&host, spawned, tag_id, abi.Bytes.from(tag_bytes[0..1])));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.add(&host, spawned, 0, abi.Bytes.from(&tag_bytes)));

    // Nothing is attached until the callback's commands are flushed.
    const entity = zcs.EntityID.fromRaw(@backingInt(spawned));
    try std.testing.expect(world.isAlive(entity));
    try std.testing.expect(!world.hasComponent(entity, T));
    var out: [sdk.wire.size(T)]u8 = undefined;
    try std.testing.expectEqual(abi.Status.not_found, table.get(&host, spawned, transform_id, &out, out.len));

    try fixture.commands.flush();
    try std.testing.expectEqual(@as(f32, 5), world.getComponent(entity, T).?.position.y);
    try std.testing.expectEqual(abi.Status.ok, table.get(&host, spawned, tag_id, &tag_bytes, tag_bytes.len));
    try std.testing.expectEqual(@as(u32, 9), (try sdk.wire.decode(TestTag, &tag_bytes)).value);

    try std.testing.expectEqual(abi.Status.ok, table.remove(&host, spawned, tag_id));
    try fixture.commands.flush();
    try std.testing.expect(world.isAlive(entity));
    try std.testing.expectEqual(abi.Status.not_found, table.get(&host, spawned, tag_id, &tag_bytes, tag_bytes.len));

    try std.testing.expectEqual(abi.Status.ok, table.despawn(&host, spawned));
    try std.testing.expect(world.isAlive(entity));
    try fixture.commands.flush();
    try std.testing.expect(!world.isAlive(entity));
    try std.testing.expectEqual(abi.Status.not_found, table.get(&host, spawned, transform_id, &out, out.len));
}

test "discarding the commands removes entities a failed callback spawned" {
    var fixture: TestHost = undefined;
    try fixture.init();
    defer fixture.deinit();
    var host = forCallback(&fixture.world, &fixture.schemas, &fixture.commands);
    const table = host.api();

    var spawned: abi.Entity = .none;
    try std.testing.expectEqual(abi.Status.ok, table.spawn(&host, &spawned));
    const entity = zcs.EntityID.fromRaw(@backingInt(spawned));
    try std.testing.expect(fixture.world.isAlive(entity));
    fixture.commands.discard();
    try std.testing.expect(!fixture.world.isAlive(entity));
}

test "point access reads and overwrites one entity without changing structure" {
    var fixture: TestHost = undefined;
    try fixture.init();
    defer fixture.deinit();
    const world = &fixture.world;
    var host = forCallback(world, &fixture.schemas, &fixture.commands);
    const table = host.api();
    const T = sdk.components.TransformComponent;
    const id = transformId(&host);

    const entity = try world.spawnWith(.{T{ .position = sdk.Vec3.new(1, 0, 0) }});
    const bare = try world.spawn();
    const handle: abi.Entity = @fromBackingInt(entity.toRaw());
    const bare_handle: abi.Entity = @fromBackingInt(bare.toRaw());

    var bytes: [sdk.wire.size(T)]u8 = undefined;
    try std.testing.expectEqual(abi.Status.ok, table.get(&host, handle, id, &bytes, bytes.len));
    try std.testing.expectEqual(@as(f32, 1), (try sdk.wire.decode(T, &bytes)).position.x);
    try std.testing.expectEqual(abi.Status.incompatible, table.get(&host, handle, id, &bytes, 1));
    try std.testing.expectEqual(abi.Status.not_found, table.get(&host, bare_handle, id, &bytes, bytes.len));
    try std.testing.expectEqual(abi.Status.invalid_argument, table.get(&host, handle, 0, &bytes, bytes.len));

    sdk.wire.encode(T, .{ .position = sdk.Vec3.new(8, 0, 0) }, &bytes);
    try std.testing.expectEqual(abi.Status.ok, table.set(&host, handle, id, abi.Bytes.from(&bytes)));
    try std.testing.expectEqual(@as(f32, 8), world.getComponent(entity, T).?.position.x);
    try std.testing.expectEqual(abi.Status.invalid_argument, table.set(&host, handle, id, abi.Bytes.from(bytes[0..2])));
    // `set` never attaches a component; that is `add`'s job.
    try std.testing.expectEqual(abi.Status.not_found, table.set(&host, bare_handle, id, abi.Bytes.from(&bytes)));
    try std.testing.expect(!world.hasComponent(bare, T));

    world.despawn(entity);
    try std.testing.expectEqual(abi.Status.not_found, table.set(&host, handle, id, abi.Bytes.from(&bytes)));
}
```

- [ ] **Verify:** Nothing to run yet; `game_module.zig` still calls `Host.init`.

## 7. Rewrite the game module: full input frame, start and stop

- [ ] **Location:** `fusion-runtime/src/core/game_module.zig` — replace the complete file.
- [ ] **Change:** `frameFor` fills every `Frame` field from the world's `Input`. `fixedUpdate` hands the schedule's command buffer to the host. New `start` and `stop` call the game outside a schedule and flush or discard themselves. `GameLibrary.registerComponents` declares components without binding callbacks; `bind` does both.
- [ ] **Why:** The authoring world needs the game's schemas but must never run its code. A `Binding` resource only in the play world is what keeps `fixedUpdate` a no-op everywhere else.
- [ ] **Why:** `Schedule.run` flushes after each phase and discards on error, so `fixedUpdate` needs no cleanup of its own. `start` and `stop` run outside a schedule and have to do it themselves.
- [ ] **Replacement:**

```zig
const builtin = @import("builtin");
const sdk = @import("fusion_sdk");
const std = @import("std");
const zcs = @import("zcs");

const SchemaRegistry = @import("../scene/schema_registry.zig");
const World = @import("../ecs/world.zig");
const Host = @import("game_host.zig");
const Input = @import("input.zig");

pub const GameModule = sdk.abi.Game;
pub const GetGame = sdk.abi.GetGame;

/// Present as a resource only in a world the game runs in.
pub const Binding = struct {
    game: *const GameModule,
    schemas: *SchemaRegistry,
};

/// Builds the game's view of this fixed step from the world's input and clock.
fn frameFor(world: *zcs.World) sdk.Frame {
    var frame: sdk.Frame = .{ .seconds = world.getResource(zcs.DeltaTime).seconds };
    const input = world.getResourceOrNull(Input) orelse return frame;

    for (&frame.keys, input.key_down) |*out, down| out.* = @intFromBool(down);
    for (&frame.keys_pressed, input.key_pressed) |*out, pressed| out.* = @intFromBool(pressed);
    for (&frame.keys_released, input.key_released) |*out, released| out.* = @intFromBool(released);
    for (&frame.mouse_buttons, input.mouse_button_down) |*out, down| out.* = @intFromBool(down);
    for (&frame.mouse_pressed, input.mouse_button_pressed) |*out, pressed| out.* = @intFromBool(pressed);
    for (&frame.mouse_released, input.mouse_button_released) |*out, released| out.* = @intFromBool(released);
    frame.mouse_position = .{ input.mouse_pos.x, input.mouse_pos.y };
    frame.mouse_delta = .{ input.mouse_delta.x, input.mouse_delta.y };
    frame.mouse_scroll = .{ input.mouse_scroll.x, input.mouse_scroll.y };
    return frame;
}

/// A fixed-update system. The schedule flushes `commands` after it returns
/// and discards them if it fails, which is the game's structural barrier.
pub fn fixedUpdate(world: *zcs.World, commands: *zcs.CommandBuffer) !void {
    const binding = world.getResourceOrNull(Binding) orelse return;
    var host = Host.forCallback(world, binding.schemas, commands);
    const api = host.api();
    const frame = frameFor(world);

    if (binding.game.fixed_update(&api, &frame) != .ok) {
        return error.GameFixedUpdateFailed;
    }
}

/// Calls the game's `start`, then applies what it queued. A no-op for a
/// world the game isn't bound to.
pub fn start(world: *World) !void {
    const binding = world.world.getResourceOrNull(Binding) orelse return;
    var host = Host.forCallback(&world.world, binding.schemas, &world.command_buffer);
    const api = host.api();
    errdefer world.command_buffer.discard();

    if (binding.game.start(&api) != .ok) {
        return error.GameStartFailed;
    }
    try world.command_buffer.flush();
}

/// Calls the game's `stop`, then applies what it queued. A no-op for a
/// world the game isn't bound to.
pub fn stop(world: *World) !void {
    const binding = world.world.getResourceOrNull(Binding) orelse return;
    var host = Host.forCallback(&world.world, binding.schemas, &world.command_buffer);
    const api = host.api();
    errdefer world.command_buffer.discard();

    if (binding.game.stop(&api) != .ok) {
        return error.GameStopFailed;
    }
    try world.command_buffer.flush();
}

pub const GameLibrary = struct {
    const supported = switch (builtin.os.tag) {
        .linux, .macos => true,
        else => false,
    };

    const Handle = if (supported) std.DynLib else struct {};

    handle: Handle,
    game: *const GameModule,

    pub fn open(path: []const u8) !GameLibrary {
        if (!supported) {
            return error.UnsupportedPlatform;
        }

        var handle = try std.DynLib.open(path);
        errdefer handle.close();

        const get_game = handle.lookup(GetGame, sdk.abi.entry_symbol) orelse return error.MissingGameLibraryEntryPoint;
        const game = get_game();

        if (game.version != sdk.abi.version or game.size != @sizeOf(GameModule)) {
            return error.IncompatibleGameLibraryVersion;
        }

        return .{
            .handle = handle,
            .game = game,
        };
    }

    /// Declares the game's components in `world`, so scenes that use them
    /// load and the editor can show them. The game does not run there.
    pub fn registerComponents(self: *const GameLibrary, world: *World) !void {
        var host = Host.forRegistration(&world.world, world.schemas);
        const api = host.api();
        if (self.game.register_components(&api) != .ok) {
            return error.GameRegistrationFailed;
        }
    }

    /// Declares the game's components in `world` and lets `start`,
    /// `fixedUpdate` and `stop` call into the game there.
    pub fn bind(self: *const GameLibrary, world: *World) !void {
        try self.registerComponents(world);
        try world.setResource(Binding, .{ .game = self.game, .schemas = world.schemas });
    }

    pub fn deinit(self: *GameLibrary) void {
        if (comptime supported) {
            self.handle.close();
        }
    }
};

const testing = std.testing;
const TransformComponent = sdk.components.TransformComponent;

const TestCounter = struct {
    count: u32 = 0,

    pub const schema_meta = sdk.scene_schema.SchemaMeta{
        .id = "9b0f6f0e-55a7-4a52-a0c7-3d4d1f7c2e11",
        .name = "test.module.counter",
        .version = 1,
        .fields = &.{.{ .name = "count", .number = 1 }},
    };
};

const TestGame = struct {
    var seen: sdk.Frame = .{};
    var stops: u32 = 0;
    var fail_update = false;

    fn onStart(world: sdk.World) !void {
        _ = try world.spawn(.{ TransformComponent{}, TestCounter{} });
    }

    fn onUpdate(world: sdk.World, frame: *const sdk.Frame) !void {
        seen = frame.*;
        var query = try world.query(.{ .write = &.{TestCounter} });
        while (try query.each()) |row| {
            var counter = try row.read(TestCounter);
            counter.count += 1;
            try row.write(TestCounter, counter);
            if (counter.count == 2) try row.despawn();
        }
        if (fail_update) {
            _ = try world.spawn(.{TransformComponent{}});
            return error.TestUpdateFailed;
        }
    }

    fn onStop(_: sdk.World) !void {
        stops += 1;
    }

    const module = sdk.game(.{
        .components = &.{TestCounter},
        .start = onStart,
        .update = onUpdate,
        .stop = onStop,
    });

    /// Stands in for an opened library; never `deinit` it.
    const library: GameLibrary = .{ .handle = undefined, .game = &module };
};

fn countTransforms(world: *zcs.World) usize {
    var count: usize = 0;
    var query = world.query(.{ .read = &.{TransformComponent} });
    while (query.each()) |_| count += 1;
    return count;
}

test "a bound game starts, updates through the schedule and stops in its world" {
    var schemas = SchemaRegistry.init(testing.allocator);
    defer schemas.deinit();
    var instance: World = undefined;
    try instance.init(testing.allocator, &schemas, .{ .components = &.{} });
    defer instance.deinit();
    const world = &instance.world;
    const schedule: zcs.Schedule.Spec = .{ .update = &.{fixedUpdate} };

    // Unbound worlds ignore every game entry point.
    try start(&instance);
    try zcs.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.5 }, schedule);
    try stop(&instance);
    try testing.expectEqual(@as(usize, 0), countTransforms(world));

    TestGame.stops = 0;
    TestGame.fail_update = false;
    try TestGame.library.bind(&instance);
    try testing.expect(schemas.getByName("test.module.counter") != null);
    try testing.expectError(error.GameRegistrationFailed, TestGame.library.registerComponents(&instance));

    try start(&instance);
    try testing.expectEqual(@as(usize, 1), countTransforms(world));

    var input: Input = .{};
    input.applyEvent(.{ .KeyPressed = .W });
    input.applyEvent(.{ .MousePressed = .Right });
    input.applyEvent(.{ .MouseMove = .{ .x = 10, .y = 20 } });
    input.applyEvent(.{ .MouseMove = .{ .x = 13, .y = 24 } });
    input.applyEvent(.{ .MouseScroll = .{ .x = 0, .y = -2 } });
    try instance.setResource(Input, input);

    try zcs.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.5 }, schedule);
    try testing.expectEqual(@as(f32, 0.5), TestGame.seen.seconds);
    try testing.expect(TestGame.seen.isKeyDown(.W));
    try testing.expect(TestGame.seen.wasKeyPressed(.W));
    try testing.expect(!TestGame.seen.wasKeyReleased(.W));
    try testing.expect(TestGame.seen.isMouseDown(.Right));
    try testing.expect(TestGame.seen.wasMousePressed(.Right));
    try testing.expect(!TestGame.seen.isMouseDown(.Left));
    try testing.expectEqual([2]f32{ 13, 24 }, TestGame.seen.mouse_position);
    try testing.expectEqual([2]f32{ 3, 4 }, TestGame.seen.mouse_delta);
    try testing.expectEqual([2]f32{ 0, -2 }, TestGame.seen.mouse_scroll);
    try testing.expectEqual(@as(usize, 1), countTransforms(world));

    // The second update despawns the counter entity once the system returns.
    try zcs.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.5 }, schedule);
    try testing.expectEqual(@as(usize, 0), countTransforms(world));

    // A failing update leaves nothing behind from that callback.
    TestGame.fail_update = true;
    try testing.expectError(error.GameFixedUpdateFailed, zcs.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.5 }, schedule));
    try testing.expectEqual(@as(usize, 0), countTransforms(world));
    TestGame.fail_update = false;

    try stop(&instance);
    try testing.expectEqual(@as(u32, 1), TestGame.stops);
}
```

- [ ] **Verify:** Nothing to run yet; `core/runtime.zig` is rewritten in goal 10.

## 8. Tolerate unknown components and delete the in-place scene reset

- [ ] **Location:** `fusion-runtime/src/scene/runtime_instance.zig` — `spawnEntity`, `reset`, and one test.
- [ ] **Change:** A scene component with no registered schema is skipped with a warning when an entity spawns. Attaching one directly still fails.
- [ ] **Why:** A project whose game library is not built yet, or that dropped a component in a rebuild, must still open. The document keeps the data either way; only the world omits it.
- [ ] **Replace `spawnEntity` with:**

```zig
pub fn spawnEntity(
    self: *SceneRuntimeInstance,
    context: RuntimeContext,
    entity: zimp.scene.SceneEntity,
) !zcs.EntityID {
    const entity_id = try context.world.spawn();
    try self.scene_to_runtime.put(entity.id, entity_id);
    try self.runtime_to_scene.put(entity_id, entity.id);

    for (entity.components) |component_data| {
        self.addComponent(context, entity_id, component_data) catch |err| switch (err) {
            // The document keeps a component whose schema isn't loaded (its
            // game library is missing or older); the world just omits it.
            error.UnknownComponent => log.warn("entity '{s}' has component {f} with no registered schema; skipping it", .{ entity.name, component_data.type_id }),
            else => return err,
        };
    }
    return entity_id;
}
```

- [ ] **Delete `reset` completely:**

```zig
pub fn reset(self: *SceneRuntimeInstance, world: *zcs.World) void {
    var entities = self.scene_to_runtime.valueIterator();
    while (entities.next()) |entity| {
        if (world.isAlive(entity.*)) {
            world.despawn(entity.*);
        }
    }

    self.scene_to_runtime.clearRetainingCapacity();
    self.runtime_to_scene.clearRetainingCapacity();
}

```

- [ ] **Why:** This is the function that left gameplay-created entities alive after Stop. Nothing calls it once Stop destroys the play world.
- [ ] **Replace the test named `"SceneRuntimeInstance reports an unregistered component type"` with:**

```zig
test "SceneRuntimeInstance spawns an entity without its unregistered components" {
    var components = [_]zimp.scene.SceneComponent{
        .{ .type_id = unknown_component_id, .fields = &.{} },
        .{ .type_id = transform_component_id, .fields = &.{} },
    };
    var entities = [_]zimp.scene.SceneEntity{.{ .id = test_source_id, .name = "source", .components = &components, .prefab = .{} }};
    var scene = testDocument(&entities);
    defer scene.deinit();
    var world = try initTestWorld();
    defer world.deinit();
    var registry = SchemaRegistry.init(testing.allocator);
    defer registry.deinit();
    try registry.register(TransformComponent);
    var instance = TestInstance.init(testing.allocator, test_scene_id);
    defer instance.deinit(&world);

    var assets: AssetManager = undefined;
    const context = testContext(&world, &registry, &assets);
    try instance.spawnEntities(context, &scene);
    const source = try instance.resolve(test_source_id);
    try testing.expect(world.isAlive(source));
    try testing.expect(world.hasComponent(source, TransformComponent));

    // Attaching one directly is still an error the editor can report.
    try testing.expectError(error.UnknownComponent, instance.addComponent(context, source, components[0]));
}
```

- [ ] **Location:** `fusion-runtime/src/scene/loaded_scene.zig` — `reset` and the end of the first test.
- [ ] **Delete `reset` completely:**

```zig
pub fn reset(self: *LoadedScene) !void {
    self.instance.reset(self.context.world);
    try self.instance.spawnEntities(self.context, &self.document);
}

```

- [ ] **Delete these lines from the end of the test `"LoadedScene keeps runtime entities and components synchronized through its mutation operations"`, leaving its closing brace:**

```zig

    try loaded.reset();
    const reset_entity = try loaded.instance.resolve(test_entity_id);
    try testing.expect(world.isAlive(reset_entity));
    try testing.expectEqual(@as(i32, 5), world.getComponent(reset_entity, TestSceneComponent).?.value);
```

- [ ] **Location:** `fusion-runtime/src/ecs/world.zig` — `resetActiveScene` and its test.
- [ ] **Delete this:**

```zig
pub fn resetActiveScene(self: *WorldInstance) !void {
    if (self.active_scene) |*scene| {
        try scene.reset();
    }
}

```

- [ ] **Delete this test:**

```zig

test "resetActiveScene is a no-op without an active scene" {
    var schemas = SchemaRegistry.init(testing.allocator);
    defer schemas.deinit();

    var instance: WorldInstance = undefined;
    try instance.init(testing.allocator, &schemas, empty_game);
    defer instance.deinit();

    try instance.resetActiveScene();
}
```

- [ ] **Location:** `fusion-runtime/src/project/project.zig` — `openGameLibrary`, its import, and its two tests.
- [ ] **Why:** The editor now copies a built library before opening it (goal 14), so nothing should open the build output path directly.
- [ ] **Delete this import:**

```zig
const GameLibrary = @import("../core/game_module.zig").GameLibrary;
```

- [ ] **Delete `openGameLibrary` completely:**

```zig
/// Opens the manifest's `game_library`, resolved against the project root.
/// Null when the project has no game code.
pub fn openGameLibrary(self: *const Project, allocator: std.mem.Allocator, io: std.Io) !?GameLibrary {
    const path = self.manifest.game_library orelse return null;
    const absolute_path = try self.root_dir.realPathFileAlloc(io, path, allocator);
    defer allocator.free(absolute_path);
    return try GameLibrary.open(absolute_path);
}

```

- [ ] **Delete these two tests:**

```zig

test "openGameLibrary returns null when the manifest has no game library" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const project = Project{ .manifest = testManifest(null), .root_dir = tmp.dir };

    try testing.expect(try project.openGameLibrary(testing.allocator, testing.io) == null);
}

test "openGameLibrary looks for the game library under the project root" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    var manifest = testManifest(null);
    manifest.game_library = "zig-out/lib/libgame.so";
    const project = Project{ .manifest = manifest, .root_dir = tmp.dir };

    try testing.expectError(error.FileNotFound, project.openGameLibrary(testing.allocator, testing.io));
}
```

- [ ] **Verify:** `grep -rn "resetActiveScene\|openGameLibrary\|fn reset" fusion-runtime/src/scene fusion-runtime/src/ecs fusion-runtime/src/project` prints nothing.

## 9. Add `Session`: one world plus its schemas

- [ ] **Location:** `fusion-runtime/src/core/session.zig` — new file.
- [ ] **Change:** A heap-allocated pair of `SchemaRegistry` and `WorldInstance`, with `create`, `loadScene`, `startGame`, and `destroy`.
- [ ] **Why:** The authoring world and the play world need the same things, and both must be replaceable as a unit. Heap allocation matters: the world's command buffer and the loaded scene hold pointers into the session, so it cannot be built on the stack and moved.
- [ ] **Why:** Each session owns its registry because `zcs` component ids are local to one world. Sharing a registry across two worlds would only work while both registered components in the same order.
- [ ] **Add this file:**

```zig
//! One ECS world together with the schemas that describe it.
//!
//! The runtime keeps an authoring session for the open scene and, while the
//! game is playing, a second disposable one built from a copy of that scene.
//! Each owns its own component registry, so destroying a session removes
//! every entity and resource in it, however it was created.

const std = @import("std");
const zimp = @import("zimp");

const AssetManager = @import("../assets/asset_manager.zig").AssetManager;
const SchemaRegistry = @import("../scene/schema_registry.zig");
const WorldInstance = @import("../ecs/world.zig");
const game_module = @import("game_module.zig");
const Input = @import("input.zig");
const Game = @import("game.zig");
const Time = @import("time.zig");
const log = @import("log.zig");

const GameLibrary = game_module.GameLibrary;

const Session = @This();

allocator: std.mem.Allocator,
schemas: SchemaRegistry,
world: WorldInstance,
/// Set once the game's `start` succeeded, so `destroy` owes it a `stop`.
game_started: bool = false,

pub const Options = struct {
    /// Declares this game's components in the session's world. The library
    /// must stay open for as long as the session exists.
    library: ?*const GameLibrary = null,
    /// Also lets the game run here: its callbacks are bound to the world.
    simulate: bool = false,
};

/// Heap-allocated because the world and its command buffer point at their
/// own storage.
pub fn create(allocator: std.mem.Allocator, comptime game: Game, options: Options) !*Session {
    const self = try allocator.create(Session);
    errdefer allocator.destroy(self);

    self.* = .{
        .allocator = allocator,
        .schemas = SchemaRegistry.init(allocator),
        .world = undefined,
    };
    errdefer self.schemas.deinit();

    try self.world.init(allocator, &self.schemas, game);
    errdefer self.world.deinit();

    try self.world.setResource(Input, .{});
    try self.world.setResource(Time.SimulationClock, .{});

    if (options.library) |library| {
        if (options.simulate) {
            try library.bind(&self.world);
        } else {
            try library.registerComponents(&self.world);
        }
    }

    return self;
}

/// Spawns `document` into the world. Takes ownership of it, including when
/// this fails.
pub fn loadScene(self: *Session, assets: *AssetManager, document: zimp.scene.SceneDocument) !void {
    try self.world.startScene(self.allocator, assets, document);
}

/// Runs the game's `start` callback. A no-op unless the session simulates.
pub fn startGame(self: *Session) !void {
    try game_module.start(&self.world);
    self.game_started = true;
}

pub fn destroy(self: *Session) void {
    if (self.game_started) {
        game_module.stop(&self.world) catch |err| {
            log.err("game stop failed: {s}", .{@errorName(err)});
        };
    }

    self.world.deinit();
    self.schemas.deinit();

    const allocator = self.allocator;
    allocator.destroy(self);
}

const testing = std.testing;

test "a session registers engine components and owns its resources" {
    const session = try Session.create(testing.allocator, .{ .components = &.{} }, .{});
    defer session.destroy();

    try testing.expect(session.schemas.getByName("fusion.runtime.transform") != null);
    try testing.expect(session.world.world.getResourceOrNull(Input) != null);
    try testing.expect(session.world.world.getResourceOrNull(Time.SimulationClock) != null);
    try testing.expect(session.world.world.getResourceOrNull(game_module.Binding) == null);
    try testing.expect(!session.game_started);

    // Without a bound game, starting is harmless.
    try session.startGame();
}

test "two sessions never share entities or registries" {
    const TransformComponent = @import("../ecs/components.zig").TransformComponent;
    const first = try Session.create(testing.allocator, .{ .components = &.{} }, .{});
    defer first.destroy();
    const second = try Session.create(testing.allocator, .{ .components = &.{} }, .{});
    defer second.destroy();

    const entity = try first.world.world.spawnWith(.{TransformComponent{}});
    try testing.expect(first.world.world.isAlive(entity));
    try testing.expect(!second.world.world.isAlive(entity));
    try testing.expect(&first.schemas != &second.schemas);
}
```

- [ ] **Location:** `fusion-runtime/src/root.zig` — the export list and the `test` block.
- [ ] **Add this directly below `pub const game_module = @import("core/game_module.zig");`:**

```zig
pub const Session = @import("core/session.zig");
```

- [ ] **Add this directly below `_ = @import("core/game_host.zig");` in the `test` block:**

```zig
    _ = @import("core/session.zig");
```

- [ ] **Verify:** Nothing to run yet; goal 10 makes the runtime compile again.

## 10. Split the runtime into an authoring session and a play session

- [ ] **Location:** `fusion-runtime/src/core/runtime.zig` — replace the complete file.
- [ ] **Change:** The `schemas` and `world` fields become `authoring: *Session`, `play: ?*Session`, and `library: ?*const GameLibrary`. New: `activeSession`, `isPlaying`, `setGameLibrary`, `beginPlay`, `endPlay`. `update`, `tickSchedule`, `render`, `input`, and `beginFrame` all follow the active session. `resetActiveScene` is gone.
- [ ] **Why:** Stop now means "destroy the play session". Whatever the game spawned, whatever resources it set, and its simulation clock all go with it, without having to track them.
- [ ] **Why:** `beginPlay` and `setGameLibrary` both build the replacement beside the current session and swap only on success. A failed start or a rejected library leaves what you had.
- [ ] **Decision:** `setGameLibrary` is allowed while playing. It rebuilds only the authoring world; the running session keeps the library it started with. That is what lets the editor install new schemas first and restart second (goal 16).
- [ ] **Decision:** `Runtime.start` still fails with `error.DefaultSceneNotFound` for a project with no default scene. Goal 19 makes `create` always write one.
- [ ] **Replacement:**

```zig
const std = @import("std");
const zcs = @import("zcs");

const AssetManager = @import("../assets/asset_manager.zig").AssetManager;
const DebugStats = @import("../graphics/debug_stats.zig");
const Renderer = @import("../graphics/renderer.zig");
const Project = @import("../project/project.zig");
const GameLibrary = @import("game_module.zig").GameLibrary;
const Session = @import("session.zig");
const Input = @import("input.zig");
const event = @import("event.zig");
const Game = @import("game.zig");
const Time = @import("time.zig");

pub fn Runtime(comptime game: Game) type {
    return struct {
        allocator: std.mem.Allocator,
        frame_cpu_start: f64 = 0,
        project: *const Project,
        /// The open scene as it is authored. Game code never runs here.
        authoring: *Session,
        /// A disposable copy of the scene the game runs in, from `beginPlay`
        /// until `endPlay`.
        play: ?*Session = null,
        /// Supplies game components to both sessions. Owned by the caller.
        library: ?*const GameLibrary = null,
        assets: AssetManager,
        time: Time,
        renderer: Renderer,
        io: std.Io,

        pub fn init(allocator: std.mem.Allocator, io: std.Io, project: *const Project) !*@This() {
            const runtime = try allocator.create(@This());
            errdefer allocator.destroy(runtime);

            runtime.* = .{
                .allocator = allocator,
                .io = io,
                .project = project,
                .authoring = undefined,
                .assets = undefined,
                .renderer = undefined,
                .time = try Time.init(game.simulation),
            };

            runtime.renderer = try Renderer.init(allocator, .opengl);
            errdefer runtime.renderer.deinit();

            runtime.assets = try AssetManager.init(allocator, io, project, &runtime.renderer.device);
            errdefer runtime.assets.deinit();

            try runtime.assets.preloadBuiltins();

            runtime.authoring = try Session.create(allocator, game, .{});
            errdefer runtime.authoring.destroy();

            return runtime;
        }

        pub fn start(self: *@This()) !void {
            const default_scene = try self.project.loadDefaultScene(
                self.allocator,
                self.io,
            );

            try self.authoring.loadScene(&self.assets, default_scene);
            self.resetSimulation();
        }

        /// The session being simulated and rendered: the play session while
        /// playing, the authoring session otherwise.
        pub fn activeSession(self: *@This()) *Session {
            return self.play orelse self.authoring;
        }

        pub fn isPlaying(self: *const @This()) bool {
            return self.play != null;
        }

        /// Rebuilds the authoring session so it knows `library`'s components,
        /// keeping the open scene and its unsaved edits. The current session
        /// is replaced only once the new one is complete.
        ///
        /// `library` must stay open until it is replaced here or the runtime
        /// is destroyed. A play session keeps using the library it started
        /// with, so that one must stay open until the session has ended or
        /// been replaced by `beginPlay`.
        pub fn setGameLibrary(self: *@This(), library: ?*const GameLibrary) !void {
            const next = try Session.create(self.allocator, game, .{ .library = library });
            errdefer next.destroy();

            if (self.authoring.world.activeSceneDocument()) |scene| {
                const document = try scene.document.clone(self.allocator);
                try next.loadScene(&self.assets, document);
            }

            self.authoring.destroy();
            self.authoring = next;
            self.library = library;
        }

        /// Starts the game in a fresh world built from a copy of the
        /// authoring scene. A session that is already playing keeps running
        /// until its replacement has started, and survives if that fails.
        pub fn beginPlay(self: *@This()) !void {
            const scene = self.authoring.world.activeSceneDocument() orelse return error.NoActiveScene;

            const next = try Session.create(self.allocator, game, .{ .library = self.library, .simulate = true });
            errdefer next.destroy();

            const document = try scene.document.clone(self.allocator);
            try next.loadScene(&self.assets, document);
            try next.startGame();

            if (self.play) |previous| {
                previous.destroy();
            }
            self.play = next;
            self.resetSimulation();
        }

        /// Destroys the play session and everything the game created in it.
        pub fn endPlay(self: *@This()) void {
            const session = self.play orelse return;
            self.play = null;
            session.destroy();
            self.resetSimulation();
        }

        fn resetSimulation(self: *@This()) void {
            self.time.reset();
            self.activeSession().world.getResource(Time.SimulationClock).* = .{};
        }

        pub fn setSimulationPaused(self: *@This(), paused: bool) void {
            self.time.setPaused(paused);
        }

        pub fn stepSimulation(self: *@This()) !void {
            try self.time.requestSingleStep();
        }

        pub fn setTimeScale(self: *@This(), scale: f64) !void {
            try self.time.setTimeScale(scale);
        }

        pub fn beginFrame(self: *@This(), now: f64, focused: bool) void {
            self.input().beginFrame();
            self.input().setFocused(focused);
            self.time.beginFrame(now);
            self.frame_cpu_start = now;
        }

        pub fn processEvents(self: *@This(), events: []const event.ZEvent) void {
            for (events) |ev| {
                self.processEvent(ev);
            }
        }

        fn processEvent(self: *@This(), ev: event.ZEvent) void {
            self.input().applyEvent(ev);
        }

        /// Input for the active session.
        pub fn input(self: *@This()) *Input {
            return self.activeSession().world.getResource(Input);
        }

        fn pumpAssets(self: *@This()) !void {
            try self.assets.pump();
        }

        pub fn update(self: *@This()) !void {
            try self.pumpAssets();
            const world = &self.activeSession().world;
            try self.time.advanceFixed(&world.world, &world.command_buffer, game.fixed_update_schedule);
            try self.tickSchedule(game.update_schedule);
        }

        pub fn updateWithSchedule(self: *@This(), comptime schedule: zcs.Schedule.Spec) !void {
            try self.pumpAssets();
            self.time.discardFixed();
            try self.tickSchedule(schedule);
        }

        pub fn tickSchedule(self: *@This(), comptime schedule: zcs.Schedule.Spec) !void {
            const world = &self.activeSession().world;
            if (world.world.getResourceOrNull(zcs.FrameCount)) |frame| {
                frame.value += 1;
            } else {
                try world.setResource(zcs.FrameCount, .{ .value = 1 });
            }
            try zcs.Schedule.run(
                &world.world,
                &world.command_buffer,
                .{ .delta_time = self.time.deltaTime() },
                schedule,
            );
        }

        pub fn render(self: *@This(), target: Renderer.RenderTarget) !void {
            try self.renderer.render(&self.activeSession().world.world, &self.assets, target);
        }

        pub fn completeFrame(self: *@This(), now: f64) void {
            const elapsed_ms: f32 = @floatCast(@max(0, now - self.frame_cpu_start) * 1000);
            self.renderer.recordCpuFrame(self.time.deltaTime(), elapsed_ms);
        }

        pub fn setDebugStatsEnabled(self: *@This(), enabled: bool) void {
            self.renderer.setDebugStatsEnabled(enabled);
        }

        pub fn debugStats(self: *const @This()) ?DebugStats {
            return self.renderer.debugStats();
        }

        pub fn deltaTime(self: *const @This()) f32 {
            return self.time.deltaTime();
        }

        pub fn deinit(self: *@This()) void {
            if (self.play) |session| session.destroy();
            self.assets.deinit();
            self.renderer.deinit();
            self.authoring.destroy();
            self.allocator.destroy(self);
        }
    };
}

const testing = std.testing;
const zimp = @import("zimp");
const sdk = @import("fusion_sdk");
const game_module = @import("game_module.zig");
const TransformComponent = @import("../ecs/components.zig").TransformComponent;

/// The CPU-side runtime services, assembled without preloading GPU builtins
/// so these tests need no window or GL context.
fn TestRig(comptime definition: Game) type {
    return struct {
        tmp: testing.TmpDir,
        project: Project,
        runtime: Runtime(definition),

        /// Initialized in place: the asset manager keeps pointers to the
        /// project and the renderer's device.
        fn init(self: *@This()) !void {
            self.tmp = testing.tmpDir(.{});
            errdefer self.tmp.cleanup();
            try self.tmp.dir.createDirPath(testing.io, ".fusion/cooked");
            var manifest = try zimp.manifest.model.testManifest(testing.allocator, &.{});
            defer manifest.deinit();
            try zimp.manifest.codec.writeToDir(testing.allocator, testing.io, self.tmp.dir, ".fusion/assets.zmanifest", &manifest);
            self.project = .{ .root_dir = self.tmp.dir, .manifest = .{ .project_id = .zero } };

            self.runtime = .{
                .allocator = testing.allocator,
                .io = testing.io,
                .project = &self.project,
                .authoring = undefined,
                .assets = undefined,
                .renderer = undefined,
                .time = try Time.init(definition.simulation),
            };
            self.runtime.renderer = try Renderer.init(testing.allocator, .opengl);
            errdefer self.runtime.renderer.deinit();
            self.runtime.assets = try AssetManager.init(testing.allocator, testing.io, &self.project, &self.runtime.renderer.device);
            errdefer self.runtime.assets.deinit();
            self.runtime.authoring = try Session.create(testing.allocator, definition, .{});
        }

        fn deinit(self: *@This()) void {
            if (self.runtime.play) |session| session.destroy();
            self.runtime.assets.deinit();
            self.runtime.renderer.deinit();
            self.runtime.authoring.destroy();
            self.tmp.cleanup();
        }
    };
}

const TestCounts = struct { fixed: u32 = 0, frames: u32 = 0, fixed_presses: u32 = 0, frame_presses: u32 = 0 };
fn testFixedSystem(world: *zcs.World, _: *zcs.CommandBuffer) !void {
    const counts = world.getResource(TestCounts);
    counts.fixed += 1;
    counts.fixed_presses += @intFromBool(world.getResource(Input).wasKeyPressed(.W));
    try testing.expectEqual(@as(f32, 0.01), world.getResource(zcs.DeltaTime).seconds);
}
fn testFrameSystem(world: *zcs.World, _: *zcs.CommandBuffer) !void {
    const counts = world.getResource(TestCounts);
    counts.frames += 1;
    counts.frame_presses += @intFromBool(world.getResource(Input).wasKeyPressed(.W));
}

test "runtime runs fixed ticks before frame updates and preserves editor schedule overrides" {
    const definition: Game = .{
        .components = &.{},
        .fixed_update_schedule = .{ .update = &.{testFixedSystem} },
        .update_schedule = .{ .update = &.{testFrameSystem} },
        .simulation = .{ .step_seconds = 0.01 },
    };
    var rig: TestRig(definition) = undefined;
    try rig.init();
    defer rig.deinit();
    const runtime = &rig.runtime;

    try runtime.authoring.world.setResource(TestCounts, .{});
    runtime.beginFrame(100, true);
    runtime.processEvents(&.{.{ .KeyPressed = .W }});
    try runtime.update();
    runtime.beginFrame(100.005, true);
    try runtime.update();
    runtime.beginFrame(100.020, true);
    try runtime.update();
    const counts = runtime.authoring.world.getResource(TestCounts);
    try testing.expectEqual(@as(u32, 2), counts.fixed);
    try testing.expectEqual(@as(u32, 3), counts.frames);
    try testing.expectEqual(@as(u32, 1), counts.fixed_presses);
    try testing.expectEqual(@as(u32, 1), counts.frame_presses);
    try testing.expectEqual(@as(u64, 3), runtime.authoring.world.getResource(zcs.FrameCount).value);
    runtime.setSimulationPaused(true);
    runtime.beginFrame(101, true);
    try runtime.update();
    try testing.expectEqual(@as(u32, 2), counts.fixed);
    try runtime.stepSimulation();
    runtime.beginFrame(102, true);
    try runtime.update();
    try testing.expectEqual(@as(u32, 3), counts.fixed);
    runtime.setSimulationPaused(false);
    runtime.beginFrame(103, true);
    try runtime.updateWithSchedule(definition.update_schedule);
    try testing.expectEqual(@as(u32, 3), counts.fixed);
    runtime.beginFrame(103.01, true);
    try runtime.update();
    try testing.expectEqual(@as(u32, 4), counts.fixed);
}

const TestMarker = struct {
    value: u32 = 0,

    pub const schema_meta = sdk.scene_schema.SchemaMeta{
        .id = "c1d2e3f4-0a1b-4c2d-8e3f-4a5b6c7d8e90",
        .name = "test.runtime.marker",
        .version = 1,
        .fields = &.{.{ .name = "value", .number = 1 }},
    };
};

const TestGame = struct {
    var starts: u32 = 0;
    var stops: u32 = 0;
    var fail_start = false;

    fn onStart(world: sdk.World) !void {
        if (fail_start) return error.TestStartFailed;
        starts += 1;
        _ = try world.spawn(.{ TransformComponent{}, TestMarker{} });
    }

    fn onUpdate(world: sdk.World, _: *const sdk.Frame) !void {
        _ = try world.spawn(.{ TransformComponent{}, TestMarker{} });
    }

    fn onStop(_: sdk.World) !void {
        stops += 1;
    }

    const module = sdk.game(.{
        .components = &.{TestMarker},
        .start = onStart,
        .update = onUpdate,
        .stop = onStop,
    });

    /// Stands in for an opened library; never `deinit` it.
    const library: GameLibrary = .{ .handle = undefined, .game = &module };
};

const play_definition: Game = .{
    .components = &.{},
    .fixed_update_schedule = .{ .update = &.{game_module.fixedUpdate} },
    .simulation = .{ .step_seconds = 0.01 },
};

const test_scene_id = zimp.SceneId.parseComptime("0c9d4a55-6b1e-4f3a-9d27-5e8f1a2b3c4d");
const test_entity_id = zimp.SceneEntityId.parseComptime("7e1f2a3b-4c5d-4e6f-8a7b-9c0d1e2f3a4b");
const transform_type_id = zimp.ComponentTypeId.parseComptime(TransformComponent.schema_meta.id);
const marker_type_id = zimp.ComponentTypeId.parseComptime(TestMarker.schema_meta.id);

/// A scene with one entity carrying a transform and the game's marker.
fn testScene() !zimp.scene.SceneDocument {
    var document = try zimp.scene.SceneDocument.init(testing.allocator, test_scene_id, .zero, "Play Test");
    errdefer document.deinit();
    const arena = document.arena.allocator();

    const components = try arena.alloc(zimp.scene.SceneComponent, 2);
    components[0] = .{ .type_id = transform_type_id, .fields = &.{} };
    components[1] = .{ .type_id = marker_type_id, .fields = &.{} };
    document.entities = try arena.alloc(zimp.scene.SceneEntity, 1);
    document.entities[0] = .{ .id = test_entity_id, .name = "entity", .components = components, .prefab = .{} };
    return document;
}

fn countTransforms(session: *Session) usize {
    var count: usize = 0;
    var query = session.world.world.query(.{ .read = &.{TransformComponent} });
    while (query.each()) |_| count += 1;
    return count;
}

test "play runs the game in a disposable copy of the authoring scene" {
    var rig: TestRig(play_definition) = undefined;
    try rig.init();
    defer rig.deinit();
    const runtime = &rig.runtime;
    TestGame.starts = 0;
    TestGame.stops = 0;
    TestGame.fail_start = false;

    try testing.expectError(error.NoActiveScene, runtime.beginPlay());

    // Without the library the marker has no schema, so the world omits it.
    try runtime.authoring.loadScene(&runtime.assets, try testScene());
    try testing.expect(runtime.authoring.schemas.get(marker_type_id) == null);
    try testing.expectEqual(@as(usize, 1), countTransforms(runtime.authoring));

    // Installing the library rebuilds the authoring world around the same scene.
    try runtime.setGameLibrary(&TestGame.library);
    try testing.expect(runtime.authoring.schemas.get(marker_type_id) != null);
    try testing.expectEqual(@as(usize, 1), countTransforms(runtime.authoring));
    try testing.expectEqual(@as(usize, 2), runtime.authoring.world.activeSceneDocument().?.document.entities[0].components.len);
    try testing.expect(!runtime.isPlaying());
    try testing.expectEqual(runtime.authoring, runtime.activeSession());

    try runtime.beginPlay();
    try testing.expect(runtime.isPlaying());
    try testing.expectEqual(runtime.play.?, runtime.activeSession());
    try testing.expectEqual(@as(u32, 1), TestGame.starts);
    try testing.expectEqual(@as(usize, 2), countTransforms(runtime.play.?));

    // Reinstalling a library mid-play rebuilds only the authoring world.
    const playing = runtime.play.?;
    try runtime.setGameLibrary(&TestGame.library);
    try testing.expectEqual(playing, runtime.play.?);
    try testing.expectEqual(@as(usize, 1), countTransforms(runtime.authoring));

    runtime.beginFrame(100, true);
    try runtime.update();
    runtime.beginFrame(100.02, true);
    try runtime.update();
    try testing.expectEqual(@as(usize, 4), countTransforms(runtime.play.?));
    // Nothing the game did reached the authoring world.
    try testing.expectEqual(@as(usize, 1), countTransforms(runtime.authoring));
    try testing.expectEqual(@as(u64, 2), runtime.play.?.world.getResource(Time.SimulationClock).tick);

    // A failed restart leaves the running session alone.
    const running = runtime.play.?;
    TestGame.fail_start = true;
    try testing.expectError(error.GameStartFailed, runtime.beginPlay());
    try testing.expectEqual(running, runtime.play.?);
    try testing.expectEqual(@as(u32, 0), TestGame.stops);
    TestGame.fail_start = false;

    // A successful restart replaces it with a fresh world.
    try runtime.beginPlay();
    try testing.expectEqual(@as(u32, 1), TestGame.stops);
    try testing.expectEqual(@as(usize, 2), countTransforms(runtime.play.?));
    try testing.expectEqual(@as(u64, 0), runtime.play.?.world.getResource(Time.SimulationClock).tick);

    runtime.endPlay();
    try testing.expect(!runtime.isPlaying());
    try testing.expectEqual(@as(u32, 2), TestGame.stops);
    try testing.expectEqual(@as(usize, 1), countTransforms(runtime.authoring));
    runtime.endPlay();
    try testing.expectEqual(@as(u32, 2), TestGame.stops);
}
```

- [ ] **Verify:** `cd fusion-runtime && zig build test --summary all` reports 109 passing tests.

## 11. Let the renderer request meshes that gameplay attached

- [ ] **Location:** `fusion-runtime/src/graphics/renderer.zig` — the top of the `while (iter.each())` loop in `gatherDrawItems`.
- [ ] **Change:** Skip an unset mesh reference. Request a mesh nobody has asked the asset manager for yet.
- [ ] **Why:** Scene loading registers every asset a scene field names. A mesh id the game writes at run time goes through none of that, so before this change it logged "missing" every frame and never drew.
- [ ] **Replace this:**

```zig
        const model = transform.modelMatrix();
        const mesh = assets.get(Mesh, target.mesh) orelse {
            switch (assets.availability(target.mesh)) {
                .pending => {},
                .missing, .failed => {
                    log.err("mesh asset {f} is missing or failed to load", .{target.mesh});
                },
                .loaded => unreachable,
            }
            continue;
        };
```

- [ ] **With:**

```zig
        // An unset mesh reference draws nothing.
        if (target.mesh.isZero()) continue;

        const model = transform.modelMatrix();
        const mesh = assets.get(Mesh, target.mesh) orelse {
            switch (assets.availability(target.mesh)) {
                .pending => {},
                // No scene field asked for this mesh, so gameplay attached
                // it at run time. Request it; it draws once it has loaded.
                .missing => _ = assets.registerId(Mesh, target.mesh) catch |err| {
                    log.err("mesh asset {f} cannot be loaded: {s}", .{ target.mesh, @errorName(err) });
                },
                .failed => log.err("mesh asset {f} failed to load", .{target.mesh}),
                .loaded => unreachable,
            }
            continue;
        };
```

- [ ] **Verify:** `zig build test` still passes. This path needs a GL context, so it is exercised in goal 22.

---

# Sandbox game (`sandbox-game`)

## 12. Port the sandbox and add a spawning example

- [ ] **Location:** `sandbox-game/src/game_components.zig` — replace the complete file.
- [ ] **Change:** Add `ProjectileLauncherComponent`, authored in scenes, and `ProjectileComponent`, runtime-only state.
- [ ] **Why:** Something in the repo has to exercise `spawn`, `despawn`, and key edges against the real library boundary. Goal 13's integration test drives this.
- [ ] **Replacement:**

```zig
const sdk = @import("fusion_sdk");

const scene = sdk.scene_schema;

pub const KeyboardMovementComponent = struct {
    speed: f32 = 2.5,
    sprint_multiplier: f32 = 2.0,

    pub const schema_meta = scene.SchemaMeta{
        .id = "8c1f2a70-3d5e-4b91-8f42-1a6b9c0d3e01",
        .name = "fusion.game.KeyboardMovement",
        .display_name = "Keyboard Movement",
        .version = 1,
        .fields = &.{
            .{ .name = "speed", .number = 1, .display_name = "Speed", .editor = .{ .min = 0 } },
            .{ .name = "sprint_multiplier", .number = 2, .display_name = "Sprint Multiplier", .editor = .{ .min = 1 } },
        },
    };
};

/// Fires a copy of its entity's mesh forward each time Space is pressed.
pub const ProjectileLauncherComponent = struct {
    speed: f32 = 6.0,
    lifetime: f32 = 2.0,
    scale: f32 = 0.25,

    pub const schema_meta = scene.SchemaMeta{
        .id = "8c1f2a70-3d5e-4b91-8f42-1a6b9c0d3e03",
        .name = "fusion.game.ProjectileLauncher",
        .display_name = "Projectile Launcher",
        .version = 1,
        .fields = &.{
            .{ .name = "speed", .number = 1, .display_name = "Speed", .editor = .{ .min = 0 } },
            .{ .name = "lifetime", .number = 2, .display_name = "Lifetime", .editor = .{ .min = 0 } },
            .{ .name = "scale", .number = 3, .display_name = "Scale", .editor = .{ .min = 0.01 } },
        },
    };
};

/// Runtime-only state of a fired projectile. Never authored in a scene.
pub const ProjectileComponent = struct {
    velocity: sdk.Vec3 = sdk.Vec3.zero,
    remaining: f32 = 0,

    pub const schema_meta = scene.SchemaMeta{
        .id = "8c1f2a70-3d5e-4b91-8f42-1a6b9c0d3e04",
        .name = "fusion.game.Projectile",
        .display_name = "Projectile",
        .version = 1,
        .fields = &.{
            .{ .name = "velocity", .number = 1, .display_name = "Velocity" },
            .{ .name = "remaining", .number = 2, .display_name = "Remaining", .editor = .{ .min = 0 } },
        },
    };
};
```

- [ ] **Location:** `sandbox-game/src/game_systems.zig` — everything above `pub fn keyboardMovementSystem`, and one line in a test helper.
- [ ] **Change:** New imports, an `update` that runs each system in order, `launchProjectilesSystem`, and `projectileSystem`. `keyboardMovementSystem` and everything below it stay as they are.
- [ ] **Replace everything above `pub fn keyboardMovementSystem` with:**

```zig
const std = @import("std");

const game_components = @import("game_components.zig");
const fusion = @import("fusion_sdk");

const KeyboardMovementComponent = game_components.KeyboardMovementComponent;
const ProjectileLauncherComponent = game_components.ProjectileLauncherComponent;
const ProjectileComponent = game_components.ProjectileComponent;
const MeshRenderComponent = fusion.components.MeshRenderComponent;
const TransformComponent = fusion.components.TransformComponent;
const Vec3 = fusion.Vec3;

/// The game's single fixed-step entry point: runs each system in order.
pub fn update(world: fusion.World, frame: *const fusion.Frame) !void {
    try keyboardMovementSystem(world, frame);
    try launchProjectilesSystem(world, frame);
    try projectileSystem(world, frame);
}

/// Spawns one projectile per launcher on the step Space goes down.
pub fn launchProjectilesSystem(world: fusion.World, frame: *const fusion.Frame) !void {
    if (!frame.wasKeyPressed(.Space)) {
        return;
    }

    var launchers = try world.query(.{
        .read = &.{ TransformComponent, MeshRenderComponent, ProjectileLauncherComponent },
    });

    while (try launchers.each()) |row| {
        const transform = try row.read(TransformComponent);
        const mesh = try row.read(MeshRenderComponent);
        const launcher = try row.read(ProjectileLauncherComponent);

        _ = try world.spawn(.{
            TransformComponent{
                .position = transform.position,
                .rotation = transform.rotation,
                .scale = transform.scale.scale(launcher.scale),
            },
            MeshRenderComponent{ .mesh = mesh.mesh },
            ProjectileComponent{
                .velocity = transform.forward().scale(launcher.speed),
                .remaining = launcher.lifetime,
            },
        });
    }
}

/// Moves projectiles and removes each one when its lifetime runs out.
pub fn projectileSystem(world: fusion.World, frame: *const fusion.Frame) !void {
    var projectiles = try world.query(.{
        .write = &.{ TransformComponent, ProjectileComponent },
    });

    while (try projectiles.each()) |row| {
        var projectile = try row.read(ProjectileComponent);
        projectile.remaining -= frame.seconds;
        if (projectile.remaining <= 0) {
            try row.despawn();
            continue;
        }
        try row.write(ProjectileComponent, projectile);

        var transform = try row.read(TransformComponent);
        transform.position = transform.position.add(projectile.velocity.scale(frame.seconds));
        try row.write(TransformComponent, transform);
    }
}
```

- [ ] **In `inputWithKeysDown`, replace** `input.keys[@intFromEnum(key)] = 1;` **with:**

```zig
        input.keys[@backingInt(key)] = 1;
```

- [ ] **Why:** `zig fmt` on 0.17 rewrites this builtin; doing it now keeps the formatter quiet in goal 22.
- [ ] **Location:** `sandbox-game/src/game.zig` — replace the complete file.
- [ ] **Replacement:**

```zig
const sdk = @import("fusion_sdk");
const components = @import("game_components.zig");
const systems = @import("game_systems.zig");

pub const module = sdk.game(.{
    .components = &.{
        components.KeyboardMovementComponent,
        components.ProjectileLauncherComponent,
        components.ProjectileComponent,
    },
    .update = systems.update,
});
```

- [ ] **Location:** `sandbox-game/.gitignore` — the `.fusion` block.
- [ ] **Add this line directly below `.fusion/cooked/`:**

```
.fusion/game/
```

- [ ] **Why:** The editor keeps a private copy of each build there (goal 14).
- [ ] **Verify:** `cd sandbox-game && zig build test --summary all` reports 6 passing tests, and `zig build` leaves `zig-out/lib/libsandbox-game.so`.

## 13. Test spawn and despawn through the real library

- [ ] **Location:** `fusion-runtime/tests/game_library.zig` — replace the complete file.
- [ ] **Change:** The existing test calls `start` before the first update. A second test fires a projectile through `Schedule.run`, checks that it appears only after the step, that holding Space does not fire again, and that it despawns when its lifetime ends.
- [ ] **Why:** The mock in goal 4 and the fake library in goal 7 never cross a real dynamic-library boundary. This does, in whatever build modes you pass.
- [ ] **Replacement:**

```zig
const std = @import("std");
const fusion = @import("fusion_runtime");
const testing = std.testing;

const TransformComponent = fusion.components.TransformComponent;
const MeshRenderComponent = fusion.components.MeshRenderComponent;

fn countMeshes(world: *fusion.EcsWorld) usize {
    var count: usize = 0;
    var query = world.query(.{ .read = &.{MeshRenderComponent} });
    while (query.each()) |_| count += 1;
    return count;
}

test "actual sandbox DLL registers, edits, serializes, queries and updates the host world" {
    var library = try fusion.game_module.GameLibrary.open(@import("test_options").library_path);
    defer library.deinit();
    var schemas = fusion.scene_schema.SchemaRegistry.init(testing.allocator);
    defer schemas.deinit();
    var instance: fusion.World = undefined;
    try instance.init(testing.allocator, &schemas, .{ .components = &.{}, .update_schedule = .{} });
    defer instance.deinit();
    try library.bind(&instance);
    const codec = schemas.getByName("fusion.game.KeyboardMovement") orelse return error.MissingGameComponent;
    try testing.expectEqualStrings("Keyboard Movement", codec.schema.display_name);
    try testing.expectEqual(@as(?f32, 0), codec.schema.fields[0].editor.min);
    const world = &instance.world;
    const moving = try world.spawnWith(.{TransformComponent{}});
    const stationary = try world.spawnWith(.{TransformComponent{}});
    try codec.attachDefault(world, moving, testing.allocator);
    try codec.writeField(world, moving, testing.allocator, 1, .{ .f32 = 3 });
    try testing.expectError(error.ValueKindMismatch, codec.writeField(world, moving, testing.allocator, 1, .{ .bool = true }));
    try testing.expectError(error.UnknownFieldNumber, codec.writeField(world, moving, testing.allocator, 99, .{ .f32 = 3 }));
    var document = try codec.readDocument(world, moving, testing.allocator);
    defer document.deinit(testing.allocator);
    try testing.expectEqual(@as(f32, 3), document.fields[0].value.f32);
    try codec.detach(world, moving, testing.allocator);
    try codec.attach(world, moving, testing.allocator, document);
    var input: fusion.Input = .{};
    input.applyEvent(.{ .KeyPressed = .W });
    input.applyEvent(.{ .KeyPressed = .LeftShift });
    try world.setResource(fusion.Input, input);
    try world.setResource(fusion.DeltaTime, .{ .seconds = 0.25 });
    try fusion.game_module.start(&instance);
    try fusion.game_module.fixedUpdate(world, &instance.command_buffer);
    try testing.expectApproxEqAbs(@as(f32, -1.5), world.getComponent(moving, TransformComponent).?.position.z, 0.0001);
    try testing.expectEqual(@as(f32, 0), world.getComponent(stationary, TransformComponent).?.position.z);
    // Inspector edits remain visible to the DLL on the next update.
    try codec.writeField(world, moving, testing.allocator, 1, .{ .f32 = 4 });
    try fusion.game_module.fixedUpdate(world, &instance.command_buffer);
    try testing.expectApproxEqAbs(@as(f32, -3.5), world.getComponent(moving, TransformComponent).?.position.z, 0.0001);
    try testing.expectError(error.GameRegistrationFailed, library.bind(&instance));
}

test "actual sandbox DLL spawns and despawns entities through the command barrier" {
    var library = try fusion.game_module.GameLibrary.open(@import("test_options").library_path);
    defer library.deinit();
    var schemas = fusion.scene_schema.SchemaRegistry.init(testing.allocator);
    defer schemas.deinit();
    var instance: fusion.World = undefined;
    try instance.init(testing.allocator, &schemas, .{ .components = &.{}, .update_schedule = .{} });
    defer instance.deinit();
    try library.bind(&instance);
    const world = &instance.world;
    const schedule: fusion.Schedule.Spec = .{ .update = &.{fusion.game_module.fixedUpdate} };

    const launcher_codec = schemas.getByName("fusion.game.ProjectileLauncher") orelse return error.MissingGameComponent;
    const mesh_id = fusion.AssetId.parseComptime("3f2a77f1-9c44-4b7e-9b1a-2f6c1d8e5a01");
    const launcher = try world.spawnWith(.{ TransformComponent{}, MeshRenderComponent{ .mesh = mesh_id } });
    try launcher_codec.attachDefault(world, launcher, testing.allocator);
    // Lifetime: long enough to survive one 0.25s step, not two.
    try launcher_codec.writeField(world, launcher, testing.allocator, 2, .{ .f32 = 0.3 });

    var input: fusion.Input = .{};
    input.applyEvent(.{ .KeyPressed = .Space });
    try world.setResource(fusion.Input, input);

    // Space went down this step, so one projectile is queued. It gains its
    // components when the step ends and first moves on the following step.
    try fusion.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.25 }, schedule);
    try testing.expectEqual(@as(usize, 2), countMeshes(world));

    var projectile: ?fusion.EntityID = null;
    var meshes = world.query(.{ .read = &.{ MeshRenderComponent, TransformComponent } });
    while (meshes.each()) |row| {
        if (!row.entity().eql(launcher)) projectile = row.entity();
    }
    const spawned = projectile orelse return error.MissingProjectile;
    try testing.expect(world.getComponent(spawned, MeshRenderComponent).?.mesh.eql(mesh_id));
    try testing.expectApproxEqAbs(@as(f32, 0.25), world.getComponent(spawned, TransformComponent).?.scale.x, 0.0001);

    // Holding Space is not a new press, so no second projectile is fired.
    world.getResource(fusion.Input).beginFrame();
    try fusion.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.25 }, schedule);
    try testing.expectEqual(@as(usize, 2), countMeshes(world));
    try testing.expectApproxEqAbs(@as(f32, -1.5), world.getComponent(spawned, TransformComponent).?.position.z, 0.0001);

    // Its lifetime runs out on the next step and it is despawned.
    try fusion.Schedule.run(world, &instance.command_buffer, .{ .delta_time = 0.25 }, schedule);
    try testing.expectEqual(@as(usize, 1), countMeshes(world));
    try testing.expect(!world.isAlive(spawned));
    try testing.expect(world.isAlive(launcher));
}
```

- [ ] **Verify:**

```sh
cd fusion-runtime
zig build test-game -Dgame-library=../sandbox-game/zig-out/lib/libsandbox-game.so --summary all
```

- [ ] Expect 2 passing tests.

---

# Editor (`fusion-editor`)

The editor does not compile until goal 20. Type goals 14–20 straight through.

## 14. Add the console log and show it in the Console panel

- [ ] **Location:** `fusion-editor/src/editor/console_log.zig` — new file.
- [ ] **Change:** A fixed ring of the last 512 log lines, a spin lock, and a `std.Options.logFn` that mirrors every `std.log` call into it.
- [ ] **Why:** A log handler can run on any thread, including asset loaders and the build task, and must not allocate or fail. A fixed ring behind a spin lock meets all three.
- [ ] **Decision:** Zig 0.17 has no `std.Thread.Mutex`, and `std.Io.Mutex` needs an `Io` the log handler does not have. The critical sections are a `memcpy`, so a spin lock is enough.
- [ ] **Add this file:**

```zig
//! The text behind the Console panel: a fixed ring of recent log lines.
//!
//! Everything logged through `std.log` lands here (see `logFn`), from any
//! thread: the editor, the runtime, asset loaders, the game library, and the
//! game build. Nothing allocates, so it is safe to call from a log handler.

const std = @import("std");

const ConsoleLog = @This();

pub const Level = enum { err, warn, info, debug };

pub const max_line_bytes = 200;
pub const capacity = 512;

pub const Line = struct {
    level: Level = .info,
    len: u8 = 0,
    bytes: [max_line_bytes]u8 = undefined,

    pub fn text(self: *const Line) []const u8 {
        return self.bytes[0..self.len];
    }
};

lines: [capacity]Line = @splat(.{}),
/// Index of the oldest line.
start: usize = 0,
count: usize = 0,
error_count: usize = 0,
/// Bumped on every change, so readers can skip work when nothing happened.
revision_number: u64 = 0,
locked: std.atomic.Value(bool) = .init(false),

/// The log every `std.log` call in the process feeds.
pub var global: ConsoleLog = .{};

comptime {
    std.debug.assert(max_line_bytes <= std.math.maxInt(u8));
}

fn lock(self: *ConsoleLog) void {
    while (self.locked.swap(true, .acquire)) std.atomic.spinLoopHint();
}

fn unlock(self: *ConsoleLog) void {
    self.locked.store(false, .release);
}

/// Appends `message`, one entry per line of text. Lines longer than
/// `max_line_bytes` are cut; empty lines are dropped.
pub fn append(self: *ConsoleLog, level: Level, message: []const u8) void {
    self.lock();
    defer self.unlock();

    var parts = std.mem.splitScalar(u8, message, '\n');
    while (parts.next()) |part| {
        const trimmed = std.mem.trimEnd(u8, part, "\r \t");
        if (trimmed.len == 0) continue;
        self.pushLocked(level, trimmed);
    }
}

pub fn print(self: *ConsoleLog, level: Level, comptime format: []const u8, args: anytype) void {
    var buffer: [2048]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    writer.print(format, args) catch {};
    self.append(level, writer.buffered());
}

fn pushLocked(self: *ConsoleLog, level: Level, text: []const u8) void {
    const index = (self.start + self.count) % capacity;
    if (self.count == capacity) {
        if (self.lines[self.start].level == .err) self.error_count -= 1;
        self.start = (self.start + 1) % capacity;
    } else {
        self.count += 1;
    }

    const line = &self.lines[index];
    const len = @min(text.len, max_line_bytes);
    line.level = level;
    line.len = @intCast(len);
    @memcpy(line.bytes[0..len], text[0..len]);
    if (level == .err) self.error_count += 1;
    self.revision_number +%= 1;
}

pub fn clear(self: *ConsoleLog) void {
    self.lock();
    defer self.unlock();
    self.start = 0;
    self.count = 0;
    self.error_count = 0;
    self.revision_number +%= 1;
}

pub fn revision(self: *ConsoleLog) u64 {
    self.lock();
    defer self.unlock();
    return self.revision_number;
}

pub fn errorCount(self: *ConsoleLog) usize {
    self.lock();
    defer self.unlock();
    return self.error_count;
}

/// Copies the newest lines, oldest first, into `out` and returns how many
/// were written.
pub fn snapshot(self: *ConsoleLog, out: []Line) usize {
    self.lock();
    defer self.unlock();

    const n = @min(out.len, self.count);
    const first = self.count - n;
    for (out[0..n], 0..) |*line, i| {
        line.* = self.lines[(self.start + first + i) % capacity];
    }
    return n;
}

/// `std.Options.logFn`: keeps the normal stderr output and mirrors each
/// message into `global`.
pub fn logFn(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    std.log.defaultLog(level, scope, format, args);

    const prefix = if (scope == .default) "" else @tagName(scope) ++ ": ";
    global.print(switch (level) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    }, prefix ++ format, args);
}

const testing = std.testing;

test "append splits lines, drops blanks and counts errors" {
    var log: ConsoleLog = .{};
    log.append(.info, "first\n\nsecond\r\n");
    log.append(.err, "broken");

    var out: [8]Line = undefined;
    const n = log.snapshot(&out);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqualStrings("first", out[0].text());
    try testing.expectEqualStrings("second", out[1].text());
    try testing.expectEqualStrings("broken", out[2].text());
    try testing.expectEqual(Level.err, out[2].level);
    try testing.expectEqual(@as(usize, 1), log.errorCount());
    try testing.expectEqual(@as(u64, 3), log.revision());
}

test "print formats and long lines are cut to the line size" {
    var log: ConsoleLog = .{};
    log.print(.warn, "value {d}", .{42});
    const long: [max_line_bytes + 30]u8 = @splat('x');
    log.append(.info, &long);

    var out: [2]Line = undefined;
    try testing.expectEqual(@as(usize, 2), log.snapshot(&out));
    try testing.expectEqualStrings("value 42", out[0].text());
    try testing.expectEqual(Level.warn, out[0].level);
    try testing.expectEqual(@as(usize, max_line_bytes), out[1].text().len);
}

test "the ring keeps the newest lines and snapshot returns the tail" {
    var log: ConsoleLog = .{};
    log.append(.err, "oldest error");
    for (0..capacity) |i| log.print(.info, "line {d}", .{i});

    try testing.expectEqual(@as(usize, 0), log.errorCount());
    var out: [2]Line = undefined;
    try testing.expectEqual(@as(usize, 2), log.snapshot(&out));
    try testing.expectEqualStrings("line 510", out[0].text());
    try testing.expectEqualStrings("line 511", out[1].text());

    var all: [capacity + 4]Line = undefined;
    try testing.expectEqual(@as(usize, capacity), log.snapshot(&all));
    try testing.expectEqualStrings("line 0", all[0].text());

    log.clear();
    try testing.expectEqual(@as(usize, 0), log.snapshot(&out));
}
```

- [ ] **Location:** `fusion-editor/src/ui/console.zig` — replace the complete file.
- [ ] **Change:** The panel lists the newest 200 lines coloured by level, keeps the newest in view, has a Clear button, and puts the error count in its tab title.
- [ ] **Why:** The Console shares a dock leaf with Assets and is not the front tab by default. The title is what tells you a build failed.
- [ ] **Replacement:**

```zig
const std = @import("std");
const ui = @import("zGUI");

const ConsoleLog = @import("../editor/console_log.zig");
const panel = @import("panel.zig");

pub const panel_id = panel.id("editor.console");
pub const descriptor: panel.Descriptor = .{
    .id = panel_id,
    .title = "Console",
    .min_size = .{ .x = 240, .y = 96 },
};

/// Only the newest lines get nodes; older ones stay in the log's ring.
const max_visible_lines = 200;
const line_height: f32 = 18;

const Console = @This();

log: *ConsoleLog,
root_node: ui.NodeId = ui.invalid_node,
body_node: ui.NodeId = ui.invalid_node,
list_node: ui.NodeId = ui.invalid_node,
clear_button: ui.NodeId = ui.invalid_node,
/// Log revision the list was last built from; null forces a rebuild.
shown_revision: ?u64 = null,
lines: [max_visible_lines]ConsoleLog.Line = undefined,
title_buffer: [40]u8 = undefined,
title_len: usize = 0,

pub fn init(log: *ConsoleLog) Console {
    return .{ .log = log };
}

pub fn mount(self: *Console, state: *ui.Ui, parent: ui.NodeId, _: panel.Services) !void {
    const root_node = try ui.widgets.column(state, parent, .{
        .width = .fill,
        .height = .fill,
        .gap = state.theme.space.sm,
        .padding = .{ .left = state.theme.space.xl, .right = state.theme.space.xl, .top = state.theme.space.lg, .bottom = state.theme.space.lg },
        .background = .shell,
        .border = .stroke_soft,
        .border_edges = .{ .top = 1 },
    });
    errdefer state.destroySubtree(root_node);

    const header = try ui.widgets.row(state, root_node, .{
        .width = .fill,
        .height = .{ .px = state.theme.metrics.compact_control_height },
        .gap = state.theme.space.sm,
    });
    _ = try ui.widgets.text(state, header, "Console", .{
        .width = .{ .px = 72 },
        .height = .fill,
        .padding = .{ .top = state.centeredTextTop(state.theme.metrics.compact_control_height, 16) },
        .size = 16,
    });
    _ = try ui.widgets.spacer(state, header);
    const clear_button = try ui.widgets.themedButton(state, header, "Clear", .{
        .height = .fill,
        .padding = .{ .left = 12, .right = 12, .top = 5, .bottom = 4 },
    });

    const body_node = try ui.widgets.column(state, root_node, .{
        .width = .fill,
        .height = .fill,
        .background = .transparent,
        .overflow_y = .scroll,
    });

    self.root_node = root_node;
    self.body_node = body_node;
    self.clear_button = clear_button;
    self.shown_revision = null;
    try self.refresh(state);
}

pub fn update(self: *Console, state: *ui.Ui, _: panel.Frame) !void {
    if (state.clicked(self.clear_button)) {
        self.log.clear();
    }
    try self.refresh(state);
}

pub fn unmount(self: *Console, state: *ui.Ui) void {
    state.destroySubtree(self.root_node);
    self.root_node = ui.invalid_node;
    self.body_node = ui.invalid_node;
    self.list_node = ui.invalid_node;
    self.clear_button = ui.invalid_node;
}

pub fn root(self: *const Console) ui.NodeId {
    return self.root_node;
}

/// The tab title, which carries the error count so a failed build is
/// noticeable while another tab is in front.
pub fn title(self: *const Console) []const u8 {
    return if (self.title_len == 0) descriptor.title else self.title_buffer[0..self.title_len];
}

fn refresh(self: *Console, state: *ui.Ui) !void {
    const revision = self.log.revision();
    if (self.shown_revision) |shown| {
        if (shown == revision) return;
    }
    self.shown_revision = revision;

    const errors = self.log.errorCount();
    const text: []const u8 = if (errors == 0)
        ""
    else
        std.fmt.bufPrint(&self.title_buffer, "Console ({d} errors)", .{errors}) catch "";
    self.title_len = text.len;

    try self.rebuildList(state);
}

fn rebuildList(self: *Console, state: *ui.Ui) !void {
    if (self.list_node != ui.invalid_node) state.destroySubtree(self.list_node);
    self.list_node = ui.invalid_node;

    const list_node = try ui.widgets.column(state, self.body_node, .{
        .width = .fill,
        .height = .hug,
        .background = .transparent,
    });
    errdefer state.destroySubtree(list_node);

    const count = self.log.snapshot(&self.lines);
    for (self.lines[0..count]) |*line| {
        _ = try ui.widgets.text(state, list_node, line.text(), .{
            .width = .fill,
            .height = .{ .px = line_height },
            .color = switch (line.level) {
                .err => .danger,
                .warn => .warning,
                .info => .text_dim,
                .debug => .text_muted,
            },
            .size = state.theme.font.small,
        });
    }
    self.list_node = list_node;

    // Keep the newest line in view.
    if (state.tree.get(self.body_node)) |body| {
        const visible = if (state.bounds(self.body_node)) |bounds| bounds.h else 0;
        const offset = @max(0, @as(f32, @floatFromInt(count)) * line_height - visible);
        body.scroll_offset.y = offset;
        body.scroll_target_offset.y = offset;
    }
}

test "the console lists log lines and reports errors in its title" {
    var log: ConsoleLog = .{};
    log.append(.info, "building game");

    var state = try ui.Ui.init(std.testing.allocator);
    defer state.deinit();
    var registry = @import("../editor/actions.zig").Registry.init(std.testing.allocator);
    defer registry.deinit();

    var console = Console.init(&log);
    try console.mount(&state, state.rootNode(), .{ .actions = &registry });
    defer console.unmount(&state);

    try std.testing.expectEqualStrings("Console", console.title());

    log.append(.err, "src/game.zig:3:5: error: expected ';'\nsecond line");
    try console.update(&state, .{});
    try std.testing.expectEqualStrings("Console (2 errors)", console.title());

    // Nothing changed, so the list is left alone.
    const list = console.list_node;
    try console.update(&state, .{});
    try std.testing.expectEqual(list, console.list_node);

    log.clear();
    try console.update(&state, .{});
    try std.testing.expectEqualStrings("Console", console.title());
}
```

- [ ] **Location:** `fusion-editor/src/ui/editor_ui.zig` — the imports and the console panel registration.
- [ ] **Add this directly below `const EditorContext = @import("../editor/context.zig");`:**

```zig
const ConsoleLog = @import("../editor/console_log.zig");
```

- [ ] **Replace** `const console_window = try addPanel(&workspace, state, console.descriptor, console.init());` **with:**

```zig
    const console_window = try addPanel(&workspace, state, console.descriptor, console.init(&ConsoleLog.global));
```

- [ ] **Verify:** Nothing to run yet.

## 15. Add `GameCode`: build the game and own the loaded library

- [ ] **Location:** `fusion-editor/src/editor/game_code.zig` — new file.
- [ ] **Change:** `requestBuild` starts `zig build` in the project root on another task. `poll` reports progress, logs the output, and on success copies the artifact to `.fusion/game/<n>-<name>` and opens the copy. `install` and `discard` settle what happens to a new library. `loadExisting` opens a previous build without building.
- [ ] **Why:** Copying before opening solves two problems. The next build overwrites the output path while the old library may still be mapped, and `dlopen` hands back the already-loaded image for a path it has seen.
- [ ] **Decision:** The build runs through `io.concurrent`, not `std.Thread.spawn`. `std.process.run` then gets real cancellation: `cancelBuild` makes it return, and its `defer child.kill` stops the compiler.
- [ ] **Decision:** The command is a bare `zig build`. The project's `build.zig` owns its defaults.
- [ ] **Decision:** `root_path` is `[:0]u8` because `realPathFileAlloc` returns a sentinel-terminated slice. Storing it as `[]u8` frees one byte short and trips the debug allocator.
- [ ] **Add this file:**

```zig
//! Builds the project's game package and owns the loaded game library.
//!
//! A build runs `zig build` in the project root on another task, so the
//! editor keeps drawing. Each finished build is copied to its own file
//! before it is opened: the build output path is overwritten by the next
//! build, and a library that is still mapped must not change underneath us.

const fusion = @import("fusion_runtime");
const std = @import("std");

const log = @import("../utilities/log.zig");

const GameLibrary = fusion.game_module.GameLibrary;

const GameCode = @This();

/// Directory, inside the project's generated directory, for library copies.
const copies_dir_name = "game";

allocator: std.mem.Allocator,
io: std.Io,
project: *const fusion.Project,
/// The library the runtime is using. Heap-allocated so sessions can keep a
/// pointer to it while a newer build is being installed.
library: ?*Loaded = null,
/// The library `poll` handed out, until `install` or `discard` claims it.
pending: ?*Loaded = null,
/// Numbers the library copies of this editor run.
generation: u32 = 0,
job: ?*BuildJob = null,

const Loaded = struct {
    library: GameLibrary,
    /// The copy this library was opened from, relative to the project root.
    copy_path: []u8,
};

const BuildJob = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    /// Absolute project root; the build's working directory.
    root_path: [:0]u8,
    future: std.Io.Future(void) = undefined,
    done: std.atomic.Value(bool) = .init(false),
    result: ?std.process.RunResult = null,
    failure: ?anyerror = null,

    fn run(job: *BuildJob) void {
        job.result = std.process.run(job.allocator, job.io, .{
            .argv = &.{ "zig", "build" },
            .cwd = .{ .path = job.root_path },
        }) catch |err| failed: {
            job.failure = err;
            break :failed null;
        };
        job.done.store(true, .release);
    }

    fn destroy(job: *BuildJob) void {
        if (job.result) |result| {
            job.allocator.free(result.stdout);
            job.allocator.free(result.stderr);
        }
        job.allocator.free(job.root_path);
        job.allocator.destroy(job);
    }
};

pub const Poll = union(enum) {
    /// No build is running and none has finished since the last poll.
    idle,
    building,
    /// The build or the load failed; the reason has been logged.
    failed,
    /// A new library is open. Pass it to `install` or `discard`.
    built: *const GameLibrary,
};

pub fn init(allocator: std.mem.Allocator, io: std.Io, project: *const fusion.Project) GameCode {
    var self: GameCode = .{ .allocator = allocator, .io = io, .project = project };
    self.removeCopies();
    return self;
}

/// Call only after every session that used the library has been destroyed.
pub fn deinit(self: *GameCode) void {
    self.cancelBuild();
    if (self.pending) |loaded| self.unload(loaded);
    if (self.library) |loaded| self.unload(loaded);
    self.* = undefined;
}

/// True when the project declares a game library and has a build script to
/// produce it.
pub fn hasPackage(self: *const GameCode) bool {
    if (self.project.manifest.game_library == null) return false;
    self.project.root_dir.access(self.io, "build.zig", .{}) catch return false;
    return true;
}

pub fn isBuilding(self: *const GameCode) bool {
    return self.job != null;
}

pub fn current(self: *const GameCode) ?*const GameLibrary {
    return if (self.library) |loaded| &loaded.library else null;
}

/// Opens the library a previous build left behind, without building. Returns
/// null, after logging why, if there is none or it cannot be used.
pub fn loadExisting(self: *GameCode) ?*const GameLibrary {
    if (self.project.manifest.game_library == null) return null;

    const loaded = self.loadArtifact() catch |err| {
        switch (err) {
            error.FileNotFound => log.info("game library has not been built yet; press Play to build it", .{}),
            else => log.warn("existing game library cannot be used ({s}); press Play to rebuild it", .{@errorName(err)}),
        }
        return null;
    };
    self.library = loaded;
    return &loaded.library;
}

/// Starts `zig build` in the project root. Poll for the result.
pub fn requestBuild(self: *GameCode) !void {
    if (self.job != null) return error.BuildInProgress;

    const root_path = try self.project.root_dir.realPathFileAlloc(self.io, ".", self.allocator);
    errdefer self.allocator.free(root_path);

    const job = try self.allocator.create(BuildJob);
    errdefer self.allocator.destroy(job);
    job.* = .{ .allocator = self.allocator, .io = self.io, .root_path = root_path };
    job.future = try self.io.concurrent(BuildJob.run, .{job});

    self.job = job;
    log.info("building game: zig build ({s})", .{root_path});
}

/// Stops a running build and throws its result away.
pub fn cancelBuild(self: *GameCode) void {
    const job = self.job orelse return;
    self.job = null;
    job.future.cancel(self.io);
    job.destroy();
}

/// Reports the build's progress. When it has finished, logs its output and,
/// on success, opens the new library next to the current one.
pub fn poll(self: *GameCode) Poll {
    const job = self.job orelse return .idle;
    if (!job.done.load(.acquire)) return .building;

    self.job = null;
    job.future.await(self.io);
    defer job.destroy();

    if (job.failure) |err| {
        log.err("could not run `zig build`: {s}", .{@errorName(err)});
        return .failed;
    }

    const result = job.result.?;
    if (!result.term.success()) {
        log.err("game build failed:\n{s}", .{result.stderr});
        return .failed;
    }
    if (result.stderr.len != 0) log.info("{s}", .{result.stderr});

    const loaded = self.loadArtifact() catch |err| {
        log.err("built game library cannot be loaded: {s}", .{@errorName(err)});
        return .failed;
    };
    self.pending = loaded;
    log.info("game build succeeded", .{});
    return .{ .built = &loaded.library };
}

/// Makes the library returned by `poll` the current one and closes the one
/// it replaces. Call only after no session uses the previous library.
pub fn install(self: *GameCode, library: *const GameLibrary) void {
    const loaded = self.takePending(library);
    if (self.library) |previous| self.unload(previous);
    self.library = loaded;
}

/// Closes a library returned by `poll` that will not be used.
pub fn discard(self: *GameCode, library: *const GameLibrary) void {
    self.unload(self.takePending(library));
}

fn takePending(self: *GameCode, library: *const GameLibrary) *Loaded {
    const loaded = self.pending.?;
    std.debug.assert(&loaded.library == library);
    self.pending = null;
    return loaded;
}

/// Copies the build output to a fresh file and opens that copy.
fn loadArtifact(self: *GameCode) !*Loaded {
    const manifest = &self.project.manifest;
    const artifact = manifest.game_library orelse return error.NoGameLibrary;
    const root = self.project.root_dir;

    const copies_dir = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ manifest.generated_dir, copies_dir_name });
    defer self.allocator.free(copies_dir);
    try root.createDirPath(self.io, copies_dir);

    self.generation += 1;
    const copy_path = try std.fmt.allocPrint(self.allocator, "{s}/{d}-{s}", .{
        copies_dir,
        self.generation,
        std.fs.path.basename(artifact),
    });
    errdefer self.allocator.free(copy_path);

    try root.copyFile(artifact, root, copy_path, self.io, .{});
    errdefer root.deleteFile(self.io, copy_path) catch {};

    const absolute = try root.realPathFileAlloc(self.io, copy_path, self.allocator);
    defer self.allocator.free(absolute);

    const loaded = try self.allocator.create(Loaded);
    errdefer self.allocator.destroy(loaded);
    loaded.* = .{ .library = try GameLibrary.open(absolute), .copy_path = copy_path };
    return loaded;
}

fn unload(self: *GameCode, loaded: *Loaded) void {
    loaded.library.deinit();
    self.project.root_dir.deleteFile(self.io, loaded.copy_path) catch {};
    self.allocator.free(loaded.copy_path);
    self.allocator.destroy(loaded);
}

/// Library copies from an editor run that did not shut down cleanly.
fn removeCopies(self: *GameCode) void {
    const copies_dir = std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.project.manifest.generated_dir, copies_dir_name }) catch return;
    defer self.allocator.free(copies_dir);
    self.project.root_dir.deleteTree(self.io, copies_dir) catch {};
}

const testing = std.testing;

fn testProject(dir: std.Io.Dir, game_library: ?[]const u8) fusion.Project {
    var manifest: fusion.ProjectManifest = .{
        .name = "Test",
        .project_id = .parseComptime("bf5a424f-e93e-4977-9a7a-0c522318dfdc"),
    };
    manifest.game_library = game_library;
    return .{ .manifest = manifest, .root_dir = dir };
}

test "a project needs both a declared library and a build script to count as a package" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();

    const bare = testProject(tmp.dir, null);
    var none = GameCode.init(testing.allocator, testing.io, &bare);
    defer none.deinit();
    try testing.expect(!none.hasPackage());
    try testing.expect(none.loadExisting() == null);
    try testing.expectEqual(Poll.idle, none.poll());

    const declared = testProject(tmp.dir, "zig-out/lib/libgame.so");
    var game = GameCode.init(testing.allocator, testing.io, &declared);
    defer game.deinit();
    try testing.expect(!game.hasPackage());
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "build.zig", .data = "" });
    try testing.expect(game.hasPackage());
    try testing.expect(!game.isBuilding());
    try testing.expect(game.current() == null);
}

test "a missing or unusable library is reported as absent rather than failing" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const project = testProject(tmp.dir, "zig-out/lib/libgame.so");
    var game = GameCode.init(testing.allocator, testing.io, &project);
    defer game.deinit();

    try testing.expect(game.loadExisting() == null);

    try tmp.dir.createDirPath(testing.io, "zig-out/lib");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zig-out/lib/libgame.so", .data = "not a library" });
    try testing.expect(game.loadExisting() == null);
    try testing.expect(game.current() == null);
    // The rejected copy is removed again.
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, ".fusion/game/2-libgame.so", .{}));
}

test "stale library copies are removed when the project is opened" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, ".fusion/game");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = ".fusion/game/7-libgame.so", .data = "stale" });

    const project = testProject(tmp.dir, "zig-out/lib/libgame.so");
    var game = GameCode.init(testing.allocator, testing.io, &project);
    defer game.deinit();
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, ".fusion/game/7-libgame.so", .{}));
}
```

- [ ] **Verify:** Nothing to run yet.

## 16. Replace the playback state

- [ ] **Location:** `fusion-editor/src/state/play_state.zig` — replace the complete file.
- [ ] **Change:** The `scene_camera` field is gone. `init` takes the ECS world directly. New `CameraState`, `spawnCamera`, and `cameraState` let an editor camera be recreated in another world with the same view.
- [ ] **Why:** The authoring world now always renders through the editor camera, so it no longer has to remember the scene's. The play world gets its own pair of cameras in goal 17.
- [ ] **Replacement:**

```zig
const fusion = @import("fusion_runtime");

const components = @import("../editor_components.zig");

const EditorPlayback = @This();

play_state: PlayState = .Stop,
/// The fly camera in the authoring world.
editor_camera: fusion.EntityID,

/// Everything that defines an editor camera's view, so one can be recreated
/// in another world looking at the same thing.
pub const CameraState = struct {
    transform: fusion.components.TransformComponent = .{},
    camera: fusion.components.CameraComponent = .{},
    controller: components.FlyCameraController = .{},
};

/// Spawns the editor camera in the authoring world, starting where the
/// scene's own camera is, and makes it the active one.
pub fn init(world: *fusion.EcsWorld) !EditorPlayback {
    var state: CameraState = .{};
    if (fusion.activeCamera(world)) |scene_camera| {
        state.transform = world.getComponent(scene_camera, fusion.components.TransformComponent).?.*;
        state.camera = world.getComponent(scene_camera, fusion.components.CameraComponent).?.*;
    }

    const editor_camera = try spawnCamera(world, state);
    errdefer world.despawn(editor_camera);
    try fusion.setActiveCamera(world, editor_camera);

    return .{ .editor_camera = editor_camera };
}

/// Spawns an editor camera without activating it.
pub fn spawnCamera(world: *fusion.EcsWorld, state: CameraState) !fusion.EntityID {
    return world.spawnWith(.{ state.transform, state.camera, state.controller });
}

/// Reads back the view of a camera made by `spawnCamera`.
pub fn cameraState(world: *fusion.EcsWorld, camera: fusion.EntityID) CameraState {
    return .{
        .transform = world.getComponent(camera, fusion.components.TransformComponent).?.*,
        .camera = world.getComponent(camera, fusion.components.CameraComponent).?.*,
        .controller = world.getComponent(camera, components.FlyCameraController).?.*,
    };
}

pub const PlayState = enum {
    Play,
    Pause,
    Stop,

    pub const Transition = struct {
        from: PlayState,
        to: PlayState,
    };

    pub fn transitionTo(current: PlayState, next: PlayState) ?Transition {
        if (next == current or (next == .Pause and current != .Play)) {
            return null;
        }

        return .{ .from = current, .to = next };
    }
};

const std = @import("std");
const testing = std.testing;

fn testWorld() !fusion.EcsWorld {
    var world = fusion.EcsWorld.init(testing.allocator);
    errdefer world.deinit();
    inline for (.{
        fusion.components.TransformComponent,
        fusion.components.CameraComponent,
        fusion.ActiveCamera,
        components.FlyCameraController,
    }) |Component| {
        _ = try world.registerType(Component, .{ .schema_hash = 0 });
    }
    return world;
}

test "the editor camera starts at the scene camera and becomes active" {
    var world = try testWorld();
    defer world.deinit();
    const scene_camera = try world.spawnWith(.{
        fusion.components.TransformComponent{ .position = fusion.Vec3.new(1, 2, 3) },
        fusion.components.CameraComponent{ .fov = 0.5 },
    });
    try fusion.setActiveCamera(&world, scene_camera);

    const playback = try EditorPlayback.init(&world);
    try testing.expectEqual(PlayState.Stop, playback.play_state);
    try testing.expect(!playback.editor_camera.eql(scene_camera));
    try testing.expectEqual(playback.editor_camera, fusion.activeCamera(&world).?);

    const state = cameraState(&world, playback.editor_camera);
    try testing.expectEqual(@as(f32, 2), state.transform.position.y);
    try testing.expectEqual(@as(f32, 0.5), state.camera.fov);
}

test "an editor camera can be recreated in another world with the same view" {
    var first = try testWorld();
    defer first.deinit();
    var second = try testWorld();
    defer second.deinit();

    // A scene without a camera still gets a default editor camera.
    const playback = try EditorPlayback.init(&first);
    const controller = first.getComponent(playback.editor_camera, components.FlyCameraController).?;
    controller.yaw = 1.25;
    first.getComponent(playback.editor_camera, fusion.components.TransformComponent).?.position.x = 9;

    const copy = try spawnCamera(&second, cameraState(&first, playback.editor_camera));
    try testing.expect(fusion.activeCamera(&second) == null);
    const state = cameraState(&second, copy);
    try testing.expectEqual(@as(f32, 9), state.transform.position.x);
    try testing.expectEqual(@as(f32, 1.25), state.controller.yaw);
}

test "play state accepts only meaningful transitions" {
    try testing.expectEqual(PlayState.Play, PlayState.Stop.transitionTo(.Play).?.to);
    try testing.expectEqual(PlayState.Pause, PlayState.Play.transitionTo(.Pause).?.to);
    try testing.expectEqual(PlayState.Stop, PlayState.Pause.transitionTo(.Stop).?.to);
    try testing.expect(PlayState.Stop.transitionTo(.Pause) == null);
    try testing.expect(PlayState.Stop.transitionTo(.Stop) == null);
}

test "pause is only meaningful while playing" {
    try testing.expect(PlayState.Pause.transitionTo(.Pause) == null);
    try testing.expect(PlayState.Stop.transitionTo(.Pause) == null);
}

test "play and stop are idempotent from their own state" {
    try testing.expect(PlayState.Play.transitionTo(.Play) == null);
    try testing.expect(PlayState.Stop.transitionTo(.Stop) == null);
}

test "play resumes playback from a paused state" {
    const transition = PlayState.Pause.transitionTo(.Play).?;
    try testing.expectEqual(PlayState.Pause, transition.from);
    try testing.expectEqual(PlayState.Play, transition.to);
}

test "stop is always reachable from play or pause" {
    try testing.expectEqual(PlayState.Stop, PlayState.Play.transitionTo(.Stop).?.to);
    try testing.expectEqual(PlayState.Stop, PlayState.Pause.transitionTo(.Stop).?.to);
}
```

- [ ] **Verify:** Nothing to run yet.

## 17. Rewrite the scene controller around sessions

- [ ] **Location:** `fusion-editor/src/editor/scene_controller.zig` — replace the complete file.
- [ ] **Change:** Play from stopped requests a build if the project has a game package, then starts a session when the build lands; without a package it starts at once. Play from paused resumes the same session. Stop destroys it. `update` picks up a finished build and `installLibrary` applies it. All authoring access goes through `runtime.authoring`.
- [ ] **Why:** Resume must not depend on the compiler, and must not reset the world. Only Play from stopped and Build create a new session.
- [ ] **Decision:** Installing a new library goes in a fixed order. First `reloadAuthoring`; if the library is rejected, discard it and change nothing. Then restart if a session is running or was requested. Then close the previous library. A library that loads but whose `start` fails leaves you stopped, because the old session cannot outlive the library it runs.
- [ ] **Decision:** Inspector edits stay enabled while playing. They change the authoring document, not the running game, and apply on the next Play.
- [ ] **Decision:** The paused view is a second fly camera spawned in the play world from the editor camera's state. The game can see that entity in its queries, as it could before this change.
- [ ] **Decision:** `commitSceneMutation` now marks the scene dirty when a mutation fails. Mutations write the document before the world, so a failure may already have changed what gets saved.
- [ ] **Replacement:**

```zig
const fusion = @import("fusion_runtime");
const zimp = @import("zimp");
const std = @import("std");

const SceneMutation = @import("scene_mutation.zig").Mutation;
const SceneInputCapture = @import("../ui/scene_input.zig");
const EditorPlayback = @import("../state/play_state.zig");
const ProjectModel = @import("project_model.zig");
const log = @import("../utilities/log.zig");
const GameCode = @import("game_code.zig");
const Game = @import("../game.zig");

const Runtime = fusion.Runtime(Game.definition);
const GameLibrary = fusion.game_module.GameLibrary;

const SceneController = @This();

const ActiveScene = struct {
    file_name: []const u8,
    dirty: bool,
};

/// The cameras of the running play session. Both live in the play world.
const PlayCameras = struct {
    /// What the game renders through; restored when resuming from pause.
    scene: fusion.EntityID,
    /// A fly camera for looking around while paused.
    editor: fusion.EntityID,
};

project: *ProjectModel,
runtime: *Runtime,
game: *GameCode,
playback: EditorPlayback,
play_cameras: ?PlayCameras = null,
/// Play was pressed and is waiting for the game build to finish.
play_when_built: bool = false,
input_capture: SceneInputCapture = .{},
active_scene: ?ActiveScene = null,
selected_entity: ?fusion.SceneEntityId = null,
revision_number: u64 = 0,

pub fn init(project: *ProjectModel, runtime: *Runtime, game: *GameCode) !SceneController {
    var controller = SceneController{
        .project = project,
        .runtime = runtime,
        .game = game,
        .playback = try preparePlayback(runtime),
    };

    if (project.project.manifest.default_scene) |scene| {
        controller.active_scene = .{
            .file_name = scene,
            .dirty = false,
        };
    }

    return controller;
}

pub fn preparePlayback(runtime: *Runtime) !EditorPlayback {
    return EditorPlayback.init(&runtime.authoring.world.world);
}

/// Points the controller at another project's runtime. Call `shutdownPlay`
/// on the old one first.
pub fn rebind(self: *SceneController, runtime: *Runtime, playback: EditorPlayback) void {
    self.runtime = runtime;
    self.playback = playback;
    self.play_cameras = null;
    self.play_when_built = false;
    self.input_capture.reset();
    self.selected_entity = null;
    self.active_scene = if (self.project.project.manifest.default_scene) |scene|
        .{ .file_name = scene, .dirty = false }
    else
        null;
    self.revision_number +%= 1;
}

fn authoringWorld(self: *SceneController) *fusion.EcsWorld {
    return &self.runtime.authoring.world.world;
}

pub fn openScene(self: *SceneController, path: []const u8) !void {
    const document = try self.project.loadScene(path);

    // A play session belongs to the scene it was started from.
    self.shutdownPlay();

    deactivateEditorCamera(self.authoringWorld(), self.playback.editor_camera) catch |err| {
        var unused = document;
        unused.deinit();
        return err;
    };
    // Takes ownership of the document, including when it fails.
    try self.runtime.authoring.loadScene(&self.runtime.assets, document);
    try fusion.setActiveCamera(self.authoringWorld(), self.playback.editor_camera);

    self.selected_entity = null;
    self.revision_number +%= 1;
    self.active_scene = .{
        .file_name = path,
        .dirty = false,
    };
}

pub fn saveScene(self: *SceneController) !void {
    const active_scene = self.activeDocument() orelse return error.NoActiveScene;
    if (self.active_scene) |*scene| {
        if (scene.dirty) {
            try self.project.saveScene(scene.file_name, &active_scene.document);
            scene.dirty = false;
        }
    }
}

pub fn markDirty(self: *SceneController) void {
    if (self.active_scene) |*scene| {
        scene.dirty = true;
    }
}

pub fn isDirty(self: *const SceneController) bool {
    if (self.active_scene) |scene| {
        return scene.dirty;
    }

    return false;
}

/// The scene being authored. Edits made while playing change this document,
/// not the running game; they take effect the next time Play starts.
pub fn activeDocument(self: *SceneController) ?*fusion.scene_schema.LoadedScene {
    return @constCast(self.runtime.authoring.world.activeSceneDocument());
}

pub fn componentSchema(self: *const SceneController, id: fusion.ComponentTypeId) ?*const zimp.scene.ComponentSchema {
    const codec = self.runtime.authoring.schemas.get(id) orelse return null;
    return &codec.schema;
}

pub fn commitSceneMutation(self: *SceneController, mutation: SceneMutation) !void {
    const active_scene = self.activeDocument();
    if (active_scene) |scene| {
        mutation.apply(scene) catch |err| {
            // A mutation writes the document before it updates the world, so
            // a failure may still have changed what will be saved.
            self.markDirty();
            self.revision_number +%= 1;
            return err;
        };
        if (self.selected_entity) |selected| {
            if (scene.document.entityIndex(selected) == null) {
                self.selected_entity = null;
            }
        }
        self.markDirty();
        self.revision_number +%= 1;
    }
}

pub fn selectEntity(self: *SceneController, entity: ?fusion.SceneEntityId) void {
    if (optionalEntityEql(self.selected_entity, entity)) {
        return;
    }
    self.selected_entity = entity;
    self.revision_number +%= 1;
}

pub fn selectedEntity(self: *const SceneController) ?fusion.SceneEntityId {
    return self.selected_entity;
}

pub fn revision(self: *const SceneController) u64 {
    return self.revision_number;
}

pub fn playState(self: *const SceneController) EditorPlayback.PlayState {
    return self.playback.play_state;
}

pub fn sceneInputCapture(self: *SceneController) *SceneInputCapture {
    return &self.input_capture;
}

/// From stopped: builds the game if the project has one, then starts a
/// fresh session. From paused: resumes the same session without building.
pub fn play(self: *SceneController) !void {
    switch (self.playback.play_state) {
        .Play => {},
        .Pause => try self.resumeSession(),
        .Stop => {
            if (!self.game.hasPackage()) {
                return self.startSession();
            }
            if (!self.game.isBuilding()) {
                try self.game.requestBuild();
            }
            self.play_when_built = true;
            self.revision_number +%= 1;
        },
    }
}

pub fn pause(self: *SceneController) !void {
    if (self.playback.play_state == .Play) {
        try self.pauseSession();
    }
}

/// Destroys the play session and forgets a Play that was waiting on a build.
pub fn stop(self: *SceneController) !void {
    if (self.play_when_built) {
        self.play_when_built = false;
        self.revision_number +%= 1;
    }
    if (self.playback.play_state != .Stop) {
        self.endSession();
    }
}

/// Builds the game. When the build lands, a running session restarts on
/// the new code; otherwise only the editor's component list is refreshed.
pub fn build(self: *SceneController) !void {
    try self.game.requestBuild();
    self.revision_number +%= 1;
}

pub fn canPlay(self: *SceneController) bool {
    return self.playback.play_state != .Play and !self.play_when_built;
}

pub fn canPause(self: *SceneController) bool {
    return self.playback.play_state == .Play;
}

pub fn canStop(self: *SceneController) bool {
    return self.playback.play_state != .Stop or self.play_when_built;
}

pub fn canBuild(self: *SceneController) bool {
    return self.game.hasPackage() and !self.game.isBuilding();
}

pub fn isBuilding(self: *const SceneController) bool {
    return self.game.isBuilding();
}

/// Ends the session and abandons any running build. For closing a scene or
/// project; afterwards nothing here refers to the game library.
pub fn shutdownPlay(self: *SceneController) void {
    self.play_when_built = false;
    self.game.cancelBuild();
    if (self.playback.play_state != .Stop) {
        self.endSession();
    }
}

/// Call once per frame: picks up a finished game build.
pub fn update(self: *SceneController) !void {
    switch (self.game.poll()) {
        .idle, .building => {},
        .failed => {
            self.play_when_built = false;
            self.revision_number +%= 1;
        },
        .built => |library| try self.installLibrary(library),
    }
}

/// Call when a frame of the play session failed: the session cannot continue.
pub fn failSession(self: *SceneController, err: anyerror) void {
    log.err("game update failed, stopping: {s}", .{@errorName(err)});
    self.endSession();
}

/// Switches the editor, and a running or requested session, to a newly
/// built library. On rejection everything keeps running on the previous one.
fn installLibrary(self: *SceneController, library: *const GameLibrary) !void {
    const restart = self.play_when_built or self.playback.play_state != .Stop;
    self.play_when_built = false;
    self.revision_number +%= 1;

    if (!try self.reloadAuthoring(library)) {
        self.game.discard(library);
        return;
    }

    if (restart) {
        self.startSession() catch |err| {
            log.err("game failed to start: {s}", .{@errorName(err)});
            // A session still running the previous library must end before
            // that library is closed below.
            self.endSession();
        };
    }
    self.game.install(library);
}

/// Rebuilds the authoring world around `library`'s components, keeping the
/// open scene and the editor camera's view. Returns false, with everything
/// left as it was, if the library is rejected.
fn reloadAuthoring(self: *SceneController, library: ?*const GameLibrary) !bool {
    const view = EditorPlayback.cameraState(self.authoringWorld(), self.playback.editor_camera);
    self.runtime.setGameLibrary(library) catch |err| {
        log.err("new game library was rejected, keeping the previous one: {s}", .{@errorName(err)});
        return false;
    };

    // The rebuild replaced the world, and the editor camera with it.
    self.playback.editor_camera = try EditorPlayback.spawnCamera(self.authoringWorld(), view);
    try fusion.setActiveCamera(self.authoringWorld(), self.playback.editor_camera);
    return true;
}

/// Starts a session from the current authoring scene, replacing a running
/// one only once the new one has started.
fn startSession(self: *SceneController) !void {
    const view = EditorPlayback.cameraState(self.authoringWorld(), self.playback.editor_camera);
    try self.runtime.beginPlay();
    errdefer self.endSession();

    const world = &self.runtime.play.?.world.world;
    const scene_camera = fusion.activeCamera(world);
    const editor_camera = try EditorPlayback.spawnCamera(world, view);
    if (scene_camera == null) {
        log.warn("the scene has no active camera; playing through the editor camera", .{});
        try fusion.setActiveCamera(world, editor_camera);
    }

    self.play_cameras = .{ .scene = scene_camera orelse editor_camera, .editor = editor_camera };
    self.playback.play_state = .Play;
    self.resetInput();
    self.revision_number +%= 1;
}

fn pauseSession(self: *SceneController) !void {
    const cameras = &(self.play_cameras orelse return);
    const world = &self.runtime.play.?.world.world;

    // The game may have switched cameras since the session started.
    cameras.scene = fusion.activeCamera(world) orelse cameras.editor;
    try fusion.setActiveCamera(world, cameras.editor);

    self.playback.play_state = .Pause;
    self.resetInput();
    self.revision_number +%= 1;
}

fn resumeSession(self: *SceneController) !void {
    const cameras = self.play_cameras orelse return;
    const world = &self.runtime.play.?.world.world;

    fusion.setActiveCamera(world, cameras.scene) catch |err| {
        log.warn("the game's camera is gone ({s}); staying on the editor camera", .{@errorName(err)});
    };

    self.playback.play_state = .Play;
    self.resetInput();
    self.revision_number +%= 1;
}

fn endSession(self: *SceneController) void {
    self.runtime.endPlay();
    self.play_cameras = null;
    self.playback.play_state = .Stop;
    self.resetInput();
    self.revision_number +%= 1;
}

fn resetInput(self: *SceneController) void {
    self.runtime.input().clear();
    self.input_capture.reset();
}

fn optionalEntityEql(a: ?fusion.SceneEntityId, b: ?fusion.SceneEntityId) bool {
    if (a) |left| {
        if (b) |right| {
            return left.eql(right);
        }
        return false;
    }
    return b == null;
}

fn deactivateEditorCamera(world: *fusion.EcsWorld, editor_camera: fusion.EntityID) !void {
    if (world.hasComponent(editor_camera, fusion.ActiveCamera)) {
        try world.removeComponent(editor_camera, fusion.ActiveCamera);
    }
}

const testing = std.testing;
const TransformComponent = fusion.components.TransformComponent;
const CameraComponent = fusion.components.CameraComponent;

test "opening a scene removes the persistent editor camera active marker" {
    var world = fusion.EcsWorld.init(testing.allocator);
    defer world.deinit();
    inline for (.{ TransformComponent, CameraComponent, fusion.ActiveCamera }) |Component| {
        _ = try world.registerType(Component, .{ .schema_hash = 0 });
    }

    const editor_camera = try world.spawnWith(.{
        TransformComponent{},
        CameraComponent{},
    });
    const scene_camera = try world.spawnWith(.{
        TransformComponent{},
        CameraComponent{},
    });
    try fusion.setActiveCamera(&world, editor_camera);

    // Scene deserialization can add this marker directly, before the editor
    // gets the chance to switch active cameras back to its own camera.
    try world.addComponent(scene_camera, fusion.ActiveCamera, .{});
    try deactivateEditorCamera(&world, editor_camera);

    try testing.expect(!world.hasComponent(editor_camera, fusion.ActiveCamera));
    try testing.expectEqual(scene_camera, fusion.activeCamera(&world).?);
}

/// A project on disk plus the CPU-side runtime services, assembled without
/// a window or GL context, with a controller on top.
const TestRig = struct {
    tmp: testing.TmpDir,
    project: fusion.Project,
    runtime: Runtime,
    model: ProjectModel,
    game: GameCode,
    controller: SceneController,

    const scene_id = fusion.SceneId.parseComptime("3b1d9f60-7c2a-4e58-a1f4-6d0e9c8b7a21");
    const camera_id = fusion.SceneEntityId.parseComptime("a4c8e2f1-5b3d-4a69-8c7e-1f2d3b4a5c6e");
    const prop_id = fusion.SceneEntityId.parseComptime("d7e1f3a5-9b2c-4d6e-8f0a-2c4e6a8b0d1f");
    const transform_type = fusion.ComponentTypeId.parseComptime(TransformComponent.schema_meta.id);
    const camera_type = fusion.ComponentTypeId.parseComptime(CameraComponent.schema_meta.id);
    const active_camera_type = fusion.ComponentTypeId.parseComptime(fusion.ActiveCamera.schema_meta.id);

    /// Initialized in place: the parts point at each other.
    fn init(self: *TestRig, with_scene_camera: bool) !void {
        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        try self.tmp.dir.createDirPath(testing.io, ".fusion/cooked");
        var manifest = try zimp.manifest.model.testManifest(testing.allocator, &.{});
        defer manifest.deinit();
        try zimp.manifest.codec.writeToDir(testing.allocator, testing.io, self.tmp.dir, ".fusion/assets.zmanifest", &manifest);
        self.project = .{ .root_dir = self.tmp.dir, .manifest = .{ .project_id = .zero } };

        self.runtime = .{
            .allocator = testing.allocator,
            .io = testing.io,
            .project = &self.project,
            .authoring = undefined,
            .assets = undefined,
            .renderer = undefined,
            .time = try fusion.Time.init(Game.definition.simulation),
        };
        self.runtime.renderer = try fusion.Renderer.init(testing.allocator, .opengl);
        errdefer self.runtime.renderer.deinit();
        self.runtime.assets = try fusion.AssetManager.init(testing.allocator, testing.io, &self.project, &self.runtime.renderer.device);
        errdefer self.runtime.assets.deinit();
        self.runtime.authoring = try fusion.Session.create(testing.allocator, Game.definition, .{});
        errdefer self.runtime.authoring.destroy();
        try self.runtime.authoring.loadScene(&self.runtime.assets, try testScene(with_scene_camera));

        self.model = ProjectModel.init(testing.allocator, testing.io, &self.project);
        self.game = GameCode.init(testing.allocator, testing.io, &self.project);
        self.controller = try SceneController.init(&self.model, &self.runtime, &self.game);
    }

    fn deinit(self: *TestRig) void {
        self.controller.shutdownPlay();
        self.game.deinit();
        self.runtime.assets.deinit();
        self.runtime.renderer.deinit();
        self.runtime.authoring.destroy();
        self.tmp.cleanup();
    }

    fn testScene(with_scene_camera: bool) !zimp.scene.SceneDocument {
        var document = try zimp.scene.SceneDocument.init(testing.allocator, scene_id, .zero, "Controller Test");
        errdefer document.deinit();
        const arena = document.arena.allocator();

        const camera_components = try arena.alloc(zimp.scene.SceneComponent, 3);
        camera_components[0] = .{ .type_id = transform_type, .fields = &.{} };
        camera_components[1] = .{ .type_id = camera_type, .fields = &.{} };
        camera_components[2] = .{ .type_id = active_camera_type, .fields = &.{} };
        const prop_components = try arena.alloc(zimp.scene.SceneComponent, 1);
        prop_components[0] = .{ .type_id = transform_type, .fields = &.{} };

        document.entities = try arena.alloc(zimp.scene.SceneEntity, 2);
        document.entities[0] = .{
            .id = camera_id,
            .name = "Camera",
            .components = if (with_scene_camera) camera_components else camera_components[0..1],
            .prefab = .{},
        };
        document.entities[1] = .{ .id = prop_id, .name = "Prop", .components = prop_components, .prefab = .{} };
        return document;
    }

    fn countTransforms(session: *fusion.Session) usize {
        var count: usize = 0;
        var query = session.world.world.query(.{ .read = &.{TransformComponent} });
        while (query.each()) |_| count += 1;
        return count;
    }
};

test "play, pause, resume and stop drive a disposable session and its cameras" {
    var rig: TestRig = undefined;
    try rig.init(true);
    defer rig.deinit();
    const controller = &rig.controller;
    const runtime = &rig.runtime;

    // Authoring: two scene entities plus the editor camera, which is active.
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.authoring));
    try testing.expectEqual(controller.playback.editor_camera, fusion.activeCamera(controller.authoringWorld()).?);
    try testing.expect(controller.canPlay());
    try testing.expect(!controller.canPause());
    try testing.expect(!controller.canStop());
    try testing.expect(!controller.canBuild());

    // No game package, so Play starts immediately.
    try controller.play();
    try testing.expectEqual(EditorPlayback.PlayState.Play, controller.playState());
    try testing.expect(runtime.isPlaying());
    const play_world = &runtime.play.?.world.world;
    const cameras = controller.play_cameras.?;
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.play.?));
    try testing.expect(!cameras.scene.eql(cameras.editor));
    try testing.expectEqual(cameras.scene, fusion.activeCamera(play_world).?);
    try testing.expect(!controller.canPlay());

    // Something the game would create exists only in the play world.
    _ = try play_world.spawnWith(.{TransformComponent{}});
    try testing.expectEqual(@as(usize, 4), TestRig.countTransforms(runtime.play.?));
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.authoring));

    try controller.pause();
    try testing.expectEqual(EditorPlayback.PlayState.Pause, controller.playState());
    try testing.expectEqual(cameras.editor, fusion.activeCamera(play_world).?);
    try testing.expect(controller.canPlay());

    // Resuming keeps the same world: the extra entity is still there.
    const session = runtime.play.?;
    try controller.play();
    try testing.expectEqual(EditorPlayback.PlayState.Play, controller.playState());
    try testing.expectEqual(session, runtime.play.?);
    try testing.expectEqual(cameras.scene, fusion.activeCamera(play_world).?);
    try testing.expectEqual(@as(usize, 4), TestRig.countTransforms(runtime.play.?));

    try controller.stop();
    try testing.expectEqual(EditorPlayback.PlayState.Stop, controller.playState());
    try testing.expect(!runtime.isPlaying());
    try testing.expect(controller.play_cameras == null);
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.authoring));
    try testing.expectEqual(controller.playback.editor_camera, fusion.activeCamera(controller.authoringWorld()).?);

    // Playing again starts from the authored scene, not the last session.
    try controller.play();
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.play.?));
    controller.failSession(error.TestFailure);
    try testing.expectEqual(EditorPlayback.PlayState.Stop, controller.playState());
    try testing.expect(!runtime.isPlaying());
}

test "a scene without a camera plays through the editor camera" {
    var rig: TestRig = undefined;
    try rig.init(false);
    defer rig.deinit();
    const controller = &rig.controller;

    try controller.play();
    const cameras = controller.play_cameras.?;
    try testing.expect(cameras.scene.eql(cameras.editor));
    try testing.expectEqual(cameras.editor, fusion.activeCamera(&rig.runtime.play.?.world.world).?);

    try controller.pause();
    try controller.play();
    try testing.expectEqual(cameras.editor, fusion.activeCamera(&rig.runtime.play.?.world.world).?);
}

test "reloading the authoring world keeps the scene and editor view and leaves play alone" {
    var rig: TestRig = undefined;
    try rig.init(true);
    defer rig.deinit();
    const controller = &rig.controller;
    const runtime = &rig.runtime;

    controller.authoringWorld().getComponent(controller.playback.editor_camera, TransformComponent).?.position.x = 12;
    // Not part of the document, so a rebuilt world will not have it.
    _ = try controller.authoringWorld().spawnWith(.{TransformComponent{}});
    try testing.expectEqual(@as(usize, 4), TestRig.countTransforms(runtime.authoring));

    try controller.play();
    const session = runtime.play.?;
    _ = try session.world.world.spawnWith(.{TransformComponent{}});

    // The path a finished build takes, minus the library hand-over.
    try testing.expect(try controller.reloadAuthoring(null));
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.authoring));
    try testing.expectEqual(controller.playback.editor_camera, fusion.activeCamera(controller.authoringWorld()).?);
    try testing.expectEqual(@as(f32, 12), controller.authoringWorld().getComponent(controller.playback.editor_camera, TransformComponent).?.position.x);
    try testing.expectEqual(session, runtime.play.?);
    try testing.expectEqual(@as(usize, 4), TestRig.countTransforms(runtime.play.?));

    // Restarting replaces the session with a fresh copy of the scene, and
    // its paused view starts where the editor camera is.
    try controller.startSession();
    try testing.expectEqual(EditorPlayback.PlayState.Play, controller.playState());
    try testing.expectEqual(@as(usize, 3), TestRig.countTransforms(runtime.play.?));
    const paused_view = runtime.play.?.world.world.getComponent(controller.play_cameras.?.editor, TransformComponent).?;
    try testing.expectEqual(@as(f32, 12), paused_view.position.x);
}
```

- [ ] **Location:** `fusion-editor/src/ui/inspector.zig` — `showAddComponentList`.
- [ ] **Replace** `const schemas = try self.scenes.runtime.schemas.sortedSchemas(self.allocator);` **with:**

```zig
    const schemas = try self.scenes.runtime.authoring.schemas.sortedSchemas(self.allocator);
```

- [ ] **Verify:** Nothing to run yet.

## 18. Register the Build action and pass `GameCode` through the context

- [ ] **Location:** `fusion-editor/src/editor/actions.zig` — the `ids` struct.
- [ ] **Replace `ids` with:**

```zig
pub const ids = struct {
    pub const new_project = actionId("editor.project.new");
    pub const open_project = actionId("editor.project.open");
    pub const save_project = actionId("editor.project.save");
    pub const play = actionId("editor.play");
    pub const pause = actionId("editor.pause");
    pub const stop = actionId("editor.stop");
    pub const build_game = actionId("editor.game.build");
};
```

- [ ] **Location:** `fusion-editor/src/editor/context.zig` — replace the complete file.
- [ ] **Change:** `create` takes a `*GameCode` and hands it to the scene controller. A "Build Game" action is registered. New Project now scaffolds the project and then switches to it, instead of only creating directories.
- [ ] **Replacement:**

```zig
const fusion = @import("fusion_runtime");
const std = @import("std");

const createProject = @import("../actions/root.zig").createProject;
const native_file_dialog = @import("../platform/native_file_dialog.zig");
const EditorPlayback = @import("../state/play_state.zig");
const SceneController = @import("scene_controller.zig");
const ProjectModel = @import("project_model.zig");
const action_mod = @import("actions.zig");
const GameCode = @import("game_code.zig");
const Game = @import("../game.zig");

const Runtime = fusion.Runtime(Game.definition);
const EditorContext = @This();

pub const Command = union(enum) {
    switch_project: []u8,
};

allocator: std.mem.Allocator,
io: std.Io,
project: ProjectModel,
scene: SceneController,
actions: action_mod.Registry,
pending_command: ?Command = null,

/// `game` must outlive the context and keep its address.
pub fn create(
    allocator: std.mem.Allocator,
    io: std.Io,
    project: *const fusion.Project,
    runtime: *Runtime,
    game: *GameCode,
) !*EditorContext {
    const context = try allocator.create(EditorContext);
    errdefer allocator.destroy(context);

    context.io = io;
    context.allocator = allocator;
    context.project = ProjectModel.init(allocator, io, project);
    context.scene = try SceneController.init(&context.project, runtime, game);
    context.actions = action_mod.Registry.init(allocator);
    context.pending_command = null;

    errdefer context.actions.deinit();

    try context.registerActions();
    return context;
}

pub fn destroy(self: *EditorContext) void {
    const allocator = self.allocator;
    self.clearPendingCommand();
    self.actions.deinit();

    allocator.destroy(self);
}

pub fn rebind(self: *EditorContext, project: *const fusion.Project, runtime: *Runtime, playback: EditorPlayback) void {
    self.project.rebind(project);
    self.scene.rebind(runtime, playback);
}

pub fn actionRegistry(self: *EditorContext) *action_mod.Registry {
    return &self.actions;
}

pub fn projectModel(self: *EditorContext) *ProjectModel {
    return &self.project;
}

pub fn sceneController(self: *EditorContext) *SceneController {
    return &self.scene;
}

pub fn takeCommand(self: *EditorContext) ?Command {
    const command = self.pending_command;
    self.pending_command = null;
    return command;
}

fn registerActions(self: *EditorContext) !void {
    try self.actions.register(action_mod.ids.new_project, action_mod.Action.bind("New Project", self, EditorContext.newProject));
    try self.actions.register(action_mod.ids.open_project, action_mod.Action.bind("Open Project", self, EditorContext.openProject));
    try self.actions.register(action_mod.ids.save_project, action_mod.Action.bind("Save Project", self, EditorContext.saveProject));
    try self.actions.register(action_mod.ids.play, action_mod.Action.bind("Play", &self.scene, SceneController.play).withEnabled(SceneController.canPlay));
    try self.actions.register(action_mod.ids.pause, action_mod.Action.bind("Pause", &self.scene, SceneController.pause).withEnabled(SceneController.canPause));
    try self.actions.register(action_mod.ids.stop, action_mod.Action.bind("Stop", &self.scene, SceneController.stop).withEnabled(SceneController.canStop));
    try self.actions.register(action_mod.ids.build_game, action_mod.Action.bind("Build Game", &self.scene, SceneController.build).withEnabled(SceneController.canBuild));
}

fn newProject(self: *EditorContext) !void {
    const selection = try native_file_dialog.chooseDirectory(self.allocator, self.io, "Choose New Project Location");
    defer if (selection) |path| self.allocator.free(path);
    if (selection) |path| {
        try self.onNewProjectDirectory(path);
    }
}

fn openProject(self: *EditorContext) !void {
    const selection = try native_file_dialog.chooseDirectory(self.allocator, self.io, "Open Project");
    defer if (selection) |path| self.allocator.free(path);
    if (selection) |path| {
        try self.requestProjectSwitch(path);
    }
}

fn saveProject(self: *EditorContext) !void {
    try self.scene.saveScene();
}

/// Scaffolds a project in `directory` and opens it.
fn onNewProjectDirectory(self: *EditorContext, directory: []const u8) !void {
    try createProject(self.allocator, self.io, directory, .{ .name = std.fs.path.basename(directory) });
    try self.requestProjectSwitch(directory);
}

fn requestProjectSwitch(self: *EditorContext, directory: []const u8) !void {
    const path = try self.allocator.dupe(u8, directory);
    self.clearPendingCommand();
    self.pending_command = .{ .switch_project = path };
}

fn clearPendingCommand(self: *EditorContext) void {
    if (self.pending_command) |command| switch (command) {
        .switch_project => |path| self.allocator.free(path),
    };
    self.pending_command = null;
}

test {
    _ = @import("project_model.zig");
    _ = @import("game_code.zig");
    _ = @import("console_log.zig");
}
```

- [ ] **Verify:** Nothing to run yet.

## 19. Scaffold a project that opens and plays

- [ ] **Location:** `fusion-editor/src/actions/project_template.zig` — new file.
- [ ] **Change:** The text of a new project's `build.zig`, `src/root.zig`, `src/game.zig`, and `.gitignore`, plus `buildZigZon`, which writes `build.zig.zon` with a valid fingerprint and either a pinned or a local SDK.
- [ ] **Why:** A project needs a default scene to open and a game package for Play to build. `create` previously wrote neither.
- [ ] **Decision:** The fingerprint is computed here, not by running `zig init`. Zig requires the high 32 bits to be the CRC-32 of the package name and the low 32 a random id that is neither 0 nor 0xffffffff.
- [ ] **Decision:** `default_sdk` still names the SDK revision from before this work. Goal 21 replaces it once the new SDK is pushed. Until then, create projects with `--sdk-path`.
- [ ] **Add this file:**

```zig
//! The files a new project starts with, besides its manifest and scene.

const builtin = @import("builtin");
const std = @import("std");

/// Where a new project's `build.zig.zon` gets the SDK from.
pub const SdkDependency = union(enum) {
    /// A published SDK revision.
    remote: struct { url: []const u8, hash: []const u8 },
    /// A local SDK checkout, as an absolute path. For working on the SDK itself.
    path: []const u8,
};

/// The SDK revision this editor's runtime was built against. Keep both
/// strings identical to the `fusion_sdk` entry in fusion-runtime's
/// `build.zig.zon`: a game built against another revision is rejected at load.
pub const default_sdk: SdkDependency = .{ .remote = .{
    .url = "git+https://github.com/Fusion-Engine-Labs/fusion-sdk.git#e7311847a91536d10c47c52f150f4cb56076fc01",
    .hash = "fusion_sdk-0.0.0-tQKBDrgeAQCP_SN2sKcjLpTQwJKudIBE8Giw4PFasBeT",
} };

pub const package_name = "game";
pub const default_scene_path = "scenes/main.scene.json";

/// Where `build_zig` installs the library, relative to the project root.
pub const game_library_path = "zig-out/lib/lib" ++ package_name ++ switch (builtin.os.tag) {
    .macos => ".dylib",
    else => ".so",
};

pub const build_zig =
    \\const std = @import("std");
    \\
    \\pub fn build(b: *std.Build) void {
    \\    const target = b.standardTargetOptions(.{});
    \\    const optimize = b.standardOptimizeOption(.{});
    \\
    \\    const sdk = b.dependency("fusion_sdk", .{
    \\        .target = target,
    \\        .optimize = optimize,
    \\    });
    \\
    \\    const game_mod = b.createModule(.{
    \\        .root_source_file = b.path("src/root.zig"),
    \\        .target = target,
    \\        .optimize = optimize,
    \\        .pic = true,
    \\        .imports = &.{
    \\            .{ .name = "fusion_sdk", .module = sdk.module("fusion_sdk") },
    \\        },
    \\    });
    \\
    \\    // The editor builds this with `zig build` and loads the result; its
    \\    // installed path is `game_library` in .fusion/fusion.proj.
    \\    const lib = b.addLibrary(.{
    \\        .name = "game",
    \\        .linkage = .dynamic,
    \\        .root_module = game_mod,
    \\    });
    \\    b.installArtifact(lib);
    \\
    \\    const tests = b.addTest(.{ .root_module = game_mod });
    \\    const run_tests = b.addRunArtifact(tests);
    \\    b.step("test", "Run game tests").dependOn(&run_tests.step);
    \\}
    \\
;

pub const root_zig =
    \\const sdk = @import("fusion_sdk");
    \\const game = @import("game.zig");
    \\
    \\comptime {
    \\    sdk.exportGame(&game.module);
    \\}
    \\
    \\test {
    \\    _ = @import("game.zig");
    \\}
    \\
;

/// The UUID of the sample component in `game_zig`, as the default scene references it.
pub const spin_component_id = "5b8f3c1e-2d4a-4f6b-9a7c-1e0d2c3b4a59";

pub const game_zig =
    \\//! Your game. The editor rebuilds and reloads this library when you press Play.
    \\
    \\const std = @import("std");
    \\const sdk = @import("fusion_sdk");
    \\
    \\const TransformComponent = sdk.components.TransformComponent;
    \\
    \\/// Turns its entity around the Y axis. Add it to an entity in the Inspector.
    \\pub const Spin = struct {
    \\    /// Radians per second.
    \\    speed: f32 = 1.0,
    \\
    \\    pub const schema_meta = sdk.scene_schema.SchemaMeta{
    \\        .id = "5b8f3c1e-2d4a-4f6b-9a7c-1e0d2c3b4a59",
    \\        .name = "game.spin",
    \\        .display_name = "Spin",
    \\        .version = 1,
    \\        .fields = &.{
    \\            .{ .name = "speed", .number = 1, .display_name = "Speed" },
    \\        },
    \\    };
    \\};
    \\
    \\pub const module = sdk.game(.{
    \\    .components = &.{Spin},
    \\    .start = start,
    \\    .update = update,
    \\});
    \\
    \\fn start(world: sdk.World) !void {
    \\    world.log(.info, "game started", .{});
    \\}
    \\
    \\fn update(world: sdk.World, frame: *const sdk.Frame) !void {
    \\    var spinners = try world.query(.{
    \\        .read = &.{Spin},
    \\        .write = &.{TransformComponent},
    \\    });
    \\
    \\    while (try spinners.each()) |row| {
    \\        const spin = try row.read(Spin);
    \\        var transform = try row.read(TransformComponent);
    \\        transform.rotation = spinStep(spin, frame.seconds).mul(transform.rotation);
    \\        try row.write(TransformComponent, transform);
    \\    }
    \\}
    \\
    \\fn spinStep(spin: Spin, seconds: f32) sdk.Quat {
    \\    return sdk.Quat.fromAxisAngle(sdk.Vec3.new(0, 1, 0), spin.speed * seconds);
    \\}
    \\
    \\test "a spin step turns by speed times elapsed time" {
    \\    const step = spinStep(.{ .speed = std.math.pi }, 0.5);
    \\    const turned = step.rotateVec3(sdk.Vec3.new(0, 0, -1));
    \\    try std.testing.expectApproxEqAbs(@as(f32, -1), turned.x, 0.0001);
    \\    try std.testing.expectApproxEqAbs(@as(f32, 0), turned.z, 0.0001);
    \\}
    \\
;

pub const gitignore =
    \\.zig-cache/
    \\zig-out/
    \\zig-pkg/
    \\
    \\.fusion/assets.zmanifest
    \\.fusion/.zcache
    \\.fusion/cooked/
    \\.fusion/game/
    \\
    \\assets/generated
    \\
;

/// `build.zig.zon` for a project at `project_root` (an absolute path).
/// `fingerprint_id` must be random and neither 0 nor 0xffffffff.
pub fn buildZigZon(
    allocator: std.mem.Allocator,
    project_root: []const u8,
    sdk: SdkDependency,
    fingerprint_id: u32,
) ![]u8 {
    // Zig checks the upper half of a fingerprint against the package name.
    const fingerprint = (@as(u64, std.hash.Crc32.hash(package_name)) << 32) | fingerprint_id;

    const dependency = switch (sdk) {
        .remote => |remote| try std.fmt.allocPrint(
            allocator,
            "            .url = \"{s}\",\n            .hash = \"{s}\",\n",
            .{ remote.url, remote.hash },
        ),
        .path => |sdk_root| path: {
            const relative = try std.fs.path.relativeAlloc(allocator, "/", null, project_root, sdk_root);
            defer allocator.free(relative);
            break :path try std.fmt.allocPrint(allocator, "            .path = \"{s}\",\n", .{relative});
        },
    };
    defer allocator.free(dependency);

    return std.fmt.allocPrint(allocator,
        \\.{{
        \\    .name = .{s},
        \\    .version = "0.0.1",
        \\    .fingerprint = 0x{x:0>16},
        \\    .minimum_zig_version = "0.17.0",
        \\    .dependencies = .{{
        \\        .fusion_sdk = .{{
        \\{s}        }},
        \\    }},
        \\    .paths = .{{
        \\        "build.zig",
        \\        "build.zig.zon",
        \\        "src",
        \\    }},
        \\}}
        \\
    , .{ package_name, fingerprint, dependency });
}

const testing = std.testing;

test "build.zig.zon pins a remote SDK by url and hash" {
    const zon = try buildZigZon(testing.allocator, "/work/game", .{ .remote = .{ .url = "git+https://example.com/sdk#abc", .hash = "sdk-1.0.0-hash" } }, 0x1234abcd);
    defer testing.allocator.free(zon);

    try testing.expect(std.mem.indexOf(u8, zon, ".name = .game,") != null);
    try testing.expect(std.mem.indexOf(u8, zon, ".url = \"git+https://example.com/sdk#abc\",") != null);
    try testing.expect(std.mem.indexOf(u8, zon, ".hash = \"sdk-1.0.0-hash\",") != null);
    try testing.expect(std.mem.indexOf(u8, zon, ".path = ") == null);

    // Low half is the random id, high half the CRC-32 of the package name.
    var expected: [64]u8 = undefined;
    const line = try std.fmt.bufPrint(&expected, ".fingerprint = 0x{x:0>8}1234abcd,", .{std.hash.Crc32.hash(package_name)});
    try testing.expect(std.mem.indexOf(u8, zon, line) != null);
}

test "build.zig.zon references a local SDK relative to the project" {
    const zon = try buildZigZon(testing.allocator, "/work/games/mine", .{ .path = "/work/fusion-sdk" }, 1);
    defer testing.allocator.free(zon);

    try testing.expect(std.mem.indexOf(u8, zon, ".path = \"../../fusion-sdk\",") != null);
    try testing.expect(std.mem.indexOf(u8, zon, ".url = ") == null);
}
```

- [ ] **Location:** `fusion-editor/src/actions/root.zig` — replace the complete file.
- [ ] **Change:** `createProject` takes `CreateOptions`, refuses an existing project, writes the default scene through `zimp`, writes the game package, and saves the manifest last.
- [ ] **Why:** Building the scene through `SceneDocument` and `write` runs the same validation a saved scene gets, instead of trusting a hand-written JSON template.
- [ ] **Decision:** The scene's Spinner entity uses the sample `Spin` component. Before the first build that component has no schema, so opening the project exercises the skip-and-warn path from goal 8; after the first Play it shows in the Inspector.
- [ ] **Replacement:**

```zig
const fusion = @import("fusion_runtime");
const zimp = @import("zimp");
const std = @import("std");

const log = @import("../utilities/log.zig");

pub const template = @import("project_template.zig");

pub const CreateOptions = struct {
    name: []const u8,
    sdk: template.SdkDependency = template.default_sdk,
};

const transform_type_id = fusion.ComponentTypeId.parseComptime(fusion.components.TransformComponent.schema_meta.id);
const camera_type_id = fusion.ComponentTypeId.parseComptime(fusion.components.CameraComponent.schema_meta.id);
const active_camera_type_id = fusion.ComponentTypeId.parseComptime(fusion.components.ActiveCamera.schema_meta.id);
const spin_type_id = fusion.ComponentTypeId.parseComptime(template.spin_component_id);

/// Turns the existing directory at `root_path` (absolute) into a project that
/// opens and plays as-is: a manifest, a default scene, and a game package.
pub fn createProject(
    allocator: std.mem.Allocator,
    io: std.Io,
    root_path: []const u8,
    options: CreateOptions,
) !void {
    var root_dir = try std.Io.Dir.openDirAbsolute(io, root_path, .{});
    defer root_dir.close(io);

    if (root_dir.access(io, zimp.project.manifest.default_manifest_path, .{})) |_| {
        return error.ProjectAlreadyExists;
    } else |_| {}

    const random_source: std.Random.IoSource = .{ .io = io };
    const random = random_source.interface();

    const manifest = zimp.ProjectManifest{
        .project_id = .v4(random),
        .name = options.name,
        .default_scene = template.default_scene_path,
        .game_library = template.game_library_path,
    };

    try root_dir.createDirPath(io, manifest.generated_dir);
    try root_dir.createDirPath(io, manifest.assets_dir);
    try root_dir.createDirPath(io, manifest.scenes_dir);
    try root_dir.createDirPath(io, manifest.cooked_assets_dir);
    try root_dir.createDirPath(io, "src");

    try writeDefaultScene(allocator, io, root_dir, &manifest, random);

    const zon = try template.buildZigZon(allocator, root_path, options.sdk, random.intRangeLessThan(u32, 1, 0xffffffff));
    defer allocator.free(zon);
    try root_dir.writeFile(io, .{ .sub_path = "build.zig.zon", .data = zon });
    try root_dir.writeFile(io, .{ .sub_path = "build.zig", .data = template.build_zig });
    try root_dir.writeFile(io, .{ .sub_path = "src/root.zig", .data = template.root_zig });
    try root_dir.writeFile(io, .{ .sub_path = "src/game.zig", .data = template.game_zig });
    try root_dir.writeFile(io, .{ .sub_path = ".gitignore", .data = template.gitignore });

    // Last, so a half-written directory is never mistaken for a project.
    try manifest.save(allocator, io, root_dir);

    log.info("Created project at {s}", .{root_path});
}

/// A camera looking at the origin and an entity that uses the sample game
/// component, so the first Play shows game code running.
fn writeDefaultScene(
    allocator: std.mem.Allocator,
    io: std.Io,
    root_dir: std.Io.Dir,
    manifest: *const zimp.ProjectManifest,
    random: std.Random,
) !void {
    var document = try zimp.scene.SceneDocument.init(allocator, .v4(random), manifest.project_id, "Main");
    defer document.deinit();
    const arena = document.arena.allocator();

    const camera_position = try arena.alloc(zimp.scene.SceneField, 1);
    camera_position[0] = .{ .number = 1, .value = .{ .vec3 = .{ 0, 0, 3 } } };
    const camera_components = try arena.alloc(zimp.scene.SceneComponent, 3);
    camera_components[0] = .{ .type_id = transform_type_id, .fields = camera_position };
    camera_components[1] = .{ .type_id = camera_type_id, .fields = &.{} };
    camera_components[2] = .{ .type_id = active_camera_type_id, .fields = &.{} };

    const spinner_components = try arena.alloc(zimp.scene.SceneComponent, 2);
    spinner_components[0] = .{ .type_id = transform_type_id, .fields = &.{} };
    spinner_components[1] = .{ .type_id = spin_type_id, .fields = &.{} };

    document.entities = try arena.alloc(zimp.scene.SceneEntity, 2);
    document.entities[0] = .{ .id = .v4(random), .name = "Camera", .components = camera_components, .prefab = .{} };
    document.entities[1] = .{ .id = .v4(random), .name = "Spinner", .components = spinner_components, .prefab = .{} };

    try document.write(allocator, io, root_dir, template.default_scene_path, .{
        .project_id = manifest.project_id,
        .format = .json,
    });
}

const testing = std.testing;

fn tmpRootPath(tmp: *testing.TmpDir, buffer: *[std.Io.Dir.max_path_bytes]u8) ![]const u8 {
    const len = try tmp.dir.realPathFile(testing.io, ".", buffer);
    return buffer[0..len];
}

fn findEntity(scene: *const zimp.scene.SceneDocument, name: []const u8) ?*const zimp.scene.SceneEntity {
    for (scene.entities) |*entity| {
        if (std.mem.eql(u8, entity.name, name)) return entity;
    }
    return null;
}

test "createProject writes a project that opens with a default scene and a game package" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_path = try tmpRootPath(&tmp, &buffer);

    try createProject(testing.allocator, testing.io, root_path, .{ .name = "Scaffold Test" });

    var project = try fusion.openProject(testing.allocator, testing.io, .{ .root_path = root_path });
    defer project.deinit(testing.allocator, testing.io);
    try testing.expectEqualStrings("Scaffold Test", project.manifest.name);
    try testing.expectEqualStrings(template.default_scene_path, project.manifest.default_scene.?);
    try testing.expectEqualStrings(template.game_library_path, project.manifest.game_library.?);

    var scene = try project.loadDefaultScene(testing.allocator, testing.io);
    defer scene.deinit();
    try testing.expectEqual(@as(usize, 2), scene.entities.len);
    // Saved scenes order entities by id, and these ids are random.
    const camera = findEntity(&scene, "Camera") orelse return error.MissingCamera;
    const spinner = findEntity(&scene, "Spinner") orelse return error.MissingSpinner;
    try testing.expect(camera.componentIndex(active_camera_type_id) != null);
    try testing.expect(camera.componentIndex(camera_type_id) != null);
    const camera_transform = camera.components[camera.componentIndex(transform_type_id).?];
    try testing.expectEqual([3]f32{ 0, 0, 3 }, camera_transform.fields[0].value.vec3);
    try testing.expect(spinner.componentIndex(spin_type_id) != null);
    try testing.expect(!camera.id.eql(spinner.id));

    inline for (.{ "build.zig", "build.zig.zon", "src/root.zig", "src/game.zig", ".gitignore", "assets", ".fusion/cooked" }) |path| {
        try tmp.dir.access(testing.io, path, .{});
    }
    const game_source = try tmp.dir.readFileAlloc(testing.io, "src/game.zig", testing.allocator, .limited(64 * 1024));
    defer testing.allocator.free(game_source);
    try testing.expect(std.mem.indexOf(u8, game_source, template.spin_component_id) != null);
}

test "createProject refuses to overwrite an existing project" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_path = try tmpRootPath(&tmp, &buffer);

    try createProject(testing.allocator, testing.io, root_path, .{ .name = "First" });
    try testing.expectError(error.ProjectAlreadyExists, createProject(testing.allocator, testing.io, root_path, .{ .name = "Second" }));

    var project = try fusion.openProject(testing.allocator, testing.io, .{ .root_path = root_path });
    defer project.deinit(testing.allocator, testing.io);
    try testing.expectEqualStrings("First", project.manifest.name);
}

test {
    _ = @import("project_template.zig");
}
```

- [ ] **Location:** `fusion-editor/src/cli/root.zig` — replace the complete file.
- [ ] **Change:** `create <path> --sdk-path <dir>` is accepted. Flags are now parsed per command, so `--pack` on `create` and `--sdk-path` on `open` are rejected.
- [ ] **Replacement:**

```zig
const std = @import("std");
const fusion = @import("fusion_runtime");

const default_project_name = "Fusion Game Example";

pub const Options = struct {
    root_path: []const u8 = ".",
    create_project: bool = false,
    project_name: []const u8 = default_project_name,
    /// `create <path> --sdk-path <dir>` points the new project's game package
    /// at a local SDK checkout instead of the published one.
    sdk_path: ?[]const u8 = null,
    /// `open <path> --pack` loads cooked assets from the project's pack, the
    /// way a shipped game does, instead of the loose cooked directory.
    asset_source: fusion.AssetSource = .loose,
};

pub fn parse(args: []const []const u8) !Options {
    var options: Options = .{};

    if (args.len == 1) {
        return error.MissingProjectPath;
    }

    if (args.len == 2) {
        if (std.mem.eql(u8, args[1], "create") or std.mem.eql(u8, args[1], "open")) {
            return error.MissingProjectPath;
        }
        return error.UnknownArgument;
    }

    options.root_path = args[2];
    const flags = args[3..];
    if (std.mem.eql(u8, args[1], "create")) {
        options.create_project = true;
        switch (flags.len) {
            0 => {},
            1 => return if (std.mem.eql(u8, flags[0], "--sdk-path")) error.MissingSdkPath else error.UnknownArgument,
            2 => {
                if (!std.mem.eql(u8, flags[0], "--sdk-path")) return error.UnknownArgument;
                options.sdk_path = flags[1];
            },
            else => return error.UnknownArgument,
        }
    } else if (std.mem.eql(u8, args[1], "open")) {
        switch (flags.len) {
            0 => {},
            1 => {
                if (!std.mem.eql(u8, flags[0], "--pack")) return error.UnknownArgument;
                options.asset_source = .pack;
            },
            else => return error.UnknownArgument,
        }
    } else {
        return error.UnknownArgument;
    }

    return options;
}

pub fn absoluteProjectRoot(allocator: std.mem.Allocator, io: std.Io, root: []const u8) ![:0]u8 {
    if (std.fs.path.isAbsolute(root)) {
        return allocator.dupeSentinel(u8, root, '\x00');
    }

    return std.Io.Dir.cwd().realPathFileAlloc(io, root, allocator);
}

const testing = std.testing;

test "parse rejects a missing project path" {
    try testing.expectError(error.MissingProjectPath, parse(&.{"fusion-editor"}));
}

test "parse create command selects create mode" {
    const options = try parse(&.{ "fusion-editor", "create", "/tmp/project" });

    try testing.expectEqualStrings("/tmp/project", options.root_path);
    try testing.expect(options.create_project);
    try testing.expect(options.sdk_path == null);
}

test "parse create --sdk-path selects a local SDK checkout" {
    const options = try parse(&.{ "fusion-editor", "create", "/tmp/project", "--sdk-path", "../fusion-sdk" });

    try testing.expect(options.create_project);
    try testing.expectEqualStrings("../fusion-sdk", options.sdk_path.?);
    try testing.expectError(error.MissingSdkPath, parse(&.{ "fusion-editor", "create", "/tmp/project", "--sdk-path" }));
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "create", "/tmp/project", "--sdk-path", "a", "b" }));
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "open", "/tmp/project", "--sdk-path", "a" }));
}

test "parse open command selects open mode" {
    const options = try parse(&.{ "fusion-editor", "open", "/tmp/project" });

    try testing.expectEqualStrings("/tmp/project", options.root_path);
    try testing.expect(!options.create_project);
}

test "parse rejects commands without a project path" {
    try testing.expectError(error.MissingProjectPath, parse(&.{ "fusion-editor", "create" }));
    try testing.expectError(error.MissingProjectPath, parse(&.{ "fusion-editor", "open" }));
}

test "parse rejects unknown arguments" {
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "wat" }));
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "wat", "/tmp/project" }));
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "open", "/tmp/project", "extra" }));
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "create", "/tmp/project", "--pack" }));
    try testing.expectError(error.UnknownArgument, parse(&.{ "fusion-editor", "open", "/tmp/project", "--pack", "extra" }));
}

test "parse open --pack loads assets from the project's pack" {
    const options = try parse(&.{ "fusion-editor", "open", "/tmp/project", "--pack" });
    try testing.expectEqualStrings("/tmp/project", options.root_path);
    try testing.expectEqual(fusion.AssetSource.pack, options.asset_source);
    try testing.expectEqual(fusion.AssetSource.loose, (try parse(&.{ "fusion-editor", "open", "/tmp/project" })).asset_source);
}
```

- [ ] **Verify:** Nothing to run yet.

## 20. Wire the application and `main`

- [ ] **Location:** `fusion-editor/src/editor/application.zig` — the import list.
- [ ] **Add this directly below `const actions = @import("actions.zig");`:**

```zig
const GameCode = @import("game_code.zig");
```

- [ ] **Location:** `fusion-editor/src/editor/application.zig` — everything from `const Runtime = fusion.Runtime(Game.definition);` down to, but not including, `const NativeMenuContext = struct {`.
- [ ] **Change:** The `lib` field becomes `game: GameCode`. `init` adopts an existing library without building. `run` adds a Game menu, calls `SceneController.update` once per frame before `beginFrame`, and routes a failing game update to `failSession`. `switchProject` no longer refuses when a library is loaded.
- [ ] **Why:** `update` runs before `beginFrame` so a session swap happens on a frame boundary, never between input processing and simulation.
- [ ] **Why:** `app.update()` used to be called with `try`, so one failing game update exited the editor. It now ends the session and logs.
- [ ] **Why:** Teardown order matters in two places. In `deinit`, the runtime goes before `GameCode` because sessions call into the library until they are destroyed. In `switchProject`, the two `errdefer`s are registered so the runtime unwinds first.
- [ ] **Replace that whole region with:**

```zig
const Runtime = fusion.Runtime(Game.definition);
pub const EditorApplication = @This();

project: ProjectState,
app: *fusion.Application(Game.definition),
/// Builds and holds the game library. Destroyed after the runtime, whose
/// sessions call into the library until then.
game: GameCode,
io: std.Io,
allocator: std.mem.Allocator,
/// Kept when switching projects.
asset_source: fusion.AssetSource,

pub fn init(allocator: std.mem.Allocator, io: std.Io, root_path: []const u8, asset_source: fusion.AssetSource) !EditorApplication {
    var project = try ProjectState.init(allocator, io, root_path, asset_source);
    errdefer project.deinit(allocator, io);

    const App = fusion.Application(Game.definition);
    const app = try App.init(allocator, io, .{
        .width = null,
        .height = null,
        .title = "Fusion Editor",
    }, project.project);
    errdefer app.deinit();

    var game = GameCode.init(allocator, io, project.project);
    errdefer game.deinit();
    try adoptExistingLibrary(&game, app.runtime);

    return .{
        .project = project,
        .app = app,
        .game = game,
        .io = io,
        .allocator = allocator,
        .asset_source = asset_source,
    };
}

/// Gives `runtime` the components of a library left by an earlier build, so
/// the project's scenes load with their game data. Nothing is built here.
fn adoptExistingLibrary(game: *GameCode, runtime: *Runtime) !void {
    const library = game.loadExisting() orelse return;
    runtime.setGameLibrary(library) catch |err| {
        log.warn("existing game library was rejected ({s}); press Play to rebuild it", .{@errorName(err)});
        return;
    };
}

pub fn deinit(self: *EditorApplication) void {
    self.game.cancelBuild();
    self.app.deinit();
    self.game.deinit();
    self.project.deinit(self.allocator, self.io);
    self.* = undefined;
}

pub fn run(self: *EditorApplication) !void {
    const app = self.app;
    const native_ui_scale = xwaylandScaleFactor();
    app.setDebugStatsEnabled(true);
    try app.start();

    const editor_context = try EditorContext.create(
        self.allocator,
        self.io,
        self.project.project,
        app.runtime,
        &self.game,
    );
    defer editor_context.destroy();

    var native_menu_context = NativeMenuContext{ .registry = editor_context.actionRegistry(), .window = app.window };
    const window_handle = try app.window.nativeMenuWindowHandle();
    var native_menu = try native_ui.NativeMenu.init(window_handle, "Fusion Editor", &native_menu_context, nativeMenuAction);
    defer native_menu.deinit();

    const file = try native_menu.addMenu("File");
    try native_menu.addItem(file, "New Project", actions.ids.new_project);
    try native_menu.addItem(file, "Open Project", actions.ids.open_project);
    try native_menu.addItem(file, "Save", actions.ids.save_project);

    const game_menu = try native_menu.addMenu("Game");
    try native_menu.addItem(game_menu, "Play", actions.ids.play);
    try native_menu.addItem(game_menu, "Pause", actions.ids.pause);
    try native_menu.addItem(game_menu, "Stop", actions.ids.stop);
    try native_menu.addItem(game_menu, "Build", actions.ids.build_game);

    var ui_renderer = try ui.OpenGlRenderer.init(self.allocator, fusion.Window.getProcAddress);
    defer ui_renderer.deinit();

    const font_bytes = @embedFile("../resources/fonts/Inter-Regular.ttf");
    var font_atlas = try ui.FontAtlas.init(self.allocator, font_bytes, 1024, 1024);
    defer font_atlas.deinit();
    try font_atlas.prewarmAscii(&.{ 10, 11, 12, 13, 14, 16, 18 }, native_ui_scale);

    var icons = try Icons.init(&ui_renderer, self.allocator);
    defer icons.deinit(&ui_renderer);

    var ui_state = try ui.Ui.init(self.allocator);
    defer ui_state.deinit();
    ui_state.setFontAtlas(&font_atlas);

    var viewport_target = try ViewportTarget.init(&app.runtime.renderer.device);
    defer viewport_target.deinit();

    var viewport_texture = try ui_renderer.registerExternalTexture(viewport_target.nativeTextureId());
    defer ui_renderer.destroyTexture(&viewport_texture);
    var viewport_binding = viewport.TextureBinding{ .texture = viewport_texture };

    var editor = try EditorUi.init(self.allocator, &ui_state, .{
        .context = editor_context,
        .viewport_texture = &viewport_binding,
        .icons = icons,
    });
    defer editor.deinit(&ui_state);

    var ui_backend = Backend.init(self.allocator, &ui_renderer);
    defer ui_backend.deinit();

    while (app.window.shouldCloseWindow()) {
        native_menu.poll();

        if (editor_context.takeCommand()) |command| switch (command) {
            .switch_project => |root_path| {
                self.switchProject(
                    root_path,
                    editor_context,
                    &ui_renderer,
                    &viewport_target,
                    &viewport_texture,
                    &viewport_binding,
                ) catch |err| log.err("Failed to switch project: {}", .{err});
                self.allocator.free(root_path);
            },
        };

        // Picks up a finished game build: may replace the authoring world
        // and start or restart the play session.
        try editor_context.sceneController().update();

        const window_size = app.window.getWindowSize();
        const runtime_events = app.beginFrame();
        const frame = try ui_backend.beginFrame(.{
            .window = app.window,
            .window_size = Backend.toUiSize(window_size, native_ui_scale),
            .framebuffer_size = Backend.toPixelSize(app.window.getFramebufferSize()),
            .ui_scale = native_ui_scale,
            .dt = app.deltaTime(),
        }, runtime_events);
        try ui_state.beginFrame(frame.toBeginFrame());

        _ = try editor.dockSpace(&ui_state, frame.window_size);
        try editor.update(&ui_state, .{ .debug_stats = app.debugStats() });
        Backend.setCursor(app.window, ui_state.requestedCursor());

        ui_state.setTextRasterScale(frame.text_raster_scale);
        try ui_state.endFrame();
        // endFrame can lazily rasterize new glyphs; upload them before this
        // frame's draw instead of leaving them blank until the next frame.
        try ui_renderer.syncFontAtlas(&font_atlas);

        const viewport_rect = editor.viewportRect();
        _ = try viewport_target.ensureSize(viewport_rect, frame.text_raster_scale);
        var input_capture = ui_state.inputCapture();
        input_capture.wants_mouse = input_capture.wants_mouse or editor.isInteracting();
        editor_context.sceneController().sceneInputCapture().processSceneEvents(
            app.input(),
            runtime_events,
            viewport_rect,
            ui_state.mousePosition(),
            input_capture,
        );

        switch (editor_context.sceneController().playState()) {
            // A game that fails mid-frame ends its session, not the editor.
            .Play => app.update() catch |err| editor_context.sceneController().failSession(err),
            .Pause, .Stop => try app.updateWithSchedule(Game.editor_schedule_override),
        }
        if (viewport_target.renderTarget()) |target| try app.renderScene(target);

        try ui_renderer.render(ui_state.drawData());
        try ui_renderer.endFrame();
        app.present();
    }
}

fn switchProject(
    self: *EditorApplication,
    root_path: []const u8,
    editor_context: *EditorContext,
    ui_renderer: *ui.OpenGlRenderer,
    viewport_target: *ViewportTarget,
    viewport_texture: *ui.TextureHandle,
    viewport_binding: *viewport.TextureBinding,
) !void {
    // Nothing of the current project may keep running game code or building.
    editor_context.sceneController().shutdownPlay();

    var next_project = try ProjectState.init(self.allocator, self.io, root_path, self.asset_source);
    errdefer next_project.deinit(self.allocator, self.io);

    const next_runtime = try Runtime.init(self.allocator, self.io, next_project.project);
    var next_game = GameCode.init(self.allocator, self.io, next_project.project);
    // Registered in this order so that on failure the runtime is destroyed
    // before the library its world took components from is closed.
    errdefer next_game.deinit();
    errdefer next_runtime.deinit();

    try adoptExistingLibrary(&next_game, next_runtime);
    try next_runtime.start();
    next_runtime.setDebugStatsEnabled(true);

    const next_playback = try SceneController.preparePlayback(next_runtime);
    var next_viewport_target = try ViewportTarget.init(&next_runtime.renderer.device);
    errdefer next_viewport_target.deinit();
    var next_viewport_texture = try ui_renderer.registerExternalTexture(next_viewport_target.nativeTextureId());
    errdefer ui_renderer.destroyTexture(&next_viewport_texture);

    const previous_runtime = self.app.runtime;
    var previous_project = self.project;
    var previous_game = self.game;
    var previous_viewport_target = viewport_target.*;
    var previous_viewport_texture = viewport_texture.*;

    self.project = next_project;
    self.app.runtime = next_runtime;
    // The scene controller points at `self.game`, which keeps its address.
    self.game = next_game;
    viewport_target.* = next_viewport_target;
    viewport_texture.* = next_viewport_texture;
    viewport_binding.replace(next_viewport_texture);
    editor_context.rebind(self.project.project, next_runtime, next_playback);

    ui_renderer.destroyTexture(&previous_viewport_texture);
    previous_viewport_target.deinit();
    previous_runtime.deinit();
    previous_game.deinit();
    previous_project.deinit(self.allocator, self.io);
}
```

- [ ] **Location:** `fusion-editor/src/main.zig` — replace the complete file.
- [ ] **Change:** `std_options` installs the console's `logFn`. `create` passes the SDK source through and reports failure instead of propagating it. The test block now pulls in `actions/root.zig` and `ui/console.zig`.
- [ ] **Replacement:**

```zig
const builtin = @import("builtin");
const std = @import("std");

const EditorApplication = @import("editor/application.zig");
const ConsoleLog = @import("editor/console_log.zig");
const actions = @import("actions/root.zig");
const log = @import("utilities/log.zig");
const cli = @import("cli/root.zig");

/// Routes every `std.log` message to the Console panel as well as stderr.
pub const std_options: std.Options = .{
    .logFn = ConsoleLog.logFn,
};

inline fn allocator(gpa: std.mem.Allocator) std.mem.Allocator {
    if (builtin.mode == .Debug) {
        return gpa;
    }

    return std.heap.smp_allocator;
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = cli.parse(args) catch |err| {
        log.err("Invalid editor arguments: {}", .{err});
        return;
    };

    const project_root = try cli.absoluteProjectRoot(init.gpa, init.io, options.root_path);
    defer init.gpa.free(project_root);

    if (options.create_project) {
        const sdk_path = if (options.sdk_path) |path| try cli.absoluteProjectRoot(init.gpa, init.io, path) else null;
        defer if (sdk_path) |path| init.gpa.free(path);

        actions.createProject(init.gpa, init.io, project_root, .{
            .name = options.project_name,
            .sdk = if (sdk_path) |path| .{ .path = path } else actions.template.default_sdk,
        }) catch |err| log.err("Failed to create project: {}", .{err});
        return;
    }

    var editor_application = EditorApplication.init(init.gpa, init.io, project_root, options.asset_source) catch |err| {
        log.err("Failed to initialize editor: {}", .{err});
        return;
    };
    defer editor_application.deinit();

    editor_application.run() catch |err| log.err("Editor failed: {}", .{err});
}

test {
    _ = @import("actions/root.zig");
    _ = @import("cli/root.zig");
    _ = @import("editor_camera.zig");
    _ = @import("editor/application.zig");
    _ = @import("state/play_state.zig");
    _ = @import("ui/console.zig");
    _ = @import("ui/scene_input.zig");
    _ = @import("platform/native_file_dialog.zig");
    _ = @import("ui/viewport.zig");
    _ = @import("viewport_target.zig");
}
```

- [ ] **Verify:**

```sh
cd fusion-editor
zig build check test --summary all
```

- [ ] Expect 62 passing tests and no compile errors.

---

# Wrap-up

## 21. Update the docs, then re-pin the SDK

- [ ] **Location:** `fusion-sdk/README.md` — the `## Gameplay` and `## MVP scope` sections.
- [ ] **Replace both sections, from the `## Gameplay` heading down to, but not including, `Use the SDK and dependency versions shipped with the engine.`, with:**

````markdown
## Gameplay

Build the game table with `sdk.game` and export it with `sdk.exportGame`, as
shown in `sandbox-game/src/root.zig`. Every field is optional:

```zig
pub const module = sdk.game(.{
    .components = &.{ Movement, Bullet },
    .start = start, // fn (sdk.World) !void
    .update = update, // fn (sdk.World, *const sdk.Frame) !void
    .stop = stop, // fn (sdk.World) !void
});
```

`start` runs once when a play session begins, after the scene has spawned.
`update` runs every fixed simulation step. `stop` runs once before the session's
world is destroyed. An error returned from any of them is logged and ends the
session.

The library stays loaded between sessions, so module-level variables keep their
values from one Play to the next. Reset them in `start`.

### Queries

```zig
var query = try world.query(.{
    .read = &.{Movement},
    .write = &.{sdk.components.TransformComponent},
});
while (try query.each()) |row| {
    const movement = try row.read(Movement);
    var transform = try row.read(sdk.components.TransformComponent);
    transform.position.x += movement.speed * frame.seconds;
    try row.write(sdk.components.TransformComponent, transform);
}
```

Reads return values; writes explicitly commit them. A row is valid until the
next `each`. No component pointers or ECS objects cross the library boundary.
Only types in the query's write set can be written through its typed API. The
host records normal ECS change ticks.

### Creating and removing entities

```zig
const bullet = try world.spawn(.{
    sdk.components.TransformComponent{ .position = origin },
    Bullet{ .speed = 12 },
});
try world.add(bullet, Lifetime{ .seconds = 2 });
try world.remove(bullet, Lifetime);
try world.despawn(bullet);
try row.despawn(); // the entity a query is currently on
```

`spawn`, `despawn`, `add`, and `remove` are queued and applied when the current
callback returns, so they are safe inside a query loop. A spawned entity's
handle is valid immediately, but it has no components, and appears in no query
and no `get`, until then. If the callback returns an error, everything it queued
is discarded and anything it spawned is removed.

Pass typed values (`Bullet{ ... }`), not anonymous literals: the component is
identified by the value's type.

An `Entity` is valid for one play session. Never store one in a component that
is saved to a scene.

### One entity at a time

```zig
if (try world.get(target, Health)) |health| {
    try world.set(target, Health{ .points = health.points - 1 });
}
```

`get` returns `null` if the entity is gone or lacks the component. `set`
overwrites an existing component immediately and fails with
`error.ComponentNotFound` otherwise; use `add` to attach a new one.

### Input

`sdk.Frame` carries the step's `seconds`, held keys and mouse buttons
(`isKeyDown`, `isMouseDown`), edges that are true for exactly one step
(`wasKeyPressed`, `wasKeyReleased`, `wasMousePressed`, `wasMouseReleased`), and
`mouse_position`, `mouse_delta`, and `mouse_scroll`.

### Logging

```zig
world.log(.info, "spawned {d} bullets", .{count});
```

Lines appear in the editor's Console. Messages longer than
`abi.max_log_message` bytes are truncated.

## Current limits

- Game components use default-initializable, fixed-size fields: bool, i32, u32,
  f32, Vec2, Vec3, Quat, asset IDs, and scene entity IDs with existing schema
  hints. Strings, containers, pointers, custom enums, and transient fields are
  not supported in registered component schemas yet.
- Queries match all declared read/write types, copy component values, and make
  one host call per read or write.
- A `SceneEntityId` field cannot yet be resolved to an `Entity`.
- `mouse_position` is in window pixels. In the editor that is the editor
  window, not the viewport.
- There is no resource API and no gamepad input.
- Native library loading supports Linux and macOS; Linux is tested. A native
  panic in game code still terminates the host process.

````

- [ ] **Location:** `fusion-editor/README.md` — directly below the code block under `## Usage`.
- [ ] **Add this paragraph:**

```markdown
`create` writes a manifest, a default scene, and a game package (`build.zig`,
`src/game.zig`). Press Play to build and run it; compile errors appear in the
Console. To build the game against a local SDK checkout instead of the pinned
one, use `create ../game --sdk-path ../fusion-sdk`.
```

- [ ] **Location:** `sandbox-game/README.md` — the end of the file.
- [ ] **Add this:**

```markdown

You do not have to build by hand to play: the editor runs `zig build` here when
you press Play. Add a Projectile Launcher component to an entity with a mesh
and press Space while playing to see gameplay spawn and despawn entities.
```

- [ ] **Location:** `docs/dynamic-game-architecture/README.md` — the first paragraph.
- [ ] **Replace** `Reviewed against the current workspace on 2026-09-11. These are implementation plans; the dynamic API, SDK, and player described here are not implemented. See [the repository audit](AUDIT.md) for evidence and verification.` **with:**

```markdown
Reviewed against the current workspace on 2026-09-11. Since then the SDK, the
ABI host, module loading, per-session play worlds, and build-on-Play have been
implemented in a simpler form than plans 01–07 and 10 describe: row-copy
queries rather than chunk visitors, and a rebuilt authoring world rather than a
separate document service. The player (plan 09) is not implemented. See
[the repository audit](AUDIT.md) for the original evidence.
```

- [ ] **Change:** Publish the SDK and put the pins back. Do this only after goal 22 passes with the path dependencies.
- [ ] Commit and push `fusion-sdk`. Note the commit hash.
- [ ] In `fusion-runtime`, run `zig fetch --save=fusion_sdk "git+https://github.com/Fusion-Engine-Labs/fusion-sdk.git#<commit>"`. This rewrites the `.fusion_sdk` entry in `build.zig.zon` with the URL and its hash.
- [ ] Run the same command in `sandbox-game`.
- [ ] **Location:** `fusion-editor/src/actions/project_template.zig` — `default_sdk`.
- [ ] Copy the `.url` and `.hash` strings from the `.fusion_sdk` entry `zig fetch` just wrote in `fusion-runtime/build.zig.zon` into `default_sdk`, replacing both existing strings.
- [ ] **Why:** A scaffolded game built against any other SDK revision is rejected at load by the ABI version check.
- [ ] **Verify:** `zig build test` passes in `fusion-runtime` and `sandbox-game` with the pins in place, and `grep -n '"../fusion-sdk"' fusion-runtime/build.zig.zon sandbox-game/build.zig.zon` prints nothing.

## 22. Validate

- [ ] **Format exactly the files this plan touched:**

```sh
zig fmt --check \
  fusion-sdk/src/abi.zig fusion-sdk/src/mouse.zig fusion-sdk/src/root.zig fusion-sdk/src/root_test.zig \
  fusion-runtime/src/core/event.zig fusion-runtime/src/core/input.zig \
  fusion-runtime/src/core/game_host.zig fusion-runtime/src/core/game_module.zig \
  fusion-runtime/src/core/session.zig fusion-runtime/src/core/runtime.zig \
  fusion-runtime/src/scene/runtime_instance.zig fusion-runtime/src/scene/loaded_scene.zig \
  fusion-runtime/src/ecs/world.zig fusion-runtime/src/project/project.zig \
  fusion-runtime/src/graphics/renderer.zig fusion-runtime/src/root.zig \
  fusion-runtime/tests/game_library.zig \
  sandbox-game/src/game_components.zig sandbox-game/src/game_systems.zig sandbox-game/src/game.zig \
  fusion-editor/src/main.zig fusion-editor/src/cli/root.zig \
  fusion-editor/src/actions/root.zig fusion-editor/src/actions/project_template.zig \
  fusion-editor/src/editor/console_log.zig fusion-editor/src/editor/game_code.zig \
  fusion-editor/src/editor/scene_controller.zig fusion-editor/src/editor/context.zig \
  fusion-editor/src/editor/actions.zig fusion-editor/src/editor/application.zig \
  fusion-editor/src/state/play_state.zig \
  fusion-editor/src/ui/console.zig fusion-editor/src/ui/editor_ui.zig fusion-editor/src/ui/inspector.zig
```

- [ ] Expect no output. Three other editor files (`ui/scene.zig`, `ui/viewport.zig`, `ui/zgui_runtime_backend.zig`) already fail `zig fmt --check` on 0.17 and are not part of this change.
- [ ] **Run every suite:**

```sh
(cd fusion-sdk && zig build test --summary all)
(cd sandbox-game && zig build test --summary all && zig build)
(cd fusion-runtime && zig build test --summary all)
(cd fusion-runtime && zig build test-game -Dgame-library=../sandbox-game/zig-out/lib/libsandbox-game.so --summary all)
(cd fusion-editor && zig build check test --summary all)
```

- [ ] Expect 55, 6, 109, 2, and 62 passing tests.
- [ ] **Prove the old paths are gone:**

```sh
grep -rn "resetActiveScene\|openGameLibrary\|GameProjectSwitchNotSupported\|playback\.scene_camera\|Host\.init(\|runtime\.world\b\|runtime\.schemas\b" \
  fusion-runtime/src fusion-runtime/tests fusion-editor/src fusion-sdk/src sandbox-game/src
grep -rn "sdk\.game(&" fusion-sdk sandbox-game --include=*.zig --include=*.md \
  --exclude-dir=zig-pkg --exclude-dir=.zig-cache --exclude-dir=zig-out
```

- [ ] Expect no output from either.
- [ ] **Scaffold and build a project from the command line:**

```sh
mkdir /tmp/fusion-new-game
cd fusion-editor
zig build run -- create /tmp/fusion-new-game --sdk-path ../fusion-sdk
(cd /tmp/fusion-new-game && zig build test --summary all && zig build && ls zig-out/lib)
```

- [ ] Expect 2 passing tests and `libgame.so`. Running `create` on the same directory again must print `Failed to create project: error.ProjectAlreadyExists`.
- [ ] **Click through the scaffolded project.** Run `zig build run -- open /tmp/fusion-new-game`. None of the following has been done by anyone yet.
- [ ] The editor opens. The Console shows a warning that entity 'Spinner' has a component with no registered schema, and a line saying the game library has not been built yet.
- [ ] Press Play. The Console shows `building game: zig build`, then `game build succeeded`, then `game: game started`. The Play button is disabled while the build runs.
- [ ] Select Spinner. The Inspector now shows a Spin component.
- [ ] Press Pause, fly the camera, press Play. The game resumes without a new build line in the Console.
- [ ] Press Stop. The viewport returns to the editor camera's view.
- [ ] Break `src/game.zig` (delete a semicolon), press Play. The Console tab title becomes `Console (N errors)`, the compiler error is listed, and the editor stays stopped. Fix the file and press Play; it builds and runs.
- [ ] While playing, change `"game started"` in `src/game.zig` and choose Game → Build. The session restarts and the new text is logged.
- [ ] **Click through the sandbox.** Run `zig build run -- open ../sandbox-game`.
- [ ] Select the monkey, Add component → Projectile Launcher, save.
- [ ] Press Play, click in the viewport, press Space several times. Small monkeys fly forward and disappear after two seconds.
- [ ] Press Stop while projectiles are in flight, then Play again. No projectiles from the previous session are present.
- [ ] File → Open Project, choose `/tmp/fusion-new-game`. The editor switches projects without the old "project switch not supported" error.
- [ ] **Verify:** Every box above is ticked, and `git status` in each repo shows only the files named in goals 1–21.
