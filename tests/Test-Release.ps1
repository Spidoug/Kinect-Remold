[CmdletBinding()]
param([string]$Root)
$ErrorActionPreference='Stop'
if(!$Root){$Root=Split-Path -Parent $PSScriptRoot}
$Root=(Resolve-Path -LiteralPath $Root).Path
$version=(Get-Content -LiteralPath (Join-Path $Root 'VERSION') -Raw).Trim()
$quad="$version.0.0"
$windows=Join-Path $Root 'binaries\windows'
$drivers=Join-Path $windows 'drivers'
$studio=Join-Path $windows 'applications\SynKinectStudio'
$expected=@(
    'KinectOneRemoldService.exe','Kinect360RemoldAudioBridge.exe',
    'Kinect360RemoldBroker.exe','Kinect360RemoldCameraBridge.exe',
    'Kinect360RemoldCameraIp.exe','Kinect360RemoldCameraSource.dll',
    'Kinect360RemoldNui.exe','Kinect360RemoldSetup.exe','Kinect360RemoldWebcam.exe'
)
$files=@(Get-ChildItem $drivers -Recurse -File -Include *.exe,*.dll)
if(Compare-Object $expected @($files.Name)){throw 'Unexpected native binary inventory'}
foreach($file in $files){
    $info=$file.VersionInfo
    if($info.FileVersion -ne $version -or $info.ProductVersion -ne $version -or
       (@($info.FileMajorPart,$info.FileMinorPart,$info.FileBuildPart,$info.FilePrivatePart) -join '.') -ne $quad -or (@($info.ProductMajorPart,$info.ProductMinorPart,$info.ProductBuildPart,$info.ProductPrivatePart) -join '.') -ne $quad -or
       $info.OriginalFilename -cne $file.Name -or $info.ProductName -ne 'Kinect Remold'){
        throw "Wrong native metadata: $($file.FullName)"
    }
}
$launcher=(Get-Item (Join-Path $studio 'SynKinectStudio.exe')).VersionInfo
if($launcher.ProductVersion -ne $version -or $launcher.FileVersion -ne $version){throw 'Wrong Studio launcher version'}
Write-Host "PASS 9 driver binaries and Studio launcher ($version)"
$infs=@(Get-ChildItem $drivers -Recurse -File -Filter '*.inf')
if($infs.Count -ne 7){throw 'Expected seven driver packages'}
foreach($inf in $infs){
    $text=Get-Content -LiteralPath $inf.FullName -Raw
    if($text -notmatch '(?im)^\s*DriverVer\s*=\s*[^,\n]+,([\d.]+)' -or $Matches[1] -ne $quad){throw "Wrong DriverVer in $inf"}
    $cat=[IO.Path]::ChangeExtension($inf.FullName,'.cat')
    if(!(Get-AuthenticodeSignature -LiteralPath $cat).SignerCertificate){throw "Unsigned catalog: $cat"}
}
Write-Host "PASS 7 INF versions ($quad) and catalog signer presence"
foreach($relative in 'drivers\kinect-one-remold','drivers\kinect-xbox-360-remold','sdk\kinect-xbox-360-remold','applications\SynKinectStudio'){
    $text=Get-Content -LiteralPath (Join-Path $windows "$relative\VERSION.txt") -Raw
    if($text.Trim() -ne $version -and $text -notmatch "(?m)^Program version: $([regex]::Escape($version))\r?$"){throw "Wrong package version: $relative"}
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$linuxLib=Join-Path $Root 'binaries/linux/applications/SynKinectStudio/lib'
foreach($lib in @((Join-Path $studio 'app'),$linuxLib)){
    foreach($name in 'SynKinectStudio.jar','SynKinectStudio-module-api.jar'){
        $zip=[IO.Compression.ZipFile]::OpenRead((Join-Path $lib $name))
        try{
            $reader=[IO.StreamReader]::new($zip.GetEntry('META-INF/MANIFEST.MF').Open())
            try{$manifest=$reader.ReadToEnd()}finally{$reader.Dispose()}
            if($manifest -notmatch "(?m)^Implementation-Version: $([regex]::Escape($version))\r?$"){throw "Wrong version in $lib/$name"}
        }finally{$zip.Dispose()}
    }
}
Write-Host 'PASS package metadata and all Windows and Linux Studio manifests'
