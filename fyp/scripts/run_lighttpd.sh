#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "${SCRIPT_DIR}/../.." && pwd)

OUT_DIR="${ROOT}/fyp/out"
RUN_DIR="${ROOT}/fyp/run"
CONFIG_TEMPLATE="${CONFIG_TEMPLATE:-${ROOT}/fyp/config/lighttpd.conf}"
RUNTIME_CONFIG="${RUN_DIR}/lighttpd.conf"

TLS_DIR="${RUN_DIR}/tls"
ECH_DIR="${RUN_DIR}/ech"
LOG_DIR="${RUN_DIR}/logs"

BORINGSSL_INSTALL="${OUT_DIR}/boringssl/install"
LIGHTTPD_INSTALL="${OUT_DIR}/lighttpd/install"

die() {
  echo "ERROR: $*" >&2
  exit 1
}

if [[ ! -f "${CONFIG_TEMPLATE}" ]]; then
  die "Missing config template: ${CONFIG_TEMPLATE}"
fi

mkdir -p "${TLS_DIR}" "${ECH_DIR}" "${LOG_DIR}"
cp "${CONFIG_TEMPLATE}" "${RUNTIME_CONFIG}"

# stat_cache requires absolute filesystem paths; relative document-root can
# trigger internal errors (HTTP 500) during path checks.
sed -i "s|^server\\.document-root[[:space:]]*=.*$|server.document-root = \"${ROOT}/fyp/www\"|" "${RUNTIME_CONFIG}"

# Locate lighttpd binary
LIGHTTPD_BIN=""
if [[ -x "${LIGHTTPD_INSTALL}/sbin/lighttpd" ]]; then
  LIGHTTPD_BIN="${LIGHTTPD_INSTALL}/sbin/lighttpd"
elif [[ -x "${LIGHTTPD_INSTALL}/bin/lighttpd" ]]; then
  LIGHTTPD_BIN="${LIGHTTPD_INSTALL}/bin/lighttpd"
elif [[ -x "${OUT_DIR}/lighttpd/build/src/lighttpd" ]]; then
  LIGHTTPD_BIN="${OUT_DIR}/lighttpd/build/src/lighttpd"
fi

if [[ -z "${LIGHTTPD_BIN}" ]]; then
  die "lighttpd binary not found. Run fyp/scripts/build_lighttpd.sh"
fi

# Locate module dir (mod_openssl.so)
MODULE_DIR=""
if [[ -f "${LIGHTTPD_INSTALL}/lib/mod_openssl.so" ]]; then
  MODULE_DIR="${LIGHTTPD_INSTALL}/lib"
elif [[ -f "${LIGHTTPD_INSTALL}/lib/lighttpd/mod_openssl.so" ]]; then
  MODULE_DIR="${LIGHTTPD_INSTALL}/lib/lighttpd"
elif [[ -f "${OUT_DIR}/lighttpd/build/src/.libs/mod_openssl.so" ]]; then
  MODULE_DIR="${OUT_DIR}/lighttpd/build/src/.libs"
fi

# Locate bssl tool for ECH generation
BSSL_BIN=""
if [[ -x "${BORINGSSL_INSTALL}/bin/bssl" ]]; then
  BSSL_BIN="${BORINGSSL_INSTALL}/bin/bssl"
elif [[ -x "${OUT_DIR}/boringssl/build/tool/bssl" ]]; then
  BSSL_BIN="${OUT_DIR}/boringssl/build/tool/bssl"
elif command -v bssl >/dev/null 2>&1; then
  BSSL_BIN="$(command -v bssl)"
fi

if [[ -z "${BSSL_BIN}" ]]; then
  die "bssl tool not found. Run fyp/scripts/build_boringssl.sh"
fi

if ! command -v openssl >/dev/null 2>&1; then
  die "openssl not found (needed for self-signed cert and base64)."
fi

# Generate TLS cert if missing
TLS_CERT="${TLS_DIR}/server.crt"
TLS_KEY="${TLS_DIR}/server.key"
if [[ ! -f "${TLS_CERT}" || ! -f "${TLS_KEY}" ]]; then
  echo "[run_lighttpd] Generating self-signed TLS cert..."
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TLS_KEY}" \
    -out "${TLS_CERT}" \
    -days 1 \
    -subj "/CN=example.com" \
    -addext "subjectAltName=DNS:example.com,DNS:localhost,IP:127.0.0.1"
fi

# Generate ECH material if missing
ECH_CONFIG="${ECH_DIR}/ech_config.bin"
ECH_CONFIG_LIST="${ECH_DIR}/ech_config_list.bin"
ECH_PRIV="${ECH_DIR}/ech_private_key.bin"
ECH_PEM="${ECH_DIR}/example.com.ech"

if [[ ! -f "${ECH_PEM}" || ! -f "${ECH_CONFIG_LIST}" ]]; then
  echo "[run_lighttpd] Generating ECH keys and config..."
  "${BSSL_BIN}" generate-ech \
    -out-ech-config-list "${ECH_CONFIG_LIST}" \
    -out-ech-config "${ECH_CONFIG}" \
    -out-private-key "${ECH_PRIV}" \
    -public-name "example.com" \
    -config-id 1

  PRIV_LEN=$(wc -c < "${ECH_PRIV}" | tr -d ' ')
  if [[ "${PRIV_LEN}" -ne 32 ]]; then
    die "Unexpected HPKE private key length: ${PRIV_LEN} bytes (expected 32 for X25519)"
  fi
  ECH_LEN=$(wc -c < "${ECH_CONFIG}" | tr -d ' ')
  if [[ "${ECH_LEN}" -lt 4 ]]; then
    die "ECH config too small: ${ECH_LEN} bytes"
  fi
  ECH_PREFIX=$(xxd -p -l 2 "${ECH_CONFIG}")
  if [[ "${ECH_PREFIX}" != "fe0d" ]]; then
    echo "[run_lighttpd] Warning: ECH config does not start with 0xfe0d (got ${ECH_PREFIX})" >&2
  fi

  # BoringSSL's bssl generate-ech outputs raw X25519 private key bytes.
  # Lighttpd accepts raw HPKE private key bytes base64-encoded in PRIVATE KEY.
  PRIV_B64=$(openssl base64 -A -in "${ECH_PRIV}" | fold -w 64)
  CFG_B64=$(openssl base64 -A -in "${ECH_CONFIG}" | fold -w 64)

  cat > "${ECH_PEM}" <<PEM
-----BEGIN PRIVATE KEY-----
${PRIV_B64}
-----END PRIVATE KEY-----
-----BEGIN ECHCONFIG-----
${CFG_B64}
-----END ECHCONFIG-----
PEM
fi

# Validate ECH PEM structure
if [[ ! -s "${ECH_PEM}" ]]; then
  die "ECH PEM file is empty: ${ECH_PEM}"
fi
if ! grep -q "BEGIN PRIVATE KEY" "${ECH_PEM}" || ! grep -q "BEGIN ECHCONFIG" "${ECH_PEM}"; then
  die "ECH PEM missing expected markers (PRIVATE KEY / ECHCONFIG): ${ECH_PEM}"
fi

# Ensure BoringSSL shared libs are visible at runtime
if [[ -d "${BORINGSSL_INSTALL}/lib" ]]; then
  export LD_LIBRARY_PATH="${BORINGSSL_INSTALL}/lib:${LD_LIBRARY_PATH:-}"
fi

LOG_FILE="${LOG_DIR}/lighttpd.log"

CMD=("${LIGHTTPD_BIN}" -D -f "${RUNTIME_CONFIG}")
if [[ -n "${MODULE_DIR}" ]]; then
  CMD+=( -m "${MODULE_DIR}" )
fi

cd "${ROOT}"

echo "[run_lighttpd] Command: ${CMD[*]}"
echo "[run_lighttpd] Config: ${RUNTIME_CONFIG}"
echo "[run_lighttpd] Module dir: ${MODULE_DIR:-<not set>}"
echo "[run_lighttpd] LD_LIBRARY_PATH: ${LD_LIBRARY_PATH:-<empty>}"
echo "[run_lighttpd] ECH keydir: ${ECH_DIR}"
if ls "${ECH_DIR}"/*.ech >/dev/null 2>&1; then
  echo "[run_lighttpd] ECH keys:"
  ls -1 "${ECH_DIR}"/*.ech
else
  echo "[run_lighttpd] ECH keys: <none>"
fi
echo "[run_lighttpd] Logs: ${LOG_FILE}"

# Config test (best effort)
echo "[run_lighttpd] Testing config..."
if [[ -n "${MODULE_DIR}" ]]; then
  if ! "${LIGHTTPD_BIN}" -t -f "${RUNTIME_CONFIG}" -m "${MODULE_DIR}"; then
    die "lighttpd config test failed"
  fi
else
  if ! "${LIGHTTPD_BIN}" -t -f "${RUNTIME_CONFIG}"; then
    die "lighttpd config test failed"
  fi
fi

echo "[run_lighttpd] Starting server (foreground)..."
"${CMD[@]}" 2>&1 | tee -a "${LOG_FILE}"
