# Implementation checklist — 01: a small ABI owned by the SDK

Plan 01 of the dynamic-game architecture: a dependency-free `fusion_abi` module in a new `fusion-sdk/` repository, its C mirror, executable layout checks, a real static/dynamic entry fixture, and the runtime binding that proves engine storage matches what games are handed.

**Read this first:** goals 1–10 only create files. Nothing is runnable until goal 11 writes `build.zig`. Each Zig ABI file can be checked on its own with `zig test <path>` as you go, because none of them import anything but `std` and their siblings. The tree is never broken — no existing code changes until goal 12, and that goal's edits are additive.

Everything in this plan was compiled and run against Zig 0.16.0, the pinned `zcs-0.0.0-ypv9mzQrAQ...`, and the current `fusion-sdk` / `zimp` / `fusion-runtime` / `fusion-editor` checkouts. Measured end state: **SDK 53, zimp 654, runtime 149, editor 49** tests passing.

**Scope note — this plan also moves the runtime onto local zimp.** Goal 12 makes `zimp.Uuid` an `extern struct`, which is what lets every engine component be an `extern struct` with a language-guaranteed C layout instead of an asserted one. Because the runtime currently pins zimp by git hash at `80b76da`, and that commit is not present in the local `zimp/` checkout, adopting the change means switching to the sibling working tree. That is a real dependency bump bundled into this plan; goal 12 says exactly what it costs and how to undo it.

---

## 1. Create the `fusion-sdk` repository skeleton

- [ ] **Location:** new directory `/home/jparsons/repos/fusion/fusion-sdk/`, a sibling of `fusion-runtime/`.
- [ ] **Why the sibling path matters:** goal 12 adds `.fusion_sdk = .{ .path = "../fusion-sdk" }` to the runtime's `build.zig.zon`, exactly how `fusion-editor` already depends on `fusion-runtime`. The directory name is load-bearing.
- [ ] **Change:** create the directory tree and initialize a git repository.

```sh
mkdir -p /home/jparsons/repos/fusion/fusion-sdk/src/abi
mkdir -p /home/jparsons/repos/fusion/fusion-sdk/include
mkdir -p /home/jparsons/repos/fusion/fusion-sdk/test
cd /home/jparsons/repos/fusion/fusion-sdk && git init
```

- [ ] **Add `fusion-sdk/build.zig.zon`:**

```zig
.{
    .name = .fusion_sdk,
    .version = "0.0.0",
    .fingerprint = 0x783eaeb3a66da556,
    .minimum_zig_version = "0.16.0",
    .dependencies = .{},
    .paths = .{
        "build.zig",
        "build.zig.zon",
        "src",
        "include",
        "test",
        "README.md",
    },
}
```

- [ ] **Decision:** `.dependencies` stays empty forever. The ABI's whole value is that it imports nothing; a dependency added here silently becomes a dependency of every game. `LICENSE` is left out of `.paths` so this plan is self-contained — add it, and the path entry, when you copy one in from `fusion-runtime/`.
- [ ] **If Zig rejects the fingerprint** (it does this when the value does not match the package name's hash), it prints the correct value. Paste that value in and continue; the rest of the plan is unaffected.
- [ ] **Add `fusion-sdk/.gitignore`:**

```text
.zig-cache/
zig-out/
```

- [ ] **Add `fusion-sdk/README.md`:**

````markdown
# fusion-sdk

Two modules:

- **`fusion_abi`** — the C-compatible game/host contract. Imports nothing but
  the Zig standard library. `include/fusion_game.h` is its C mirror, and
  `zig build test` compares the two compilers' actual layouts.
- **`fusion`** — the ergonomic module a game imports. Typed re-exports and the
  storage conversions the ABI requires.

ABI revision 1 requires exact matching. A change to any table, nested struct,
enum meaning, storage contract, or callback semantic bumps `abi_version`.

```sh
zig build test    # ABI, SDK, C layout, and static/dynamic entry tests
zig build check   # compile-only check
```
````

- [ ] **Verify:** `ls fusion-sdk` shows `build.zig.zon`, `README.md`, `include/`, `src/abi/`, `test/`.

## 2. Write the ABI primitives

- [ ] **Location:** new file `fusion-sdk/src/abi/types.zig` — the complete file.
- [ ] **Change:** the revision constant, magic, `Header`, the two byte views, raw `Uuid`, session-local handles, `Result`, the fixed vector/quaternion storage types, the configurable limits, and the validation helpers everything else calls.
- [ ] **Why `Uuid` is raw bytes:** the ABI must not know about zimp's nominal `AssetId`/`SceneEntityId` wrappers. The runtime converts explicitly at its own boundary (`zimp.Uuid.fromBytes`), which goal 12 exercises.
- [ ] **Why `parseComptime` has no runtime sibling:** the ABI carries bytes, never text. Text parsing is host work, and a runtime parser here would invite plugins to ship strings.
- [ ] **Replacement:**

```zig
//! Dependency-free primitives shared by every Fusion game/host boundary type.
//!
//! Nothing in `fusion_abi` may import the runtime, zcs, zimp, zGUI, or any
//! graphics library. The only import allowed is the Zig standard library.

const std = @import("std");

/// Bumped whenever any table, nested struct, enum meaning, storage contract,
/// or callback semantic in this module changes. Host and game must match
/// exactly; there is no append-only negotiation yet.
pub const abi_version: u32 = 1;

/// Published constant at offset zero of every ABI table: 'F', 'U', 'S', 0.
pub const magic: u32 = 0x5355_4600;

/// Fixed prefix of every ABI table. Validate it before reading any field
/// beyond it.
pub const Header = extern struct {
    magic: u32 = magic,
    abi_version: u32 = abi_version,
    struct_size: u32,
    reserved: u32 = 0,
};

/// Borrowed immutable pointer/count view. An empty view may carry a null
/// pointer; a positive length must not.
pub const Bytes = extern struct {
    ptr: ?[*]const u8 = null,
    len: usize = 0,

    pub const empty: Bytes = .{};

    pub fn fromSlice(slice: []const u8) Bytes {
        return .{ .ptr = slice.ptr, .len = slice.len };
    }

    pub fn asSlice(self: Bytes) ?[]const u8 {
        if (self.len == 0) return &.{};
        const ptr = self.ptr orelse return null;
        return ptr[0..self.len];
    }
};

/// Borrowed mutable pointer/count view with the same null rules as `Bytes`.
pub const MutBytes = extern struct {
    ptr: ?[*]u8 = null,
    len: usize = 0,

    pub const empty: MutBytes = .{};

    pub fn fromSlice(slice: []u8) MutBytes {
        return .{ .ptr = slice.ptr, .len = slice.len };
    }

    pub fn asSlice(self: MutBytes) ?[]u8 {
        if (self.len == 0) return &.{};
        const ptr = self.ptr orelse return null;
        return ptr[0..self.len];
    }
};

/// Raw 16-byte UUID. The ABI never uses zimp's nominal id wrappers; the host
/// converts explicitly at its own boundary.
pub const Uuid = extern struct {
    bytes: [16]u8,

    pub const zero: Uuid = .{ .bytes = [_]u8{0} ** 16 };

    pub fn eql(self: Uuid, other: Uuid) bool {
        return std.mem.eql(u8, &self.bytes, &other.bytes);
    }

    pub fn isZero(self: Uuid) bool {
        return self.eql(zero);
    }

    /// Parse canonical `8-4-4-4-12` lowercase or uppercase text at compile
    /// time. Runtime parsing is deliberately not offered: the ABI carries
    /// bytes, and text handling belongs to the host.
    pub fn parseComptime(comptime text: []const u8) Uuid {
        const parsed = comptime blk: {
            if (text.len != 36) @compileError("uuid must be 36 characters: " ++ text);
            var out: [16]u8 = undefined;
            var byte: usize = 0;
            var i: usize = 0;
            while (i < text.len) {
                if (i == 8 or i == 13 or i == 18 or i == 23) {
                    if (text[i] != '-') @compileError("uuid is missing a dash: " ++ text);
                    i += 1;
                    continue;
                }
                out[byte] = (nibble(text[i]) << 4) | nibble(text[i + 1]);
                byte += 1;
                i += 2;
            }
            break :blk out;
        };
        return .{ .bytes = parsed };
    }

    fn nibble(comptime ch: u8) u8 {
        return switch (ch) {
            '0'...'9' => ch - '0',
            'a'...'f' => ch - 'a' + 10,
            'A'...'F' => ch - 'A' + 10,
            else => @compileError("uuid contains a non-hex character"),
        };
    }
};

/// Session-local entity handle. Zero is nil and never refers to an entity.
/// Never persist it and never carry it across Stop.
pub const Entity = u64;

/// Session-local component ordinal. Zero is invalid.
pub const ComponentId = u32;

pub const Result = enum(u32) {
    ok = 0,
    failed = 1,
    invalid_argument = 2,
    invalid_handle = 3,
    not_found = 4,
    incompatible = 5,
    out_of_memory = 6,
    query_conflict = 7,
    limit_exceeded = 8,
    _,
};

pub const Vec2 = extern struct {
    x: f32 = 0,
    y: f32 = 0,

    pub const zero: Vec2 = .{};
};

pub const Vec3 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub const zero: Vec3 = .{};
    pub const one: Vec3 = .{ .x = 1, .y = 1, .z = 1 };
};

pub const Quat = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,
    w: f32 = 1,

    pub const identity: Quat = .{};
};

/// Initial configurable ceilings. They bound host copies of plugin metadata;
/// they do not prove a component combination fits a zcs chunk row.
pub const limits = struct {
    pub const max_custom_components: u32 = 1024;
    pub const max_fields_per_component: u32 = 256;
    pub const max_component_size: u32 = 4096;
    pub const max_component_alignment: u32 = 64;
    pub const max_query_terms: u32 = 64;
    pub const max_copied_metadata_bytes: usize = 4 * 1024 * 1024;
};

/// True when a pointer/count pair is representable: a positive count needs a
/// non-null pointer, and `count * stride` must not overflow `usize`.
pub fn viewIsValid(ptr: ?*const anyopaque, count: usize, stride: usize) bool {
    if (count == 0) return true;
    if (ptr == null) return false;
    const total = std.math.mul(usize, count, stride) catch return false;
    return total <= std.math.maxInt(isize);
}

/// True when `addr` satisfies `alignment`, which must be a power of two.
pub fn addrIsAligned(addr: usize, alignment: u32) bool {
    if (alignment == 0 or !std.math.isPowerOfTwo(alignment)) return false;
    return addr % alignment == 0;
}

/// Validate the fixed prefix of an ABI table before reading anything after it.
pub fn validateHeader(header: *const Header, expected_size: usize) Result {
    if (header.magic != magic) return .incompatible;
    if (header.abi_version != abi_version) return .incompatible;
    if (header.struct_size != expected_size) return .incompatible;
    if (header.reserved != 0) return .incompatible;
    return .ok;
}

const testing = std.testing;

test "Header validation rejects wrong magic, revision, size, and reserved bits" {
    const good: Header = .{ .struct_size = 16 };
    try testing.expectEqual(Result.ok, validateHeader(&good, 16));

    var bad = good;
    bad.magic = 0;
    try testing.expectEqual(Result.incompatible, validateHeader(&bad, 16));

    bad = good;
    bad.abi_version = abi_version + 1;
    try testing.expectEqual(Result.incompatible, validateHeader(&bad, 16));

    bad = good;
    try testing.expectEqual(Result.incompatible, validateHeader(&bad, 24));

    bad = good;
    bad.reserved = 1;
    try testing.expectEqual(Result.incompatible, validateHeader(&bad, 16));
}

test "empty views may be null but positive counts may not" {
    try testing.expect(viewIsValid(null, 0, 4));
    try testing.expect(!viewIsValid(null, 1, 4));

    var storage: [4]u8 = .{ 1, 2, 3, 4 };
    try testing.expect(viewIsValid(&storage, 4, 1));
    try testing.expect(!viewIsValid(&storage, std.math.maxInt(usize), 2));
}

test "Bytes round-trips a slice and normalizes an empty view" {
    const source = "fusion";
    const view = Bytes.fromSlice(source);
    try testing.expectEqualStrings(source, view.asSlice().?);
    try testing.expectEqual(@as(usize, 0), Bytes.empty.asSlice().?.len);
    const dangling: Bytes = .{ .ptr = null, .len = 3 };
    try testing.expect(dangling.asSlice() == null);
}

test "MutBytes round-trips a mutable slice" {
    var storage: [3]u8 = .{ 0, 0, 0 };
    const view = MutBytes.fromSlice(&storage);
    view.asSlice().?[1] = 7;
    try testing.expectEqual(@as(u8, 7), storage[1]);
    const dangling: MutBytes = .{ .ptr = null, .len = 1 };
    try testing.expect(dangling.asSlice() == null);
}

test "addrIsAligned rejects zero and non-power-of-two alignments" {
    try testing.expect(addrIsAligned(64, 64));
    try testing.expect(!addrIsAligned(63, 64));
    try testing.expect(!addrIsAligned(0, 0));
    try testing.expect(!addrIsAligned(0, 3));
}

test "Uuid.parseComptime matches the canonical byte order" {
    const id = Uuid.parseComptime("7fb84f38-52b6-4fd9-8c2f-fbd08c7a9001");
    try testing.expectEqual(@as(u8, 0x7f), id.bytes[0]);
    try testing.expectEqual(@as(u8, 0x52), id.bytes[4]);
    try testing.expectEqual(@as(u8, 0x01), id.bytes[15]);
    try testing.expect(!id.isZero());
    try testing.expect(Uuid.zero.isZero());
}
```

- [ ] **Verify:** `cd fusion-sdk && zig test src/abi/types.zig` prints `All 6 tests passed.`

## 3. Write the component descriptors and engine layouts

- [ ] **Location:** new file `fusion-sdk/src/abi/components.zig` — the complete file.
- [ ] **Change:** the v1 storage vocabulary, descriptor tables, the four engine component layouts with their published UUIDs and defaults, and the structural compatibility comparison the host uses when binding typed access.
- [ ] **Why the field kind owns size and alignment:** there is deliberately no per-field size in `FieldDesc`. A redundant size can disagree with the kind, and then two validators reach two different answers about the same bytes.
- [ ] **Why there is no schema hash:** `layoutsMatch` compares the canonical fields directly — size, alignment, and each numbered field's offset, kind, transient flag, asset kind, and enum vocabulary. zimp's existing `schemaHash` keeps its current persistence meaning and is untouched.
- [ ] **Decision — Transform keeps `rotation` first.** The obvious ordering is position/rotation/scale, but `zimp/src/scene/schema_descriptor.zig:schemaHash` folds fields in declaration order, and `fusion-runtime/src/ecs/components.zig:TransformComponent` declares rotation first today. Reordering would change the hash recorded for existing scenes for no gain. Field *numbers* stay 1=position, 2=rotation, 3=scale, which is what persistence actually matches on.
- [ ] **Replacement:**

```zig
//! Component descriptors, the storage vocabulary, and the engine component
//! layouts that every game binds against.

const std = @import("std");

const types = @import("types.zig");

const Bytes = types.Bytes;
const Quat = types.Quat;
const Uuid = types.Uuid;
const Vec2 = types.Vec2;
const Vec3 = types.Vec3;

/// V1 storage vocabulary. The kind alone fixes a field's size and alignment,
/// so no redundant per-field size is carried that could disagree with it.
pub const FieldKind = enum(u32) {
    /// Zig `bool` is stored as `u8`; only 0 and 1 are valid encodings.
    bool_u8 = 1,
    i32 = 2,
    u32 = 3,
    f32 = 4,
    vec2 = 5,
    vec3 = 6,
    quat = 7,
    /// Closed enums are stored as `u32` and validated against the declared
    /// entry vocabulary.
    enum_u32 = 8,
    asset_uuid = 9,
    scene_entity_uuid = 10,
    /// Session-local entity handle. Always transient; never persisted.
    entity_handle = 11,
    _,

    pub fn size(self: FieldKind) ?u32 {
        return switch (self) {
            .bool_u8 => 1,
            .i32, .u32, .f32, .enum_u32 => 4,
            .vec2 => 8,
            .vec3 => 12,
            .quat => 16,
            .asset_uuid, .scene_entity_uuid => 16,
            .entity_handle => 8,
            _ => null,
        };
    }

    pub fn alignment(self: FieldKind) ?u32 {
        return switch (self) {
            .bool_u8 => 1,
            .i32, .u32, .f32, .enum_u32, .vec2, .vec3, .quat => 4,
            .asset_uuid, .scene_entity_uuid => 1,
            .entity_handle => 8,
            _ => null,
        };
    }

    pub fn isPersistable(self: FieldKind) bool {
        return switch (self) {
            .entity_handle => false,
            else => self.size() != null,
        };
    }
};

/// Mirrors zimp's asset kind numbering. The host converts explicitly.
pub const AssetKind = enum(u32) {
    mesh = 0,
    texture = 1,
    shader_stage = 2,
    material = 3,
    _,
};

pub const field_flag_transient: u32 = 1 << 0;
pub const field_flag_has_min: u32 = 1 << 1;
pub const field_flag_has_max: u32 = 1 << 2;
pub const field_flag_has_step: u32 = 1 << 3;
pub const field_flag_readonly: u32 = 1 << 4;
pub const field_flag_hidden: u32 = 1 << 5;
/// Every bit outside this mask is reserved and must be zero.
pub const field_flags_known: u32 = 0x3f;

pub const EnumEntry = extern struct {
    value: u32,
    reserved: u32 = 0,
    name: Bytes,
    display_name: Bytes,
};

pub const FieldDesc = extern struct {
    /// Persisted, nonzero, unique within the component, never reused.
    number: u32,
    /// Byte offset inside the component's native storage.
    offset: u32,
    kind: FieldKind,
    flags: u32 = 0,
    /// Only meaningful when `kind` is `.asset_uuid`.
    asset_kind: AssetKind = .mesh,
    reserved0: u32 = 0,
    editor_min: f32 = 0,
    editor_max: f32 = 0,
    editor_step: f32 = 0,
    reserved1: u32 = 0,
    name: Bytes,
    display_name: Bytes,
    enum_entries: ?[*]const EnumEntry = null,
    enum_entry_count: usize = 0,
};

pub const ComponentDesc = extern struct {
    uuid: Uuid,
    schema_version: u32,
    /// Native storage size in bytes; zero marks a filter-only tag.
    size: u32,
    /// Power of two, at most `limits.max_component_alignment`; one for a tag.
    alignment: u32,
    field_count: u32,
    name: Bytes,
    display_name: Bytes,
    fields: ?[*]const FieldDesc = null,
    /// Exactly `size` bytes of zero-initialized, per-field encoded defaults.
    default_bytes: Bytes = .{},

    pub fn fieldSlice(self: *const ComponentDesc) ?[]const FieldDesc {
        if (self.field_count == 0) return &.{};
        const ptr = self.fields orelse return null;
        return ptr[0..self.field_count];
    }
};

pub const GameDescription = extern struct {
    uuid: Uuid,
    component_count: u32,
    reserved0: u32 = 0,
    name: Bytes,
    display_name: Bytes,
    components: ?[*]const ComponentDesc = null,

    pub fn componentSlice(self: *const GameDescription) ?[]const ComponentDesc {
        if (self.component_count == 0) return &.{};
        const ptr = self.components orelse return null;
        return ptr[0..self.component_count];
    }
};

/// Engine storage layouts. A game binds these once through `component_resolve`
/// and must never redeclare them as components it owns.
pub const engine = struct {
    pub const Transform = extern struct {
        rotation: Quat = Quat.identity,
        position: Vec3 = Vec3.zero,
        scale: Vec3 = Vec3.one,
    };

    pub const MeshRender = extern struct {
        mesh: Uuid = Uuid.zero,
    };

    pub const Camera = extern struct {
        fov: f32 = std.math.pi / 4.0,
        far: f32 = 1000.0,
        near: f32 = 0.1,
    };

    /// Filter-only tag marking the camera entity selected for rendering.
    pub const ActiveCamera = extern struct {};

    pub const transform_uuid = Uuid.parseComptime("7fb84f38-52b6-4fd9-8c2f-fbd08c7a9001");
    pub const mesh_render_uuid = Uuid.parseComptime("7fb84f38-52b6-4fd9-8c2f-fbd08c7a9002");
    pub const camera_uuid = Uuid.parseComptime("7fb84f38-52b6-4fd9-8c2f-fbd08c7a9003");
    pub const active_camera_uuid = Uuid.parseComptime("32ccdb02-85b1-4a9e-9db4-4034dc5679bf");

    const transform_default = Transform{};
    const mesh_render_default = MeshRender{};
    const camera_default = Camera{};

    const transform_fields = [_]FieldDesc{
        .{
            .number = 1,
            .offset = @offsetOf(Transform, "position"),
            .kind = .vec3,
            .name = Bytes.fromSlice("position"),
            .display_name = Bytes.fromSlice("Position"),
        },
        .{
            .number = 2,
            .offset = @offsetOf(Transform, "rotation"),
            .kind = .quat,
            .name = Bytes.fromSlice("rotation"),
            .display_name = Bytes.fromSlice("Rotation"),
        },
        .{
            .number = 3,
            .offset = @offsetOf(Transform, "scale"),
            .kind = .vec3,
            .name = Bytes.fromSlice("scale"),
            .display_name = Bytes.fromSlice("Scale"),
        },
    };

    const mesh_render_fields = [_]FieldDesc{
        .{
            .number = 1,
            .offset = @offsetOf(MeshRender, "mesh"),
            .kind = .asset_uuid,
            .asset_kind = .mesh,
            .name = Bytes.fromSlice("mesh"),
            .display_name = Bytes.fromSlice("Mesh"),
        },
    };

    const camera_fields = [_]FieldDesc{
        .{
            .number = 1,
            .offset = @offsetOf(Camera, "fov"),
            .kind = .f32,
            .flags = field_flag_has_min | field_flag_has_max,
            .editor_min = 0.01,
            .editor_max = 3.1,
            .name = Bytes.fromSlice("fov"),
            .display_name = Bytes.fromSlice("Field Of View"),
        },
        .{
            .number = 2,
            .offset = @offsetOf(Camera, "near"),
            .kind = .f32,
            .flags = field_flag_has_min,
            .editor_min = 0.001,
            .name = Bytes.fromSlice("near"),
            .display_name = Bytes.fromSlice("Near Plane"),
        },
        .{
            .number = 3,
            .offset = @offsetOf(Camera, "far"),
            .kind = .f32,
            .flags = field_flag_has_min,
            .editor_min = 0.01,
            .name = Bytes.fromSlice("far"),
            .display_name = Bytes.fromSlice("Far Plane"),
        },
    };

    pub const transform_desc = ComponentDesc{
        .uuid = transform_uuid,
        .schema_version = 1,
        .size = @sizeOf(Transform),
        .alignment = @alignOf(Transform),
        .field_count = transform_fields.len,
        .name = Bytes.fromSlice("fusion.runtime.transform"),
        .display_name = Bytes.fromSlice("Transform"),
        .fields = &transform_fields,
        .default_bytes = Bytes.fromSlice(std.mem.asBytes(&transform_default)),
    };

    pub const mesh_render_desc = ComponentDesc{
        .uuid = mesh_render_uuid,
        .schema_version = 1,
        .size = @sizeOf(MeshRender),
        .alignment = @alignOf(MeshRender),
        .field_count = mesh_render_fields.len,
        .name = Bytes.fromSlice("fusion.runtime.mesh.render"),
        .display_name = Bytes.fromSlice("Mesh"),
        .fields = &mesh_render_fields,
        .default_bytes = Bytes.fromSlice(std.mem.asBytes(&mesh_render_default)),
    };

    pub const camera_desc = ComponentDesc{
        .uuid = camera_uuid,
        .schema_version = 1,
        .size = @sizeOf(Camera),
        .alignment = @alignOf(Camera),
        .field_count = camera_fields.len,
        .name = Bytes.fromSlice("fusion.runtime.camera"),
        .display_name = Bytes.fromSlice("Camera"),
        .fields = &camera_fields,
        .default_bytes = Bytes.fromSlice(std.mem.asBytes(&camera_default)),
    };

    pub const active_camera_desc = ComponentDesc{
        .uuid = active_camera_uuid,
        .schema_version = 1,
        .size = 0,
        .alignment = 1,
        .field_count = 0,
        .name = Bytes.fromSlice("fusion.runtime.active_camera"),
        .display_name = Bytes.fromSlice("Active Camera"),
    };

    pub const all = [_]*const ComponentDesc{
        &transform_desc,
        &mesh_render_desc,
        &camera_desc,
        &active_camera_desc,
    };

    /// True when `uuid` names an engine component. Declaring one of these as a
    /// custom component is an error the host must reject.
    pub fn isEngineUuid(uuid: Uuid) bool {
        for (all) |desc| {
            if (desc.uuid.eql(uuid)) return true;
        }
        return false;
    }
};

/// Structural comparison used when the host binds typed access. Names,
/// display names, field ordering, and editor hints never affect the verdict.
pub fn layoutsMatch(expected: *const ComponentDesc, actual: *const ComponentDesc) bool {
    if (!expected.uuid.eql(actual.uuid)) return false;
    if (expected.size != actual.size) return false;
    if (expected.alignment != actual.alignment) return false;
    if (expected.field_count != actual.field_count) return false;

    const expected_fields = expected.fieldSlice() orelse return false;
    const actual_fields = actual.fieldSlice() orelse return false;

    for (expected_fields) |want| {
        const got = findField(actual_fields, want.number) orelse return false;
        if (want.offset != got.offset) return false;
        if (want.kind != got.kind) return false;
        if ((want.flags & field_flag_transient) != (got.flags & field_flag_transient)) return false;
        if (want.kind == .asset_uuid and want.asset_kind != got.asset_kind) return false;
        if (want.kind == .enum_u32 and !enumVocabularyMatches(&want, got)) return false;
    }
    return true;
}

fn findField(fields: []const FieldDesc, number: u32) ?*const FieldDesc {
    for (fields) |*field| {
        if (field.number == number) return field;
    }
    return null;
}

fn enumVocabularyMatches(want: *const FieldDesc, got: *const FieldDesc) bool {
    if (want.enum_entry_count != got.enum_entry_count) return false;
    if (want.enum_entry_count == 0) return true;
    const want_entries = (want.enum_entries orelse return false)[0..want.enum_entry_count];
    const got_entries = (got.enum_entries orelse return false)[0..got.enum_entry_count];
    for (want_entries) |entry| {
        for (got_entries) |other| {
            if (entry.value == other.value) break;
        } else return false;
    }
    return true;
}

const testing = std.testing;

test "field kinds report a single source of size and alignment" {
    try testing.expectEqual(@as(?u32, 1), FieldKind.bool_u8.size());
    try testing.expectEqual(@as(?u32, 12), FieldKind.vec3.size());
    try testing.expectEqual(@as(?u32, 16), FieldKind.quat.size());
    try testing.expectEqual(@as(?u32, 16), FieldKind.asset_uuid.size());
    try testing.expectEqual(@as(?u32, 4), FieldKind.vec3.alignment());
    try testing.expectEqual(@as(?u32, 1), FieldKind.asset_uuid.alignment());

    const unknown: FieldKind = @enumFromInt(4095);
    try testing.expectEqual(@as(?u32, null), unknown.size());
    try testing.expect(!unknown.isPersistable());
    try testing.expect(!FieldKind.entity_handle.isPersistable());
    try testing.expect(FieldKind.f32.isPersistable());
}

test "engine transform keeps its published uuid, layout, and defaults" {
    try testing.expectEqual(@as(u32, 40), engine.transform_desc.size);
    try testing.expectEqual(@as(u32, 4), engine.transform_desc.alignment);
    try testing.expectEqual(@as(u32, 16), engine.transform_fields[0].offset);
    try testing.expectEqual(@as(u32, 0), engine.transform_fields[1].offset);
    try testing.expectEqual(@as(u32, 28), engine.transform_fields[2].offset);
    try testing.expectEqual(
        @as(usize, 40),
        engine.transform_desc.default_bytes.asSlice().?.len,
    );

    const defaults = engine.transform_desc.default_bytes.asSlice().?;
    const decoded: *const engine.Transform = @ptrCast(@alignCast(defaults.ptr));
    try testing.expectEqual(@as(f32, 1), decoded.rotation.w);
    try testing.expectEqual(@as(f32, 1), decoded.scale.x);
    try testing.expectEqual(@as(f32, 0), decoded.position.x);
}

test "engine mesh render, camera, and active camera match their declarations" {
    try testing.expectEqual(@as(u32, 16), engine.mesh_render_desc.size);
    try testing.expectEqual(@as(u32, 1), engine.mesh_render_desc.alignment);
    try testing.expectEqual(AssetKind.mesh, engine.mesh_render_fields[0].asset_kind);

    try testing.expectEqual(@as(u32, 12), engine.camera_desc.size);
    try testing.expectEqual(@as(u32, 0), engine.camera_fields[0].offset);
    try testing.expectEqual(@as(u32, 8), engine.camera_fields[1].offset);
    try testing.expectEqual(@as(u32, 4), engine.camera_fields[2].offset);

    try testing.expectEqual(@as(u32, 0), engine.active_camera_desc.size);
    try testing.expectEqual(@as(u32, 1), engine.active_camera_desc.alignment);
    try testing.expectEqual(@as(u32, 0), engine.active_camera_desc.field_count);
    try testing.expect(engine.active_camera_desc.fields == null);
}

test "engine uuids are recognized and distinct" {
    try testing.expect(engine.isEngineUuid(engine.transform_uuid));
    try testing.expect(engine.isEngineUuid(engine.active_camera_uuid));
    try testing.expect(!engine.isEngineUuid(Uuid.zero));
    try testing.expect(!engine.transform_uuid.eql(engine.camera_uuid));
}

test "layout compatibility ignores names and ordering but not offsets" {
    const swapped_fields = [_]FieldDesc{
        .{
            .number = 3,
            .offset = @offsetOf(engine.Transform, "scale"),
            .kind = .vec3,
            .name = Bytes.fromSlice("renamed_scale"),
            .display_name = Bytes.fromSlice("Renamed"),
        },
        .{
            .number = 2,
            .offset = @offsetOf(engine.Transform, "rotation"),
            .kind = .quat,
            .name = Bytes.fromSlice("renamed_rotation"),
            .display_name = Bytes.fromSlice("Renamed"),
        },
        .{
            .number = 1,
            .offset = @offsetOf(engine.Transform, "position"),
            .kind = .vec3,
            .name = Bytes.fromSlice("renamed_position"),
            .display_name = Bytes.fromSlice("Renamed"),
        },
    };
    const reordered = ComponentDesc{
        .uuid = engine.transform_uuid,
        .schema_version = 1,
        .size = @sizeOf(engine.Transform),
        .alignment = @alignOf(engine.Transform),
        .field_count = swapped_fields.len,
        .name = Bytes.fromSlice("whatever"),
        .display_name = Bytes.fromSlice("Whatever"),
        .fields = &swapped_fields,
    };
    try testing.expect(layoutsMatch(&engine.transform_desc, &reordered));

    var moved_fields = swapped_fields;
    moved_fields[2].offset = 4;
    var moved = reordered;
    moved.fields = &moved_fields;
    try testing.expect(!layoutsMatch(&engine.transform_desc, &moved));
}

test "equal total size with swapped field offsets is incompatible" {
    const uuid = Uuid.parseComptime("11111111-2222-4333-8444-555555555555");
    const a_fields = [_]FieldDesc{
        .{ .number = 1, .offset = 0, .kind = .f32, .name = Bytes.fromSlice("a"), .display_name = Bytes.fromSlice("a") },
        .{ .number = 2, .offset = 4, .kind = .f32, .name = Bytes.fromSlice("b"), .display_name = Bytes.fromSlice("b") },
    };
    const b_fields = [_]FieldDesc{
        .{ .number = 1, .offset = 4, .kind = .f32, .name = Bytes.fromSlice("a"), .display_name = Bytes.fromSlice("a") },
        .{ .number = 2, .offset = 0, .kind = .f32, .name = Bytes.fromSlice("b"), .display_name = Bytes.fromSlice("b") },
    };
    const a = ComponentDesc{
        .uuid = uuid,
        .schema_version = 1,
        .size = 8,
        .alignment = 4,
        .field_count = 2,
        .name = Bytes.fromSlice("x"),
        .display_name = Bytes.fromSlice("x"),
        .fields = &a_fields,
    };
    var b = a;
    b.fields = &b_fields;

    try testing.expect(!layoutsMatch(&a, &b));
    try testing.expect(layoutsMatch(&a, &a));
}
```

- [ ] **Note on `Vec2`:** it is imported but only used through the field-kind vocabulary in this file. `zig fmt` and the compiler both accept the unused alias because it is a `const` at file scope, and goal 6 re-exports it.
- [ ] **Verify:** `zig test src/abi/components.zig` prints `All 12 tests passed.` The last two tests are the subtle regression fixture from the design doc: equal total size with swapped offsets is rejected, and renamed/reordered metadata over the same offsets is accepted.

## 4. Write the fixed input representation

- [ ] **Location:** new file `fusion-sdk/src/abi/input.zig` — the complete file.
- [ ] **Change:** key and mouse-button codes, the bitset shape, `InputFrame`, `Frame`, the bit/mask accessors, and the validation that rejects patterns a host must never publish.
- [ ] **Why these key numbers:** they are the values `fusion-runtime/src/core/event.zig:Key` already carries (they are GLFW's codes), so the host mapping is the identity and no translation table can drift. `event.zig` keeps importing GLFW; this file does not.
- [ ] **Why the spare-bit check:** `key_count` is 349 but the bitset holds 352 bits. Without rejecting the three unused top bits, a plugin could set key codes the ABI has never defined and a future `key_count` increase would silently inherit them.
- [ ] **Replacement:**

```zig
//! Batched per-step input. Key codes are fixed here in ABI v1 and are defined
//! without importing GLFW; the host maps its window backend onto them.

const std = @import("std");

const types = @import("types.zig");

/// One past the highest key code. Fixed for ABI v1.
pub const key_count: u32 = 349;
/// 32-bit words needed to hold `key_count` bits.
pub const key_bitset_words: u32 = (key_count + 31) / 32;
/// One past the highest mouse button code. Fixed for ABI v1.
pub const mouse_button_count: u32 = 8;
/// Upper bound on Unicode scalars delivered in one step.
pub const max_text_scalars: u32 = 256;

pub const Key = enum(u16) {
    unknown = 0,
    space = 32,
    apostrophe = 39,
    comma = 44,
    minus = 45,
    period = 46,
    slash = 47,
    num0 = 48,
    num1 = 49,
    num2 = 50,
    num3 = 51,
    num4 = 52,
    num5 = 53,
    num6 = 54,
    num7 = 55,
    num8 = 56,
    num9 = 57,
    semicolon = 59,
    equal = 61,
    a = 65,
    b = 66,
    c = 67,
    d = 68,
    e = 69,
    f = 70,
    g = 71,
    h = 72,
    i = 73,
    j = 74,
    k = 75,
    l = 76,
    m = 77,
    n = 78,
    o = 79,
    p = 80,
    q = 81,
    r = 82,
    s = 83,
    t = 84,
    u = 85,
    v = 86,
    w = 87,
    x = 88,
    y = 89,
    z = 90,
    left_bracket = 91,
    backslash = 92,
    right_bracket = 93,
    grave_accent = 96,
    world1 = 161,
    world2 = 162,
    escape = 256,
    enter = 257,
    tab = 258,
    backspace = 259,
    insert = 260,
    delete = 261,
    right = 262,
    left = 263,
    down = 264,
    up = 265,
    page_up = 266,
    page_down = 267,
    home = 268,
    end = 269,
    caps_lock = 280,
    scroll_lock = 281,
    num_lock = 282,
    print_screen = 283,
    pause = 284,
    f1 = 290,
    f2 = 291,
    f3 = 292,
    f4 = 293,
    f5 = 294,
    f6 = 295,
    f7 = 296,
    f8 = 297,
    f9 = 298,
    f10 = 299,
    f11 = 300,
    f12 = 301,
    f13 = 302,
    f14 = 303,
    f15 = 304,
    f16 = 305,
    f17 = 306,
    f18 = 307,
    f19 = 308,
    f20 = 309,
    f21 = 310,
    f22 = 311,
    f23 = 312,
    f24 = 313,
    f25 = 314,
    kp0 = 320,
    kp1 = 321,
    kp2 = 322,
    kp3 = 323,
    kp4 = 324,
    kp5 = 325,
    kp6 = 326,
    kp7 = 327,
    kp8 = 328,
    kp9 = 329,
    kp_decimal = 330,
    kp_divide = 331,
    kp_multiply = 332,
    kp_subtract = 333,
    kp_add = 334,
    kp_enter = 335,
    kp_equal = 336,
    left_shift = 340,
    left_control = 341,
    left_alt = 342,
    left_super = 343,
    right_shift = 344,
    right_control = 345,
    right_alt = 346,
    right_super = 347,
    menu = 348,
    _,
};

pub const MouseButton = enum(u8) {
    left = 0,
    right = 1,
    middle = 2,
    button3 = 3,
    button4 = 4,
    button5 = 5,
    button6 = 6,
    button7 = 7,
    _,
};

/// Valid for the duration of one `update` call only. The text view is
/// borrowed host memory and must not be retained.
pub const InputFrame = extern struct {
    keys_held: [key_bitset_words]u32 = [_]u32{0} ** key_bitset_words,
    keys_pressed: [key_bitset_words]u32 = [_]u32{0} ** key_bitset_words,
    keys_released: [key_bitset_words]u32 = [_]u32{0} ** key_bitset_words,
    mouse_held: u32 = 0,
    mouse_pressed: u32 = 0,
    mouse_released: u32 = 0,
    cursor_x: f32 = 0,
    cursor_y: f32 = 0,
    cursor_dx: f32 = 0,
    cursor_dy: f32 = 0,
    scroll_x: f32 = 0,
    scroll_y: f32 = 0,
    /// Zero or one; any other value is invalid.
    focused: u8 = 0,
    reserved0: [3]u8 = .{ 0, 0, 0 },
    text_count: u32 = 0,
    text: ?[*]const u32 = null,
};

pub const Frame = extern struct {
    simulation_index: u64,
    /// Finite and nonnegative.
    delta_seconds: f32,
    reserved0: u32 = 0,
    input: InputFrame,
};

pub fn bitTest(words: []const u32, index: u32) bool {
    if (index >= key_count) return false;
    return (words[index / 32] & (@as(u32, 1) << @intCast(index % 32))) != 0;
}

pub fn bitSet(words: []u32, index: u32) void {
    if (index >= key_count) return;
    words[index / 32] |= @as(u32, 1) << @intCast(index % 32);
}

pub fn keyHeld(frame: *const InputFrame, key: Key) bool {
    return bitTest(&frame.keys_held, @intFromEnum(key));
}

pub fn keyPressed(frame: *const InputFrame, key: Key) bool {
    return bitTest(&frame.keys_pressed, @intFromEnum(key));
}

pub fn keyReleased(frame: *const InputFrame, key: Key) bool {
    return bitTest(&frame.keys_released, @intFromEnum(key));
}

pub fn mouseHeld(frame: *const InputFrame, button: MouseButton) bool {
    return (frame.mouse_held & mouseMask(button)) != 0;
}

pub fn mousePressed(frame: *const InputFrame, button: MouseButton) bool {
    return (frame.mouse_pressed & mouseMask(button)) != 0;
}

pub fn mouseReleased(frame: *const InputFrame, button: MouseButton) bool {
    return (frame.mouse_released & mouseMask(button)) != 0;
}

pub fn mouseMask(button: MouseButton) u32 {
    const index = @intFromEnum(button);
    if (index >= mouse_button_count) return 0;
    return @as(u32, 1) << @intCast(index);
}

/// Borrowed Unicode scalars for this step, or null when the view is malformed.
pub fn textScalars(frame: *const InputFrame) ?[]const u32 {
    if (frame.text_count == 0) return &.{};
    if (frame.text_count > max_text_scalars) return null;
    const ptr = frame.text orelse return null;
    return ptr[0..frame.text_count];
}

/// Reject bit patterns a host must never publish and a game must never trust.
pub fn validateFrame(frame: *const Frame) types.Result {
    if (!std.math.isFinite(frame.delta_seconds)) return .invalid_argument;
    if (frame.delta_seconds < 0) return .invalid_argument;
    if (frame.reserved0 != 0) return .invalid_argument;

    const input = &frame.input;
    if (input.focused > 1) return .invalid_argument;
    for (input.reserved0) |byte| {
        if (byte != 0) return .invalid_argument;
    }
    if (input.mouse_held >= (@as(u32, 1) << mouse_button_count)) return .invalid_argument;
    if (input.mouse_pressed >= (@as(u32, 1) << mouse_button_count)) return .invalid_argument;
    if (input.mouse_released >= (@as(u32, 1) << mouse_button_count)) return .invalid_argument;

    const scalars = textScalars(input) orelse return .invalid_argument;
    for (scalars) |scalar| {
        if (scalar > 0x10FFFF) return .invalid_argument;
        if (scalar >= 0xD800 and scalar <= 0xDFFF) return .invalid_argument;
    }

    // The unused tail bits of the final bitset word must be zero so that
    // `keys_held` cannot smuggle key codes the ABI has not defined.
    const spare_bits: u32 = key_bitset_words * 32 - key_count;
    if (spare_bits > 0) {
        const spare_mask: u32 = ~(@as(u32, 0)) << @intCast(32 - spare_bits);
        inline for (.{ &input.keys_held, &input.keys_pressed, &input.keys_released }) |words| {
            if ((words[key_bitset_words - 1] & spare_mask) != 0) return .invalid_argument;
        }
    }
    return .ok;
}

const testing = std.testing;

test "key codes match the values the host window backend already publishes" {
    try testing.expectEqual(@as(u16, 32), @intFromEnum(Key.space));
    try testing.expectEqual(@as(u16, 65), @intFromEnum(Key.a));
    try testing.expectEqual(@as(u16, 290), @intFromEnum(Key.f1));
    try testing.expectEqual(@as(u16, 340), @intFromEnum(Key.left_shift));
    try testing.expectEqual(@as(u16, 348), @intFromEnum(Key.menu));
    try testing.expectEqual(@as(u32, 349), key_count);
    try testing.expectEqual(@as(u32, 11), key_bitset_words);
}

test "a key pressed and released in the same step reports both edges" {
    var frame: Frame = .{ .simulation_index = 1, .delta_seconds = 0.016, .input = .{} };
    bitSet(&frame.input.keys_pressed, @intFromEnum(Key.space));
    bitSet(&frame.input.keys_released, @intFromEnum(Key.space));

    try testing.expect(keyPressed(&frame.input, .space));
    try testing.expect(keyReleased(&frame.input, .space));
    try testing.expect(!keyHeld(&frame.input, .space));
    try testing.expectEqual(types.Result.ok, validateFrame(&frame));
}

test "mouse masks are confined to the declared button count" {
    var frame: InputFrame = .{};
    frame.mouse_held = mouseMask(.left) | mouseMask(.button7);
    try testing.expect(mouseHeld(&frame, .left));
    try testing.expect(mouseHeld(&frame, .button7));
    try testing.expect(!mouseHeld(&frame, .right));
    try testing.expectEqual(@as(u32, 0), mouseMask(@enumFromInt(9)));
}

test "empty text round-trips and an oversized or null view is rejected" {
    var frame: Frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };
    try testing.expectEqual(@as(usize, 0), textScalars(&frame.input).?.len);
    try testing.expectEqual(types.Result.ok, validateFrame(&frame));

    const scalars = [_]u32{ 'h', 'i' };
    frame.input.text = &scalars;
    frame.input.text_count = scalars.len;
    try testing.expectEqualSlices(u32, &scalars, textScalars(&frame.input).?);
    try testing.expectEqual(types.Result.ok, validateFrame(&frame));

    frame.input.text = null;
    try testing.expect(textScalars(&frame.input) == null);
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));

    frame.input.text = &scalars;
    frame.input.text_count = max_text_scalars + 1;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));
}

test "frame validation rejects bad deltas, focus, reserved bits, and scalars" {
    var frame: Frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };

    frame.delta_seconds = -1;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));
    frame.delta_seconds = std.math.nan(f32);
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));

    frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };
    frame.input.focused = 2;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));

    frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };
    frame.input.reserved0[1] = 1;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));

    frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };
    frame.input.mouse_held = 1 << mouse_button_count;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));

    frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };
    const surrogate = [_]u32{0xD800};
    frame.input.text = &surrogate;
    frame.input.text_count = 1;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));

    frame = .{ .simulation_index = 0, .delta_seconds = 0, .input = .{} };
    frame.input.keys_held[key_bitset_words - 1] = 1 << 31;
    try testing.expectEqual(types.Result.invalid_argument, validateFrame(&frame));
}
```

- [ ] **Verify:** `zig test src/abi/input.zig` prints `All 11 tests passed.`

## 5. Write the function tables, query, and chunk contract

- [ ] **Location:** new file `fusion-sdk/src/abi/tables.zig` — the complete file.
- [ ] **Change:** `GameApi`, `HostApi`, the chunk/column/query shapes, the entry-point type and symbol name, and the three validators that run before anything is called.
- [ ] **Why every callback field is nullable:** validation must be able to reject a missing required function *before* calling it. `checkGameApi` returns a `CheckedGameApi` whose fields are non-optional, so callers never re-check and never null-test at a call site.
- [ ] **Why `checkQueryDesc` rejects an empty descriptor:** a query with no terms matches every archetype, which is never what a caller meant and would hand a plugin the whole world.
- [ ] **Replacement:**

```zig
//! The two function tables that cross the native boundary, plus the query and
//! chunk shapes they exchange.

const std = @import("std");

const components = @import("components.zig");
const input = @import("input.zig");
const types = @import("types.zig");

const Bytes = types.Bytes;
const ComponentDesc = components.ComponentDesc;
const ComponentId = types.ComponentId;
const Entity = types.Entity;
const Frame = input.Frame;
const GameDescription = components.GameDescription;
const Header = types.Header;
const MutBytes = types.MutBytes;
const Result = types.Result;
const Uuid = types.Uuid;

/// The single exported symbol a game module provides.
pub const entry_symbol = "fusion_game_get_api";

/// `fusion_game_get_api(requested_abi_version)`. Returns the header at offset
/// zero of an immutable `GameApi`, or null when the revision is unsupported.
pub const GetApi = *const fn (u32) callconv(.c) ?*const Header;

pub const LogLevel = enum(u32) {
    debug = 0,
    info = 1,
    warn = 2,
    err = 3,
    _,
};

pub const VisitResult = enum(u32) {
    next = 0,
    stop = 1,
    failed = 2,
    _,
};

/// Opaque session host state. Only the host may dereference it.
pub const HostContext = opaque {};

/// Opaque private game instance state. Only the game may dereference it.
pub const GameInstance = opaque {};

pub const ConstColumn = extern struct {
    component: ComponentId,
    reserved0: u32 = 0,
    data: ?[*]const u8 = null,
    stride: usize = 0,
};

pub const MutColumn = extern struct {
    component: ComponentId,
    reserved0: u32 = 0,
    data: ?[*]u8 = null,
    stride: usize = 0,
};

/// Borrowed for exactly the duration of one visitor call.
pub const Chunk = extern struct {
    entities: ?[*]const Entity = null,
    row_count: usize = 0,
    read_columns: ?[*]const ConstColumn = null,
    read_column_count: usize = 0,
    write_columns: ?[*]const MutColumn = null,
    write_column_count: usize = 0,

    pub fn entitySlice(self: *const Chunk) ?[]const Entity {
        if (self.row_count == 0) return &.{};
        const ptr = self.entities orelse return null;
        return ptr[0..self.row_count];
    }

    pub fn readColumn(self: *const Chunk, component: ComponentId) ?ConstColumn {
        if (self.read_column_count == 0) return null;
        const ptr = self.read_columns orelse return null;
        for (ptr[0..self.read_column_count]) |column| {
            if (column.component == component) return column;
        }
        return null;
    }

    pub fn writeColumn(self: *const Chunk, component: ComponentId) ?MutColumn {
        if (self.write_column_count == 0) return null;
        const ptr = self.write_columns orelse return null;
        for (ptr[0..self.write_column_count]) |column| {
            if (column.component == component) return column;
        }
        return null;
    }
};

pub const QueryDesc = extern struct {
    read: ?[*]const ComponentId = null,
    read_count: usize = 0,
    write: ?[*]const ComponentId = null,
    write_count: usize = 0,
    with: ?[*]const ComponentId = null,
    with_count: usize = 0,
    without: ?[*]const ComponentId = null,
    without_count: usize = 0,

    pub fn termCount(self: *const QueryDesc) usize {
        return self.read_count + self.write_count + self.with_count + self.without_count;
    }
};

pub const Visitor = *const fn (?*anyopaque, *const Chunk) callconv(.c) VisitResult;

/// Host services. Every callback takes the stable session context first.
/// There is no allocator, resource store, raw world pointer, threading
/// primitive, or renderer interface here, and none may be added in v1.
pub const HostApi = extern struct {
    header: Header = .{ .struct_size = @sizeOf(HostApi) },
    context: ?*HostContext = null,

    component_resolve: ?*const fn (?*HostContext, *const ComponentDesc, *ComponentId) callconv(.c) Result = null,
    entity_alive: ?*const fn (?*HostContext, Entity, *u8) callconv(.c) Result = null,
    component_has: ?*const fn (?*HostContext, Entity, ComponentId, *u8) callconv(.c) Result = null,
    component_read: ?*const fn (?*HostContext, Entity, ComponentId, MutBytes) callconv(.c) Result = null,
    component_write: ?*const fn (?*HostContext, Entity, ComponentId, Bytes) callconv(.c) Result = null,
    entity_spawn: ?*const fn (?*HostContext, *Entity) callconv(.c) Result = null,
    entity_despawn: ?*const fn (?*HostContext, Entity) callconv(.c) Result = null,
    component_add: ?*const fn (?*HostContext, Entity, ComponentId, Bytes) callconv(.c) Result = null,
    component_remove: ?*const fn (?*HostContext, Entity, ComponentId) callconv(.c) Result = null,
    query_each: ?*const fn (?*HostContext, *const QueryDesc, Visitor, ?*anyopaque) callconv(.c) Result = null,
    scene_entity_resolve: ?*const fn (?*HostContext, *const Uuid, *Entity) callconv(.c) Result = null,
    camera_active_get: ?*const fn (?*HostContext, *Entity) callconv(.c) Result = null,
    camera_active_set: ?*const fn (?*HostContext, Entity) callconv(.c) Result = null,
    asset_request: ?*const fn (?*HostContext, *const Uuid, components.AssetKind) callconv(.c) Result = null,
    log: ?*const fn (?*HostContext, LogLevel, Bytes) callconv(.c) Result = null,
    report_error: ?*const fn (?*HostContext, Bytes) callconv(.c) Result = null,
    last_error: ?*const fn (?*HostContext, *Bytes) callconv(.c) Result = null,
};

/// The immutable table a game module publishes. `description` and all four
/// lifecycle callbacks are required; validation rejects a missing one before
/// any instance is created.
pub const GameApi = extern struct {
    header: Header = .{ .struct_size = @sizeOf(GameApi) },
    description: ?*const GameDescription = null,
    create: ?*const fn (*const HostApi, *?*GameInstance) callconv(.c) Result = null,
    start: ?*const fn (*GameInstance) callconv(.c) Result = null,
    update: ?*const fn (*GameInstance, *const Frame) callconv(.c) Result = null,
    destroy: ?*const fn (*GameInstance) callconv(.c) void = null,
};

/// Non-null lifecycle callbacks cached once, so callers never re-check.
pub const CheckedGameApi = struct {
    description: *const GameDescription,
    create: *const fn (*const HostApi, *?*GameInstance) callconv(.c) Result,
    start: *const fn (*GameInstance) callconv(.c) Result,
    update: *const fn (*GameInstance, *const Frame) callconv(.c) Result,
    destroy: *const fn (*GameInstance) callconv(.c) void,
};

/// Validate the header, then every required field. Call this before reading
/// anything else out of a plugin-supplied table.
pub fn checkGameApi(api: *const GameApi) error{Incompatible}!CheckedGameApi {
    if (types.validateHeader(&api.header, @sizeOf(GameApi)) != .ok) return error.Incompatible;
    return .{
        .description = api.description orelse return error.Incompatible,
        .create = api.create orelse return error.Incompatible,
        .start = api.start orelse return error.Incompatible,
        .update = api.update orelse return error.Incompatible,
        .destroy = api.destroy orelse return error.Incompatible,
    };
}

/// Validate a host table the same way from the game's side.
pub fn checkHostApi(host: *const HostApi) Result {
    const header_result = types.validateHeader(&host.header, @sizeOf(HostApi));
    if (header_result != .ok) return header_result;

    inline for (@typeInfo(HostApi).@"struct".fields) |field| {
        if (comptime std.mem.eql(u8, field.name, "header")) continue;
        if (comptime std.mem.eql(u8, field.name, "context")) continue;
        if (@field(host, field.name) == null) return .incompatible;
    }
    return .ok;
}

/// Reject a query before any chunk is visited: empty term sets, zero ids,
/// duplicates within a set, and read/write or with/without conflicts.
pub fn checkQueryDesc(desc: *const QueryDesc) Result {
    const total = desc.termCount();
    if (total == 0) return .invalid_argument;
    if (total > types.limits.max_query_terms) return .limit_exceeded;

    const sets = [_]struct { ptr: ?[*]const ComponentId, count: usize }{
        .{ .ptr = desc.read, .count = desc.read_count },
        .{ .ptr = desc.write, .count = desc.write_count },
        .{ .ptr = desc.with, .count = desc.with_count },
        .{ .ptr = desc.without, .count = desc.without_count },
    };

    for (sets, 0..) |set, i| {
        if (!types.viewIsValid(set.ptr, set.count, @sizeOf(ComponentId))) return .invalid_argument;
        if (set.count == 0) continue;
        const ids = set.ptr.?[0..set.count];
        for (ids, 0..) |id, index| {
            if (id == 0) return .invalid_argument;
            for (ids[0..index]) |prev| {
                if (prev == id) return .query_conflict;
            }
        }
        for (sets[0..i]) |other| {
            if (other.count == 0) continue;
            for (other.ptr.?[0..other.count]) |other_id| {
                for (ids) |id| {
                    if (id == other_id) return .query_conflict;
                }
            }
        }
    }
    return .ok;
}

const testing = std.testing;

fn stubCreate(_: *const HostApi, _: *?*GameInstance) callconv(.c) Result {
    return .ok;
}

fn stubStart(_: *GameInstance) callconv(.c) Result {
    return .ok;
}

fn stubUpdate(_: *GameInstance, _: *const Frame) callconv(.c) Result {
    return .ok;
}

fn stubDestroy(_: *GameInstance) callconv(.c) void {}

const stub_description = GameDescription{
    .uuid = Uuid.parseComptime("9c1b6c0d-2c11-4a57-9e2a-d3a9d1c0f001"),
    .component_count = 0,
    .name = Bytes.fromSlice("fixture"),
    .display_name = Bytes.fromSlice("Fixture"),
};

fn stubGameApi() GameApi {
    return .{
        .description = &stub_description,
        .create = &stubCreate,
        .start = &stubStart,
        .update = &stubUpdate,
        .destroy = &stubDestroy,
    };
}

test "a complete game table validates and caches its callbacks" {
    const api = stubGameApi();
    const checked = try checkGameApi(&api);
    try testing.expectEqual(Result.ok, checked.start(@ptrFromInt(0x1000)));
    try testing.expectEqualStrings("fixture", checked.description.name.asSlice().?);
}

test "wrong revision, wrong table size, and missing callbacks all fail first" {
    var api = stubGameApi();
    api.header.abi_version = types.abi_version + 1;
    try testing.expectError(error.Incompatible, checkGameApi(&api));

    api = stubGameApi();
    api.header.struct_size = @sizeOf(GameApi) - 8;
    try testing.expectError(error.Incompatible, checkGameApi(&api));

    api = stubGameApi();
    api.header.struct_size = @sizeOf(GameApi) + 8;
    try testing.expectError(error.Incompatible, checkGameApi(&api));

    inline for (.{ "description", "create", "start", "update", "destroy" }) |name| {
        var missing = stubGameApi();
        @field(missing, name) = null;
        try testing.expectError(error.Incompatible, checkGameApi(&missing));
    }
}

test "a host table missing any service is rejected" {
    var host = HostApi{};
    try testing.expectEqual(Result.incompatible, checkHostApi(&host));

    host = filledHostApi();
    try testing.expectEqual(Result.ok, checkHostApi(&host));

    host = filledHostApi();
    host.query_each = null;
    try testing.expectEqual(Result.incompatible, checkHostApi(&host));

    host = filledHostApi();
    host.header.magic = 0;
    try testing.expectEqual(Result.incompatible, checkHostApi(&host));
}

fn filledHostApi() HostApi {
    const stub = struct {
        fn any() callconv(.c) void {}
    };
    var host = HostApi{};
    inline for (@typeInfo(HostApi).@"struct".fields) |field| {
        if (comptime std.mem.eql(u8, field.name, "header")) continue;
        if (comptime std.mem.eql(u8, field.name, "context")) continue;
        @field(host, field.name) = @ptrCast(&stub.any);
    }
    return host;
}

test "query validation rejects empty, zero, duplicate, and conflicting terms" {
    const empty = QueryDesc{};
    try testing.expectEqual(Result.invalid_argument, checkQueryDesc(&empty));

    const zero_ids = [_]ComponentId{0};
    var desc = QueryDesc{ .read = &zero_ids, .read_count = 1 };
    try testing.expectEqual(Result.invalid_argument, checkQueryDesc(&desc));

    const duplicate_ids = [_]ComponentId{ 3, 3 };
    desc = .{ .read = &duplicate_ids, .read_count = 2 };
    try testing.expectEqual(Result.query_conflict, checkQueryDesc(&desc));

    const read_ids = [_]ComponentId{2};
    const write_ids = [_]ComponentId{2};
    desc = .{ .read = &read_ids, .read_count = 1, .write = &write_ids, .write_count = 1 };
    try testing.expectEqual(Result.query_conflict, checkQueryDesc(&desc));

    const with_ids = [_]ComponentId{5};
    const without_ids = [_]ComponentId{5};
    desc = .{ .with = &with_ids, .with_count = 1, .without = &without_ids, .without_count = 1 };
    try testing.expectEqual(Result.query_conflict, checkQueryDesc(&desc));

    const many = [_]ComponentId{1} ** (types.limits.max_query_terms + 1);
    desc = .{ .read = &many, .read_count = many.len };
    try testing.expectEqual(Result.limit_exceeded, checkQueryDesc(&desc));

    const good_read = [_]ComponentId{ 1, 2 };
    const good_write = [_]ComponentId{3};
    desc = .{
        .read = &good_read,
        .read_count = 2,
        .write = &good_write,
        .write_count = 1,
    };
    try testing.expectEqual(Result.ok, checkQueryDesc(&desc));
}

test "chunk column lookup matches by component id and normalizes empties" {
    const read_columns = [_]ConstColumn{
        .{ .component = 7, .data = null, .stride = 12 },
    };
    const write_columns = [_]MutColumn{
        .{ .component = 9, .data = null, .stride = 40 },
    };
    const chunk = Chunk{
        .entities = null,
        .row_count = 0,
        .read_columns = &read_columns,
        .read_column_count = read_columns.len,
        .write_columns = &write_columns,
        .write_column_count = write_columns.len,
    };

    try testing.expectEqual(@as(usize, 0), chunk.entitySlice().?.len);
    try testing.expectEqual(@as(usize, 12), chunk.readColumn(7).?.stride);
    try testing.expect(chunk.readColumn(9) == null);
    try testing.expectEqual(@as(usize, 40), chunk.writeColumn(9).?.stride);
    try testing.expect(chunk.writeColumn(7) == null);
}
```

- [ ] **Verify:** `zig test src/abi/tables.zig` passes 22 tests (its own 5 plus the transitively imported ones).

## 6. Write the `fusion_abi` module root

- [ ] **Location:** new file `fusion-sdk/src/abi/root.zig` — the complete file.
- [ ] **Change:** namespaced sub-modules plus flat re-exports, and a `test` block that pulls every sub-module into `zig build test`.
- [ ] **Replacement:**

```zig
//! `fusion_abi`: the complete native game/host contract.
//!
//! This module imports nothing but the Zig standard library. The runtime, the
//! editor, and every game bind to these declarations; none of them may reach
//! into each other through this module.

pub const types = @import("types.zig");
pub const components = @import("components.zig");
pub const input = @import("input.zig");
pub const tables = @import("tables.zig");

pub const abi_version = types.abi_version;
pub const magic = types.magic;
pub const limits = types.limits;

pub const Bytes = types.Bytes;
pub const ComponentId = types.ComponentId;
pub const Entity = types.Entity;
pub const Header = types.Header;
pub const MutBytes = types.MutBytes;
pub const Quat = types.Quat;
pub const Result = types.Result;
pub const Uuid = types.Uuid;
pub const Vec2 = types.Vec2;
pub const Vec3 = types.Vec3;

pub const AssetKind = components.AssetKind;
pub const ComponentDesc = components.ComponentDesc;
pub const EnumEntry = components.EnumEntry;
pub const FieldDesc = components.FieldDesc;
pub const FieldKind = components.FieldKind;
pub const GameDescription = components.GameDescription;
pub const engine = components.engine;
pub const layoutsMatch = components.layoutsMatch;

pub const Frame = input.Frame;
pub const InputFrame = input.InputFrame;
pub const Key = input.Key;
pub const MouseButton = input.MouseButton;

pub const Chunk = tables.Chunk;
pub const ConstColumn = tables.ConstColumn;
pub const GameApi = tables.GameApi;
pub const GameInstance = tables.GameInstance;
pub const GetApi = tables.GetApi;
pub const HostApi = tables.HostApi;
pub const HostContext = tables.HostContext;
pub const LogLevel = tables.LogLevel;
pub const MutColumn = tables.MutColumn;
pub const QueryDesc = tables.QueryDesc;
pub const VisitResult = tables.VisitResult;
pub const Visitor = tables.Visitor;
pub const entry_symbol = tables.entry_symbol;

test {
    _ = types;
    _ = components;
    _ = input;
    _ = tables;
}
```

- [ ] **Verify:** `zig test src/abi/root.zig` passes 23 tests — every ABI test in one run.

## 7. Write the C mirror header

- [ ] **Location:** new file `fusion-sdk/include/fusion_game.h` — the complete file.
- [ ] **Why enums are typedefs, not C `enum`s:** C leaves the underlying type of an `enum` implementation-defined. `typedef uint32_t FusionResult;` plus `#define` constants makes every enum exactly 32 bits on every compiler, matching Zig's `enum(u32)`.
- [ ] **Why ActiveCamera has no C struct:** it is a zero-size, alignment-one tag. Zig gives `extern struct {}` size 0; a zero-size struct is not portable C. The tag is described only by its descriptor, and the comment in the header says so.
- [ ] **Decision — `far_plane`/`near_plane` in `FusionCamera`.** `far` and `near` are legacy MSVC keywords, so the C names differ from the Zig field names. Only offsets are compared, so this is safe; goal 8's probe pushes them positionally.
- [ ] **Replacement:**

```c
/* Fusion game/host ABI, revision 1.
 *
 * C mirror of `fusion_abi`. Every struct here must keep the same field order
 * as its Zig declaration; `test/abi_layout.c` and `src/abi/layout_check.zig`
 * compare the compilers' actual answers on the build target.
 *
 * Enumerations are fixed-width typedefs plus constants, never C `enum` tags,
 * because C leaves the underlying type of an `enum` implementation-defined.
 *
 * The ActiveCamera tag has no struct here: it is a zero-size, alignment-one,
 * filter-only component, and a zero-size struct is not portable C.
 */
#ifndef FUSION_GAME_H
#define FUSION_GAME_H

#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#  define FUSION_EXPORT __declspec(dllexport)
#else
#  define FUSION_EXPORT __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define FUSION_ABI_VERSION 1u
#define FUSION_ABI_MAGIC 0x53554600u
#define FUSION_GAME_ENTRY_SYMBOL "fusion_game_get_api"

#define FUSION_MAX_CUSTOM_COMPONENTS 1024u
#define FUSION_MAX_FIELDS_PER_COMPONENT 256u
#define FUSION_MAX_COMPONENT_SIZE 4096u
#define FUSION_MAX_COMPONENT_ALIGNMENT 64u
#define FUSION_MAX_QUERY_TERMS 64u
#define FUSION_MAX_COPIED_METADATA_BYTES (4u * 1024u * 1024u)

typedef uint32_t FusionResult;
#define FUSION_RESULT_OK 0u
#define FUSION_RESULT_FAILED 1u
#define FUSION_RESULT_INVALID_ARGUMENT 2u
#define FUSION_RESULT_INVALID_HANDLE 3u
#define FUSION_RESULT_NOT_FOUND 4u
#define FUSION_RESULT_INCOMPATIBLE 5u
#define FUSION_RESULT_OUT_OF_MEMORY 6u
#define FUSION_RESULT_QUERY_CONFLICT 7u
#define FUSION_RESULT_LIMIT_EXCEEDED 8u

typedef uint32_t FusionFieldKind;
#define FUSION_FIELD_BOOL_U8 1u
#define FUSION_FIELD_I32 2u
#define FUSION_FIELD_U32 3u
#define FUSION_FIELD_F32 4u
#define FUSION_FIELD_VEC2 5u
#define FUSION_FIELD_VEC3 6u
#define FUSION_FIELD_QUAT 7u
#define FUSION_FIELD_ENUM_U32 8u
#define FUSION_FIELD_ASSET_UUID 9u
#define FUSION_FIELD_SCENE_ENTITY_UUID 10u
#define FUSION_FIELD_ENTITY_HANDLE 11u

typedef uint32_t FusionAssetKind;
#define FUSION_ASSET_MESH 0u
#define FUSION_ASSET_TEXTURE 1u
#define FUSION_ASSET_SHADER_STAGE 2u
#define FUSION_ASSET_MATERIAL 3u

#define FUSION_FIELD_FLAG_TRANSIENT (1u << 0)
#define FUSION_FIELD_FLAG_HAS_MIN (1u << 1)
#define FUSION_FIELD_FLAG_HAS_MAX (1u << 2)
#define FUSION_FIELD_FLAG_HAS_STEP (1u << 3)
#define FUSION_FIELD_FLAG_READONLY (1u << 4)
#define FUSION_FIELD_FLAG_HIDDEN (1u << 5)
#define FUSION_FIELD_FLAGS_KNOWN 0x3fu

typedef uint32_t FusionLogLevel;
#define FUSION_LOG_DEBUG 0u
#define FUSION_LOG_INFO 1u
#define FUSION_LOG_WARN 2u
#define FUSION_LOG_ERROR 3u

typedef uint32_t FusionVisitResult;
#define FUSION_VISIT_NEXT 0u
#define FUSION_VISIT_STOP 1u
#define FUSION_VISIT_FAILED 2u

#define FUSION_KEY_COUNT 349u
#define FUSION_KEY_BITSET_WORDS 11u
#define FUSION_MOUSE_BUTTON_COUNT 8u
#define FUSION_MAX_TEXT_SCALARS 256u

typedef uint64_t FusionEntity;
typedef uint32_t FusionComponentId;
typedef uint16_t FusionKey;
typedef uint8_t FusionMouseButton;

typedef struct FusionHeader {
    uint32_t magic;
    uint32_t abi_version;
    uint32_t struct_size;
    uint32_t reserved;
} FusionHeader;

typedef struct FusionBytes {
    const uint8_t *ptr;
    size_t len;
} FusionBytes;

typedef struct FusionMutBytes {
    uint8_t *ptr;
    size_t len;
} FusionMutBytes;

typedef struct FusionUuid {
    uint8_t bytes[16];
} FusionUuid;

typedef struct FusionVec2 {
    float x;
    float y;
} FusionVec2;

typedef struct FusionVec3 {
    float x;
    float y;
    float z;
} FusionVec3;

typedef struct FusionQuat {
    float x;
    float y;
    float z;
    float w;
} FusionQuat;

typedef struct FusionEnumEntry {
    uint32_t value;
    uint32_t reserved;
    FusionBytes name;
    FusionBytes display_name;
} FusionEnumEntry;

typedef struct FusionFieldDesc {
    uint32_t number;
    uint32_t offset;
    FusionFieldKind kind;
    uint32_t flags;
    FusionAssetKind asset_kind;
    uint32_t reserved0;
    float editor_min;
    float editor_max;
    float editor_step;
    uint32_t reserved1;
    FusionBytes name;
    FusionBytes display_name;
    const FusionEnumEntry *enum_entries;
    size_t enum_entry_count;
} FusionFieldDesc;

typedef struct FusionComponentDesc {
    FusionUuid uuid;
    uint32_t schema_version;
    uint32_t size;
    uint32_t alignment;
    uint32_t field_count;
    FusionBytes name;
    FusionBytes display_name;
    const FusionFieldDesc *fields;
    FusionBytes default_bytes;
} FusionComponentDesc;

typedef struct FusionGameDescription {
    FusionUuid uuid;
    uint32_t component_count;
    uint32_t reserved0;
    FusionBytes name;
    FusionBytes display_name;
    const FusionComponentDesc *components;
} FusionGameDescription;

typedef struct FusionInputFrame {
    uint32_t keys_held[FUSION_KEY_BITSET_WORDS];
    uint32_t keys_pressed[FUSION_KEY_BITSET_WORDS];
    uint32_t keys_released[FUSION_KEY_BITSET_WORDS];
    uint32_t mouse_held;
    uint32_t mouse_pressed;
    uint32_t mouse_released;
    float cursor_x;
    float cursor_y;
    float cursor_dx;
    float cursor_dy;
    float scroll_x;
    float scroll_y;
    uint8_t focused;
    uint8_t reserved0[3];
    uint32_t text_count;
    const uint32_t *text;
} FusionInputFrame;

typedef struct FusionFrame {
    uint64_t simulation_index;
    float delta_seconds;
    uint32_t reserved0;
    FusionInputFrame input;
} FusionFrame;

typedef struct FusionConstColumn {
    FusionComponentId component;
    uint32_t reserved0;
    const uint8_t *data;
    size_t stride;
} FusionConstColumn;

typedef struct FusionMutColumn {
    FusionComponentId component;
    uint32_t reserved0;
    uint8_t *data;
    size_t stride;
} FusionMutColumn;

typedef struct FusionChunk {
    const FusionEntity *entities;
    size_t row_count;
    const FusionConstColumn *read_columns;
    size_t read_column_count;
    const FusionMutColumn *write_columns;
    size_t write_column_count;
} FusionChunk;

typedef struct FusionQueryDesc {
    const FusionComponentId *read;
    size_t read_count;
    const FusionComponentId *write;
    size_t write_count;
    const FusionComponentId *with;
    size_t with_count;
    const FusionComponentId *without;
    size_t without_count;
} FusionQueryDesc;

typedef struct FusionHostContext FusionHostContext;
typedef struct FusionGameInstance FusionGameInstance;

typedef FusionVisitResult (*FusionVisitor)(void *user, const FusionChunk *chunk);

typedef struct FusionHostApi {
    FusionHeader header;
    FusionHostContext *context;

    FusionResult (*component_resolve)(FusionHostContext *, const FusionComponentDesc *, FusionComponentId *);
    FusionResult (*entity_alive)(FusionHostContext *, FusionEntity, uint8_t *);
    FusionResult (*component_has)(FusionHostContext *, FusionEntity, FusionComponentId, uint8_t *);
    FusionResult (*component_read)(FusionHostContext *, FusionEntity, FusionComponentId, FusionMutBytes);
    FusionResult (*component_write)(FusionHostContext *, FusionEntity, FusionComponentId, FusionBytes);
    FusionResult (*entity_spawn)(FusionHostContext *, FusionEntity *);
    FusionResult (*entity_despawn)(FusionHostContext *, FusionEntity);
    FusionResult (*component_add)(FusionHostContext *, FusionEntity, FusionComponentId, FusionBytes);
    FusionResult (*component_remove)(FusionHostContext *, FusionEntity, FusionComponentId);
    FusionResult (*query_each)(FusionHostContext *, const FusionQueryDesc *, FusionVisitor, void *);
    FusionResult (*scene_entity_resolve)(FusionHostContext *, const FusionUuid *, FusionEntity *);
    FusionResult (*camera_active_get)(FusionHostContext *, FusionEntity *);
    FusionResult (*camera_active_set)(FusionHostContext *, FusionEntity);
    FusionResult (*asset_request)(FusionHostContext *, const FusionUuid *, FusionAssetKind);
    FusionResult (*log)(FusionHostContext *, FusionLogLevel, FusionBytes);
    FusionResult (*report_error)(FusionHostContext *, FusionBytes);
    FusionResult (*last_error)(FusionHostContext *, FusionBytes *);
} FusionHostApi;

typedef struct FusionGameApi {
    FusionHeader header;
    const FusionGameDescription *description;
    FusionResult (*create)(const FusionHostApi *, FusionGameInstance **);
    FusionResult (*start)(FusionGameInstance *);
    FusionResult (*update)(FusionGameInstance *, const FusionFrame *);
    void (*destroy)(FusionGameInstance *);
} FusionGameApi;

/* Engine component storage. A game binds these through component_resolve and
 * must never declare their UUIDs as components it owns. */

typedef struct FusionTransform {
    FusionQuat rotation;
    FusionVec3 position;
    FusionVec3 scale;
} FusionTransform;

typedef struct FusionMeshRender {
    FusionUuid mesh;
} FusionMeshRender;

typedef struct FusionCamera {
    float fov;
    float far_plane;
    float near_plane;
} FusionCamera;

#define FUSION_TRANSFORM_UUID "7fb84f38-52b6-4fd9-8c2f-fbd08c7a9001"
#define FUSION_MESH_RENDER_UUID "7fb84f38-52b6-4fd9-8c2f-fbd08c7a9002"
#define FUSION_CAMERA_UUID "7fb84f38-52b6-4fd9-8c2f-fbd08c7a9003"
#define FUSION_ACTIVE_CAMERA_UUID "32ccdb02-85b1-4a9e-9db4-4034dc5679bf"

/* The one symbol a game module exports. */
typedef const FusionHeader *(*FusionGetApi)(uint32_t requested_abi_version);

FUSION_EXPORT const FusionHeader *fusion_game_get_api(uint32_t requested_abi_version);

#ifdef __cplusplus
}
#endif

#endif /* FUSION_GAME_H */
```

- [ ] **Verify:** `cc -fsyntax-only -std=c11 -Wall -Wextra -Werror -Iinclude include/fusion_game.h` exits cleanly. The real check arrives in goal 8.

## 8. Write the executable C/Zig layout comparison

- [ ] **Location:** new files `fusion-sdk/test/abi_layout.c` and `fusion-sdk/src/abi/layout_check.zig`.
- [ ] **Change:** the C file reports what the C compiler actually computed for every boundary type; the Zig test derives the same sequence from `@sizeOf`/`@alignOf`/`@offsetOf` and compares element by element.
- [ ] **Why not only `_Static_assert`s:** static asserts compare C against hand-typed numbers, so a matching pair of mistakes passes. Having each compiler report its own answer and comparing them is what "compare actual C and Zig constants" means. A handful of static asserts stay in the C file anyway, because they fail at compile time with a readable message.
- [ ] **Add `test/abi_layout.c`:**

```c
/* Executable C-side layout probe.
 *
 * `fusion_abi_layout_probe` reports what the C compiler actually computed for
 * every boundary type, in a fixed order: for each type, its size, its
 * alignment, then one offset per field in declaration order. The Zig test in
 * `src/abi/layout_check.zig` derives the same sequence with @sizeOf/@alignOf/
 * @offsetOf and compares element by element, so a divergence in either
 * language fails the build rather than corrupting memory at run time.
 *
 * Keep the PUSH_* calls below in the same order as `probe_types` in
 * `layout_check.zig`. A count mismatch is reported before any value is.
 */

#include <stdint.h>
#include <stddef.h>

#include "fusion_game.h"

_Static_assert(sizeof(FusionHeader) == 16, "FusionHeader must be 16 bytes");
_Static_assert(sizeof(FusionUuid) == 16, "FusionUuid must be 16 bytes");
_Static_assert(_Alignof(FusionUuid) == 1, "FusionUuid must be byte aligned");
_Static_assert(sizeof(FusionTransform) == 40, "FusionTransform must be 40 bytes");
_Static_assert(offsetof(FusionTransform, rotation) == 0, "rotation must lead Transform");
_Static_assert(offsetof(FusionTransform, position) == 16, "position must follow rotation");
_Static_assert(offsetof(FusionTransform, scale) == 28, "scale must follow position");
_Static_assert(sizeof(FusionMeshRender) == 16, "FusionMeshRender must be 16 bytes");
_Static_assert(sizeof(FusionCamera) == 12, "FusionCamera must be 12 bytes");
_Static_assert(sizeof(FusionResult) == 4, "every ABI enum is exactly 32 bits");
_Static_assert(FUSION_KEY_BITSET_WORDS * 32u >= FUSION_KEY_COUNT, "key bitset must cover every key");

#define PUSH(v)                        \
    do {                               \
        if (n < cap) out[n] = (uint32_t)(v); \
        ++n;                           \
    } while (0)

#define PUSH_TYPE(T)          \
    do {                      \
        PUSH(sizeof(T));      \
        PUSH(_Alignof(T));    \
    } while (0)

#define PUSH_OFF(T, f) PUSH(offsetof(T, f))

uint32_t fusion_abi_layout_probe(uint32_t *out, uint32_t cap)
{
    uint32_t n = 0;

    PUSH_TYPE(FusionHeader);
    PUSH_OFF(FusionHeader, magic);
    PUSH_OFF(FusionHeader, abi_version);
    PUSH_OFF(FusionHeader, struct_size);
    PUSH_OFF(FusionHeader, reserved);

    PUSH_TYPE(FusionBytes);
    PUSH_OFF(FusionBytes, ptr);
    PUSH_OFF(FusionBytes, len);

    PUSH_TYPE(FusionMutBytes);
    PUSH_OFF(FusionMutBytes, ptr);
    PUSH_OFF(FusionMutBytes, len);

    PUSH_TYPE(FusionUuid);
    PUSH_OFF(FusionUuid, bytes);

    PUSH_TYPE(FusionVec2);
    PUSH_OFF(FusionVec2, x);
    PUSH_OFF(FusionVec2, y);

    PUSH_TYPE(FusionVec3);
    PUSH_OFF(FusionVec3, x);
    PUSH_OFF(FusionVec3, y);
    PUSH_OFF(FusionVec3, z);

    PUSH_TYPE(FusionQuat);
    PUSH_OFF(FusionQuat, x);
    PUSH_OFF(FusionQuat, y);
    PUSH_OFF(FusionQuat, z);
    PUSH_OFF(FusionQuat, w);

    PUSH_TYPE(FusionEnumEntry);
    PUSH_OFF(FusionEnumEntry, value);
    PUSH_OFF(FusionEnumEntry, reserved);
    PUSH_OFF(FusionEnumEntry, name);
    PUSH_OFF(FusionEnumEntry, display_name);

    PUSH_TYPE(FusionFieldDesc);
    PUSH_OFF(FusionFieldDesc, number);
    PUSH_OFF(FusionFieldDesc, offset);
    PUSH_OFF(FusionFieldDesc, kind);
    PUSH_OFF(FusionFieldDesc, flags);
    PUSH_OFF(FusionFieldDesc, asset_kind);
    PUSH_OFF(FusionFieldDesc, reserved0);
    PUSH_OFF(FusionFieldDesc, editor_min);
    PUSH_OFF(FusionFieldDesc, editor_max);
    PUSH_OFF(FusionFieldDesc, editor_step);
    PUSH_OFF(FusionFieldDesc, reserved1);
    PUSH_OFF(FusionFieldDesc, name);
    PUSH_OFF(FusionFieldDesc, display_name);
    PUSH_OFF(FusionFieldDesc, enum_entries);
    PUSH_OFF(FusionFieldDesc, enum_entry_count);

    PUSH_TYPE(FusionComponentDesc);
    PUSH_OFF(FusionComponentDesc, uuid);
    PUSH_OFF(FusionComponentDesc, schema_version);
    PUSH_OFF(FusionComponentDesc, size);
    PUSH_OFF(FusionComponentDesc, alignment);
    PUSH_OFF(FusionComponentDesc, field_count);
    PUSH_OFF(FusionComponentDesc, name);
    PUSH_OFF(FusionComponentDesc, display_name);
    PUSH_OFF(FusionComponentDesc, fields);
    PUSH_OFF(FusionComponentDesc, default_bytes);

    PUSH_TYPE(FusionGameDescription);
    PUSH_OFF(FusionGameDescription, uuid);
    PUSH_OFF(FusionGameDescription, component_count);
    PUSH_OFF(FusionGameDescription, reserved0);
    PUSH_OFF(FusionGameDescription, name);
    PUSH_OFF(FusionGameDescription, display_name);
    PUSH_OFF(FusionGameDescription, components);

    PUSH_TYPE(FusionInputFrame);
    PUSH_OFF(FusionInputFrame, keys_held);
    PUSH_OFF(FusionInputFrame, keys_pressed);
    PUSH_OFF(FusionInputFrame, keys_released);
    PUSH_OFF(FusionInputFrame, mouse_held);
    PUSH_OFF(FusionInputFrame, mouse_pressed);
    PUSH_OFF(FusionInputFrame, mouse_released);
    PUSH_OFF(FusionInputFrame, cursor_x);
    PUSH_OFF(FusionInputFrame, cursor_y);
    PUSH_OFF(FusionInputFrame, cursor_dx);
    PUSH_OFF(FusionInputFrame, cursor_dy);
    PUSH_OFF(FusionInputFrame, scroll_x);
    PUSH_OFF(FusionInputFrame, scroll_y);
    PUSH_OFF(FusionInputFrame, focused);
    PUSH_OFF(FusionInputFrame, reserved0);
    PUSH_OFF(FusionInputFrame, text_count);
    PUSH_OFF(FusionInputFrame, text);

    PUSH_TYPE(FusionFrame);
    PUSH_OFF(FusionFrame, simulation_index);
    PUSH_OFF(FusionFrame, delta_seconds);
    PUSH_OFF(FusionFrame, reserved0);
    PUSH_OFF(FusionFrame, input);

    PUSH_TYPE(FusionConstColumn);
    PUSH_OFF(FusionConstColumn, component);
    PUSH_OFF(FusionConstColumn, reserved0);
    PUSH_OFF(FusionConstColumn, data);
    PUSH_OFF(FusionConstColumn, stride);

    PUSH_TYPE(FusionMutColumn);
    PUSH_OFF(FusionMutColumn, component);
    PUSH_OFF(FusionMutColumn, reserved0);
    PUSH_OFF(FusionMutColumn, data);
    PUSH_OFF(FusionMutColumn, stride);

    PUSH_TYPE(FusionChunk);
    PUSH_OFF(FusionChunk, entities);
    PUSH_OFF(FusionChunk, row_count);
    PUSH_OFF(FusionChunk, read_columns);
    PUSH_OFF(FusionChunk, read_column_count);
    PUSH_OFF(FusionChunk, write_columns);
    PUSH_OFF(FusionChunk, write_column_count);

    PUSH_TYPE(FusionQueryDesc);
    PUSH_OFF(FusionQueryDesc, read);
    PUSH_OFF(FusionQueryDesc, read_count);
    PUSH_OFF(FusionQueryDesc, write);
    PUSH_OFF(FusionQueryDesc, write_count);
    PUSH_OFF(FusionQueryDesc, with);
    PUSH_OFF(FusionQueryDesc, with_count);
    PUSH_OFF(FusionQueryDesc, without);
    PUSH_OFF(FusionQueryDesc, without_count);

    PUSH_TYPE(FusionHostApi);
    PUSH_OFF(FusionHostApi, header);
    PUSH_OFF(FusionHostApi, context);
    PUSH_OFF(FusionHostApi, component_resolve);
    PUSH_OFF(FusionHostApi, entity_alive);
    PUSH_OFF(FusionHostApi, component_has);
    PUSH_OFF(FusionHostApi, component_read);
    PUSH_OFF(FusionHostApi, component_write);
    PUSH_OFF(FusionHostApi, entity_spawn);
    PUSH_OFF(FusionHostApi, entity_despawn);
    PUSH_OFF(FusionHostApi, component_add);
    PUSH_OFF(FusionHostApi, component_remove);
    PUSH_OFF(FusionHostApi, query_each);
    PUSH_OFF(FusionHostApi, scene_entity_resolve);
    PUSH_OFF(FusionHostApi, camera_active_get);
    PUSH_OFF(FusionHostApi, camera_active_set);
    PUSH_OFF(FusionHostApi, asset_request);
    PUSH_OFF(FusionHostApi, log);
    PUSH_OFF(FusionHostApi, report_error);
    PUSH_OFF(FusionHostApi, last_error);

    PUSH_TYPE(FusionGameApi);
    PUSH_OFF(FusionGameApi, header);
    PUSH_OFF(FusionGameApi, description);
    PUSH_OFF(FusionGameApi, create);
    PUSH_OFF(FusionGameApi, start);
    PUSH_OFF(FusionGameApi, update);
    PUSH_OFF(FusionGameApi, destroy);

    PUSH_TYPE(FusionTransform);
    PUSH_OFF(FusionTransform, rotation);
    PUSH_OFF(FusionTransform, position);
    PUSH_OFF(FusionTransform, scale);

    PUSH_TYPE(FusionMeshRender);
    PUSH_OFF(FusionMeshRender, mesh);

    PUSH_TYPE(FusionCamera);
    PUSH_OFF(FusionCamera, fov);
    PUSH_OFF(FusionCamera, far_plane);
    PUSH_OFF(FusionCamera, near_plane);

    /* Published constants, in the same order as `probe_constants`. */
    PUSH(FUSION_ABI_VERSION);
    PUSH(FUSION_ABI_MAGIC);
    PUSH(FUSION_KEY_COUNT);
    PUSH(FUSION_KEY_BITSET_WORDS);
    PUSH(FUSION_MOUSE_BUTTON_COUNT);
    PUSH(FUSION_MAX_TEXT_SCALARS);
    PUSH(FUSION_MAX_CUSTOM_COMPONENTS);
    PUSH(FUSION_MAX_FIELDS_PER_COMPONENT);
    PUSH(FUSION_MAX_COMPONENT_SIZE);
    PUSH(FUSION_MAX_COMPONENT_ALIGNMENT);
    PUSH(FUSION_MAX_QUERY_TERMS);
    PUSH(FUSION_FIELD_FLAGS_KNOWN);

    return n;
}

#undef PUSH_OFF
#undef PUSH_TYPE
#undef PUSH
```

- [ ] **Add `src/abi/layout_check.zig`:**

```zig
//! Compares the C compiler's actual layout answers against Zig's for every
//! boundary type. `test/abi_layout.c` fills the same sequence; see the comment
//! at the top of that file for the ordering contract.

const std = @import("std");

const components = @import("components.zig");
const input = @import("input.zig");
const tables = @import("tables.zig");
const types = @import("types.zig");

extern fn fusion_abi_layout_probe(out: [*]u32, cap: u32) u32;

/// Zig tracks `@embedFile` inputs for caching but not the headers a C source
/// file includes. Embedding the header makes an edit to it invalidate this
/// test instead of silently reusing a stale binary.
const header_source = @embedFile("fusion_game_header");

/// Declaration order must match the PUSH_TYPE calls in `test/abi_layout.c`.
const probe_types = .{
    types.Header,
    types.Bytes,
    types.MutBytes,
    types.Uuid,
    types.Vec2,
    types.Vec3,
    types.Quat,
    components.EnumEntry,
    components.FieldDesc,
    components.ComponentDesc,
    components.GameDescription,
    input.InputFrame,
    input.Frame,
    tables.ConstColumn,
    tables.MutColumn,
    tables.Chunk,
    tables.QueryDesc,
    tables.HostApi,
    tables.GameApi,
    components.engine.Transform,
    components.engine.MeshRender,
    components.engine.Camera,
};

/// Declaration order must match the trailing PUSH calls in `test/abi_layout.c`.
const probe_constants = [_]u32{
    types.abi_version,
    types.magic,
    input.key_count,
    input.key_bitset_words,
    input.mouse_button_count,
    input.max_text_scalars,
    types.limits.max_custom_components,
    types.limits.max_fields_per_component,
    types.limits.max_component_size,
    types.limits.max_component_alignment,
    types.limits.max_query_terms,
    components.field_flags_known,
};

const expected = blk: {
    var acc: []const u32 = &.{};
    for (probe_types) |T| {
        acc = acc ++ [_]u32{ @sizeOf(T), @alignOf(T) };
        for (@typeInfo(T).@"struct".fields) |field| {
            acc = acc ++ [_]u32{@offsetOf(T, field.name)};
        }
    }
    break :blk acc ++ probe_constants;
};

/// Human-readable label for entry `index`, so a failure names the type and
/// field instead of an opaque ordinal.
fn labelFor(index: usize) []const u8 {
    comptime var labels: []const []const u8 = &.{};
    comptime {
        for (probe_types) |T| {
            labels = labels ++ [_][]const u8{
                @typeName(T) ++ " size",
                @typeName(T) ++ " alignment",
            };
            for (@typeInfo(T).@"struct".fields) |field| {
                labels = labels ++ [_][]const u8{@typeName(T) ++ "." ++ field.name};
            }
        }
        for (0..probe_constants.len) |i| {
            labels = labels ++ [_][]const u8{std.fmt.comptimePrint("constant #{d}", .{i})};
        }
    }
    return labels[index];
}

test "the C header and the Zig ABI agree on every boundary layout" {
    try std.testing.expect(std.mem.indexOf(u8, header_source, "FUSION_GAME_H") != null);

    var actual: [expected.len + 16]u32 = undefined;
    const count = fusion_abi_layout_probe(&actual, actual.len);

    try std.testing.expectEqual(@as(u32, expected.len), count);

    var mismatches: usize = 0;
    for (expected, 0..) |want, i| {
        if (actual[i] != want) {
            std.debug.print(
                "ABI layout mismatch at {s}: zig={d} c={d}\n",
                .{ labelFor(i), want, actual[i] },
            );
            mismatches += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, 0), mismatches);
}
```

- [ ] **Verify (after goal 11):** temporarily widen one C field — change `FusionEnumEntry.reserved` from `uint32_t` to `uint64_t` — and confirm `zig build test` fails with four labeled lines naming `components.EnumEntry`. Change it back.

## 9. Write the `fusion` module root

- [ ] **Location:** new file `fusion-sdk/src/root.zig` — the complete file.
- [ ] **Change:** the game-facing surface: typed re-exports plus the storage conversions the ABI mandates.
- [ ] **Why it is thin:** component derivation is plan 06's job. What must exist now are the boolean and enum conversions, because arbitrary component bytes must never become an invalid Zig `bool` or an out-of-range closed enum.
- [ ] **Replacement:**

```zig
//! `fusion`: the ergonomic game-facing module.
//!
//! In this plan it is a thin, typed surface over `fusion_abi` plus the storage
//! conversions the ABI requires. Component derivation lands in plan 06; keep
//! everything here dependency-free so a game imports only `fusion` and `std`.

const std = @import("std");

pub const abi = @import("fusion_abi");

pub const Entity = abi.Entity;
pub const Quat = abi.Quat;
pub const Uuid = abi.Uuid;
pub const Vec2 = abi.Vec2;
pub const Vec3 = abi.Vec3;
pub const Key = abi.Key;
pub const MouseButton = abi.MouseButton;
pub const Frame = abi.Frame;

pub const Transform = abi.engine.Transform;
pub const MeshRender = abi.engine.MeshRender;
pub const Camera = abi.engine.Camera;
pub const ActiveCamera = abi.engine.ActiveCamera;

/// Component bytes must never decode into an invalid Zig `bool`, so booleans
/// cross the ABI as `u8` and are converted here.
pub fn boolFromStorage(raw: u8) bool {
    return raw != 0;
}

pub fn boolToStorage(value: bool) u8 {
    return @intFromBool(value);
}

/// Decode a `u32` enum field, returning null for a value outside the declared
/// vocabulary rather than producing an invalid closed-enum representation.
pub fn enumFromStorage(comptime E: type, raw: u32) ?E {
    return std.enums.fromInt(E, raw);
}

pub fn enumToStorage(comptime E: type, value: E) u32 {
    return @intFromEnum(value);
}

pub fn keyHeld(frame: *const Frame, key: Key) bool {
    return abi.input.keyHeld(&frame.input, key);
}

pub fn keyPressed(frame: *const Frame, key: Key) bool {
    return abi.input.keyPressed(&frame.input, key);
}

pub fn keyReleased(frame: *const Frame, key: Key) bool {
    return abi.input.keyReleased(&frame.input, key);
}

pub fn mouseHeld(frame: *const Frame, button: MouseButton) bool {
    return abi.input.mouseHeld(&frame.input, button);
}

pub fn textScalars(frame: *const Frame) []const u32 {
    return abi.input.textScalars(&frame.input) orelse &.{};
}

const testing = std.testing;

test "boolean storage conversion never produces an invalid bool" {
    try testing.expect(!boolFromStorage(0));
    try testing.expect(boolFromStorage(1));
    try testing.expect(boolFromStorage(0xff));
    try testing.expectEqual(@as(u8, 1), boolToStorage(true));
    try testing.expectEqual(@as(u8, 0), boolToStorage(false));
}

test "enum storage conversion rejects values outside the vocabulary" {
    const Mode = enum(u32) { idle = 0, walk = 1, run = 7 };

    try testing.expectEqual(Mode.run, enumFromStorage(Mode, 7).?);
    try testing.expect(enumFromStorage(Mode, 2) == null);
    try testing.expectEqual(@as(u32, 7), enumToStorage(Mode, .run));
}

test "input helpers read the borrowed frame view" {
    var frame: Frame = .{ .simulation_index = 3, .delta_seconds = 0.5, .input = .{} };
    abi.input.bitSet(&frame.input.keys_held, @intFromEnum(Key.w));
    frame.input.mouse_held = abi.input.mouseMask(.right);

    try testing.expect(keyHeld(&frame, .w));
    try testing.expect(!keyPressed(&frame, .w));
    try testing.expect(mouseHeld(&frame, .right));
    try testing.expectEqual(@as(usize, 0), textScalars(&frame).len);
}

test "the sdk re-exports engine storage with the published layout" {
    try testing.expectEqual(@as(usize, 40), @sizeOf(Transform));
    try testing.expectEqual(@as(usize, 16), @sizeOf(MeshRender));
    try testing.expectEqual(@as(usize, 12), @sizeOf(Camera));
    try testing.expectEqual(@as(usize, 0), @sizeOf(ActiveCamera));
}
```

- [ ] **Verify (after goal 11):** these four tests run as the second test binary.

## 10. Write one fixture game used by both entry paths

- [ ] **Location:** new files `fusion-sdk/test/fixture_game.zig` and `fusion-sdk/test/entry_test.zig`.
- [ ] **Change:** a real compiled game — a custom component, private instance state, one exported symbol — and the tests that reach it statically and through `std.DynLib`.
- [ ] **Why a real fixture:** a hand-written `GameApi` value proves nothing about symbol visibility or about the code staying mapped. This one is compiled once into a shared library and once into the test binary.
- [ ] **Add `test/fixture_game.zig`:**

```zig
//! One fixture game, used by both the static and the dynamic entry tests.
//!
//! A fabricated table cannot prove symbol visibility or that the code stays
//! mapped, so this is a real compiled game: it declares a custom component,
//! allocates private instance state, and exports exactly one C symbol.

const std = @import("std");

const fusion = @import("fusion");

const abi = fusion.abi;

pub const Health = extern struct {
    current: f32 = 100,
    max: f32 = 100,
    invulnerable: u8 = 0,
    reserved0: [3]u8 = .{ 0, 0, 0 },
};

const health_uuid = abi.Uuid.parseComptime("2f4b8f91-6a3d-4c22-9f18-77b1d0e5c401");
const game_uuid = abi.Uuid.parseComptime("c0ffee00-1111-4222-8333-444455556666");

const health_default = Health{};

const health_fields = [_]abi.FieldDesc{
    .{
        .number = 1,
        .offset = @offsetOf(Health, "current"),
        .kind = .f32,
        .name = abi.Bytes.fromSlice("current"),
        .display_name = abi.Bytes.fromSlice("Current"),
    },
    .{
        .number = 2,
        .offset = @offsetOf(Health, "max"),
        .kind = .f32,
        .name = abi.Bytes.fromSlice("max"),
        .display_name = abi.Bytes.fromSlice("Max"),
    },
    .{
        .number = 3,
        .offset = @offsetOf(Health, "invulnerable"),
        .kind = .bool_u8,
        .name = abi.Bytes.fromSlice("invulnerable"),
        .display_name = abi.Bytes.fromSlice("Invulnerable"),
    },
};

const health_desc = abi.ComponentDesc{
    .uuid = health_uuid,
    .schema_version = 1,
    .size = @sizeOf(Health),
    .alignment = @alignOf(Health),
    .field_count = health_fields.len,
    .name = abi.Bytes.fromSlice("fixture.health"),
    .display_name = abi.Bytes.fromSlice("Health"),
    .fields = &health_fields,
    .default_bytes = abi.Bytes.fromSlice(std.mem.asBytes(&health_default)),
};

const custom_components = [_]abi.ComponentDesc{health_desc};

const description = abi.GameDescription{
    .uuid = game_uuid,
    .component_count = custom_components.len,
    .name = abi.Bytes.fromSlice("fixture"),
    .display_name = abi.Bytes.fromSlice("Fixture Game"),
    .components = &custom_components,
};

/// Private game state. The host never sees inside this, and nothing here is
/// restricted to the ABI's POD storage rules.
const Instance = struct {
    host: *const abi.HostApi,
    health_id: abi.ComponentId = 0,
    steps: u64 = 0,
    log_buffer: std.ArrayListUnmanaged(u8) = .empty,
};

fn create(host: *const abi.HostApi, out: *?*abi.GameInstance) callconv(.c) abi.Result {
    const allocator = std.heap.page_allocator;
    const instance = allocator.create(Instance) catch return .out_of_memory;
    instance.* = .{ .host = host };

    const resolve = host.component_resolve orelse {
        allocator.destroy(instance);
        return .incompatible;
    };
    const result = resolve(host.context, &health_desc, &instance.health_id);
    if (result != .ok) {
        allocator.destroy(instance);
        return result;
    }

    out.* = @ptrCast(instance);
    return .ok;
}

fn start(handle: *abi.GameInstance) callconv(.c) abi.Result {
    const instance: *Instance = @ptrCast(@alignCast(handle));
    instance.steps = 0;
    return .ok;
}

fn update(handle: *abi.GameInstance, frame: *const abi.Frame) callconv(.c) abi.Result {
    const instance: *Instance = @ptrCast(@alignCast(handle));
    if (abi.input.validateFrame(frame) != .ok) return .invalid_argument;
    instance.steps += 1;
    return .ok;
}

fn destroy(handle: *abi.GameInstance) callconv(.c) void {
    const instance: *Instance = @ptrCast(@alignCast(handle));
    instance.log_buffer.deinit(std.heap.page_allocator);
    std.heap.page_allocator.destroy(instance);
}

const game_api = abi.GameApi{
    .description = &description,
    .create = &create,
    .start = &start,
    .update = &update,
    .destroy = &destroy,
};

/// The only symbol this module exports. Static and dynamic hosts both reach
/// the game through it, so neither depends on Zig name mangling.
pub export fn fusion_game_get_api(requested_abi_version: u32) callconv(.c) ?*const abi.Header {
    if (requested_abi_version != abi.abi_version) return null;
    return &game_api.header;
}
```

- [ ] **Note the `pub` on the export.** Without it the entry test cannot call the static path by name, and the compiler says so explicitly.
- [ ] **Add `test/entry_test.zig`:**

```zig
//! Proves the fixture is reachable the same way when it is compiled into the
//! host and when it is loaded from a shared library.

const std = @import("std");

const abi = @import("fusion_abi");
const build_options = @import("build_options");

const fixture = @import("fixture_game.zig");

fn apiFromHeader(header: *const abi.Header) *const abi.GameApi {
    return @ptrCast(@alignCast(header));
}

test "the statically linked fixture publishes a validated table" {
    const header = fixture.fusion_game_get_api(abi.abi_version) orelse
        return error.EntryReturnedNull;
    const api = apiFromHeader(header);
    const checked = try abi.tables.checkGameApi(api);

    try std.testing.expectEqualStrings("fixture", checked.description.name.asSlice().?);
    try std.testing.expectEqual(@as(u32, 1), checked.description.component_count);
    try std.testing.expect(fixture.fusion_game_get_api(abi.abi_version + 1) == null);
}

test "the same fixture loads dynamically through its exported symbol" {
    var lib = std.DynLib.open(build_options.fixture_library_path) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer lib.close();

    const get_api = lib.lookup(abi.GetApi, "fusion_game_get_api") orelse
        return error.EntrySymbolMissing;
    const header = get_api(abi.abi_version) orelse return error.EntryReturnedNull;
    const checked = try abi.tables.checkGameApi(apiFromHeader(header));

    try std.testing.expectEqualStrings("fixture", checked.description.name.asSlice().?);
    try std.testing.expect(get_api(abi.abi_version + 1) == null);

    // Nothing but the entry point may be visible: a host that reached the
    // callbacks by name would be depending on Zig's symbol mangling.
    try std.testing.expect(lib.lookup(*const anyopaque, "create") == null);
    try std.testing.expect(lib.lookup(*const anyopaque, "start") == null);
    try std.testing.expect(lib.lookup(*const anyopaque, "update") == null);
    try std.testing.expect(lib.lookup(*const anyopaque, "destroy") == null);
}

test "the fixture's custom component obeys the v1 storage rules" {
    const header = fixture.fusion_game_get_api(abi.abi_version).?;
    const checked = try abi.tables.checkGameApi(apiFromHeader(header));
    const descs = checked.description.componentSlice().?;

    try std.testing.expectEqual(@as(usize, 1), descs.len);
    const desc = descs[0];
    try std.testing.expect(!abi.engine.isEngineUuid(desc.uuid));
    try std.testing.expectEqual(@as(usize, desc.size), desc.default_bytes.asSlice().?.len);
    try std.testing.expect(desc.alignment <= abi.limits.max_component_alignment);
    try std.testing.expect(desc.size <= abi.limits.max_component_size);

    for (desc.fieldSlice().?) |field| {
        try std.testing.expect(field.number != 0);
        try std.testing.expect(field.kind.isPersistable());
        try std.testing.expect(field.offset + field.kind.size().? <= desc.size);
        try std.testing.expectEqual(@as(u32, 0), field.flags & ~abi.components.field_flags_known);
    }
}
```

- [ ] **Verify (after goal 11):** the fourth test binary reports 3 passing tests.

## 11. Write `build.zig` and run the whole SDK

- [ ] **Location:** new file `fusion-sdk/build.zig` — the complete file.
- [ ] **Change:** export the two modules, install the public header, and wire four test binaries: ABI, SDK, C layout, and entry.
- [ ] **Decision — the C layout test and the entry test both set `link_libc = true`, for different reasons.** The layout test needs libc because it compiles a C translation unit. The entry test needs it because `std.DynLib` falls back to its own hand-rolled ELF loader when libc is absent, and that loader returned a garbage pointer for this library; with libc it uses `dlopen`, which is what a real host does. This cost an hour to find — do not remove either.
- [ ] **Decision — the header is registered as an anonymous import as well as an include path.** Zig's build cache does not track the headers a C source file includes, so editing `fusion_game.h` alone leaves a stale, passing layout test. The `addAnonymousImport` + `@embedFile` pair makes the header a tracked input. Verified: without it a deliberate header change was silently ignored; with it the test fails immediately.
- [ ] **Replacement:**

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // The ABI module imports nothing but std. Never add a dependency here.
    const abi_mod = b.addModule("fusion_abi", .{
        .root_source_file = b.path("src/abi/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const sdk_mod = b.addModule("fusion", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "fusion_abi", .module = abi_mod }},
    });
    b.installDirectory(.{
        .source_dir = b.path("include"),
        .install_dir = .header,
        .install_subdir = "",
    });

    const abi_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/abi/root.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });

    const sdk_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "fusion_abi", .module = abi_mod }},
        }),
    });

    // The C mirror is checked by compiling it and comparing the C compiler's
    // own offsets against Zig's, so this test must link libc.
    const layout_module = b.createModule(.{
        .root_source_file = b.path("src/abi/layout_check.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    layout_module.addIncludePath(b.path("include"));
    // Zig caches C compilation without tracking the headers it includes, so
    // the header is also registered as an embedded asset. Editing it then
    // invalidates this test instead of silently reusing a stale binary.
    layout_module.addAnonymousImport("fusion_game_header", .{
        .root_source_file = b.path("include/fusion_game.h"),
    });
    layout_module.addCSourceFile(.{
        .file = b.path("test/abi_layout.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    const layout_tests = b.addTest(.{ .root_module = layout_module });

    // One fixture game, reached two ways. A hand-written table would not prove
    // symbol visibility or that the code stays mapped.
    const fixture_mod = b.createModule(.{
        .root_source_file = b.path("test/fixture_game.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "fusion", .module = sdk_mod }},
    });
    const fixture_lib = b.addLibrary(.{
        .name = "fusion_fixture_game",
        .linkage = .dynamic,
        .root_module = fixture_mod,
    });

    const entry_options = b.addOptions();
    entry_options.addOptionPath("fixture_library_path", fixture_lib.getEmittedBin());

    const entry_mod = b.createModule(.{
        .root_source_file = b.path("test/entry_test.zig"),
        .target = target,
        .optimize = optimize,
        // Without libc, std.DynLib uses its own ELF loader instead of dlopen;
        // load the fixture the way a real host will.
        .link_libc = true,
        .imports = &.{
            .{ .name = "fusion", .module = sdk_mod },
            .{ .name = "fusion_abi", .module = abi_mod },
        },
    });
    entry_mod.addOptions("build_options", entry_options);
    const entry_tests = b.addTest(.{ .root_module = entry_mod });

    const test_step = b.step("test", "Run ABI, SDK, and C layout tests");
    test_step.dependOn(&b.addRunArtifact(abi_tests).step);
    test_step.dependOn(&b.addRunArtifact(sdk_tests).step);
    test_step.dependOn(&b.addRunArtifact(layout_tests).step);
    test_step.dependOn(&b.addRunArtifact(entry_tests).step);

    const check_module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "fusion_abi", .module = abi_mod }},
    });
    const check_compile = b.addObject(.{
        .name = "fusion_sdk_check",
        .root_module = check_module,
    });
    const check = b.step("check", "Check if the SDK compiles");
    check.dependOn(&check_compile.step);
}
```

- [ ] **Verify:**

```sh
cd /home/jparsons/repos/fusion/fusion-sdk
zig build test --summary all
```

Expect `Build Summary: 11/11 steps succeeded; 53/53 tests passed`, split 23 + 4 + 23 + 3 across the four binaries.

- [ ] **Verify the ABI has no dependencies:** `zig build check` succeeds, and the audit greps in goal 14 come back empty.

## 12. Give zimp's identifiers a C layout

- [ ] **Location:** `zimp/src/id/uuid.zig` — `Uuid`; `zimp/src/id/id_types.zig` — the struct `TypedId` returns.
- [ ] **Change:** two words. Both become `extern struct`.
- [ ] **Why:** an `extern struct` field must itself be extern-compatible. `MeshRenderComponent.mesh` is a `zimp.AssetId`, which wraps a `Uuid`, which wraps `[16]u8`. While those are plain structs, `MeshRenderComponent` cannot be an `extern struct` at all, and its layout can only be *asserted* rather than *guaranteed*. Making the two wrappers extern costs nothing — the layout is already 16 bytes at alignment 1 — and lets all four engine components carry a real language guarantee.
- [ ] **Why it is safe:** `extern` on a Zig struct changes the layout guarantee, not the API. Every method on `Uuid` and `TypedId` — `v4`, `deriveV8`, `parse`, `parseComptime`, `toString`, `eql`, `jsonParse`, `jsonStringify`, `format` — is untouched, and the byte layout is identical to what auto layout already produced. Verified: all 654 zimp tests pass with no other edit.
- [ ] **In `zimp/src/id/uuid.zig`, replace:**

```zig
pub const Uuid = struct {
    bytes: [16]u8,
```

with:

```zig
pub const Uuid = extern struct {
    bytes: [16]u8,
```

- [ ] **In `zimp/src/id/id_types.zig`, replace:**

```zig
    return struct {
        uuid: Uuid,
```

with:

```zig
    return extern struct {
        uuid: Uuid,
```

- [ ] **Verify:**

```sh
cd /home/jparsons/repos/fusion/zimp && zig build test --summary all
```

Expect `654/654 tests passed`.

- [ ] **Now point the runtime at this checkout.** In `fusion-runtime/build.zig.zon`, replace:

```zig
        .zimp = .{
            .url = "git+https://github.com/Fusion-Engine-Labs/zimp.git#80b76da76d836e4eb347cb22424e061ab45196a3",
            .hash = "zimp-0.0.0-jO8AWqpREwC2UpIz-wPOSSGNeLI945vSbaHHs0k0EsU6",
        },
```

with:

```zig
        .zimp = .{
            .path = "../zimp",
        },
```

- [ ] **Understand what that costs.** The pinned commit `80b76da` is not an object in the local `zimp/` repository, so this is not only a "use my edits" switch — it moves the runtime from a fetched tarball onto local `zimp` HEAD (`6a9b88b`, currently on the `rename` branch). Verified: the runtime's full suite and the editor's full suite pass against local HEAD *before* the `extern` edits, so the version move on its own is clean. `fusion-runtime` is the only consumer of zimp in this workspace, so nothing else is affected.
- [ ] **Before anyone else builds this,** commit the two-word change in `zimp/`, push it, and re-pin `fusion-runtime/build.zig.zon` to that commit's URL and hash. A path dependency is right while the two repos are co-developed — `fusion-editor` already depends on `fusion-runtime` this way — but it does not travel. The audit's warning applies: testing a local dependency does not prove a consumer uses it.
- [ ] **To undo just this goal,** restore the `.url`/`.hash` pair above and revert the two `extern` keywords; goal 13 then needs `MeshRenderComponent` left as a plain `struct` and the extern assertion in `abi_layout.zig` dropped. Everything else in this plan is unaffected.
- [ ] **Verify:**

```sh
cd /home/jparsons/repos/fusion/fusion-runtime && zig build test --summary all
```

Expect `145/145 tests passed` — unchanged from before this goal. The runtime does not yet know about the ABI; that is goal 13.

## 13. Point the runtime at `fusion_abi` and prove engine storage conformance

- [ ] **Location:** `fusion-runtime/build.zig.zon`, `fusion-runtime/build.zig`, `fusion-runtime/src/core/math.zig`, `fusion-runtime/src/ecs/components.zig`, `fusion-runtime/src/root.zig`, and a new `fusion-runtime/src/ecs/abi_layout.zig`.
- [ ] **Decision — the runtime declares its own storage types and proves they match the ABI, rather than aliasing the ABI structs.** The design doc said "use ABI engine storage aliases". Goal 12 removed the zimp half of what blocked that. The zlm half remains, and it is not a matter of call-site count: zlm's matrix API is *typed on zlm's own `Vec3`*. `Mat4.createLookAt(eye: Vec3, center: Vec3, up: Vec3)`, `Mat4.createTranslation(v: Vec3)`, `Mat4.createAngleAxis(axis: Vec3, …)`, and `Vec3.transformPosition(mat: Mat4)` all take and return `zlm.Vec3`. Aliasing `TransformComponent.position` to `abi.Vec3` — a bare `extern struct` with no methods, as it must be inside a dependency-free module — would therefore insert a conversion at every matrix boundary in the renderer, the scene codecs, and the editor camera. The alternative is dropping zlm and writing Fusion's own `Mat4`/`Mat3`, which is a plan of its own.

  So: each engine component is declared once in the ABI (for games) and once in the runtime (for the engine), both as `extern struct`s with guaranteed C layout, and a compile-time check asserts the two descriptions are the same bytes. That is the property a loaded game actually depends on. Revisit this if and when zlm is replaced.

- [ ] **In `fusion-runtime/build.zig.zon`, add this as the first entry in `.dependencies`:**

```zig
        .fusion_sdk = .{
            .path = "../fusion-sdk",
        },
```

- [ ] **In `fusion-runtime/build.zig`, add this immediately above `const zlm_dep = b.dependency("zlm", .{`:**

```zig
    const sdk_dep = b.dependency("fusion_sdk", .{
        .target = target,
        .optimize = optimize,
    });
    b.modules.put(b.graph.arena, b.dupe("fusion_abi"), sdk_dep.module("fusion_abi")) catch @panic("OOM");

```

- [ ] **Why the `b.modules.put`:** it re-exports `fusion_abi` under the runtime's own build so downstream consumers (the editor, and later the player) can reach it, exactly as the file already does for `zimp`.
- [ ] **In the same file, add this as the first field of the `const deps: Deps = .{` initializer:**

```zig
        .fusion_abi = sdk_dep.module("fusion_abi"),
```

- [ ] **Add this as the first field of `const Deps = struct {`:**

```zig
    fusion_abi: *std.Build.Module,
```

- [ ] **Add this as the first line of `Deps.wire`:**

```zig
        mod.addImport("fusion_abi", deps.fusion_abi);
```

- [ ] **In `fusion-runtime/src/core/math.zig`, replace:**

```zig
pub const Quat = struct {
```

with:

```zig
pub const Quat = extern struct {
```

- [ ] **Why this is the whole change to `math.zig`:** `Quat` is the runtime's own type, not zlm's, so marking it `extern` costs nothing. Every method, `Quat.identity`, `toMat4`, `slerp`, and all call sites keep working.
- [ ] **In `fusion-runtime/src/ecs/components.zig`, make all four engine components `extern`.** Replace each of these four declaration lines:

```zig
pub const TransformComponent = struct {
pub const MeshRenderComponent = struct {
pub const CameraComponent = struct {
pub const ActiveCamera = struct {
```

with, respectively:

```zig
pub const TransformComponent = extern struct {
pub const MeshRenderComponent = extern struct {
pub const CameraComponent = extern struct {
pub const ActiveCamera = extern struct {
```

- [ ] **`MeshRenderComponent` only compiles as `extern` because of goal 12.** If that goal was skipped or reverted, this line fails with a message about `AssetId` not being extern-compatible.
- [ ] **Change nothing else in that file.** The `schema_meta` blocks, field order, defaults, and every method stay exactly as they are; `extern` is a layout guarantee, not an API change, and `deriveSchema` reads `@typeInfo(T).@"struct".fields` the same way for both layouts.
- [ ] **Add the new file `fusion-runtime/src/ecs/abi_layout.zig`:**

```zig
//! Compile-time proof that the runtime's engine component storage is exactly
//! the layout `fusion_abi` publishes to games.
//!
//! Every engine component is an `extern struct`, so each one has a guaranteed
//! C layout. What still has to be checked is that the guaranteed layout is the
//! one the ABI published: total size, alignment, and the offset and storage
//! kind of every numbered field. A mismatch fails the build rather than the
//! play session.

const std = @import("std");

const abi = @import("fusion_abi");

const components = @import("components.zig");

/// One engine component: the runtime storage type, the descriptor games bind
/// against, and the runtime field name behind each persisted field number.
const Binding = struct {
    Storage: type,
    desc: *const abi.ComponentDesc,
    names: []const struct { number: u32, field: []const u8 },
};

pub const bindings = [_]Binding{
    .{
        .Storage = components.TransformComponent,
        .desc = &abi.engine.transform_desc,
        .names = &.{
            .{ .number = 1, .field = "position" },
            .{ .number = 2, .field = "rotation" },
            .{ .number = 3, .field = "scale" },
        },
    },
    .{
        .Storage = components.MeshRenderComponent,
        .desc = &abi.engine.mesh_render_desc,
        .names = &.{.{ .number = 1, .field = "mesh" }},
    },
    .{
        .Storage = components.CameraComponent,
        .desc = &abi.engine.camera_desc,
        .names = &.{
            .{ .number = 1, .field = "fov" },
            .{ .number = 2, .field = "near" },
            .{ .number = 3, .field = "far" },
        },
    },
    .{
        .Storage = components.ActiveCamera,
        .desc = &abi.engine.active_camera_desc,
        .names = &.{},
    },
};

comptime {
    for (bindings) |binding| {
        const name = @typeName(binding.Storage);

        if (@typeInfo(binding.Storage).@"struct".layout != .@"extern") {
            @compileError(name ++ ": engine component storage must be an extern struct");
        }
        if (@sizeOf(binding.Storage) != binding.desc.size) {
            @compileError(name ++ ": storage size does not match its ABI descriptor");
        }
        if (@alignOf(binding.Storage) != binding.desc.alignment) {
            @compileError(name ++ ": storage alignment does not match its ABI descriptor");
        }
        if (binding.names.len != binding.desc.field_count) {
            @compileError(name ++ ": binding lists a different number of fields than its ABI descriptor");
        }

        const fields = binding.desc.fields;
        for (binding.names) |entry| {
            const declared = findField(fields, binding.desc.field_count, entry.number) orelse
                @compileError(name ++ "." ++ entry.field ++ ": no ABI field carries this number");

            if (@offsetOf(binding.Storage, entry.field) != declared.offset) {
                @compileError(name ++ "." ++ entry.field ++ ": native offset does not match its ABI descriptor");
            }

            const StorageField = @FieldType(binding.Storage, entry.field);
            const kind_size = declared.kind.size() orelse
                @compileError(name ++ "." ++ entry.field ++ ": ABI field kind has no defined size");
            if (@sizeOf(StorageField) != kind_size) {
                @compileError(name ++ "." ++ entry.field ++ ": native field size does not match its ABI kind");
            }
        }
    }
}

fn findField(
    fields: ?[*]const abi.FieldDesc,
    count: u32,
    number: u32,
) ?*const abi.FieldDesc {
    const ptr = fields orelse return null;
    for (ptr[0..count]) |*field| {
        if (field.number == number) return field;
    }
    return null;
}

const testing = std.testing;

test "engine storage sizes and alignments match the published ABI" {
    try testing.expectEqual(@as(u32, 40), abi.engine.transform_desc.size);
    try testing.expectEqual(@as(usize, 40), @sizeOf(components.TransformComponent));
    try testing.expectEqual(@as(usize, 16), @sizeOf(components.MeshRenderComponent));
    try testing.expectEqual(@as(usize, 12), @sizeOf(components.CameraComponent));
    try testing.expectEqual(@as(usize, 0), @sizeOf(components.ActiveCamera));
}

test "engine component uuids still match the schemas persisted in scenes" {
    const zimp = @import("zimp");
    const derive = @import("../scene/derive_schema.zig");

    inline for (.{
        .{ components.TransformComponent, abi.engine.transform_uuid },
        .{ components.MeshRenderComponent, abi.engine.mesh_render_uuid },
        .{ components.CameraComponent, abi.engine.camera_uuid },
        .{ components.ActiveCamera, abi.engine.active_camera_uuid },
    }) |pair| {
        const schema = comptime derive.deriveSchema(pair[0]);
        const expected = zimp.ComponentTypeId.fromUuid(
            zimp.Uuid.fromBytes(pair[1].bytes),
        );
        try testing.expect(schema.id.eql(expected));
    }
}

test "an asset reference is byte-identical on both sides of the boundary" {
    const zimp = @import("zimp");

    const mesh_id = zimp.AssetId.parseComptime("11111111-2222-4333-8444-555555555555");
    const storage = components.MeshRenderComponent{ .mesh = mesh_id };

    // The ABI carries raw bytes; the runtime converts explicitly. Both views
    // must describe the same 16 bytes at the same offset.
    const raw: abi.Uuid = @bitCast(storage.mesh);
    try testing.expectEqualSlices(u8, &mesh_id.uuid.bytes, &raw.bytes);
    try testing.expect(zimp.AssetId.fromUuid(zimp.Uuid.fromBytes(raw.bytes)).eql(mesh_id));
}

test "every persisted field number maps to the same native offset on both sides" {
    inline for (bindings) |binding| {
        inline for (binding.names) |entry| {
            const declared = findField(binding.desc.fields, binding.desc.field_count, entry.number).?;
            try testing.expectEqual(
                @as(u32, @offsetOf(binding.Storage, entry.field)),
                declared.offset,
            );
        }
    }
}
```

- [ ] **Why the uuid test matters:** it is the only place that closes the loop between the ABI's raw 16 bytes and zimp's nominal `ComponentTypeId` through the real `deriveSchema` path, which is the conversion the design doc calls for ("the runtime converts explicitly to zimp nominal IDs").
- [ ] **Why the asset round-trip test matters:** it is the concrete payoff of goal 12 — `@bitCast` from `zimp.AssetId` to `abi.Uuid` is only legal, and only meaningful, because both are now extern structs over the same 16 bytes.
- [ ] **In `fusion-runtime/src/root.zig`, replace:**

```zig
pub const components = @import("ecs/components.zig");
```

with:

```zig
pub const abi = @import("fusion_abi");
pub const components = @import("ecs/components.zig");
```

- [ ] **In the same file's `test {` block, replace:**

```zig
    _ = @import("ecs/components.zig");
```

with:

```zig
    _ = @import("ecs/components.zig");
    _ = @import("ecs/abi_layout.zig");
```

- [ ] **No changes are needed in `fusion-editor`.** It depends on the runtime by path, and nothing in goals 12–13 is an API change — `editor_camera.zig`, `game_systems.zig`, `scene_controller.zig`, `play_state.zig`, and `scene_entity_row.zig` all compile and pass unchanged. This was checked, not assumed.
- [ ] **Verify:**

```sh
cd /home/jparsons/repos/fusion/fusion-runtime && zig build test --summary all
```

Expect `149/149 tests passed` — 145 existing plus the four new ones.

- [ ] **Verify both guards bite.** Temporarily drop `extern` from `MeshRenderComponent` and rebuild; expect:

```text
src/ecs/abi_layout.zig:60:13: error: ecs.components.MeshRenderComponent: engine component storage must be an extern struct
```

Restore it, then temporarily swap the `near` and `far` declarations in `CameraComponent` and rebuild; expect:

```text
src/ecs/abi_layout.zig:78:17: error: ecs.components.CameraComponent.near: native offset does not match its ABI descriptor
```

Restore that too and confirm `149/149` again.

## 14. Format and validate the whole change

- [ ] Format the SDK:

```sh
cd /home/jparsons/repos/fusion/fusion-sdk
zig fmt build.zig src test
zig fmt --check build.zig src test
```

- [ ] Format exactly the zimp and runtime files this plan touched (do not run `zig fmt` over the whole runtime tree — several files carry unrelated uncommitted work):

```sh
cd /home/jparsons/repos/fusion/zimp
zig fmt src/id/uuid.zig src/id/id_types.zig

cd /home/jparsons/repos/fusion/fusion-runtime
zig fmt \
  build.zig \
  src/core/math.zig \
  src/ecs/components.zig \
  src/ecs/abi_layout.zig \
  src/root.zig
```

- [ ] Run every suite, in dependency order:

```sh
cd /home/jparsons/repos/fusion/fusion-sdk     && zig build test --summary all        # 53/53
cd /home/jparsons/repos/fusion/zimp           && zig build test --summary all        # 654/654
cd /home/jparsons/repos/fusion/fusion-runtime && zig build test --summary all        # 149/149
cd /home/jparsons/repos/fusion/fusion-editor  && zig build check test --summary all  # 49/49
```

- [ ] Prove the ABI really has no dependencies:

```sh
cd /home/jparsons/repos/fusion
grep -rn "zcs\|zimp\|zGUI\|zlm\|glfw\|glad\|fusion_runtime" \
  fusion-sdk/src fusion-sdk/include fusion-sdk/test fusion-sdk/build.zig.zon
```

Expect no output.

- [ ] Prove every ABI file imports only `std` and its siblings:

```sh
grep -rhn "@import(" fusion-sdk/src/abi | sort -u
```

Expect only `std`, `types.zig`, `components.zig`, `input.zig`, `tables.zig`, and `fusion_game_header`.

- [ ] Prove every engine component really is `extern`:

```sh
cd /home/jparsons/repos/fusion
grep -nE "^pub const (TransformComponent|MeshRenderComponent|CameraComponent|ActiveCamera) = " \
  fusion-runtime/src/ecs/components.zig
```

Expect four lines, every one of them `extern struct {`.

- [ ] Prove the fixture exports exactly one symbol:

```sh
cd /home/jparsons/repos/fusion/fusion-sdk
zig build test
nm -D --defined-only "$(find .zig-cache -name 'libfusion_fixture_game.so' | head -1)" \
  | grep -i fusion
```

Expect one line, `fusion_game_get_api`. No `create`, `start`, `update`, or `destroy`.

- [ ] Prove the C mirror is genuinely checked, not just compiled. In `include/fusion_game.h`, change `FusionEnumEntry`'s `uint32_t reserved;` to `uint64_t reserved;`, run `zig build test`, and confirm four labeled mismatch lines appear:

```text
ABI layout mismatch at components.EnumEntry size: zig=40 c=48
ABI layout mismatch at components.EnumEntry.reserved: zig=4 c=8
ABI layout mismatch at components.EnumEntry.name: zig=8 c=16
ABI layout mismatch at components.EnumEntry.display_name: zig=24 c=32
```

Revert the header and confirm `zig build test` passes again.

- [ ] Confirm the change touched only what it claims:

```sh
cd /home/jparsons/repos/fusion/zimp && git status --porcelain           # 2 files, both in src/id/
cd /home/jparsons/repos/fusion/fusion-editor && git status --porcelain  # empty
```

- [ ] **Acceptance criteria, each now checkable:**
  - The supported ABI has a C mirror and executable layout checks — goal 8, proven by the deliberate-mismatch run above.
  - Games bind to engine layouts once without zcs/zimp imports — goal 3 declares them, goal 10's fixture binds through `component_resolve`, and the grep above proves the imports are absent.
  - Descriptors survive plugin unload because the host owns copies — the ABI only ever hands out `Bytes` views; the copying host lands in plan 02, and `limits.max_copied_metadata_bytes` is the budget it must respect.
  - Dynamic loading requires no scene-file or hash migration — the uuid test in goal 13 shows the persisted `ComponentTypeId`s are unchanged, and `zimp/src/scene/schema_descriptor.zig` was not touched.
  - V1 exposes no unimplemented state-preservation or thread-safety promises — `GameApi` has exactly five members; there is no `stop`, `save_state`, `load_state`, or event callback, and `HostApi` has no allocator, threading primitive, or renderer handle.

---

## Deferred to later plans

- The `fusion` module is a thin surface. Compile-time component derivation (rejecting unsupported storage, emitting deterministic defaults, failing with field and type names) is [plan 06](06-game-package.md).
- Host-side descriptor validation and translation — copying plugin metadata, enforcing the limits, rejecting an engine UUID declared as a custom component — is [plan 02](02-dynamic-world.md). The ABI declares the rules and the `limits`; the host enforces them.
- Literal ABI storage aliases in the runtime, if zlm is ever replaced by Fusion's own matrix types. See the decision in goal 13.

The design rationale this checklist was derived from is unchanged and lives in [README.md](README.md) and [AUDIT.md](AUDIT.md).
