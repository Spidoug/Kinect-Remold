[CmdletBinding()]
param([switch]$ElevatedSetup)
$ErrorActionPreference='Stop'

$Toolchain=Join-Path $PSScriptRoot 'Toolchain.ps1'
$OfficialConfig=Join-Path $PSScriptRoot 'wdk-vscommunity.dsc.yaml'
$VsConfig=Join-Path $PSScriptRoot 'wdk-desktop.vsconfig'

function Test-Toolchain {
    try {
        $null=& $Toolchain
        return $true
    } catch {
        Write-Host ("Windows native toolchain not ready: {0}" -f $_.Exception.Message) -ForegroundColor Yellow
        return $false
    }
}

. (Join-Path $PSScriptRoot '..\..\..\..\..\..\scripts\windows\Build-Tools.ps1')

function Test-Administrator {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Start-ToolchainSetup([string]$ScriptPath) {
    Write-Host '[toolchain] Approve the Windows administrator prompt to install Visual C++ and Windows driver tools.' -ForegroundColor Yellow
    $arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "{0}" -ElevatedSetup' -f $ScriptPath
    try {
        $child = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -Verb RunAs -Wait -PassThru
        return $child.ExitCode
    } catch {
        $errorDetail = $_.Exception.GetBaseException()
        if ($errorDetail -is [ComponentModel.Win32Exception] -and $errorDetail.NativeErrorCode -eq 1223) {
            return 1223
        }
        throw
    }
}

function Get-SetupResult([int]$Code) {
    # Some installers report HRESULT_FROM_WIN32 instead of the raw MSI status.
    if (($Code -band 0xffff0000) -eq 0x80070000) { $Code = $Code -band 0xffff }
    switch ($Code) {
        0 { return 0 }
        1223 { return 1223 }
        1602 { return 1223 }
        1641 { return 3010 }
        3010 { return 3010 }
        default { return $Code }
    }
}

function Stop-Setup([int]$Code) {
    switch ($Code) {
        1223 { Write-Host 'Installation cancelled. Run setup.cmd again and approve the Windows prompt to continue.' -ForegroundColor Yellow }
        3010 { Write-Host 'Restart Windows, then run setup.cmd again to complete setup.' -ForegroundColor Yellow }
        default { Write-Host "Native setup failed (exit $Code). Check Visual Studio C++ components and Windows SDK/WDK installation." -ForegroundColor Red }
    }
    exit $Code
}

function Get-VisualStudioInstance {
    $vswhere=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if(!(Test-Path -LiteralPath $vswhere -PathType Leaf)){return $null}
    $path=& $vswhere -latest -products * -property installationPath 2>$null | Select-Object -First 1
    if([string]::IsNullOrWhiteSpace([string]$path)){return $null}
    return ([string]$path).Trim()
}

function Invoke-VisualStudioConfigRepair {
    if(!(Test-Path -LiteralPath $VsConfig -PathType Leaf)){return $false}
    $installPath=Get-VisualStudioInstance
    if([string]::IsNullOrWhiteSpace($installPath)){return $false}

    $setup=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'
    if(!(Test-Path -LiteralPath $setup -PathType Leaf)){return $false}

    Write-Host ''
    Write-Host '[toolchain] Existing Visual Studio detected; importing the official WDK desktop component set...' -ForegroundColor Cyan
    $argumentLine='modify --installPath "{0}" --config "{1}" --passive --norestart' -f $installPath,$VsConfig
    $process=Start-Process -FilePath $setup -ArgumentList $argumentLine -Wait -PassThru
    $code=Get-SetupResult $process.ExitCode
    if($code -ne 0){Stop-Setup $code}
    return $true
}

if(Test-Toolchain){
    Write-Host 'Visual Studio C++ / Windows SDK / WDK toolchain: READY' -ForegroundColor Green
    exit 0
}

if(-not (Test-Administrator)){
    if($ElevatedSetup){throw 'Windows did not grant administrator privileges to the setup process.'}
    $code=Get-SetupResult (Start-ToolchainSetup $PSCommandPath)
    if($code -ne 0){Stop-Setup $code}
    if(-not (Test-Toolchain)){throw 'Setup finished but the compiler or driver kit is still unavailable.'}
    exit 0
}

$script:WinGet=Get-WinGetPath
if([string]::IsNullOrWhiteSpace($script:WinGet)){
    throw 'WinGet was not found. Windows 11 normally provides it through Microsoft App Installer. Install/update App Installer from Microsoft Store and run setup.cmd --rebuild again.'
}

if(!(Test-Path -LiteralPath $OfficialConfig -PathType Leaf)){
    throw "Official WDK WinGet configuration is missing: $OfficialConfig"
}
if(!(Test-Path -LiteralPath $VsConfig -PathType Leaf)){
    throw "Official Visual Studio component configuration is missing: $VsConfig"
}

$wingetVersion=& $script:WinGet --version 2>$null | Select-Object -First 1
Write-Host ("WinGet: {0}" -f $wingetVersion) -ForegroundColor DarkGray
Write-Host '[toolchain] Applying Microsoft WDK configuration with administrator privileges.'
$cancelled=$false
& $script:WinGet configure -f $OfficialConfig --accept-configuration-agreements --disable-interactivity |
    ForEach-Object {
        Write-Host $_
        if($_ -match 'InstallerErrorCode[^0-9]+(2147944002|2147943623|1602|1223)\b'){$cancelled=$true}
    }
$code=Get-SetupResult $LASTEXITCODE
if($cancelled){Stop-Setup 1223}
if($code -in 1223,3010){Stop-Setup $code}
if($code -ne 0){
    Write-Warning "WinGet reported $code. Checking whether all required native tools are usable."
    if(Test-Toolchain){exit 0}
    Stop-Setup $code
}

Start-Sleep -Seconds 2
if(Test-Toolchain){
    Write-Host 'Visual Studio C++ / Windows SDK / WDK toolchain: READY' -ForegroundColor Green
    exit 0
}

# If an existing Visual Studio installation is missing WDK/C++ components,
# import the same official .vsconfig directly into that instance.
[void](Invoke-VisualStudioConfigRepair)
Start-Sleep -Seconds 2
if(Test-Toolchain){
    Write-Host 'Visual Studio C++ / Windows SDK / WDK toolchain: READY' -ForegroundColor Green
    exit 0
}

throw ('Automatic Microsoft toolchain bootstrap did not produce a usable MSBuild/SDK/WDK environment. ' +
       'See the WinGet/Visual Studio output above. If Windows requested a restart, restart once and run setup.cmd --rebuild again; all successfully installed components will be reused.')
