#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

RUN_DIR="${ROOT}/fyp/run"
RESULTS_FILE="${RUN_DIR}/results.json"
LOG_DIR="${RUN_DIR}/logs"
LOG_FILE="${LOG_DIR}/bssl_client.log"

HOST=${HOST:-example.com}
PORT=${PORT:-9443}
START_SERVER=${START_SERVER:-0}
MEASURE_TIMING=${MEASURE_TIMING:-1}
TIMEOUT_SECONDS=${TIMEOUT_SECONDS:-8}

ECH_CONFIG_LIST="${RUN_DIR}/ech/ech_config_list.bin"
SERVER_PID=""

cleanup() {
  if [[ -n "${SERVER_PID}" ]]; then
    set +e
    if kill -0 "${SERVER_PID}" >/dev/null 2>&1; then
      kill "${SERVER_PID}" >/dev/null 2>&1
      wait "${SERVER_PID}" >/dev/null 2>&1
    fi
    set -e
  fi
}

now_ms() {
  local ts
  if ts="$(date +%s%3N 2>/dev/null)" && [[ "${ts}" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "${ts}"
  else
    printf '%s\n' "$(( $(date +%s) * 1000 ))"
  fi
}
trap cleanup EXIT

write_results() {
  cat > "${RESULTS_FILE}" <<JSON
{
  "test": "ech",
  "success": ${SUCCESS},
  "classification": "${CLASSIFICATION}",
  "ech_attempted": ${ECH_ATTEMPTED},
  "ech_accepted": ${ECH_ACCEPTED},
  "host": "${HOST}",
  "port": ${PORT},
  "timing_enabled": ${TIMING_ENABLED},
  "handshake_time_ms": ${HANDSHAKE_TIME_MS},
  "bssl_exit_code": ${BSSL_EXIT_CODE},
  "notes": "${NOTES}",
  "bssl_client_log": "${LOG_FILE}"
}
JSON
}

mkdir -p "${RUN_DIR}" "${LOG_DIR}"

# Locate the BoringSSL test client.
BSSL_BIN=""
if [[ -x "${ROOT}/fyp/out/boringssl/install/bin/bssl" ]]; then
  BSSL_BIN="${ROOT}/fyp/out/boringssl/install/bin/bssl"
elif [[ -x "${ROOT}/fyp/out/boringssl/build/tool/bssl" ]]; then
  BSSL_BIN="${ROOT}/fyp/out/boringssl/build/tool/bssl"
elif command -v bssl >/dev/null 2>&1; then
  BSSL_BIN="$(command -v bssl)"
fi

ECH_ATTEMPTED=false
ECH_ACCEPTED=null
SUCCESS=false
CLASSIFICATION="ECH failed"
BSSL_EXIT_CODE="null"
HANDSHAKE_TIME_MS="null"
TIMING_ENABLED=false
NOTES=""
OUTPUT=""

if [[ "${START_SERVER}" == "1" ]]; then
  echo "[test_ech] Starting server via run_lighttpd.sh..."
  "${ROOT}/fyp/scripts/run_lighttpd.sh" >/dev/null 2>&1 &
  SERVER_PID=$!
  sleep 2
fi

if [[ -z "${BSSL_BIN}" ]]; then
  NOTES="bssl binary not found"
  write_results
  echo "[test_ech] status='${CLASSIFICATION}' success=${SUCCESS} notes='${NOTES}'"
  exit 1
fi

if [[ ! -f "${ECH_CONFIG_LIST}" ]]; then
  NOTES="ECH config list not found at ${ECH_CONFIG_LIST}"
  write_results
  echo "[test_ech] status='${CLASSIFICATION}' success=${SUCCESS} notes='${NOTES}'"
  exit 1
fi

if ! command -v timeout >/dev/null 2>&1; then
  NOTES="timeout command not found (coreutils)"
  write_results
  echo "[test_ech] status='${CLASSIFICATION}' success=${SUCCESS} notes='${NOTES}'"
  exit 1
fi

ECH_ATTEMPTED=true
if [[ "${MEASURE_TIMING}" == "1" ]]; then
  TIMING_ENABLED=true
  START_MS="$(now_ms)"
fi

if OUTPUT="$(
  timeout "${TIMEOUT_SECONDS}s" "${BSSL_BIN}" client \
    -connect "127.0.0.1:${PORT}" \
    -server-name "${HOST}" \
    -ech-config-list "${ECH_CONFIG_LIST}" \
    -debug < /dev/null 2>&1
)"; then
  BSSL_EXIT_CODE=0
else
  BSSL_EXIT_CODE=$?
fi

if [[ "${TIMING_ENABLED}" == true ]]; then
  END_MS="$(now_ms)"
  HANDSHAKE_TIME_MS="$(( END_MS - START_MS ))"
fi

# Always persist the raw client output for inspection/debugging.
printf "%s\n" "${OUTPUT}" > "${LOG_FILE}"

if [[ "${BSSL_EXIT_CODE}" -ne 0 ]]; then
  CLASSIFICATION="ECH failed"
  NOTES="bssl client failed with exit code ${BSSL_EXIT_CODE}"
  write_results
  echo "[test_ech] status='${CLASSIFICATION}' success=${SUCCESS} notes='${NOTES}'"
  echo "[test_ech] results=${RESULTS_FILE}"
  exit 1
fi

# Strict classification:
# - "Encrypted ClientHello: yes" => accepted (success)
# - "Encrypted ClientHello: no"  => fallback (failure for this test)
# - no explicit ECH status line  => failed
if grep -Fq "Encrypted ClientHello: yes" "${LOG_FILE}"; then
  ECH_ACCEPTED=true
  SUCCESS=true
  CLASSIFICATION="ECH accepted"
  NOTES="ECH accepted by server"
elif grep -Fq "Encrypted ClientHello: no" "${LOG_FILE}"; then
  ECH_ACCEPTED=false
  SUCCESS=false
  CLASSIFICATION="ECH fallback"
  NOTES="Handshake succeeded but ECH was not accepted"
else
  ECH_ACCEPTED=false
  SUCCESS=false
  CLASSIFICATION="ECH failed"
  NOTES="Could not find explicit ECH acceptance/fallback marker in client output"
fi

write_results
echo "[test_ech] status='${CLASSIFICATION}' success=${SUCCESS} host=${HOST} port=${PORT}"
echo "[test_ech] results=${RESULTS_FILE}"

if [[ "${SUCCESS}" != true ]]; then
  exit 1
fi
