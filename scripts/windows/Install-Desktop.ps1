[CmdletBinding()]
param([switch]$Uninstall,[ValidatePattern('^[a-f0-9]{32}$')][string]$SessionId)

$ErrorActionPreference='Stop'

function Write-SetupStep([string]$Component,[string]$State) {
    if($SessionId){[IO.File]::AppendAllText($steps,"$SessionId $Component $State"+[Environment]::NewLine)}
}

# User content lives outside the replaceable Desktop image. Never grant write
# access to the runtime, plugins, drivers or setup files.
function Initialize-StudioUserData([string]$Parent) {
    $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
    $base=Join-Path $Parent 'UserData'
    $folder=Join-Path $base ([Environment]::UserName)
    foreach($path in $base,$folder){
        $dir=[IO.Directory]::CreateDirectory($path)
        if($dir.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Unexpected data link: $path"}
    }
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    $inherit=[Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
    foreach($sid in 'S-1-5-18','S-1-5-32-544'){
        $principal=[Security.Principal.SecurityIdentifier]::new($sid)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($principal,'FullControl',$inherit,'None','Allow'))
    }
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($identity.User,'Modify',$inherit,'None','Allow'))
    Set-Acl -LiteralPath $folder -AclObject $acl
}

function Copy-SetupImage([string]$Source,[string]$Destination) {
    $app='applications\SynKinectStudio'
    $modules=@('drivers\kinect-xbox-360-remold','drivers\kinect-one-remold')
    $files=foreach($folder in @($app)+$modules){
        $from=Join-Path $Source $folder
        $to=Join-Path $Destination $folder
        if(!(Test-Path -LiteralPath $from -PathType Container)){throw "Missing component: $from"}
        [void][IO.Directory]::CreateDirectory((Split-Path $to))
        [void][IO.Directory]::CreateDirectory($to)
        $entries=Get-ChildItem -LiteralPath $from -Force | Where-Object {$folder -ne $app -or $_.Name -ne 'UserData'}
        foreach($entry in $entries){
            Copy-Item -LiteralPath $entry.FullName -Destination $to -Recurse -Force
        }
        $filesToVerify=foreach($entry in $entries){
            if($entry.PSIsContainer){Get-ChildItem -LiteralPath $entry.FullName -Recurse -File -Force}
            else{$entry}
        }
        foreach($file in $filesToVerify){
            $file.FullName.Substring($Source.Length+1)
            $copy=Join-Path $to $file.FullName.Substring($from.Length+1)
            if((Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $copy).Hash){
                throw "Copy verification failed: $copy"
            }
        }
    }
    Set-Content -LiteralPath "$Destination\.setup-files" -Value $files -Encoding UTF8
    foreach($name in @("$app\SynKinectStudio.exe","$app\app\SynKinectStudio.jar","$app\runtime\bin\javaw.exe",
        'drivers\kinect-xbox-360-remold\system\Uninstall.ps1','drivers\kinect-one-remold\Install.ps1','drivers\kinect-xbox-360-remold\system\Install.ps1')){
        if(!(Test-Path -LiteralPath (Join-Path $Destination $name) -PathType Leaf)){throw "Missing installed file: $name"}
    }
}

function Install-StudioImage([string]$Source,[string]$Parent) {
    $target=Join-Path $Parent 'Desktop'
    $previous=Join-Path $Parent 'Desktop.previous'
    $stage=Join-Path $Parent ([guid]::NewGuid().ToString('N'))
    if(Test-Path -LiteralPath $previous){throw "Check the previous installation: $previous"}
    if(Test-Path -LiteralPath $target){
        if(!(Test-Path -LiteralPath "$target\applications\SynKinectStudio\SynKinectStudio.exe")){
            throw "Unrecognized installation directory: $target"
        }
    }
    try {
        Copy-SetupImage $Source $stage
        $modules='applications\SynKinectStudio\modules'
        $installed=Join-Path $target $modules
        $newModules=Join-Path $stage $modules
        [void][IO.Directory]::CreateDirectory($newModules)
        if(Test-Path -LiteralPath $installed -PathType Container){
            foreach($item in Get-ChildItem -LiteralPath $installed -Force){
                if(!(Test-Path -LiteralPath (Join-Path $newModules $item.Name))){
                    Copy-Item -LiteralPath $item.FullName -Destination $newModules -Recurse -Force
                }
            }
        }
        if(Test-Path -LiteralPath $target){[IO.Directory]::Move($target,$previous)}
        try {
            [IO.Directory]::Move($stage,$target)
        } catch {
            if(Test-Path -LiteralPath $previous){[IO.Directory]::Move($previous,$target)}
            throw
        }
        if(Test-Path -LiteralPath $previous){Remove-Item -LiteralPath $previous -Recurse -Force}
    } finally {
        if(Test-Path -LiteralPath $stage){Remove-Item -LiteralPath $stage -Recurse -Force}
    }
}

function Invoke-DriverBundles([string]$Root,[switch]$Remove) {
    $action=if($Remove){'Uninstall'}else{'Install'}
    $failed=@()
    foreach($module in 'kinect-xbox-360-remold','kinect-one-remold'){
        $key=if($module -eq 'kinect-xbox-360-remold'){'x360'}else{'one'}
        Write-SetupStep $key Working
        Write-Host "$action $module"
        try {
            [Environment]::ExitCode=0
            if($module -eq 'kinect-xbox-360-remold'){
                if($Remove){
                    & "$Root\$module\system\Uninstall.ps1" -NoBanner
                }else{
                    & "$Root\$module\system\Install.ps1" -Simple
                }
            }else{
                & "$Root\$module\Install.ps1" -Action $action -NoBanner -NoPause
            }
            if(!$? -or [Environment]::ExitCode -ne 0){throw "Installer exit code $([Environment]::ExitCode)"}
            Write-SetupStep $key Done
        } catch {
            Write-SetupStep $key Failed
            Write-Host "$action failed for $module. $_"
            $failed+=$module
        }
    }
    if($failed.Count){throw "Driver $action incomplete: $($failed -join ', ')"}
}

function Assert-DriverRemoval([string]$Parent) {
    $product=Import-PowerShellDataFile -LiteralPath "$Parent\Desktop\drivers\kinect-xbox-360-remold\system\Product.psd1"
    $names=@($product.Services.Values)+'KinectOneRemold'
    $services=Get-Service | Where-Object { $_.Name -in $names }
    if($services){throw "Services remain registered: $($services.Name -join ', '). Restart Windows and retry."}
    foreach($module in 'kinect-xbox-360-remold','kinect-one-remold'){
        if(Test-Path -LiteralPath "$Parent\$module"){throw "Driver runtime remains: $module"}
    }
    $packages=@($product.DriverPackages | ForEach-Object {Split-Path $_.Inf -Leaf})+'KinectOneRemoldWinUSB.inf'
    $remaining=Get-WindowsDriver -Online -All -ErrorAction Stop | Where-Object {
        $_.OriginalFileName -and [IO.Path]::GetFileName($_.OriginalFileName) -in $packages
    }
    if($remaining){throw "Driver packages remain: $($remaining.Driver -join ', '). Restart Windows and retry."}
}

function Remove-StudioImage([string]$Parent,[string]$Source,[string]$Shortcut) {
    $target=Join-Path $Parent 'Desktop'
    foreach($item in @($Parent,$target)){
        if((Get-Item -LiteralPath $item -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Unexpected link: $item"}
    }
    $files=@(Get-ChildItem -LiteralPath $target -Recurse -Force)
    foreach($item in $files){
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Unexpected link: $item"}
    }
    foreach($name in 'applications\SynKinectStudio\SynKinectStudio.exe','drivers\kinect-xbox-360-remold\system\Uninstall.ps1','drivers\kinect-one-remold\Install.ps1'){
        if(!(Test-Path -LiteralPath "$target\$name" -PathType Leaf)){throw "Incomplete installation. Reinstall first: $name"}
    }
    $owned=@{'.setup-files'=$true}
    $manifest=Join-Path $target '.setup-files'
    if(Test-Path -LiteralPath $manifest){
        foreach($name in Get-Content -LiteralPath $manifest -Encoding UTF8){$owned[$name]=$true}
    }else{
        # Earlier 1.0 installs did not record the file list.
        foreach($name in 'applications\SynKinectStudio','drivers\kinect-xbox-360-remold','drivers\kinect-one-remold'){
            if(!(Test-Path -LiteralPath "$Source\$name")){continue}
            foreach($file in Get-ChildItem -LiteralPath "$Source\$name" -File -Recurse -Force){
                $owned[$file.FullName.Substring($Source.Length+1)]=$true
            }
        }
    }
    Invoke-DriverBundles "$target\drivers" -Remove
    Assert-DriverRemoval $Parent
    Write-SetupStep studio Working
    $saved=Join-Path $Parent ('Saved-'+[guid]::NewGuid().ToString('N'))
    foreach($file in $files){
        if($file.PSIsContainer){continue}
        $relative=$file.FullName.Substring($target.Length+1)
        if(!$owned.ContainsKey($relative)){
            $copy=Join-Path $saved $relative
            [void][IO.Directory]::CreateDirectory((Split-Path $copy))
            Copy-Item -LiteralPath $file.FullName -Destination $copy
        }
    }
    if(Test-Path -LiteralPath $saved){Write-Host "Additional files saved in $saved"}
    if(Test-Path -LiteralPath $Shortcut){Remove-Item -LiteralPath $Shortcut -Force}
    Remove-Item -LiteralPath $target -Recurse -Force
    Write-SetupStep studio Done
}

if($MyInvocation.InvocationName -eq '.'){return}
$principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if(!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Administrator access is required.'}
$parent=Join-Path ([Environment]::GetFolderPath('ProgramFiles')) 'Kinect Remold'
[void][IO.Directory]::CreateDirectory($parent)
$log=Join-Path $parent 'Setup.log'
$steps=Join-Path $parent 'Setup.steps'
$code=1
try{
    $guard=[IO.File]::Open((Join-Path $parent 'Setup.lock'),'OpenOrCreate','ReadWrite','None')
}catch [IO.IOException]{exit 3}
$logging=$false
try {
    Start-Transcript -LiteralPath $log -Force | Out-Null
    $logging=$true
    [IO.File]::WriteAllText($steps,'')
    if(Get-Process -Name SynKinectStudio -ErrorAction SilentlyContinue){throw 'Close Studio and retry.'}
    $source=Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'binaries\windows'
    $link=Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'SynKinect Studio.lnk'
    if($Uninstall){
        if(Test-Path -LiteralPath $link){
            $shell=New-Object -ComObject WScript.Shell
            if($shell.CreateShortcut($link).TargetPath -ne "$parent\Desktop\applications\SynKinectStudio\SynKinectStudio.exe"){
                throw "The shortcut points to a different application: $link"
            }
        }
        Remove-StudioImage $parent $source $link
    }else{
        Write-SetupStep studio Working
        Initialize-StudioUserData $parent
        Install-StudioImage $source $parent
        $studio=Join-Path $parent 'Desktop\applications\SynKinectStudio'
        $shell=New-Object -ComObject WScript.Shell
        $shortcut=$shell.CreateShortcut($link)
        $shortcut.TargetPath=Join-Path $studio 'SynKinectStudio.exe'
        $shortcut.WorkingDirectory=$studio
        $shortcut.Save()
        Write-SetupStep studio Done
        $code=2
        Invoke-DriverBundles (Join-Path $parent 'Desktop\drivers')
    }
    $code=0
} catch {
    Write-Host $_
} finally {
    $guard.Dispose()
    if($logging){Stop-Transcript | Out-Null}
}
exit $code
