# Test the production resolver without accessing the network.
$ErrorActionPreference='Stop'
$source=Join-Path (Split-Path $PSScriptRoot) 'scripts/windows/Build-Studio.ps1'
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$null)
foreach($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){
    . ([scriptblock]::Create($fn.Extent.Text))
}
$base=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$RepoRoot=Split-Path $PSScriptRoot
$settings=ConvertFrom-StringData (Get-Content (Join-Path $RepoRoot 'config/build.env') -Raw)
function Invoke-WebRequest { throw 'Unexpected network access' }
try {
    foreach($jar in Get-ChildItem (Join-Path $RepoRoot 'third_party/jogamp') -Filter '*.jar'){
        $library=if($jar.Name.StartsWith('jogl')){'JOGL'}else{'GLUEGEN'}
        $platform=if($jar.Name -match '-natives-(windows|linux)-'){'_'+$Matches[1]+'_NATIVE'}else{''}
        $dep=@{Name=$jar.Name;Sha256=$settings["REMOLD_$library$($platform)_SHA256"];Targets=@($base)}
        Stage-Dependency $dep
        if((File-Sha256 (Join-Path $base $jar.Name)) -ne $dep.Sha256){throw 'Incorrect library staged'}
    }
    if(@(Get-ChildItem $base -Filter '*.jar').Count -ne 6){throw 'Expected six JogAmp libraries'}
    $PrepareOnly=$true
    $dep.Targets=@((Join-Path $base 'preflight'))
    Stage-Dependency $dep
    if(Test-Path -LiteralPath $dep.Targets[0]){throw 'Preflight published application files'}
    $PrepareOnly=$false
    $dep.Sha256='0'*64
    foreach($name in @($jar.Name,'missing.jar')){
        $dep.Name=$name
        try { Stage-Dependency $dep; throw 'Invalid library accepted' }
        catch { if($_.Exception.Message -notlike 'Missing or corrupt bundled library*'){throw} }
    }
    Write-Host 'PASS: six bundled libraries, preflight isolation, missing and invalid inputs'
} finally {
    if(Test-Path -LiteralPath $base){Remove-Item -LiteralPath $base -Force -Recurse}
}
