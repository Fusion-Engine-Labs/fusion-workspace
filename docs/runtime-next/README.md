# Runtime next implementation plans

These are developer handoffs for roadmap items 4–7. They are grounded in the runtime after implementation of item 1 (synchronized, budgeted asset completions) and item 2 (fixed simulation and input accumulation). Both runtime schedules use the local zcs `Schedule.run` API with scoped timing and command cleanup; rendering uses the latest ECS transforms.

| Roadmap item | Plan | Suggested dependency |
| --- | --- | --- |
| 4 | [Transactional scene lifecycle](04-scene-lifecycle.md) | First for ownership foundations |
| 5 | [Asset lifetime and hot reload](05-asset-lifetime-and-reload.md) | Scene ownership from 4 |
| 6 | [Frustum culling and work counters](06-frustum-culling.md) | Can proceed independently |
| 7 | [Material overrides and instances](07-material-instances.md) | Prefer ownership/lifetime from 4 and 5 |

Each plan distinguishes existing APIs from proposed additions, includes integration callsites, ordered checklists, targeted tests, acceptance criteria, and rollout risks. Runtime source paths are relative to `fusion-runtime/`; sibling paths identify coordinated integration work. These plans do not depend on other documents under `../docs/`.

Current scheduling behavior: `Game.update_schedule` remains frame-based, `Game.fixed_update_schedule` is opt-in, and the editor's schedule override continues to drive its camera. Future scene replacement/reset should use runtime-level lifecycle APIs to keep the simulation clock and pending input consistent.
