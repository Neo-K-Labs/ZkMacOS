#!/bin/bash
# Builds Mesa's EGL, Zink and KosmicKrisp from checksum-verified archives.
# scripts/fetch-assets.py prepares the inputs before this script runs.
#
# The version is pinned on purpose: KosmicKrisp from Mesa 26.3 on unrolls every
# draw whose fragment shader has flat inputs unless the engine asks for
# first-vertex provoking, so the engine and Mesa have to move together.
#
# Usage: build-mesa.sh <work dir> <install prefix>
# Env:
#   MOLTENVK_DIR   default: $(brew --prefix molten-vk), only its headers are used
#   LLVM_PREFIX    default: $(brew --prefix llvm), for KosmicKrisp's kernels
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="$(mkdir -p "$1" && cd "$1" && pwd)"
PREFIX="$(mkdir -p "$2" && cd "$2" && pwd)"
MESA_VERSION=26.3.0
MOLTENVK_DIR="${MOLTENVK_DIR:-$(brew --prefix molten-vk)}"
LLVM_PREFIX="${LLVM_PREFIX:-$(brew --prefix llvm)}"
# Mono also ships pkg-config, but it cannot discover Homebrew dependencies.
export PKG_CONFIG="$(brew --prefix)/bin/pkg-config"
MESA_SRC="$WORK_DIR/mesa-$MESA_VERSION"
MESA_BUILD="$WORK_DIR/build-$MESA_VERSION"
KK_BUILD="$WORK_DIR/build-kk-$MESA_VERSION"
LIBCLC_VERSION=22.1.8.3
LIBCLC_SRC="$WORK_DIR/mesa-libclc-$LIBCLC_VERSION"
LIBCLC_PREFIX="$WORK_DIR/libclc-install"

if [ ! -d "$MESA_SRC" ]; then
	MESA_TARBALL="$WORK_DIR/mesa-$MESA_VERSION.tar"
	test -f "$MESA_TARBALL" || { echo "Run build-app.sh to prepare pinned Mesa inputs." >&2; exit 1; }
	mkdir -p "$MESA_SRC"
	tar -xf "$MESA_TARBALL" -C "$MESA_SRC" --strip-components 1

fi

uv run --no-project --python python3 python - "$MESA_SRC" "$ROOT" <<'PY'
from pathlib import Path
import hashlib
import json
import subprocess
import sys
source, root = map(Path, sys.argv[1:])
for filename, expected in json.loads((root / 'assets.lock.json').read_text())['mesa'].get('patches', {}).items():
    patch = root / 'patches' / filename
    if hashlib.sha256(patch.read_bytes()).hexdigest() != expected:
        raise RuntimeError(f'{filename} differs from the asset lock')
    applied = subprocess.run(['git', 'apply', '--reverse', '--check', str(patch)], cwd=source, capture_output=True)
    if applied.returncode:
        subprocess.run(['git', 'apply', '--check', str(patch)], cwd=source, check=True)
        subprocess.run(['git', 'apply', str(patch)], cwd=source, check=True)
PY

# LLVM 23+ libclc lacks the SPIR-V target Mesa compiles KosmicKrisp's kernels for,
# Homebrew's mesa uses this fork for the same reason
if [ ! -f "$LIBCLC_PREFIX/share/pkgconfig/mesa-libclc.pc" ]; then
	test -f "$WORK_DIR/mesa-libclc-$LIBCLC_VERSION.tar.bz2" || { echo "Missing pinned libclc archive." >&2; exit 1; }
	tar -xf "$WORK_DIR/mesa-libclc-$LIBCLC_VERSION.tar.bz2" -C "$WORK_DIR"
	cmake -S "$LIBCLC_SRC" -B "$LIBCLC_SRC/build" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$LIBCLC_PREFIX" \
		-DCMAKE_PREFIX_PATH="$LLVM_PREFIX" \
		-DLLVM_DIR="$LLVM_PREFIX/lib/cmake/llvm"
	cmake --build "$LIBCLC_SRC/build" --parallel "${BUILD_JOBS:-4}"
	cmake --install "$LIBCLC_SRC/build"
fi

# Mesa's code generators need mako and pyyaml, the build needs a newer bison
uv venv --allow-existing --python "$(brew --prefix python@3.14)/bin/python3.14" "$WORK_DIR/venv"
uv pip install --python "$WORK_DIR/venv/bin/python" mako==1.4.3 pyyaml==6.0.3 packaging==26.3
export PATH="$WORK_DIR/venv/bin:$(brew --prefix bison)/bin:$PATH"

COMMON_ARGS=(
	--buildtype=release
	--prefix="$PREFIX"
	-Db_ndebug=true
	-Dstrip=true
	-Dplatforms=macos
	-Dglx=disabled
	-Dgles1=disabled
	-Dvulkan-layers=
	-Dgallium-rusticl=false
	-Dvideo-codecs=
	-Dtools=
)

RECONFIGURE=
[ -d "$MESA_BUILD/meson-private" ] && RECONFIGURE=--reconfigure
meson setup $RECONFIGURE "$MESA_BUILD" "$MESA_SRC" "${COMMON_ARGS[@]}" \
	-Dopengl=true \
	-Degl=enabled \
	-Dgles2=enabled \
	-Dgallium-drivers=zink \
	-Dvulkan-drivers= \
	-Dllvm=disabled \
	-Dmoltenvk-dir="$MOLTENVK_DIR" \
	-Dvulkan-loader-rpath=@loader_path/../lib
ninja -C "$MESA_BUILD" -j "${BUILD_JOBS:-4}" install

RECONFIGURE=
[ -d "$KK_BUILD/meson-private" ] && RECONFIGURE=--reconfigure
PATH="$LLVM_PREFIX/bin:$PATH" PKG_CONFIG_PATH="$LIBCLC_PREFIX/share/pkgconfig:${PKG_CONFIG_PATH:-}" \
	meson setup $RECONFIGURE "$KK_BUILD" "$MESA_SRC" "${COMMON_ARGS[@]}" \
	-Dopengl=false \
	-Degl=disabled \
	-Dgles2=disabled \
	-Dgallium-drivers= \
	-Dvulkan-drivers=kosmickrisp \
	-Dllvm=enabled
PATH="$LLVM_PREFIX/bin:$PATH" ninja -C "$KK_BUILD" -j "${BUILD_JOBS:-4}" install
shasum -a 256 "$ROOT/assets.lock.json" "$ROOT/scripts/build-mesa.sh" "$ROOT/patches/mesa-gpu-sharing.patch" \
	| shasum -a 256 > "$PREFIX/.zk-build-inputs.sha256"
