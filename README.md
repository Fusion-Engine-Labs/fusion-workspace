# Fusion workspace

One checkout that sets up everything needed to build, run and develop the
Fusion engine:

- the engine repositories, cloned side by side;
- the pinned toolchain: Zig and the Vulkan SDK shader tools;
- the design plans in [`docs/`](docs/).

## Quick start

Linux (x86_64 or arm64) or macOS (Apple silicon or Intel). This repository
is private for now, so the first clone needs GitHub access to
Fusion-Engine-Labs: use the GitHub CLI (`gh auth login` first) or SSH. The
engine repositories are public, and `setup.sh` clones them without auth.

```sh
gh repo clone Fusion-Engine-Labs/fusion-workspace fusion
# or: git clone git@github.com:Fusion-Engine-Labs/fusion-workspace.git fusion
cd fusion
./setup.sh
. .toolchain/env.sh          # fish: source .toolchain/env.fish

cd fusion-editor
zig build run -- open ../sandbox-game
```

`setup.sh` needs no root, except to install missing system packages. It asks
before it does, or skips the question with `--yes`. Run it again whenever you
like. It repeats only what is missing or out of date, and it checks that the
toolchain still runs.

Load the toolchain in every new shell with `. .toolchain/env.sh`. You can
instead let [direnv](https://direnv.net) load it whenever you enter the
workspace: run `direnv allow` once. Re-sourcing the env file is harmless.

## What `setup.sh` does

1. **System packages.** It checks for the commands it needs and offers to
   install the missing ones with apt, dnf, pacman, zypper or Homebrew.

   | Needed for | Linux | macOS |
   | --- | --- | --- |
   | Setup and builds (required) | git, curl, tar, xz | git, curl, tar, unzip, Xcode Command Line Tools |
   | zimp's perf suite, sandbox content scripts | python3 | python3 |
   | The editor's folder picker | zenity | — |

   GLFW's X11 and Wayland headers come with the Zig packages, so building
   needs no distribution dev packages.

2. **Toolchain.** It installs the exact versions in
   [`toolchain.lock`](toolchain.lock) into `.toolchain/`. Every download is
   checked against its SHA-256 and cached in `~/.cache/fusion-workspace`
   (or `$FUSION_DOWNLOAD_CACHE`).
   - Zig, from ziglang.org.
   - The Vulkan SDK shader tools: `slangc`, `spirv-cross`, `spirv-val` and
     `glslangValidator`.
     - On Linux it extracts only these and slangc's libraries from LunarG's
       archive, not the whole 2 GB SDK.
     - On macOS it runs LunarG's installer unattended into `.toolchain/`.
     - LunarG ships no Linux arm64 SDK. There, setup warns and installs Zig
       only. GLSL cooks work without the tools.

   Old versions are removed when the lock changes.

3. **Repositories.** It clones every repository in [`repos.txt`](repos.txt)
   that is not already here, on the branch listed. Use `--ssh` to clone over
   SSH. It never touches a checkout that already exists.

4. **Zig packages.** It downloads every checkout's Zig dependencies, so the
   first build needs no network. If a package host fails it retries, and
   after three failures it warns and carries on; `zig build` will try again
   later. A checkout whose own `build.zig` does not configure with the pinned
   Zig gets a one-line warning and is skipped.

5. **Environment.** It writes `.toolchain/env.sh` (bash and zsh) and
   `.toolchain/env.fish`. They put the toolchain first on `PATH` and set
   `ZIMP_SLANGC` and `ZIMP_SPIRV_CROSS`. On Linux they also put slangc's
   libraries on `LD_LIBRARY_PATH`, which slangc needs.

Run `./setup.sh --help` for the options.

## Layout

```
fusion/                 this repository
├── setup.sh            the bootstrap script
├── toolchain.lock      pinned tool versions and checksums
├── repos.txt           the repositories to clone
├── docs/               design plans
├── .toolchain/         installed toolchain (ignored)
├── zimp/               asset pipeline: cooking, packs, shader tools
├── fusion-sdk/         the SDK package games depend on
├── fusion-runtime/     the engine runtime
├── fusion-editor/      the editor (builds against ../fusion-runtime)
├── zGUI/  zcs/  zob/  zig.glad/
└── sandbox-game/       example game project
```

The repositories must stay side by side. The editor depends on
`../fusion-runtime` by path. Cross-repository changes build against local
checkouts with `zig build --fork=../zimp --fork=../fusion-sdk`. Everything at
the top level except this repository's own files is ignored by git, so the
checkouts are never committed here.

## Already have the repositories?

Clone this repository, move your existing checkouts into it, then run
`./setup.sh`. It leaves the checkouts it finds alone, clones any that are
missing, and installs the toolchain.

## Updating the toolchain

The versions in `toolchain.lock` must match CI. To change them:

1. Edit `toolchain.lock`.
   - Zig checksums are in <https://ziglang.org/download/index.json>.
   - Vulkan SDK checksums are at
     `https://sdk.lunarg.com/sdk/sha/<version>/<linux|mac>/<file>.txt`.
   - Set `SLANG_VERSION` to what that SDK's `slangc -v` prints.
2. Update the CI pins to match:
   - `version:` of `mlugg/setup-zig` in the workflows of fusion-editor,
     fusion-runtime, fusion-sdk, zGUI (`modern`), zimp and zob;
   - `VULKAN_SDK_*` and `SLANG_VERSION` in zimp's
     `.github/workflows/test.yml`.
3. Run `./setup.sh` on each machine.

This repository's own CI (`.github/workflows/setup.yml`) runs `setup.sh`
from scratch on Ubuntu, Fedora and macOS, then builds and tests the engine.
It runs on every change, and the Linux jobs also run weekly, so a broken
download or dependency change shows up before a new developer hits it.

## Adding a repository

Add a line to `repos.txt` (directory, URL, branch). That is all, because the
`.gitignore` already ignores every top-level directory that isn't listed in
it.

## Not yet supported

Windows. The engine builds there (CI covers it), but `setup.sh` is bash-only.
For now, install the versions from `toolchain.lock` by hand and set
`ZIMP_SLANGC` and `ZIMP_SPIRV_CROSS`.
