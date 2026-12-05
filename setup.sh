#!/usr/bin/env bash
# Sets up a Fusion engine workspace on a fresh Linux or macOS machine:
#
#   1. checks (and offers to install) the few system packages the build needs;
#   2. installs the pinned toolchain from toolchain.lock into .toolchain/,
#      verifying every download against its SHA-256;
#   3. clones the engine repositories from repos.txt next to this script;
#   4. downloads their Zig packages, retrying a failing package host;
#   5. writes .toolchain/env.sh and .toolchain/env.fish to load the toolchain.
#
# Safe to re-run: finished steps are skipped, and the toolchain is probed
# every time. Written for bash 3.2, the version macOS ships.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./setup.sh [options]

Options:
  --yes          Install missing system packages without asking.
  --skip-system  Only report missing system packages; install nothing.
  --skip-repos   Do not clone the engine repositories.
  --ssh          Clone over SSH (git@github.com:...) instead of HTTPS.
  -h, --help     Show this help.

Downloads are cached in $FUSION_DOWNLOAD_CACHE
(default: ${XDG_CACHE_HOME:-~/.cache}/fusion-workspace).
EOF
}

log() { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die() {
    printf '\033[1;31merror:\033[0m %s\n' "$*" >&2
    exit 1
}

assume_yes=0
skip_system=0
skip_repos=0
use_ssh=0
while [ $# -gt 0 ]; do
    case "$1" in
        --yes | -y) assume_yes=1 ;;
        --skip-system) skip_system=1 ;;
        --skip-repos) skip_repos=1 ;;
        --ssh) use_ssh=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            die "unknown option: $1"
            ;;
    esac
    shift
done

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
toolchain="$root/.toolchain"
cache_dir="${FUSION_DOWNLOAD_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/fusion-workspace}"
case "$root" in
    *"'"*) die "the workspace path must not contain a single quote: $root" ;;
esac

# shellcheck source=toolchain.lock
. "$root/toolchain.lock"

# --- platform ---------------------------------------------------------------

case "$(uname -s)" in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    *) die "unsupported OS $(uname -s); Linux and macOS are supported" ;;
esac
case "$(uname -m)" in
    x86_64 | amd64) arch=x86_64 ;;
    aarch64 | arm64) arch=aarch64 ;;
    *) die "unsupported CPU $(uname -m)" ;;
esac
# A shell running under Rosetta reports x86_64 on Apple silicon.
if [ "$os" = macos ] && [ "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" = 1 ]; then
    arch=aarch64
fi
host="$arch-$os"
log "workspace $root ($host)"

# --- system packages --------------------------------------------------------

# Commands the setup and build need, then ones that are only recommended:
# python3 runs zimp's perf suite and the sandbox content generators, zenity
# is the editor's folder picker on Linux.
required="git curl tar"
recommended="python3"
if [ "$os" = linux ]; then
    required="$required xz"
    recommended="$recommended zenity"
else
    required="$required unzip"
fi

package_manager=""
for candidate in apt-get dnf pacman zypper brew; do
    if command -v "$candidate" >/dev/null 2>&1; then
        package_manager="$candidate"
        break
    fi
done

package_for() {
    case "$package_manager:$1" in
        apt-get:xz) echo xz-utils ;;
        pacman:python3 | brew:python3) echo python ;;
        *) echo "$1" ;;
    esac
}

install_packages() {
    local sudo=""
    if [ "$package_manager" != brew ] && [ "$(id -u)" -ne 0 ]; then
        command -v sudo >/dev/null 2>&1 || die "sudo is needed to install: $*"
        sudo=sudo
    fi
    case "$package_manager" in
        apt-get) $sudo apt-get update && $sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
        dnf) $sudo dnf install -y "$@" ;;
        pacman) $sudo pacman -S --needed --noconfirm "$@" ;;
        zypper) $sudo zypper install -y "$@" ;;
        brew) brew install "$@" ;;
    esac
}

check_system() {
    local missing_required="" missing_recommended="" name packages=""
    for name in $required; do
        command -v "$name" >/dev/null 2>&1 || missing_required="$missing_required $name"
    done
    for name in $recommended; do
        command -v "$name" >/dev/null 2>&1 || missing_recommended="$missing_recommended $name"
    done
    if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
        missing_required="$missing_required sha256sum"
    fi
    if [ "$os" = macos ] && ! xcode-select -p >/dev/null 2>&1; then
        # Zig links GLFW against the macOS SDK frameworks from these tools.
        [ "$skip_system" = 1 ] && die "the Xcode Command Line Tools are missing; run: xcode-select --install"
        xcode-select --install || true
        die "finish installing the Xcode Command Line Tools, then re-run ./setup.sh"
    fi

    if [ -z "$missing_required$missing_recommended" ]; then
        log "system packages present"
        return 0
    fi
    [ -n "$missing_recommended" ] && warn "recommended but missing:$missing_recommended"
    [ -n "$missing_required" ] && warn "required but missing:$missing_required"

    if [ "$skip_system" = 1 ] || [ -z "$package_manager" ]; then
        [ -z "$package_manager" ] && warn "no supported package manager (apt-get, dnf, pacman, zypper, brew) found"
        [ -n "$missing_required" ] && die "install the required commands above, then re-run ./setup.sh"
        return 0
    fi
    for name in $missing_required $missing_recommended; do
        [ "$name" = sha256sum ] && name=coreutils
        packages="$packages $(package_for "$name")"
    done
    if [ "$assume_yes" != 1 ]; then
        if [ ! -t 0 ]; then
            die "missing packages:$packages (re-run with --yes to install them with $package_manager)"
        fi
        printf 'Install%s with %s? [Y/n] ' "$packages" "$package_manager" >&2
        local answer
        read -r answer
        case "$answer" in
            "" | y | Y | yes) ;;
            *) die "install the packages above, then re-run ./setup.sh" ;;
        esac
    fi
    # shellcheck disable=SC2086 # one word per package
    install_packages $packages
}

# --- downloads --------------------------------------------------------------

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

# Prints the path of the cached, checksum-verified download of $1.
fetch() {
    local url="$1" expected="$2" file
    file="$cache_dir/${url##*/}"
    mkdir -p "$cache_dir"
    if [ -f "$file" ] && [ "$(sha256_of "$file")" = "$expected" ]; then
        log "using cached ${url##*/}"
    else
        log "downloading ${url##*/}"
        local progress=--silent
        [ -t 2 ] && progress=--progress-bar
        curl --fail --location --retry 3 --show-error "$progress" --output "$file.part" "$url"
        local actual
        actual="$(sha256_of "$file.part")"
        if [ "$actual" != "$expected" ]; then
            rm -f "$file.part"
            die "checksum mismatch for ${url##*/}: expected $expected, got $actual"
        fi
        mv "$file.part" "$file"
    fi
    printf '%s\n' "$file"
}

# --- toolchain --------------------------------------------------------------

zig_dir="$toolchain/zig-$ZIG_VERSION"
sdk_dir="$toolchain/vulkan-sdk-$VULKAN_SDK_VERSION"
if [ "$os" = linux ]; then
    sdk_root="$sdk_dir"
else
    sdk_root="$sdk_dir/macOS"
fi
sdk_available=1

# Removes other toolchain versions and staging left by an interrupted run.
prune_toolchain() {
    local entry
    for entry in "$toolchain"/zig-* "$toolchain"/vulkan-sdk-* "$toolchain"/.zig.* "$toolchain"/.sdk.*; do
        [ -e "$entry" ] || continue
        case "$entry" in "$zig_dir" | "$sdk_dir") continue ;; esac
        log "removing ${entry##*/}"
        rm -rf "$entry"
    done
}

install_zig() {
    if [ -x "$zig_dir/zig" ] && [ "$("$zig_dir/zig" version 2>/dev/null)" = "$ZIG_VERSION" ]; then
        log "zig $ZIG_VERSION installed"
        return 0
    fi
    local expected
    case "$host" in
        x86_64-linux) expected="$ZIG_SHA256_x86_64_linux" ;;
        aarch64-linux) expected="$ZIG_SHA256_aarch64_linux" ;;
        x86_64-macos) expected="$ZIG_SHA256_x86_64_macos" ;;
        aarch64-macos) expected="$ZIG_SHA256_aarch64_macos" ;;
    esac
    local archive staging
    archive="$(fetch "https://ziglang.org/download/$ZIG_VERSION/zig-$host-$ZIG_VERSION.tar.xz" "$expected")"
    mkdir -p "$toolchain"
    staging="$(mktemp -d "$toolchain/.zig.XXXXXX")"
    tar -xJf "$archive" -C "$staging" --strip-components=1
    rm -rf "$zig_dir"
    mv "$staging" "$zig_dir"
    log "installed zig $ZIG_VERSION"
}

install_sdk() {
    if [ -f "$sdk_dir/.installed" ]; then
        log "Vulkan SDK $VULKAN_SDK_VERSION shader tools installed"
        return 0
    fi
    local version="$VULKAN_SDK_VERSION" archive staging
    mkdir -p "$toolchain"
    case "$host" in
        x86_64-linux)
            archive="$(fetch "https://sdk.lunarg.com/sdk/download/$version/linux/vulkansdk-linux-x86_64-$version.tar.xz" "$VULKAN_SDK_SHA256_linux")"
            staging="$(mktemp -d "$toolchain/.sdk.XXXXXX")"
            # Only the shader toolchain, not the whole 2 GB SDK.
            # glslangValidator is a symlink to glslang.
            local bin="$version/x86_64/bin"
            tar -xJf "$archive" -C "$staging" --strip-components=2 --wildcards \
                "$bin/slangc" "$bin/spirv-cross" "$bin/spirv-val" "$bin/spirv-dis" \
                "$bin/glslang" "$bin/glslangValidator" "$version/x86_64/lib/libslang*.so"
            rm -rf "$sdk_dir"
            mv "$staging" "$sdk_dir"
            ;;
        *-macos)
            archive="$(fetch "https://sdk.lunarg.com/sdk/download/$version/mac/vulkansdk-macos-$version.zip" "$VULKAN_SDK_SHA256_macos")"
            staging="$(mktemp -d "$toolchain/.sdk.XXXXXX")"
            unzip -q "$archive" -d "$staging"
            rm -rf "$sdk_dir"
            # The SDK installer's unattended mode; it needs an absent target.
            "$staging/vulkansdk-macOS-$version.app/Contents/MacOS/vulkansdk-macOS-$version" \
                --root "$sdk_dir" --accept-licenses --default-answer --confirm-command install
            rm -rf "$staging"
            ;;
        *)
            warn "LunarG publishes no $host Vulkan SDK $version. Install slangc $SLANG_VERSION and spirv-cross yourself and set ZIMP_SLANGC and ZIMP_SPIRV_CROSS; GLSL-only cooks work without them."
            sdk_available=0
            return 0
            ;;
    esac
    touch "$sdk_dir/.installed"
    log "installed Vulkan SDK $version shader tools"
}

# Runs every tool the way a developer shell will, after sourcing env.sh.
probe_toolchain() {
    local version
    version="$("$zig_dir/zig" version)"
    [ "$version" = "$ZIG_VERSION" ] || die "zig reports $version, expected $ZIG_VERSION"
    log "zig $version"
    [ "$sdk_available" = 1 ] || return 0

    # On Linux libslang.so loads libslang-glsl-module.so by name and has no
    # RUNPATH, so slangc needs its lib directory on LD_LIBRARY_PATH even when
    # run by absolute path. The macOS binaries find theirs through rpaths.
    probe() {
        if [ "$os" = linux ]; then
            LD_LIBRARY_PATH="$sdk_root/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$@"
        else
            "$@"
        fi
    }

    if ! version="$(probe "$sdk_root/bin/slangc" -v 2>&1)"; then
        die "slangc does not run: $version"
    fi
    case "$version" in
        "$SLANG_VERSION"*) log "slangc $version" ;;
        *) die "slangc reports $version, expected $SLANG_VERSION" ;;
    esac
    local tool output
    for tool in "spirv-cross --revision" "spirv-val --version" "glslangValidator --version"; do
        # shellcheck disable=SC2086 # the tool, then its argument
        set -- $tool
        output="$(probe "$sdk_root/bin/$1" "$2" 2>&1)" || die "$1 does not run: $output"
    done
    log "spirv-cross, spirv-val and glslangValidator run"
}

# --- repositories -----------------------------------------------------------

clone_repos() {
    local dir url branch
    # Read on fd 3 so git can still prompt on stdin.
    while read -r dir url branch <&3; do
        case "$dir" in "" | \#*) continue ;; esac
        if [ -d "$root/$dir/.git" ]; then
            log "$dir present (on $(git -C "$root/$dir" branch --show-current 2>/dev/null || echo "a detached HEAD"))"
            continue
        fi
        [ -e "$root/$dir" ] && die "$root/$dir exists but is not a git checkout"
        [ "$use_ssh" = 1 ] && url="git@github.com:${url#https://github.com/}"
        log "cloning $dir ($branch)"
        git clone --branch "$branch" "$url" "$root/$dir"
    done 3<"$root/repos.txt"
}

# Downloads every checkout's Zig packages (zig build --help configures the
# project, which fetches them), so the first build needs no network and a
# flaky package host is retried here instead of failing a build.
fetch_packages() {
    local dir url branch attempt log
    log="$(mktemp)"
    log "downloading Zig packages"
    while read -r dir url branch <&3; do
        case "$dir" in "" | \#*) continue ;; esac
        [ -f "$root/$dir/build.zig.zon" ] || continue
        attempt=1
        while ! (cd "$root/$dir" && "$zig_dir/zig" build --help >/dev/null 2>"$log"); do
            # Zig reports download failures against the dependency in
            # build.zig.zon; anything else is the project's own build.zig.
            if ! grep -q "build.zig.zon:" "$log"; then
                warn "$dir does not configure with Zig $ZIG_VERSION, so its packages were not downloaded: $(grep -m 1 "error:" "$log" || head -n 1 "$log")"
                break
            fi
            if [ "$attempt" -ge 3 ]; then
                warn "could not download $dir's Zig packages; zig build will try again: $(grep -m 1 "error:" "$log")"
                break
            fi
            warn "downloading $dir's Zig packages failed; retrying: $(grep -m 1 "error:" "$log")"
            sleep $((attempt * 20))
            attempt=$((attempt + 1))
        done
    done 3<"$root/repos.txt"
    rm -f "$log"
}

# --- environment files ------------------------------------------------------

write_env() {
    local sh="$toolchain/env.sh" fish="$toolchain/env.fish"
    # Each line is skipped when its entry is already there, so sourcing twice
    # changes nothing.
    cat >"$sh" <<EOF
# Generated by setup.sh; re-run it to refresh. Load the pinned toolchain in
# bash or zsh with:  . '$sh'
_fusion_prepend() {
    case ":\$2:" in
        *":\$1:"*) printf '%s' "\$2" ;;
        *) printf '%s' "\$1\${2:+:\$2}" ;;
    esac
}
PATH=\$(_fusion_prepend '$zig_dir' "\$PATH")
EOF
    cat >"$fish" <<EOF
# Generated by setup.sh; re-run it to refresh. Load the pinned toolchain in
# fish with:  source '$fish'
contains -- '$zig_dir' \$PATH; or set -gx --prepend PATH '$zig_dir'
EOF
    if [ "$sdk_available" = 1 ]; then
        cat >>"$sh" <<EOF
PATH=\$(_fusion_prepend '$sdk_root/bin' "\$PATH")
export ZIMP_SLANGC='$sdk_root/bin/slangc'
export ZIMP_SPIRV_CROSS='$sdk_root/bin/spirv-cross'
EOF
        cat >>"$fish" <<EOF
contains -- '$sdk_root/bin' \$PATH; or set -gx --prepend PATH '$sdk_root/bin'
set -gx ZIMP_SLANGC '$sdk_root/bin/slangc'
set -gx ZIMP_SPIRV_CROSS '$sdk_root/bin/spirv-cross'
EOF
        if [ "$os" = linux ]; then
            cat >>"$sh" <<EOF
# slangc loads its libraries by name (see probe_toolchain in setup.sh).
LD_LIBRARY_PATH=\$(_fusion_prepend '$sdk_root/lib' "\${LD_LIBRARY_PATH:-}")
export LD_LIBRARY_PATH
EOF
            cat >>"$fish" <<EOF
# slangc loads its libraries by name (see probe_toolchain in setup.sh).
contains -- '$sdk_root/lib' \$LD_LIBRARY_PATH; or set -gx --prepend LD_LIBRARY_PATH '$sdk_root/lib'
EOF
        fi
    fi
    printf 'export PATH\nunset -f _fusion_prepend\n' >>"$sh"
    log "wrote .toolchain/env.sh and .toolchain/env.fish"
}

# --- main -------------------------------------------------------------------

check_system
install_zig
install_sdk
prune_toolchain
probe_toolchain
[ "$skip_repos" = 1 ] || clone_repos
fetch_packages
write_env

cat >&2 <<EOF

Workspace ready. Load the toolchain in each new shell:
  bash/zsh:  . .toolchain/env.sh
  fish:      source .toolchain/env.fish
  direnv:    direnv allow   (once; then it loads on cd)

Then, for example:
  (cd zimp && zig build test)
  (cd fusion-editor && zig build run -- open ../sandbox-game)
EOF
