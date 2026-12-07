#!/usr/bin/env sh
# Build the plugin files into build/
set -e
cd "$(dirname "$0")/.."
mkdir -p build
rojo build default.project.json -o build/SecretCoUGCSetup.rbxmx
rojo build default.project.json -o build/SecretCoUGCSetup.rbxm
echo "Built build/SecretCoUGCSetup.rbxmx and .rbxm"
