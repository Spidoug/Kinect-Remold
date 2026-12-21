# Exercise the actual preflight functions with isolated dependency probes.
$ErrorActionPreference='Stop'
$Root=Split-Path $PSScriptRoot
$source=Join-Path $Root 'drivers/modules/kinect-one-remold/windows/source/Build.ps1'
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$null)
$functions=$ast.FindAll({param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -in 'Ensure-NativeToolchain','Test-NativeToolchain'
},$true)
if($functions.Count -ne 2){throw 'Missing preflight functions'}
foreach($fn in $functions){. ([scriptblock]::Create($fn.Extent.Text))}
$setupPath=Join-Path $Root 'drivers/modules/kinect-xbox-360-remold/windows/source/build/Ensure-Toolchain.ps1'
if(!(Test-Path -LiteralPath $setupPath)){throw 'Missing setup script'}
function powershell.exe {
    if($args[-1] -ne $setupPath){throw 'Unexpected setup path'}
    $script:calls++
    $script:LASTEXITCODE=$script:code
    $script:ready=$script:after
}
function Test-NativeToolchain {return $script:ready}
function Test-Scenario($name,$initial,$installed,$result,$count,$errorPattern){
    $script:calls=0
    $script:ready=$initial
    $script:after=$installed
    $script:code=$result
    $message=''
    try{Ensure-NativeToolchain}catch{$message=$_.Exception.Message}
    if($script:calls -ne $count -or $message -notmatch $errorPattern){throw "$name failed ($message)"}
    Write-Host "PASS $name"
}
Test-Scenario 'already installed' $true $true 0 0 '^$'
Test-Scenario 'fresh install' $false $true 0 1 '^$'
Test-Scenario 'setup failure' $false $false 17 1 'exit 17'
Test-Scenario 'incomplete install' $false $false 0 1 'not detected'
$Root=$PSScriptRoot
Test-Scenario 'missing bootstrap' $false $false 0 0 'Missing Windows toolchain setup'

# Load only the control functions. No install commands or UAC dialogs are run.
$ast=[Management.Automation.Language.Parser]::ParseFile($setupPath,[ref]$null,[ref]$null)
$handlers=$ast.FindAll({param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -in 'Get-SetupResult','Start-ToolchainSetup'
},$true)
if($handlers.Count -ne 2){throw 'Missing elevation handlers'}
foreach($fn in $handlers){. ([scriptblock]::Create($fn.Extent.Text))}
foreach($case in @(@(0,0),@(1223,1223),@(1602,1223),@(-2147023294,1223),@(3010,3010),@(1641,3010),@(-1978286075,-1978286075))){
    if((Get-SetupResult $case[0]) -ne $case[1]){throw "Incorrect installer status $($case[0])"}
    Write-Host "PASS installer status $($case[0])"
}
function Start-Process {
    param($FilePath,$ArgumentList,$Verb,[switch]$Wait,[switch]$PassThru)
    if($Verb -ne 'RunAs' -or !$Wait -or !$PassThru -or $ArgumentList -notlike '*"C:\Build Test\setup.ps1" -ElevatedSetup'){
        throw 'Invalid elevation request'
    }
    if($script:deny){throw [ComponentModel.Win32Exception]::new(1223)}
    return [pscustomobject]@{ExitCode=0}
}
$script:deny=$true
if((Start-ToolchainSetup 'C:\Build Test\setup.ps1') -ne 1223){throw 'Missing cancellation status'}
Write-Host 'PASS elevation declined'
$script:deny=$false
if((Start-ToolchainSetup 'C:\Build Test\setup.ps1') -ne 0){throw 'Incorrect success status'}
Write-Host 'PASS elevation approved'

# Exercise the portable package layout without relying on the inherited PATH.
& {
    . (Join-Path (Split-Path $PSScriptRoot) 'scripts/windows/Build-Tools.ps1')
    $packageRoot=Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
    $package=Get-ChildItem -LiteralPath $packageRoot -Directory -Filter 'Kitware.CMake_*' -ErrorAction SilentlyContinue
    if(!$package){
        Write-Host 'SKIP portable CMake (no user package)'
        return
    }
    function Get-ApplicationPath { return $null }
    function Install-BuildPackage { throw 'Attempted to reinstall an existing CMake' }
    $found=Ensure-CMake
    if(!$found -or !(Test-Path -LiteralPath $found -PathType Leaf)){throw 'CMake discovery failed'}
    Write-Host "PASS CMake without PATH: $found"
}
