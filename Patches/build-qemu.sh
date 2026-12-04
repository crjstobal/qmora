#!/bin/sh
# Builds the QEMU that runs QNX 8.0 with hardware acceleration (hvf) on Apple silicon:
# QEMU 11.2.0-rc3 plus qemu-11.2.0-rc3-hvf-qnx.patch, installed as
# ~/.qmora/qemu-hvf/bin/qemu-system-aarch64. qMora uses it when it is there and falls back
# to Homebrew's QEMU with software emulation (TCG) when it is not.
#
# Needs: Xcode command line tools, Homebrew's qemu (for its libraries: glib, pixman,
# libslirp), pkg-config, python3 and ninja. Takes about ten minutes and 1.5 GB while building.
#
# Usage: Patches/build-qemu.sh [work-directory]      (default: ~/.qmora/qemu-hvf/src)
set -eu

TAG=v11.2.0-rc3
HERE=$(cd "$(dirname "$0")" && pwd)
DEST="$HOME/.qmora/qemu-hvf"
WORK=${1:-"$DEST/src"}
PYTHON=${PYTHON:-$(command -v python3)}

for tool in git make ninja pkg-config "$PYTHON"; do
    command -v "$tool" >/dev/null || { echo "build-qemu: $tool is missing (brew install ninja pkgconf python)" >&2; exit 1; }
done

mkdir -p "$DEST/bin"
# The stamp is written only after the patch applied: a clone or patch that was interrupted is
# thrown away and done again, never built (an unpatched QEMU hangs QNX under hvf).
if [ ! -f "$WORK/.qmora-patched" ]; then
    rm -rf "$WORK"
    git clone --depth 1 --branch "$TAG" https://gitlab.com/qemu-project/qemu.git "$WORK"
    git -C "$WORK" apply "$HERE/qemu-11.2.0-rc3-hvf-qnx.patch"
    touch "$WORK/.qmora-patched"
fi

mkdir -p "$WORK/build"
cd "$WORK/build"
../configure --target-list=aarch64-softmmu --enable-hvf --enable-slirp --disable-docs \
    --disable-cocoa --disable-sdl --disable-gtk --disable-vnc --disable-spice --disable-opengl \
    --disable-rust --python="$PYTHON"
make -j"$(sysctl -n hw.ncpu)"

# The build signs the binary with the com.apple.security.hypervisor entitlement.
# Copy, then rename: a target running the previous build keeps its file.
cp qemu-system-aarch64 "$DEST/bin/qemu-system-aarch64.new"
mv "$DEST/bin/qemu-system-aarch64.new" "$DEST/bin/qemu-system-aarch64"
"$DEST/bin/qemu-system-aarch64" --version | head -1
echo "Installed $DEST/bin/qemu-system-aarch64"
