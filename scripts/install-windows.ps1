# Copies the built plugin into Roblox Studio's local plugins folder.
# Run from the repo folder:  powershell -ExecutionPolicy Bypass -File scripts\install-windows.ps1
$src = Join-Path $PSScriptRoot "..\build\SecretCoUGCSetup.rbxmx"
$dest = Join-Path $env:LOCALAPPDATA "Roblox\Plugins"
New-Item -ItemType Directory -Force -Path $dest | Out-Null
Copy-Item -Force $src $dest
Write-Host "Installed to $dest\SecretCoUGCSetup.rbxmx - restart Roblox Studio."
