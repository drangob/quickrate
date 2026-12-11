#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="${1:-debug}"
TARGET="${2:-}"

cd "${ROOT_DIR}"

CARGO_ARGS=(-p quickrate-core)
if [[ "${PROFILE}" == "release" ]]; then
  CARGO_ARGS+=(--release)
fi
if [[ -n "${TARGET}" ]]; then
  CARGO_ARGS+=(--target "${TARGET}")
  LIB_DIR="${ROOT_DIR}/target/${TARGET}/${PROFILE}"
else
  LIB_DIR="${ROOT_DIR}/target/${PROFILE}"
fi

cargo build "${CARGO_ARGS[@]}"

GEN_DIR="${ROOT_DIR}/macos/Sources/QuickRateCore/Generated"
FFI_DIR="${ROOT_DIR}/macos/Sources/QuickRateCoreFFI"
MAC_LIB_DIR="${ROOT_DIR}/macos/Lib"

rm -rf "${GEN_DIR}" "${FFI_DIR}" "${MAC_LIB_DIR}"
mkdir -p "${GEN_DIR}" "${FFI_DIR}/include" "${MAC_LIB_DIR}"

cargo run -p quickrate-core --features bindgen-cli --bin uniffi-bindgen -- \
  generate \
  --library "${LIB_DIR}/libquickrate_core.dylib" \
  --language swift \
  --out-dir "${GEN_DIR}"

mv "${GEN_DIR}/quickrate_coreFFI.h" "${FFI_DIR}/include/quickrate_coreFFI.h"
mv "${GEN_DIR}/quickrate_coreFFI.modulemap" "${FFI_DIR}/include/module.modulemap"
echo "/* SwiftPM C target placeholder */" > "${FFI_DIR}/shim.c"

cp "${LIB_DIR}/libquickrate_core.a" "${MAC_LIB_DIR}/libquickrate_core.a"
echo "Generated UniFFI Swift bindings and static library (${PROFILE})"
