#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${ROOT_DIR}/build"
mkdir -p "${OUT_DIR}"

echo "Building QuickRate-x86_64.AppImage via Docker (linux/amd64)..."
DOCKER_BUILDKIT=1 docker build \
  --platform linux/amd64 \
  --file "${ROOT_DIR}/crates/quickrate-linux/packaging/Dockerfile" \
  --target export \
  --output "type=local,dest=${OUT_DIR}" \
  "${ROOT_DIR}"

chmod +x "${OUT_DIR}/QuickRate-x86_64.AppImage"
echo "Built ${OUT_DIR}/QuickRate-x86_64.AppImage"
