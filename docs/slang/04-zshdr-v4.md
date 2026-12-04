# 04 — Round-trip a compiled program through shader format v4

## Goal

A test can serialize the phase 03 output, open it through a zero-copy view and validate the embedded program independently of the compiler. The active v3 CLI and consumers still build at this checkpoint.

## Implementation checklist

- [ ] Stage the new model and codec alongside the active modules, for example in new `zimp/src/assets/cooked/shader_program.zig` and `zimp/src/formats/zshdr_v4.zig`. Register their tests in `src/root.zig`. Phase 06 promotes them to the public shader API in one change with its callers.
- [ ] Map reflection to entries, sorted bindings and material members. Use stage tags vertex 0 and fragment 1, binding kinds UBO 0 and sampled texture 1, and member kinds float, vec2, vec3, vec4, int, uint, bool and other numbered 0–7. Reject duplicate stages or set/binding pairs, and collisions between distinct names used for hash lookup. Enforce the overview's fixed layout and descriptor-array rule.
- [ ] For frame and draw blocks compare reflected block name, byte size and member layout to the shared interface in phase 02. A swapped view/projection with the same total size must fail. Permit a shader to omit unused engine blocks. Material layout belongs to the shader. Use reflection for member types and offsets.
- [ ] Use the existing shader magic, version 4 and the shared little-endian wire primitives in `src/shared/wire.zig`. Write five aligned sections in header order. Pack strings as entry name then GLSL for each entry, followed by each binding name. Sort bindings by (set, binding) and material members by name hash. Keep explicit limits of 2 entries, 32 binding records and 255 members. The descriptor contract can further restrict which records are legal.

```zig
pub const Header = extern struct {
    file: wire.FileHeader,
    entry_count: u8,
    binding_count: u8,
    member_count: u8,
    _reserved0: u8 = 0,
    /// Size of the set-1 binding-0 uniform buffer, 0 without one.
    material_block_size: u32,
    spirv_word_count: u32,
    _reserved1: u32 = 0,
    entries: wire.Span,
    bindings: wire.Span,
    members: wire.Span,
    spirv: wire.Span,
    strings: wire.Span,
};

pub const Entry = extern struct {
    stage: u8,
    _reserved0: [3]u8 = @splat(0),
    name: wire.Span,
    glsl: wire.Span,
};

pub const Binding = extern struct {
    set: u8,
    binding: u8,
    kind: u8,
    _reserved0: u8 = 0,
    /// std140 size for a uniform buffer, 0 for a texture.
    size: u32,
    /// `wire.nameHash` of `name`.
    name_hash: u64,
    /// GL block name or sampler uniform name.
    name: wire.Span,
};

pub const MaterialMember = extern struct {
    /// `wire.nameHash` of the member (material param) name.
    name_hash: u64,
    offset: u32,
    kind: u8,
    _reserved0: [3]u8 = @splat(0),
};
```

- [ ] Implement checked write/view using `wire.Layout`, `SectionOrder`, `sectionSlice` and bounded string references. Check reserved fields, sort order, counts, stage names, nonempty GLSL, SPIR-V header, hashes, and correspondence between the material UBO and member table. Check writable member offset plus type width against the declared block size before returning a view. A module has empty sections and zero material size.
- [ ] Expose entry-by-stage, binding-by-index, sampler-by-hash, member-by-hash and aligned SPIR-V word accessors on the v4 view. Document that they borrow the containing asset bytes. Prepare v4 inspector output in `src/inspectors/zshdr.zig` covering entries, sizes, sets, bindings and material offsets. Keep v3 dispatch in use until phase 06.

## Verify

- [ ] Round-trip the compiled standard program and a module-only file through the v4 writer and reader. Inspect standard for two stages, eight bindings and 23 material members. Confirm a sampler lookup and a vec3-plus-adjacent-scalar member pair.
- [ ] In a tool-backed test, load the **serialized bytes** through the new view, write its SPIR-V slice to a temporary file and run `spirv-val --target-env vulkan1.1` on that file. Offline-link the two GLSL strings returned by the same view.
- [ ] Corrupt spans, stage tags, resource kinds, duplicated bindings, member widths, string hashes and SPIR-V magic in focused fixtures. Require an error from the public view before a consumer can access the data.
- [ ] Run `zig build check` and `zig build test` from zimp. Existing v3 CLI inspect, runtime and pack tests still pass here. Switch their fixtures to v4 with production dispatch in phase 06.
