# Final Year Project  
## Implementing and Evaluating Encrypted ClientHello (ECH) in Lighttpd

This repository contains the implementation, testing framework, and evaluation artefacts for a Final Year Project investigating **Encrypted ClientHello (ECH)** within the **Lighttpd web server**.

The project focuses on enabling ECH support using **BoringSSL**, and developing a **reproducible test harness** to evaluate protocol behaviour, correctness, and privacy guarantees.

---

## 📌 Overview

Transport Layer Security (TLS) encrypts application data but leaves certain metadata exposed, including the **Server Name Indication (SNI)**. This allows third parties to infer which websites users are accessing.

**Encrypted ClientHello (ECH)** is a proposed TLS extension that encrypts this metadata.

This project:
- Integrates ECH into Lighttpd using BoringSSL
- Implements a dual-layer testing framework
- Evaluates ECH behaviour under multiple configurations
- Provides a reproducible environment for experimentation

---

## 🏗️ Architecture

The system consists of two main layers:

### 1. Server Layer
- **Lighttpd** with ECH-aware TLS handling (`mod_openssl`)
- Linked against **BoringSSL** for ECH support
- Handles:
  - ECH key loading
  - TLS handshake processing
  - ECH-based virtual host routing

### 2. Testing Layer
Two complementary test environments:

#### 🔹 Standalone Harness (`fyp/`)
- Script-based experimentation framework
- Generates TLS and ECH material
- Runs controlled experiments
- Outputs structured **JSON results**

#### 🔹 Native Lighttpd Test Suite (`lighttpd/tests/`)
- Integrated into Lighttpd’s TAP-based testing system
- Uses Perl harness (`LightyTest.pm`)
- Validates protocol-level behaviour and routing logic

---

## 📂 Repository Structure
fyp/
├── config/ # Lighttpd runtime configuration
├── scripts/ # Build, run, and test automation
├── www/ # Test web content
├── README.md # Harness documentation

lighttpd/
├── src/ # Modified server code (mod_openssl.c)
├── tests/ # ECH test cases (.t files)

boringssl/ # TLS library with ECH support


---

## ⚙️ Key Features

- ECH-enabled TLS handshake using BoringSSL
- Automated test harness with:
  - Curl-based TLS validation
  - `bssl` ECH handshake verification
- Behavioural testing of:
  - ECH acceptance
  - Fallback to standard TLS
  - Rejection scenarios
  - Hidden vs public virtual host routing
- Full test matrix execution across:
  - ECH enabled/disabled
  - Client ECH usage
  - HTTP/1.1 and HTTP/2

---

## 🚀 Getting Started

### 1. Build Dependencies
./fyp/scripts/build_boringssl.sh
./fyp/scripts/build_lighttpd.sh

### 2. Run The Server
./fyp/scripts/run_lighttpd.sh

### 3. Running tests
### tls
./fyp/scripts/test_tls.sh
### ech
./fyp/scripts/test_ech.sh
### compare ech vs non ech
./fyp/scripts/compare_server_ech.sh

### full test matrix
./fyp/scripts/run_matrix.sh

### native lighttdp test matrix
cd lighttpd/tests
./prepare.sh
./mod-openssl-ech.t
./mod-openssl-ech-extra.t
