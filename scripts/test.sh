#!/usr/bin/env sh
# Lint, unit tests, then the end-to-end smoke test against the built plugin.
set -e
cd "$(dirname "$0")/.."
mkdir -p build
selene src tests
lune run tests/run
rojo build default.project.json -o build/SecretCoUGCSetup.rbxm
lune run tests/smoke
