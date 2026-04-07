#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

RUN_DIR="${ROOT}/fyp/run"
COMPARE_DIR="${RUN_DIR}/compare"
ECH_ON_DIR="${COMPARE_DIR}/ech_on"
ECH_OFF_DIR="${COMPARE_DIR}/ech_off"
SUMMARY_FILE="${COMPARE_DIR}/summary.json"
PID_FILE="${RUN_DIR}/lighttpd.pid"

HOST=${HOST:-example.com}
PORT=${PORT:-9443}
TIMEOUT_SECONDS=${TIMEOUT_SECONDS:-8}

RUN_WRAPPER_PID=""

safe_copy() {
  local src="$1"
  local dst="$2"
  if [[ -f "${src}" ]]; then
    cp -f "${src}" "${dst}"
  else
    echo "[compare] WARNING: missing artifact: ${src}" >&2
  fi
}

stop_server() {
  set +e

  if [[ -n "${RUN_WRAPPER_PID}" ]]; then
    if kill -0 "${RUN_WRAPPER_PID}" >/dev/null 2>&1; then
      kill "${RUN_WRAPPER_PID}" >/dev/null 2>&1
      wait "${RUN_WRAPPER_PID}" >/dev/null 2>&1
    fi
    RUN_WRAPPER_PID=""
  fi

  if [[ -f "${PID_FILE}" ]]; then
    local lighttpd_pid
    lighttpd_pid="$(cat "${PID_FILE}" 2>/dev/null || true)"
    if [[ -n "${lighttpd_pid}" ]] && kill -0 "${lighttpd_pid}" >/dev/null 2>&1; then
      kill "${lighttpd_pid}" >/dev/null 2>&1
    fi
  else
    pkill -f "lighttpd.*fyp/run/lighttpd.conf" >/dev/null 2>&1 || true
  fi

  sleep 1
  set -e
}

wait_for_server() {
  # Wait for TCP/TLS accept. HTTP status is not validated here.
  local max_tries=20
  local i
  for i in $(seq 1 "${max_tries}"); do
    if curl -k --silent --show-error \
      --resolve "${HOST}:${PORT}:127.0.0.1" \
      --output /dev/null \
      --max-time 2 \
      "https://${HOST}:${PORT}/" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

create_ech_off_config() {
  local src="${ROOT}/fyp/config/lighttpd.conf"
  local dst="$1"

  # Derive ech_off config by commenting ECH directives/blocks from the source.
  awk '
    BEGIN {
      in_ech_opts = 0
    }
    /^[[:space:]]*ssl\.ech-opts[[:space:]]*=[[:space:]]*\(/ {
      in_ech_opts = 1
      print "# " $0 "  # disabled for ech_off"
      next
    }
    in_ech_opts == 1 {
      print "# " $0
      if ($0 ~ /^[[:space:]]*\)[[:space:]]*$/) {
        in_ech_opts = 0
      }
      next
    }
    /^[[:space:]]*ssl\.ech-public-name[[:space:]]*=/ {
      print "# " $0 "  # disabled for ech_off"
      next
    }
    {
      print $0
    }
  ' "${src}" > "${dst}"
}

locate_bssl() {
  if [[ -x "${ROOT}/fyp/out/boringssl/install/bin/bssl" ]]; then
    printf "%s\n" "${ROOT}/fyp/out/boringssl/install/bin/bssl"
    return 0
  fi
  if [[ -x "${ROOT}/fyp/out/boringssl/build/tool/bssl" ]]; then
    printf "%s\n" "${ROOT}/fyp/out/boringssl/build/tool/bssl"
    return 0
  fi
  if command -v bssl >/dev/null 2>&1; then
    command -v bssl
    return 0
  fi
  return 1
}

trap stop_server EXIT

mkdir -p "${ECH_ON_DIR}" "${ECH_OFF_DIR}"

echo "[compare] Building dependencies..."
"${ROOT}/fyp/scripts/build_boringssl.sh"
"${ROOT}/fyp/scripts/build_lighttpd.sh"

if ! command -v curl >/dev/null 2>&1; then
  echo "[compare] ERROR: curl is required." >&2
  exit 1
fi

# -----------------------------
# 1) ech_on run (ECH enabled)
# -----------------------------
echo "[compare] Running ech_on scenario..."
stop_server

eon_server_started=false
eon_tls_success=false
eon_tls_rc=125
eon_ech_success=false
eon_ech_rc=125

"${ROOT}/fyp/scripts/run_lighttpd.sh" > "${ECH_ON_DIR}/run_lighttpd.out" 2>&1 &
RUN_WRAPPER_PID=$!

if wait_for_server; then
  eon_server_started=true

  if HOST="${HOST}" PORT="${PORT}" START_SERVER=0 "${ROOT}/fyp/scripts/test_tls.sh" \
      > "${ECH_ON_DIR}/test_tls.out" 2>&1; then
    eon_tls_success=true
    eon_tls_rc=0
  else
    eon_tls_rc=$?
  fi

  if HOST="${HOST}" PORT="${PORT}" START_SERVER=0 "${ROOT}/fyp/scripts/test_ech.sh" \
      > "${ECH_ON_DIR}/test_ech.out" 2>&1; then
    eon_ech_success=true
    eon_ech_rc=0
  else
    eon_ech_rc=$?
  fi
else
  echo "[compare] WARNING: ech_on server did not become reachable." >&2
fi

safe_copy "${RUN_DIR}/results_tls.json" "${ECH_ON_DIR}/results_tls.json"
safe_copy "${RUN_DIR}/results.json" "${ECH_ON_DIR}/results_ech.json"
safe_copy "${RUN_DIR}/logs/lighttpd.log" "${ECH_ON_DIR}/lighttpd.log"
safe_copy "${RUN_DIR}/logs/access.log" "${ECH_ON_DIR}/access.log"
safe_copy "${RUN_DIR}/logs/curl_tls.log" "${ECH_ON_DIR}/curl_tls.log"
safe_copy "${RUN_DIR}/logs/bssl_client.log" "${ECH_ON_DIR}/bssl_client.log"

stop_server

# -----------------------------------------
# 2) ech_off run (ECH directives commented)
# -----------------------------------------
echo "[compare] Running ech_off scenario..."
stop_server

ECH_OFF_CONFIG="${ECH_OFF_DIR}/lighttpd.ech_off.conf"
create_ech_off_config "${ECH_OFF_CONFIG}"

eoff_server_started=false
eoff_tls_success=false
eoff_tls_rc=125
eoff_baseline_success=false
eoff_baseline_rc=125
eoff_baseline_classification="ECH failed"
eoff_baseline_notes=""

CONFIG_TEMPLATE="${ECH_OFF_CONFIG}" "${ROOT}/fyp/scripts/run_lighttpd.sh" \
  > "${ECH_OFF_DIR}/run_lighttpd.out" 2>&1 &
RUN_WRAPPER_PID=$!

if wait_for_server; then
  eoff_server_started=true

  if HOST="${HOST}" PORT="${PORT}" START_SERVER=0 "${ROOT}/fyp/scripts/test_tls.sh" \
      > "${ECH_OFF_DIR}/test_tls.out" 2>&1; then
    eoff_tls_success=true
    eoff_tls_rc=0
  else
    eoff_tls_rc=$?
  fi

  # Baseline client run without ECH config list (no-ECH behavior check).
  BSSL_BIN=""
  if BSSL_BIN="$(locate_bssl)"; then
    if command -v timeout >/dev/null 2>&1; then
      baseline_output=""
      if baseline_output="$(
        timeout "${TIMEOUT_SECONDS}s" "${BSSL_BIN}" client \
          -connect "127.0.0.1:${PORT}" \
          -server-name "${HOST}" \
          -debug < /dev/null 2>&1
      )"; then
        eoff_baseline_rc=0
      else
        eoff_baseline_rc=$?
      fi

      printf "%s\n" "${baseline_output}" > "${ECH_OFF_DIR}/bssl_no_ech.log"

      if [[ "${eoff_baseline_rc}" -eq 0 ]]; then
        if grep -Fq "Encrypted ClientHello: no" "${ECH_OFF_DIR}/bssl_no_ech.log"; then
          eoff_baseline_success=true
          eoff_baseline_classification="ECH fallback"
          eoff_baseline_notes="ECH not accepted in ech_off mode (expected)"
        elif grep -Fq "Encrypted ClientHello: yes" "${ECH_OFF_DIR}/bssl_no_ech.log"; then
          eoff_baseline_classification="ECH accepted"
          eoff_baseline_notes="Unexpected ECH acceptance in ech_off mode"
        else
          eoff_baseline_classification="ECH failed"
          eoff_baseline_notes="ECH status marker not found in baseline output"
        fi
      else
        eoff_baseline_classification="ECH failed"
        eoff_baseline_notes="Baseline bssl run failed with exit code ${eoff_baseline_rc}"
      fi
    else
      eoff_baseline_rc=127
      eoff_baseline_classification="ECH failed"
      eoff_baseline_notes="timeout command not found"
    fi
  else
    eoff_baseline_rc=127
    eoff_baseline_classification="ECH failed"
    eoff_baseline_notes="bssl binary not found"
  fi
else
  echo "[compare] WARNING: ech_off server did not become reachable." >&2
fi

cat > "${ECH_OFF_DIR}/results_no_ech.json" <<JSON
{
  "test": "ech_no_ech_baseline",
  "success": ${eoff_baseline_success},
  "classification": "${eoff_baseline_classification}",
  "host": "${HOST}",
  "port": ${PORT},
  "bssl_exit_code": ${eoff_baseline_rc},
  "notes": "${eoff_baseline_notes}",
  "bssl_log": "${ECH_OFF_DIR}/bssl_no_ech.log"
}
JSON

safe_copy "${RUN_DIR}/results_tls.json" "${ECH_OFF_DIR}/results_tls.json"
safe_copy "${RUN_DIR}/logs/lighttpd.log" "${ECH_OFF_DIR}/lighttpd.log"
safe_copy "${RUN_DIR}/logs/access.log" "${ECH_OFF_DIR}/access.log"
safe_copy "${RUN_DIR}/logs/curl_tls.log" "${ECH_OFF_DIR}/curl_tls.log"

stop_server

# -----------------------------
# 3) Combined summary
# -----------------------------
overall_success=true
for b in "${eon_server_started}" "${eon_tls_success}" "${eon_ech_success}" \
         "${eoff_server_started}" "${eoff_tls_success}" "${eoff_baseline_success}"; do
  if [[ "${b}" != "true" ]]; then
    overall_success=false
  fi
done

cat > "${SUMMARY_FILE}" <<JSON
{
  "host": "${HOST}",
  "port": ${PORT},
  "ech_on": {
    "config": "${ROOT}/fyp/config/lighttpd.conf",
    "server_started": ${eon_server_started},
    "tls_test_success": ${eon_tls_success},
    "tls_test_rc": ${eon_tls_rc},
    "ech_test_success": ${eon_ech_success},
    "ech_test_rc": ${eon_ech_rc},
    "artifacts_dir": "${ECH_ON_DIR}"
  },
  "ech_off": {
    "config": "${ECH_OFF_CONFIG}",
    "server_started": ${eoff_server_started},
    "tls_test_success": ${eoff_tls_success},
    "tls_test_rc": ${eoff_tls_rc},
    "no_ech_baseline_success": ${eoff_baseline_success},
    "no_ech_baseline_rc": ${eoff_baseline_rc},
    "no_ech_baseline_classification": "${eoff_baseline_classification}",
    "artifacts_dir": "${ECH_OFF_DIR}"
  },
  "overall_success": ${overall_success}
}
JSON

echo "[compare] ech_on : server=${eon_server_started} tls=${eon_tls_success} ech=${eon_ech_success}"
echo "[compare] ech_off: server=${eoff_server_started} tls=${eoff_tls_success} baseline=${eoff_baseline_success} (${eoff_baseline_classification})"
echo "[compare] summary: ${SUMMARY_FILE}"

