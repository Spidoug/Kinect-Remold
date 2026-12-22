# Isolated fixtures only. Never run a real driver installer from this test.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. "$root\scripts\windows\Install-Desktop.ps1"
$temp=Join-Path ([IO.Path]::GetTempPath()) ('kr-'+[guid]::NewGuid().ToString('N').Substring(0,10))
$source=Join-Path $temp 'build image'
$parent=Join-Path $temp 'PF'
$studio='applications\SynKinectStudio'
$first='drivers\kinect-xbox-360-remold\system\Install.ps1'
$second='drivers\kinect-one-remold\Install.ps1'
function Get-Service {}
function Get-WindowsDriver([switch]$Online,[switch]$All){
    if($script:residual){[pscustomobject]@{OriginalFileName='KinectOneRemoldWinUSB.inf';Driver='oem1.inf'}}
}
function Write-Fixture($path,$value){
    $file=Join-Path $source $path
    [void][IO.Directory]::CreateDirectory((Split-Path $file))
    Set-Content -LiteralPath $file -Value $value
}
try{
    foreach($item in 'SynKinectStudio.exe','app\SynKinectStudio.jar','runtime\bin\javaw.exe'){
        Write-Fixture "$studio\$item" 'original'
    }
    $uninstaller='drivers\kinect-xbox-360-remold\system\Uninstall.ps1'
    Write-Fixture 'drivers\kinect-xbox-360-remold\system\Product.psd1' '@{Services=@{};DriverPackages=@()}'
    Write-Fixture $uninstaller 'param([switch]$NoBanner) if(!$NoBanner){throw "interactive"}; [Environment]::ExitCode=1'
    Write-Fixture $first 'param([switch]$Simple) if(!$Simple){throw "interactive"}; Add-Content "$PSScriptRoot\events" first'
    Write-Fixture $second 'param($Action,[switch]$NoBanner,[switch]$NoPause) if($Action -ne "Install" -or !$NoPause){throw "wrong arguments"}; Add-Content "$PSScriptRoot\events" second'
    Write-Fixture "$studio\UserData\surveillance\recordings\private.avi" "private"
    Install-StudioImage $source $parent
    if(Test-Path "$parent\Desktop\$studio\UserData"){throw 'Portable user data was deployed'}
    $existing=Join-Path $parent 'UserData\fixture\surveillance\recordings\event.avi'
    [void][IO.Directory]::CreateDirectory((Split-Path $existing))
    Set-Content -LiteralPath $existing -Value 'preserve'

    $target=Join-Path $parent 'Desktop'
    $SessionId=[guid]::NewGuid().ToString('N')
    $steps=Join-Path $parent 'Setup.steps'
    Invoke-DriverBundles "$target\drivers"
    foreach($file in $first,$second){
        if(!(Test-Path -LiteralPath (Join-Path (Split-Path "$target\$file") 'events'))){throw 'Missing driver invocation'}
    }
    $events=Get-Content -LiteralPath $steps
    if(($events -join ',') -ne "$SessionId x360 Working,$SessionId x360 Done,$SessionId one Working,$SessionId one Done"){throw 'Unexpected driver progress'}
    Write-Host 'PASS fresh install, both driver invocations and progress'
    if(!(Test-Path -LiteralPath "$target\$studio\modules" -PathType Container)){throw 'Missing default modules directory'}
    Set-Content "$target\$studio\modules\external.jar" 'external'
    Write-Fixture "$studio\SynKinectStudio.exe" 'upgrade'
    Remove-Item -LiteralPath "$source\$second"
    try{Install-StudioImage $source $parent; throw 'Missing file accepted'}
    catch{if($_.Exception.Message -notlike 'Missing installed file:*'){throw}}
    if((Get-Content "$target\$studio\SynKinectStudio.exe") -ne 'original'){throw 'Old application lost'}
    Write-Host 'PASS failed staging preserves the application'
    Write-Fixture $first 'param([switch]$Simple) [Environment]::ExitCode=1'
    Write-Fixture $second 'param($Action,[switch]$NoBanner,[switch]$NoPause) Set-Content "$PSScriptRoot\events" retried'
    Install-StudioImage $source $parent
    if((Get-Content "$target\$studio\SynKinectStudio.exe") -ne 'upgrade'){throw 'Upgrade missing'}
    try{Invoke-DriverBundles "$target\drivers"; throw 'False success'}
    catch{if($_.Exception.Message -ne 'Driver Install incomplete: kinect-xbox-360-remold'){throw}}
    if((Get-Content "$target\drivers\kinect-one-remold\events") -ne 'retried'){throw 'Second installer skipped'}
    if((Get-Content "$target\$studio\modules\external.jar") -ne 'external'){throw 'Lost module'}
    if((Get-Content -LiteralPath $existing) -ne 'preserve'){throw 'Recordings lost on update'}
    Write-Host 'PASS upgrade, module preservation and partial driver failure'
    $link=Join-Path $parent 'Studio.lnk'
    Set-Content $link 'shortcut'
    Set-Content "$target\$second" 'param($Action,[switch]$NoBanner,[switch]$NoPause) if(!$NoPause){throw "interactive"}; Set-Content "$PSScriptRoot\events" $Action'
    try{Remove-StudioImage $parent $source $link; throw 'False success'}
    catch{if($_.Exception.Message -ne 'Driver Uninstall incomplete: kinect-xbox-360-remold'){throw}}
    if(!(Test-Path $link) -or (Get-Content "$target\drivers\kinect-one-remold\events") -ne 'Uninstall'){throw 'Incomplete removal mishandled'}
    Set-Content "$target\$uninstaller" 'param([switch]$NoBanner) if(!$NoBanner){throw "interactive"}'
    $script:residual=$true
    try{Remove-StudioImage $parent $source $link; throw 'Residual driver accepted'}
    catch{if($_.Exception.Message -notlike 'Driver packages remain:*'){throw}}
    $script:residual=$false
    Remove-StudioImage $parent $source $link
    if((Test-Path $link) -or (Test-Path $target)){throw 'Cleanup failed'}
    if(!(Get-ChildItem $parent -Recurse -Filter external.jar)){throw 'Extra module not saved'}
    Install-StudioImage $source $parent
    if(!(Test-Path "$target\$studio\SynKinectStudio.exe")){throw 'Reinstallation failed'}
    if(!(Select-String -LiteralPath $steps -SimpleMatch "$SessionId x360 Failed")){throw 'Missing failure progress'}
    Write-Host 'PASS partial uninstall, retry, shortcut cleanup, extra file backup and reinstall'
}finally{
    if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Recurse -Force}
}
