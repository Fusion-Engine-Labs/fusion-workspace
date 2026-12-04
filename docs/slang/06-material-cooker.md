# 06 — Cook and pack a material against its single reflected shader

## Goal

Switch zimp's public pipeline to shader v4 and material v7 in a buildable change. A project cook validates every shader-visible value it will serialize, and a material loaded from a pack resolves the same shader and textures as a loose load.

## Implementation checklist

1. **Resolve the program.** In `zimp/src/assets/raw/material.zig` keep the TOML render state, texture settings and named params. Retire the variant list. Resolve an extensionless shader reference to one `.slang` source. Use builtin registry IDs for reserved paths and the existing project namespace for authored paths. In `src/extractors/material.zig:extractMaterialDeps` record project shader and texture edges. Builtin paths resolve from the registry.
2. **Obtain reflection.** In `src/cookers/material.zig` compile the referenced shader in reflection-only mode. Directory cooks may have no published builtins and the project publisher runs after executor jobs, so this path must work before a cooked shader exists. Require both named graphics stages and the same validated descriptor layout as the shader cooker. Include the material and shader path in failures.
3. **Assemble effective values by name.** In `src/assets/cooked/material.zig` generate `features` and `alpha_cutoff`. For each supplied slot generate `<slot>_uv_linear`, `_uv_offset` and `_uv_set`. Add `normal_scale` for the normal slot and `occlusion_strength` for the AO slot. Pack the linear transform as `[cos(r)*sx, sin(r)*sx, -sin(r)*sy, cos(r)*sy]`. Use bits 0–7 for alpha test, alpha blend, double sided, albedo, normal, AO, emissive and metallic/roughness respectively. Keep those values synchronized with `fusion/material.slang`.
4. **Merge then validate.** An authored value overrides an injected value with the exact same name. Retain each effective value's name and provenance until validation is complete. Every authored param must resolve to a settable reflected member. An injected param may be absent from the shader. Whenever the shader declares it, validate the winning value with the same compatibility rules as authored params. Fail before writing for an incompatible type. Report material, shader, member, expected and supplied type. Distinct names with the same hash are errors before merging or serializing.

   | Authored or injected value | Accepted reflected type |
   | --- | --- |
   | Float, vec2, vec3, vec4 | Corresponding float or exact vector width |
   | Signed integer | int, or uint for nonnegative values |
   | Boolean | bool, int or uint with 0/1 representation |

5. **Validate textures.** Each authored slot must resolve to a reflected scalar combined Sampler2D. Preserve the existing missing-texture diagnostic and sampler encoding. Continue checking duplicate slots, hash collisions and count limits. Emit the effective params and authored slots sorted by name hash.
6. **Implement v7 in `src/formats/zamat.zig`.** Retain existing render-state, sampler and param codecs. Use a 48-byte header with file header, single shader AssetRef, alpha cutoff, alpha/cull/blend/flags bytes, u8 slot/param counts and zeroed reserved bytes. Each 32-byte slot holds texture AssetRef, u64 name hash, packed u32 sampler and reserved u32. Each 32-byte param keeps its existing inline value encoding. Drop the variant tail. Validate exact length, enums, reserved fields, nonzero IDs and strict ordering. Cap slots at 32 and total params at 255 after injection. Assert record sizes at compile time.
7. **Switch all zimp consumers together.** Promote the staged codec/model to `src/formats/zshdr.zig` and `src/assets/cooked/shader.zig`. Switch `src/assets/asset_registry.zig`, `src/runtime.zig`, `src/root.zig`, both format inspectors and `src/commands/pack/packer.zig`. Follow one shader ID and every texture ID during pack reference validation. Rename asset kind tag 2 from `shader_stage` to `shader` throughout manifests, cache, runtime and pack code. Update inspect, command, pack-store and watcher fixtures. Preserve the error material's stable ID.
8. **Publish and invalidate.** In `src/builtin/registry.zig` publish standard.slang, error.slang and error.zamat. Keep common.slang and material.slang in the include tree. Enable phase 05 discovery on public entry points. Bump `src/cache/cache.zig:VERSION` from 9 to 10 with the format switch. The ordinary project cook must rebuild from old caches and generate a manifest/pack containing only current assets. Remove the old zimp stage sources, preprocessing, minifier and variant exports after all zimp call sites switch.
9. **Migrate producers exercised by zimp.** Update `src/parsers/gltf/material_generator.zig:TextureRole.slotName`, its param writer and generation tests, builtin materials and `zimp/examples/assets`. Drop the `u_` prefix on reserved slots/params. The example's basic shader accepts albedo, roughness, light_dir and light_color. Remove its old normal-map slot. Regenerate representative glTF materials and compare them to the reflected interface. Phase 08 handles the remaining sandbox content after the first editor draw.

## Tests and acceptance

- [ ] Cook a material with injected `features` against a shader declaring `float4 features`. Expect a diagnostic and no usable v7 result. Cover the same name absent, correctly typed as uint, and overridden by a compatible authored value. Test UV rotation/scale/offset, feature bits, malformed authored params, unknown slots, negative integers for uint, hash collisions and post-merge limits.
- [ ] Round-trip a real v7 material. Compare render state, sampler bits, texture IDs, feature mask and params. Reject truncated or unsorted records, old versions and invalid references. In `src/commands/pack/packer.zig` test a missing shader and a wrong-kind texture.
- [ ] Extend the phase 05 fixture with a material. Cook normally, change a transitive include, then cook again. Assert the dependent shader **and material** were recooked via executor results, even if the material's serialized values are identical. Require unrelated assets to stay cached.
- [ ] From the workspace root run the commands below. Inspect standard for two entries/eight bindings/23 members, and the material for one shader ID, its slot and effective params. Load corresponding bytes through the loose and packed stores in an integration test.

```sh
set -eu
(cd zimp && zig build check && zig build test && zig build)
(cd zimp/examples && zig build cook)
zimp/zig-out/bin/zimp inspect zimp/examples/output/fusion/standard.zshdr
zimp/zig-out/bin/zimp inspect zimp/examples/output/materials/test.zamat
zimp/zig-out/bin/zimp pack --project zimp/examples
```
