[CmdletBinding()]
param([switch]$DriversOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $PSScriptRoot 'Build-Tools.ps1')

# Do not depend on the order of the driver directories.
$native = Join-Path $root 'drivers\modules\kinect-xbox-360-remold\windows\source\build\Ensure-Toolchain.ps1'
if (-not (Test-Path -LiteralPath $native -PathType Leaf)) {
    throw "Missing driver toolchain setup: $native"
}
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $native
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$cmake = Ensure-CMake
Write-Host "[toolchain] CMake: $cmake"
if ($DriversOnly) { return }

# Native ONNX Runtime needs the desktop x64 C++ redistributable.
$runtime = Join-Path $env:SystemRoot 'System32\msvcp140_1.dll'
if (-not (Test-Path -LiteralPath $runtime -PathType Leaf)) {
    Install-BuildPackage 'Microsoft.VCRedist.2015+.x64'
    if (-not (Test-Path -LiteralPath $runtime -PathType Leaf)) {
        throw 'The x64 Visual C++ runtime is still unavailable. Restart Windows if requested.'
    }
}
$studio = Join-Path $PSScriptRoot 'Build-Studio.ps1'
Invoke-Native powershell.exe '-NoProfile' '-ExecutionPolicy' 'Bypass' '-File' $studio '-PrepareOnly'
Write-Host '[toolchain] Driver and Studio prerequisites ready.' -ForegroundColor Green
