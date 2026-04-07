#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

die() {
  echo "ERROR: $*" >&2
  exit 1
}

OUT_DIR="${ROOT}/fyp/out/lighttpd"
BUILD_DIR="${OUT_DIR}/build"
INSTALL_DIR="${OUT_DIR}/install"

BORINGSSL_INSTALL="${ROOT}/fyp/out/boringssl/install"

if [[ ! -d "${BORINGSSL_INSTALL}/include" || ! -d "${BORINGSSL_INSTALL}/lib" ]]; then
  die "BoringSSL install not found at ${BORINGSSL_INSTALL}. Run fyp/scripts/build_boringssl.sh first."
fi

if ! command -v make >/dev/null 2>&1; then
  die "make not found. Please install build tools."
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

echo "[build_lighttpd] ROOT: ${ROOT}"
echo "[build_lighttpd] BUILD_DIR: ${BUILD_DIR}"
echo "[build_lighttpd] INSTALL_DIR: ${INSTALL_DIR}"

configure_out_of_tree() {
  ( cd "${BUILD_DIR}" && "${ROOT}/lighttpd/configure" \
      --prefix="${INSTALL_DIR}" \
      --with-openssl \
      --with-openssl-includes="${BORINGSSL_INSTALL}/include" \
      --with-openssl-libs="${BORINGSSL_INSTALL}/lib" )
}

configure_in_tree_copy() {
  local src_copy_root="${OUT_DIR}/in-tree"
  local src_copy="${src_copy_root}/lighttpd-src"
  echo "[build_lighttpd] Preparing in-tree copy at ${src_copy}"
  rm -rf "${src_copy}"
  mkdir -p "${src_copy_root}"
  cp -a "${ROOT}/lighttpd" "${src_copy}"
  ( cd "${src_copy}" && ./configure \
      --prefix="${INSTALL_DIR}" \
      --with-openssl \
      --with-openssl-includes="${BORINGSSL_INSTALL}/include" \
      --with-openssl-libs="${BORINGSSL_INSTALL}/lib" )
  BUILD_DIR="${src_copy}"
}

echo "[build_lighttpd] Configuring (out-of-tree)..."
if ! configure_out_of_tree; then
  echo "[build_lighttpd] Out-of-tree configure failed; falling back to in-tree build in copy." >&2
  configure_in_tree_copy || die "In-tree copy configure failed."
fi

echo "[build_lighttpd] Building..."
( cd "${BUILD_DIR}" && make -j"${JOBS}" )

echo "[build_lighttpd] Installing..."
( cd "${BUILD_DIR}" && make install )

echo "[build_lighttpd] Done."
