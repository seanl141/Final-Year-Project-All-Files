# FYP: ECH‑Enabled Lighttpd with BoringSSL

This directory provides a reproducible, portable setup to build Lighttpd against BoringSSL and run an ECH‑enabled TLS test server. **Upstream `lighttpd/` and `boringssl/` are unmodified**; integration is via build scripts and linking `mod_openssl` against BoringSSL’s `libssl`/`libcrypto`.

## Prerequisites

- `bash`, `cmake`, `make` or `ninja`
- `gcc` or `clang`
- `perl`, `python3`
- `openssl` (for self‑signed cert generation)
- `curl` (for TLS smoke test)

## Quickstart

```
./fyp/scripts/demo.sh
```

This runs the full build + run + test flow and writes logs/results under `fyp/run/`.

## Build

```
./fyp/scripts/build_boringssl.sh
./fyp/scripts/build_lighttpd.sh
```

Build outputs go to:

- `fyp/out/boringssl/install`
- `fyp/out/lighttpd/install`

### Build Notes (Out‑of‑Tree vs In‑Tree)

`build_lighttpd.sh` attempts an out‑of‑tree (VPATH) build first. If the configure step fails, it falls back to an **in‑tree build inside a copied source tree** under `fyp/out/lighttpd/in-tree/lighttpd-src`. This ensures no build artifacts are written into the upstream `lighttpd/` directory.

## Run

```
./fyp/scripts/run_lighttpd.sh
```

Runtime artifacts (certs, ECH keys, logs) are created under `fyp/run/` and are gitignored.

## Test

```
./fyp/scripts/test_tls.sh
./fyp/scripts/test_ech.sh
```

`test_ech.sh` writes a machine‑readable result file to `fyp/run/results.json`.

## Configuration Notes

The Lighttpd ECH directives used are:

- `ssl.ech-opts` — specifies the ECH key directory and options
- `ssl.ech-public-name` — placed inside a `$HTTP["host"]` condition for ECH‑only hosts

Note: `ssl.ech-opts` → `public-names` must be a **key array** (e.g. `( "example.com" => "" )`), not a value list.

See `fyp/config/lighttpd.conf` for a minimal working example. The config uses relative paths; `run_lighttpd.sh` runs from repo root so those paths resolve correctly.

### How ECH keys are produced

`run_lighttpd.sh` uses the BoringSSL tool `bssl generate-ech` to create:

- `ech_config_list.bin` (serialized ECHConfigList)
- `ech_config.bin` (serialized ECHConfig)
- `ech_private_key.bin` (raw HPKE private key)

It then wraps the **raw HPKE private key bytes** and the `ECHConfig` into a single PEM file:

```
-----BEGIN PRIVATE KEY-----
(base64 of raw HPKE private key)
-----END PRIVATE KEY-----
-----BEGIN ECHCONFIG-----
(base64 of ECHConfig)
-----END ECHCONFIG-----
```

Lighttpd accepts this format (raw HPKE private key bytes) and loads `*.ech` files from the `keydir` via `SSL_CTX_set1_ech_keys`.

### Verifying ECH

Use `./fyp/scripts/test_ech.sh` to run a BoringSSL client and check for `Encrypted ClientHello: yes` in `fyp/run/logs/bssl_client.log`.

## Limitations

- BoringSSL ECH is experimental.
- Browsers require DNS HTTPS/SVCB records to discover ECH in real deployments.
- Self‑signed certificates are used in this test setup; browsers will warn.
