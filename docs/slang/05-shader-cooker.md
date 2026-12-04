# 05 — Cook Slang programs and track the files the compiler actually used

## Goal

A directory-mode fixture produces v4 bytes and invalidates the correct programs when imports change. Complete the new cooker and planner tests alongside the current production registry. The project-wide switch, format dispatch and cache-version bump land together in phase 06.

## Implementation checklist

- [ ] In `zimp/src/assets/asset.zig`, classify `.slang` as a shader source and `.slangh` as dependency-only. Prepare `src/assets/asset_registry.zig` descriptors, scanner coverage and `src/path.zig:cookedOutput` for the new path rule. For example, `shaders/basic.slang` produces `shaders/basic.zshdr`. Keep the legacy stage extension rule for the active cooker during this checkpoint. Preserve output-collision checks.
- [ ] Implement the Slang path in `src/cookers/shader.zig` using the phase 03 driver and v4 writer. Accept a compiler-validated module as an empty shader asset. Emit diagnostics for invalid programs and let the executor's atomic output/error handling run. Share the compiler's module decision with material validation.
- [ ] At `src/commands/cook/planner.zig:buildDependencyGraph` special-case Slang program/module dependencies where the cook context and cache are available. Read the compiler's transitive depfile using the phase 03 helper. Keep every resolved project input, including nested headers, on the importing shader's row. A header is tracked as source data and does not need a standalone compilation. Preserve the existing extraction path for other asset types.
- [ ] Reuse a Slang row only while its importer, all previously resolved dependencies, compile configuration and searchable file membership are fresh. An added nearer module, a removed header or a rename can change resolution while the importer bytes stay identical. Start with conservative invalidation of Slang rows when the set of searchable project paths changes. Compare the previous and new resolved path sets and **force the affected shader dirty** when they differ. Rebuilding only graph edges can leave the old output cached.
- [ ] With the same file membership, rediscover dependencies when a tracked input changes, including a helper that adds a new include. Record the root-relative paths in the dependency cache and feed the resulting edges to the existing dependency/dependent graphs. Treat embedded `fusion/` inputs as engine dependencies covered by the cache version. Bump that version whenever embedded sources or compiler flags change. Store a toolchain fingerprint with Slang dependency rows (resolved executable identities and versions, include search order and compile flags). A changed fingerprint invalidates both the row and its shader output. Resolve it once per cook that needs shaders.
- [ ] Wire discovery errors into `planner.zig` and `executor.zig`. A failed discovery must invalidate the prior good row/output and keep the shader eligible for retry. Propagate failed shader dependencies to materials so a cached material cannot appear current. Retain per-asset diagnostics and unrelated work. Verify the next cook succeeds after a missing include is restored.
- [ ] Exercise the staged planner, executor and writer in a temporary directory-mode integration test with only the new shader descriptors enabled. Keep public project cooks on their existing registry until v7 dependencies and readers are ready. At cutover, register `.slang` and `.slangh` on the normal CLI and watcher paths.

## Tests and acceptance

| Change to the fixture | Expected observation |
| --- | --- |
| Initial cook of two shaders, one nested import and one root-resolved quoted include | v4 views open. The dependent shader's row contains the files Slang read. |
| Second identical cook | Project shader outputs and cache results show reuse. |
| Change a leaf's return value, keeping its importer untouched | The dependent shader recompiles, its payload changes, and the unrelated shader stays cached. |
| Add a same-named helper nearer the importer, then remove it | The selected path and output change in each direction. |
| Change the toolchain fingerprint without touching sources | Shader rows are rediscovered and dependent shaders/materials are recooked after the phase 06 cutover. |
| Introduce a missing include in a helper, cook, then restore it | The diagnostic names the shader and missing file. Repair recovers on an ordinary cook. |
| Import a module from a directory containing spaces | The recorded paths match compiler resolution. |

Run `zig build check` and `zig build test` from zimp. Phase 06 extends the same regression fixture through the material edge and the normal CLI. Phase 08 repeats it through the editor watcher.
