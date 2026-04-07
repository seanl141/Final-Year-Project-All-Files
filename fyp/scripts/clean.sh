#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

OUT_DIR="${ROOT}/fyp/out"
RUN_DIR="${ROOT}/fyp/run"

if [[ -d "${OUT_DIR}" ]]; then
  echo "[clean] Removing ${OUT_DIR}"
  rm -rf "${OUT_DIR}"
fi

if [[ -d "${RUN_DIR}" ]]; then
  echo "[clean] Removing ${RUN_DIR}"
  rm -rf "${RUN_DIR}"
fi

echo "[clean] Done."
