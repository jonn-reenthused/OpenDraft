#!/usr/bin/env bash
# Builds a minimal static OpenCascade (OCCT) for the rover_occt shim.
#
# Usage: tools/build_occt.sh [install-prefix]
# Default prefix: ~/.cache/opendraft/occt-<version>-<os>-<arch>
# Modules: FoundationClasses, ModelingData, ModelingAlgorithms, DataExchange.
set -euo pipefail

VERSION="${OCCT_VERSION:-8.0.2}"
TAG="V${VERSION//./_}"
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
PREFIX="${1:-$HOME/.cache/opendraft/occt-$VERSION-$OS-$ARCH}"
WORK="${OCCT_WORK_DIR:-$(mktemp -d)}"
JOBS="${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

if [[ -f "$PREFIX/.complete" ]]; then
  echo "OCCT $VERSION already installed at $PREFIX"
  exit 0
fi

echo "Building OCCT $VERSION into $PREFIX (work dir $WORK)"
cd "$WORK"
# GitHub archives unpack to OCCT-<version with underscores> (no "V").
SRC="OCCT-${VERSION//./_}"
if [[ ! -d "$SRC" ]]; then
  curl -fsSL -o occt.tar.gz "https://github.com/Open-Cascade-SAS/OCCT/archive/refs/tags/$TAG.tar.gz"
  echo "sha256: $(shasum -a 256 occt.tar.gz | cut -d' ' -f1)"
  tar xzf occt.tar.gz
  rm occt.tar.gz
fi

cmake -S "$SRC" -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=10.15 \
  -DBUILD_LIBRARY_TYPE=Static \
  -DBUILD_MODULE_FoundationClasses=ON \
  -DBUILD_MODULE_ModelingData=ON \
  -DBUILD_MODULE_ModelingAlgorithms=ON \
  -DBUILD_MODULE_DataExchange=ON \
  -DBUILD_MODULE_Visualization=OFF \
  -DBUILD_MODULE_ApplicationFramework=OFF \
  -DBUILD_MODULE_Draw=OFF \
  -DUSE_EIGEN=OFF -DUSE_XLIB=OFF \
  -DBUILD_DOC_Overview=OFF \
  -DBUILD_SAMPLES_QT=OFF \
  -DBUILD_GTEST=OFF \
  -DUSE_FREETYPE=OFF -DUSE_FREEIMAGE=OFF -DUSE_TK=OFF -DUSE_TBB=OFF \
  -DUSE_VTK=OFF -DUSE_RAPIDJSON=OFF -DUSE_DRACO=OFF -DUSE_OPENGL=OFF \
  -DUSE_GLES2=OFF -DUSE_OPENVR=OFF -DUSE_FFMPEG=OFF -DUSE_TCL=OFF
cmake --build build --parallel "$JOBS"
cmake --install build
touch "$PREFIX/.complete"
# Keep the source licence next to the libraries (LGPL 2.1 + exception).
cp "$SRC"/LICENSE* "$SRC"/OCCT_LGPL_EXCEPTION.txt "$PREFIX/" 2>/dev/null || true
if [[ -z "${OCCT_WORK_DIR:-}" ]]; then rm -rf "$WORK"; fi
echo "Done: $PREFIX"
