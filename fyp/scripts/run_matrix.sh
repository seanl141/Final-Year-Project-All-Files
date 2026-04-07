#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

RUN_DIR="${ROOT}/fyp/run"
EXPERIMENTS_DIR="${RUN_DIR}/experiments"
TIMESTAMP="${TIMESTAMP:-$(date -u +%Y%m%dT%H%M%SZ)}"
EXPERIMENT_DIR="${EXPERIMENTS_DIR}/${TIMESTAMP}"
SUMMARY_FILE="${EXPERIMENT_DIR}/summary.json"
ENTRIES_FILE="${EXPERIMENT_DIR}/summary_entries.jsonl"
PID_FILE="${RUN_DIR}/lighttpd.pid"

DEFAULT_CONFIG="${ROOT}/fyp/config/lighttpd.conf"
ECH_OFF_CONFIG="${EXPERIMENT_DIR}/lighttpd.ech_off.conf"
ECH_CONFIG_LIST="${RUN_DIR}/ech/ech_config_list.bin"

HOST=${HOST:-example.com}
PORT=${PORT:-9443}
TIMEOUT_SECONDS=${TIMEOUT_SECONDS:-8}
MEASURE_TIMING=${MEASURE_TIMING:-1}
BUILD_PREREQS=${BUILD_PREREQS:-1}

SERVER_WRAPPER_PID=""
BSSL_BIN=""

total_runs=0
server_start_failures=0
bssl_accepted_count=0
bssl_fallback_count=0
bssl_failed_count=0
curl_http_ok_count=0
curl_protocol_ok_count=0

die() {
  echo "[matrix] ERROR: $*" >&2
  exit 1
}

json_escape() {
  local s="$1"
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  printf '%s' "${s}"
}

now_ms() {
  local ts
  if ts="$(date +%s%3N 2>/dev/null)" && [[ "${ts}" =~ ^[0-9]+$ ]]; then
    printf '%s\n' "${ts}"
  else
    printf '%s\n' "$(( $(date +%s) * 1000 ))"
  fi
}

safe_copy() {
  local src="$1"
  local dst="$2"
  if [[ -f "${src}" ]]; then
    cp -f "${src}" "${dst}"
  fi
}

stop_server() {
  set +e

  if [[ -n "${SERVER_WRAPPER_PID}" ]] && kill -0 "${SERVER_WRAPPER_PID}" >/dev/null 2>&1; then
    kill "${SERVER_WRAPPER_PID}" >/dev/null 2>&1
    wait "${SERVER_WRAPPER_PID}" >/dev/null 2>&1
  fi
  SERVER_WRAPPER_PID=""

  if [[ -f "${PID_FILE}" ]]; then
    local lighttpd_pid=""
    if lighttpd_pid="$(cat "${PID_FILE}" 2>/dev/null)"; then
      if [[ -n "${lighttpd_pid}" ]] && kill -0 "${lighttpd_pid}" >/dev/null 2>&1; then
        kill "${lighttpd_pid}" >/dev/null 2>&1
      fi
    fi
  else
    pkill -f "lighttpd.*fyp/run/lighttpd.conf" >/dev/null 2>&1
  fi

  sleep 1
  set -e
}

wait_for_server() {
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

locate_bssl() {
  if [[ -x "${ROOT}/fyp/out/boringssl/install/bin/bssl" ]]; then
    printf '%s\n' "${ROOT}/fyp/out/boringssl/install/bin/bssl"
    return 0
  fi
  if [[ -x "${ROOT}/fyp/out/boringssl/build/tool/bssl" ]]; then
    printf '%s\n' "${ROOT}/fyp/out/boringssl/build/tool/bssl"
    return 0
  fi
  if command -v bssl >/dev/null 2>&1; then
    command -v bssl
    return 0
  fi
  return 1
}

create_ech_off_config() {
  local src="${DEFAULT_CONFIG}"
  local dst="$1"

  # Comment out ECH directives while keeping all non-ECH settings identical.
  awk '
    BEGIN { in_ech_opts = 0 }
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
    { print $0 }
  ' "${src}" > "${dst}"
}

start_server() {
  local server_mode="$1"
  local run_dir="$2"

  mkdir -p "${RUN_DIR}/logs"
  : > "${RUN_DIR}/logs/lighttpd.log"
  : > "${RUN_DIR}/logs/access.log"

  if [[ "${server_mode}" == "ech_on" ]]; then
    "${ROOT}/fyp/scripts/run_lighttpd.sh" > "${run_dir}/run_lighttpd.out" 2>&1 &
  else
    CONFIG_TEMPLATE="${ECH_OFF_CONFIG}" "${ROOT}/fyp/scripts/run_lighttpd.sh" \
      > "${run_dir}/run_lighttpd.out" 2>&1 &
  fi
  SERVER_WRAPPER_PID=$!

  wait_for_server
}

run_bssl_test() {
  local client_mode="$1"
  local run_dir="$2"

  BSSL_EXIT_CODE=0
  BSSL_CLASSIFICATION="failed"
  BSSL_ACCEPTED="null"
  BSSL_HANDSHAKE_MS="null"
  BSSL_NOTES=""

  local bssl_log="${run_dir}/bssl_client.log"
  local output=""
  local -a cmd
  cmd=(
    timeout "${TIMEOUT_SECONDS}s" "${BSSL_BIN}" client
    -connect "127.0.0.1:${PORT}"
    -server-name "${HOST}"
    -debug
  )

  if [[ "${client_mode}" == "ech" ]]; then
    if [[ ! -f "${ECH_CONFIG_LIST}" ]]; then
      BSSL_EXIT_CODE=127
      BSSL_CLASSIFICATION="failed"
      BSSL_ACCEPTED="null"
      BSSL_NOTES="ECH config list missing: ${ECH_CONFIG_LIST}"
      printf '%s\n' "${BSSL_NOTES}" > "${bssl_log}"
      return 0
    fi
    cmd+=( -ech-config-list "${ECH_CONFIG_LIST}" )
  fi

  local start_ms=""
  local end_ms=""
  if [[ "${MEASURE_TIMING}" == "1" ]]; then
    start_ms="$(now_ms)"
  fi

  set +e
  output="$("${cmd[@]}" < /dev/null 2>&1)"
  BSSL_EXIT_CODE=$?
  set -e

  if [[ "${MEASURE_TIMING}" == "1" ]]; then
    end_ms="$(now_ms)"
    BSSL_HANDSHAKE_MS="$(( end_ms - start_ms ))"
  fi

  printf '%s\n' "${output}" > "${bssl_log}"

  if [[ "${BSSL_EXIT_CODE}" -ne 0 ]]; then
    BSSL_CLASSIFICATION="failed"
    BSSL_ACCEPTED="null"
    BSSL_NOTES="bssl exited with code ${BSSL_EXIT_CODE}"
    return 0
  fi

  if grep -Fq "Encrypted ClientHello: yes" "${bssl_log}"; then
    BSSL_CLASSIFICATION="accepted"
    BSSL_ACCEPTED=true
    BSSL_NOTES="ECH accepted"
  elif grep -Fq "Encrypted ClientHello: no" "${bssl_log}"; then
    BSSL_CLASSIFICATION="fallback"
    BSSL_ACCEPTED=false
    BSSL_NOTES="ECH fallback"
  else
    BSSL_CLASSIFICATION="failed"
    BSSL_ACCEPTED="null"
    BSSL_NOTES="ECH status marker not found in bssl output"
  fi
}

run_curl_test() {
  local http_mode="$1"
  local run_dir="$2"

  CURL_EXIT_CODE=0
  CURL_HTTP_CODE="null"
  CURL_PROTOCOL="unknown"
  CURL_PROTOCOL_OK=false
  CURL_HTTP_OK=false
  CURL_TIME_TOTAL="null"
  CURL_TIME_APPCONNECT="null"
  CURL_NOTES=""

  local expected_protocol=""
  local -a curl_mode_args
  case "${http_mode}" in
    http1)
      curl_mode_args=(--http1.1)
      expected_protocol="1.1"
      ;;
    http2)
      curl_mode_args=(--http2)
      expected_protocol="2"
      ;;
    *)
      die "unknown http_mode: ${http_mode}"
      ;;
  esac

  local url="https://${HOST}:${PORT}/"
  local curl_log="${run_dir}/curl_client.log"
  local format=$'http_code=%{http_code}\nhttp_version=%{http_version}\ntime_total=%{time_total}\ntime_appconnect=%{time_appconnect}\n'
  local output=""

  set +e
  output="$(
    curl -k --silent --show-error \
      --resolve "${HOST}:${PORT}:127.0.0.1" \
      --connect-timeout 5 \
      --max-time 10 \
      "${curl_mode_args[@]}" \
      --output /dev/null \
      --write-out "${format}" \
      "${url}" 2>&1
  )"
  CURL_EXIT_CODE=$?
  set -e

  printf '%s\n' "${output}" > "${curl_log}"

  local parsed=""
  parsed="$(awk -F= '/^http_code=/{print $2}' <<< "${output}" | tail -n1)"
  if [[ -n "${parsed}" ]]; then
    CURL_HTTP_CODE="${parsed}"
  fi

  parsed="$(awk -F= '/^http_version=/{print $2}' <<< "${output}" | tail -n1)"
  if [[ -n "${parsed}" ]]; then
    CURL_PROTOCOL="${parsed}"
  fi

  parsed="$(awk -F= '/^time_total=/{print $2}' <<< "${output}" | tail -n1)"
  if [[ -n "${parsed}" ]]; then
    CURL_TIME_TOTAL="${parsed}"
  fi

  parsed="$(awk -F= '/^time_appconnect=/{print $2}' <<< "${output}" | tail -n1)"
  if [[ -n "${parsed}" ]]; then
    CURL_TIME_APPCONNECT="${parsed}"
  fi

  if [[ "${CURL_HTTP_CODE}" == "200" ]]; then
    CURL_HTTP_OK=true
  fi

  if [[ "${http_mode}" == "http1" && "${CURL_PROTOCOL}" == "1.1" ]]; then
    CURL_PROTOCOL_OK=true
  elif [[ "${http_mode}" == "http2" && ( "${CURL_PROTOCOL}" == "2" || "${CURL_PROTOCOL}" == "2.0" ) ]]; then
    CURL_PROTOCOL_OK=true
  fi

  if [[ "${CURL_EXIT_CODE}" -ne 0 ]]; then
    CURL_NOTES="curl exited with code ${CURL_EXIT_CODE}"
  elif [[ "${CURL_PROTOCOL_OK}" != true ]]; then
    CURL_NOTES="Expected HTTP protocol ${expected_protocol}, got ${CURL_PROTOCOL}"
  elif [[ "${CURL_HTTP_OK}" != true ]]; then
    CURL_NOTES="Expected HTTP 200, got ${CURL_HTTP_CODE}"
  else
    CURL_NOTES="HTTP request succeeded"
  fi
}

write_run_json() {
  local run_json="$1"
  local run_id="$2"
  local server_mode="$3"
  local client_mode="$4"
  local http_mode="$5"
  local server_started="$6"
  local server_config="$7"
  local run_dir="$8"

  local status="ok"
  if [[ "${server_started}" != true ]]; then
    status="server_failed"
  elif [[ "${BSSL_CLASSIFICATION}" == "failed" ]]; then
    status="bssl_failed"
  elif [[ "${CURL_EXIT_CODE}" -ne 0 ]]; then
    status="curl_failed"
  elif [[ "${CURL_PROTOCOL_OK}" != true ]]; then
    status="protocol_failed"
  elif [[ "${CURL_HTTP_OK}" != true ]]; then
    status="http_failed"
  fi

  cat > "${run_json}" <<JSON
{
  "run_id": "$(json_escape "${run_id}")",
  "server_mode": "$(json_escape "${server_mode}")",
  "client_mode": "$(json_escape "${client_mode}")",
  "http_mode": "$(json_escape "${http_mode}")",
  "status": "$(json_escape "${status}")",
  "host": "$(json_escape "${HOST}")",
  "port": ${PORT},
  "server_started": ${server_started},
  "server_config": "$(json_escape "${server_config}")",
  "bssl": {
    "classification": "$(json_escape "${BSSL_CLASSIFICATION}")",
    "accepted": ${BSSL_ACCEPTED},
    "exit_code": ${BSSL_EXIT_CODE},
    "handshake_ms": ${BSSL_HANDSHAKE_MS},
    "notes": "$(json_escape "${BSSL_NOTES}")",
    "log": "$(json_escape "${run_dir}/bssl_client.log")"
  },
  "curl": {
    "exit_code": ${CURL_EXIT_CODE},
    "http_code": ${CURL_HTTP_CODE},
    "http_ok": ${CURL_HTTP_OK},
    "protocol": "$(json_escape "${CURL_PROTOCOL}")",
    "protocol_ok": ${CURL_PROTOCOL_OK},
    "time_total_seconds": ${CURL_TIME_TOTAL},
    "time_appconnect_seconds": ${CURL_TIME_APPCONNECT},
    "notes": "$(json_escape "${CURL_NOTES}")",
    "log": "$(json_escape "${run_dir}/curl_client.log")"
  }
}
JSON

  printf '%s\n' "{\"run_id\":\"$(json_escape "${run_id}")\",\"server_mode\":\"$(json_escape "${server_mode}")\",\"client_mode\":\"$(json_escape "${client_mode}")\",\"http_mode\":\"$(json_escape "${http_mode}")\",\"status\":\"$(json_escape "${status}")\",\"server_started\":${server_started},\"bssl_classification\":\"$(json_escape "${BSSL_CLASSIFICATION}")\",\"curl_http_ok\":${CURL_HTTP_OK},\"curl_protocol_ok\":${CURL_PROTOCOL_OK},\"run_json\":\"$(json_escape "${run_json}")\"}" >> "${ENTRIES_FILE}"
}

trap stop_server EXIT

mkdir -p "${EXPERIMENT_DIR}"
: > "${ENTRIES_FILE}"

if [[ ! -f "${DEFAULT_CONFIG}" ]]; then
  die "missing config template: ${DEFAULT_CONFIG}"
fi

if ! command -v curl >/dev/null 2>&1; then
  die "curl not found"
fi
if ! command -v timeout >/dev/null 2>&1; then
  die "timeout not found"
fi

if [[ "${BUILD_PREREQS}" == "1" ]]; then
  echo "[matrix] Building prerequisites..."
  "${ROOT}/fyp/scripts/build_boringssl.sh"
  "${ROOT}/fyp/scripts/build_lighttpd.sh"
fi

BSSL_BIN="$(locate_bssl)" || die "bssl not found"
create_ech_off_config "${ECH_OFF_CONFIG}"

echo "[matrix] Output directory: ${EXPERIMENT_DIR}"

server_modes=(ech_on ech_off)
client_modes=(ech no_ech)
http_modes=(http1 http2)

for server_mode in "${server_modes[@]}"; do
  for client_mode in "${client_modes[@]}"; do
    for http_mode in "${http_modes[@]}"; do
      total_runs=$(( total_runs + 1 ))

      run_id="${server_mode}__${client_mode}__${http_mode}"
      run_dir="${EXPERIMENT_DIR}/${run_id}"
      run_json="${run_dir}/result.json"

      mkdir -p "${run_dir}"
      stop_server

      BSSL_EXIT_CODE=127
      BSSL_CLASSIFICATION="failed"
      BSSL_ACCEPTED="null"
      BSSL_HANDSHAKE_MS="null"
      BSSL_NOTES="test not run"
      CURL_EXIT_CODE=127
      CURL_HTTP_CODE="null"
      CURL_PROTOCOL="unknown"
      CURL_PROTOCOL_OK=false
      CURL_HTTP_OK=false
      CURL_TIME_TOTAL="null"
      CURL_TIME_APPCONNECT="null"
      CURL_NOTES="test not run"

      server_started=false
      server_config="${DEFAULT_CONFIG}"
      if [[ "${server_mode}" == "ech_off" ]]; then
        server_config="${ECH_OFF_CONFIG}"
      fi

      echo "[matrix] Run ${run_id}"
      if start_server "${server_mode}" "${run_dir}"; then
        server_started=true
        run_bssl_test "${client_mode}" "${run_dir}"
        run_curl_test "${http_mode}" "${run_dir}"
      else
        server_start_failures=$(( server_start_failures + 1 ))
        BSSL_NOTES="server did not start"
        CURL_NOTES="server did not start"
      fi

      stop_server

      safe_copy "${RUN_DIR}/logs/lighttpd.log" "${run_dir}/lighttpd.log"
      safe_copy "${RUN_DIR}/logs/access.log" "${run_dir}/access.log"

      write_run_json "${run_json}" "${run_id}" "${server_mode}" "${client_mode}" "${http_mode}" "${server_started}" "${server_config}" "${run_dir}"

      case "${BSSL_CLASSIFICATION}" in
        accepted) bssl_accepted_count=$(( bssl_accepted_count + 1 )) ;;
        fallback) bssl_fallback_count=$(( bssl_fallback_count + 1 )) ;;
        *) bssl_failed_count=$(( bssl_failed_count + 1 )) ;;
      esac

      if [[ "${CURL_HTTP_OK}" == true ]]; then
        curl_http_ok_count=$(( curl_http_ok_count + 1 ))
      fi
      if [[ "${CURL_PROTOCOL_OK}" == true ]]; then
        curl_protocol_ok_count=$(( curl_protocol_ok_count + 1 ))
      fi
    done
  done
done

{
  echo "{"
  echo "  \"timestamp\": \"$(json_escape "${TIMESTAMP}")\","
  echo "  \"host\": \"$(json_escape "${HOST}")\","
  echo "  \"port\": ${PORT},"
  echo "  \"experiment_dir\": \"$(json_escape "${EXPERIMENT_DIR}")\","
  echo "  \"counts\": {"
  echo "    \"total_runs\": ${total_runs},"
  echo "    \"server_start_failures\": ${server_start_failures},"
  echo "    \"bssl_accepted\": ${bssl_accepted_count},"
  echo "    \"bssl_fallback\": ${bssl_fallback_count},"
  echo "    \"bssl_failed\": ${bssl_failed_count},"
  echo "    \"curl_http_ok\": ${curl_http_ok_count},"
  echo "    \"curl_protocol_ok\": ${curl_protocol_ok_count}"
  echo "  },"
  echo "  \"runs\": ["
  first=true
  while IFS= read -r line; do
    if [[ "${first}" == true ]]; then
      echo "    ${line}"
      first=false
    else
      echo "    ,${line}"
    fi
  done < "${ENTRIES_FILE}"
  echo "  ]"
  echo "}"
} > "${SUMMARY_FILE}"

rm -f "${ENTRIES_FILE}"

echo "[matrix] Completed ${total_runs} runs."
echo "[matrix] bssl: accepted=${bssl_accepted_count} fallback=${bssl_fallback_count} failed=${bssl_failed_count}"
echo "[matrix] curl: http_ok=${curl_http_ok_count}/${total_runs} protocol_ok=${curl_protocol_ok_count}/${total_runs}"
echo "[matrix] Summary: ${SUMMARY_FILE}"
