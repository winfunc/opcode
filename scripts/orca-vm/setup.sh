#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
bun install --frozen-lockfile
bun run build
cargo fetch --locked --manifest-path src-tauri/Cargo.toml
