#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)
RUN_DIR="${ROOT}/fyp/run"
LOG_DIR="${RUN_DIR}/logs"
RESULTS_FILE="${RUN_DIR}/results_tls.json"
LOG_FILE="${LOG_DIR}/curl_tls.log"

HOST=${HOST:-example.com}
PORT=${PORT:-9443}
START_SERVER=${START_SERVER:-0}
MEASURE_TIMING=${MEASURE_TIMING:-1}
CONNECT_TIMEOUT=${CONNECT_TIMEOUT:-5}
MAX_TIME=${MAX_TIME:-10}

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

if [[ "${START_SERVER}" == "1" ]]; then
  echo "[test_tls] Starting server via run_lighttpd.sh..."
  "${ROOT}/fyp/scripts/run_lighttpd.sh" >/dev/null 2>&1 &
  SERVER_PID=$!
  sleep 2
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "curl not found" >&2
  exit 1
fi

mkdir -p "${RUN_DIR}" "${LOG_DIR}"
URL="https://${HOST}:${PORT}/"
HTTP_CODE="null"
HANDSHAKE_TIME="null"
REQUEST_TIME="null"
ELAPSED_MS="null"
TIMING_ENABLED=false
STATUS="failed"
SUCCESS=false
NOTES=""

# Capture only response metadata; body is discarded.
if [[ "${MEASURE_TIMING}" == "1" ]]; then
  TIMING_ENABLED=true
  CURL_FORMAT=$'http_code=%{http_code}\ntime_total=%{time_total}\ntime_appconnect=%{time_appconnect}\n'
else
  CURL_FORMAT=$'http_code=%{http_code}\n'
fi

START_MS="$(now_ms)"
if CURL_OUTPUT="$(curl -k --silent --show-error \
  --connect-timeout "${CONNECT_TIMEOUT}" \
  --max-time "${MAX_TIME}" \
  --resolve "${HOST}:${PORT}:127.0.0.1" \
  --output /dev/null \
  --write-out "${CURL_FORMAT}" \
  "${URL}" 2>&1)"; then
  END_MS="$(now_ms)"
  ELAPSED_MS="$(( END_MS - START_MS ))"
else
  CURL_RC=$?
  END_MS="$(now_ms)"
  ELAPSED_MS="$(( END_MS - START_MS ))"
  printf "%s\n" "${CURL_OUTPUT}" > "${LOG_FILE}"
  NOTES="curl failed with exit code ${CURL_RC}"
  cat > "${RESULTS_FILE}" <<JSON
{
  "test": "tls",
  "success": ${SUCCESS},
  "status": "${STATUS}",
  "host": "${HOST}",
  "port": ${PORT},
  "url": "${URL}",
  "http_code": ${HTTP_CODE},
  "timing_enabled": ${TIMING_ENABLED},
  "handshake_time_seconds": ${HANDSHAKE_TIME},
  "request_time_seconds": ${REQUEST_TIME},
  "elapsed_ms": ${ELAPSED_MS},
  "notes": "${NOTES}",
  "curl_log": "${LOG_FILE}"
}
JSON
  echo "[test_tls] status=${STATUS} success=${SUCCESS} notes='${NOTES}'"
  exit 1
fi

printf "%s\n" "${CURL_OUTPUT}" > "${LOG_FILE}"
HTTP_CODE="$(awk -F= '/^http_code=/{print $2}' <<< "${CURL_OUTPUT}")"
if [[ -z "${HTTP_CODE}" ]]; then
  HTTP_CODE="null"
  NOTES="curl output missing http_code"
  cat > "${RESULTS_FILE}" <<JSON
{
  "test": "tls",
  "success": ${SUCCESS},
  "status": "${STATUS}",
  "host": "${HOST}",
  "port": ${PORT},
  "url": "${URL}",
  "http_code": ${HTTP_CODE},
  "timing_enabled": ${TIMING_ENABLED},
  "handshake_time_seconds": ${HANDSHAKE_TIME},
  "request_time_seconds": ${REQUEST_TIME},
  "elapsed_ms": ${ELAPSED_MS},
  "notes": "${NOTES}",
  "curl_log": "${LOG_FILE}"
}
JSON
  echo "[test_tls] status=${STATUS} success=${SUCCESS} notes='${NOTES}'"
  exit 1
fi

if [[ "${TIMING_ENABLED}" == true ]]; then
  REQUEST_TIME="$(awk -F= '/^time_total=/{print $2}' <<< "${CURL_OUTPUT}")"
  HANDSHAKE_TIME="$(awk -F= '/^time_appconnect=/{print $2}' <<< "${CURL_OUTPUT}")"
fi

if [[ "${HTTP_CODE}" == "200" ]]; then
  STATUS="passed"
  SUCCESS=true
  NOTES="HTTP 200 received"
else
  NOTES="Expected HTTP 200 but got HTTP ${HTTP_CODE}"
fi

cat > "${RESULTS_FILE}" <<JSON
{
  "test": "tls",
  "success": ${SUCCESS},
  "status": "${STATUS}",
  "host": "${HOST}",
  "port": ${PORT},
  "url": "${URL}",
  "http_code": ${HTTP_CODE},
  "timing_enabled": ${TIMING_ENABLED},
  "handshake_time_seconds": ${HANDSHAKE_TIME},
  "request_time_seconds": ${REQUEST_TIME},
  "elapsed_ms": ${ELAPSED_MS},
  "notes": "${NOTES}",
  "curl_log": "${LOG_FILE}"
}
JSON

echo "[test_tls] status=${STATUS} success=${SUCCESS} http_code=${HTTP_CODE} url=${URL}"
echo "[test_tls] results=${RESULTS_FILE}"

if [[ "${SUCCESS}" != true ]]; then
  exit 1
fi
