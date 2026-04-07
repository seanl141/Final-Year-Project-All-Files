#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

LOG_DIR="${ROOT}/fyp/run/logs"
RESULTS_FILE="${ROOT}/fyp/run/results.json"
PID_FILE="${ROOT}/fyp/run/lighttpd.pid"
RUN_LOG="${LOG_DIR}/run_lighttpd.out"

mkdir -p "${LOG_DIR}"

cleanup() {
  if [[ -f "${PID_FILE}" ]]; then
    LIGHTTPD_PID=$(cat "${PID_FILE}" 2>/dev/null || true)
    if [[ -n "${LIGHTTPD_PID}" ]]; then
      kill "${LIGHTTPD_PID}" >/dev/null 2>&1 || true
    fi
  else
    pkill -f "lighttpd.*fyp/run/lighttpd.conf" >/dev/null 2>&1 || true
  fi
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "${SERVER_PID}" >/dev/null 2>&1 || true
    wait "${SERVER_PID}" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

"${ROOT}/fyp/scripts/build_boringssl.sh"
"${ROOT}/fyp/scripts/build_lighttpd.sh"

"${ROOT}/fyp/scripts/run_lighttpd.sh" > "${RUN_LOG}" 2>&1 &
SERVER_PID=$!

sleep 2

"${ROOT}/fyp/scripts/test_tls.sh"
"${ROOT}/fyp/scripts/test_ech.sh"

echo "[demo] Logs:"
echo "  ${RUN_LOG}"
echo "  ${ROOT}/fyp/run/logs/lighttpd.log"
echo "  ${ROOT}/fyp/run/logs/bssl_client.log"

# Updated results reporting: print both TLS and ECH result files with labels.
TLS_RESULTS_FILE="${ROOT}/fyp/run/results_tls.json"
ECH_RESULTS_FILE="${RESULTS_FILE}"

echo "[demo] Results:"

# TLS result output (warn if missing).
if [[ -f "${TLS_RESULTS_FILE}" ]]; then
  echo "  TLS  (${TLS_RESULTS_FILE}):"
  cat "${TLS_RESULTS_FILE}"
else
  echo "  WARNING: TLS results file not found: ${TLS_RESULTS_FILE}"
fi

# ECH result output (warn if missing).
if [[ -f "${ECH_RESULTS_FILE}" ]]; then
  echo "  ECH  (${ECH_RESULTS_FILE}):"
  cat "${ECH_RESULTS_FILE}"
else
  echo "  WARNING: ECH results file not found: ${ECH_RESULTS_FILE}"
fi
