#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

OUT_DIR="${ROOT}/fyp/out/boringssl"
BUILD_DIR="${OUT_DIR}/build"
INSTALL_DIR="${OUT_DIR}/install"

if ! command -v cmake >/dev/null 2>&1; then
  echo "cmake not found. Please install cmake." >&2
  exit 1
fi

GENERATOR=""
if command -v ninja >/dev/null 2>&1; then
  GENERATOR="-G Ninja"
fi

JOBS=${JOBS:-}
if [[ -z "${JOBS}" ]]; then
  if command -v getconf >/dev/null 2>&1; then
    JOBS=$(getconf _NPROCESSORS_ONLN || echo 4)
  else
    JOBS=4
  fi
fi

mkdir -p "${BUILD_DIR}"

echo "[build_boringssl] ROOT: ${ROOT}"
echo "[build_boringssl] BUILD_DIR: ${BUILD_DIR}"
echo "[build_boringssl] INSTALL_DIR: ${INSTALL_DIR}"

echo "[build_boringssl] Configuring..."
# Prefer shared libs so lighttpd can link/dlopen cleanly.
cmake ${GENERATOR} \
  -S "${ROOT}/boringssl" \
  -B "${BUILD_DIR}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_SHARED_LIBS=1 \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_INSTALL_PREFIX="${INSTALL_DIR}"

echo "[build_boringssl] Building..."
cmake --build "${BUILD_DIR}" -- -j"${JOBS}"

echo "[build_boringssl] Installing..."
cmake --install "${BUILD_DIR}"

echo "[build_boringssl] Done."
