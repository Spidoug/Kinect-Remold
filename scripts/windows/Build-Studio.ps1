[CmdletBinding()]
param([string]$JdkHome='', [switch]$PrepareOnly)
$ErrorActionPreference='Stop'

function Find-RepositoryRoot([string]$Start){
  $dir=[IO.DirectoryInfo]([IO.Path]::GetFullPath($Start))
  for($i=0;$i -lt 12 -and $null -ne $dir;$i++){
    if((Test-Path -LiteralPath (Join-Path $dir.FullName 'VERSION') -PathType Leaf) -and
       (Test-Path -LiteralPath (Join-Path $dir.FullName 'drivers') -PathType Container) -and
       (Test-Path -LiteralPath (Join-Path $dir.FullName 'applications') -PathType Container)){return $dir.FullName}
    $dir=$dir.Parent
  }
  throw "Repository root was not found above $Start. Extract the complete project tree."
}
$RepoRoot=Find-RepositoryRoot $PSScriptRoot
$ProjectVersion=[IO.File]::ReadAllText((Join-Path $RepoRoot 'VERSION')).Trim()
$BuildConfig=Join-Path $RepoRoot 'config\build.env'
if(!(Test-Path -LiteralPath $BuildConfig -PathType Leaf)){throw "Build dependency metadata was not found: $BuildConfig"}
$BuildDefaults=@{}
foreach($line in [IO.File]::ReadAllLines($BuildConfig)){
  $trim=$line.Trim(); if($trim.Length -eq 0 -or $trim.StartsWith('#')){continue}
  $i=$trim.IndexOf('='); if($i -le 0){continue}
  $key=$trim.Substring(0,$i).Trim(); $value=$trim.Substring($i+1).Trim()
  if($key -match '^REMOLD_[A-Z0-9_]+$'){
    $fromEnv=[Environment]::GetEnvironmentVariable($key)
    $BuildDefaults[$key]=if([string]::IsNullOrWhiteSpace($fromEnv)){$value}else{$fromEnv}
  }
}
function Build-Setting([string]$Name){
  if(!$BuildDefaults.ContainsKey($Name)){throw "Missing build setting: $Name"}
  return [string]$BuildDefaults[$Name]
}
$JavaFeature=[int](Build-Setting 'REMOLD_JAVA_FEATURE')
$JdkVersion=Build-Setting 'REMOLD_JDK_VERSION'
$ProcessingVersion=Build-Setting 'REMOLD_PROCESSING_VERSION'
$JoglVersion=Build-Setting 'REMOLD_JOGL_VERSION'
$GluegenVersion=Build-Setting 'REMOLD_GLUEGEN_VERSION'
$JdkWindowsArch=Build-Setting 'REMOLD_JDK_WINDOWS_ARCH'
$JoglNativeArch=Build-Setting 'REMOLD_JOGL_NATIVE_ARCH'
$Sketch=Join-Path $RepoRoot 'applications\processing\SynKinectStudio'
$ModuleSdk=Join-Path $RepoRoot 'applications\studio-module-sdk'
$ModuleApiSrc=Join-Path $ModuleSdk 'src\main\java'
$PublishedApp=Join-Path $RepoRoot 'binaries\windows\applications\SynKinectStudio'
$work=Join-Path (Split-Path $PublishedApp) ('.studio-'+[guid]::NewGuid().ToString('N'))
$WindowsApp=Join-Path $work 'image'
$WindowsLib=Join-Path $WindowsApp 'lib'
$WindowsModules=Join-Path $WindowsApp 'modules'
$CacheRoot=$env:REMOLD_CACHE_ROOT
if([string]::IsNullOrWhiteSpace($CacheRoot)){
  $LocalCacheRoot=$env:LOCALAPPDATA
  if([string]::IsNullOrWhiteSpace($LocalCacheRoot)){$LocalCacheRoot=[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)}
  if([string]::IsNullOrWhiteSpace($LocalCacheRoot)){$LocalCacheRoot=[IO.Path]::GetTempPath()}
  $CacheRoot=Join-Path $LocalCacheRoot 'Kinect Remold\Cache'
}
$DownloadRoot=$env:REMOLD_DOWNLOAD_ROOT
if([string]::IsNullOrWhiteSpace($DownloadRoot)){
  $LocalDownloadRoot=$env:LOCALAPPDATA
  if([string]::IsNullOrWhiteSpace($LocalDownloadRoot)){$LocalDownloadRoot=[Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)}
  if([string]::IsNullOrWhiteSpace($LocalDownloadRoot)){$LocalDownloadRoot=[IO.Path]::GetTempPath()}
  $DownloadRoot=Join-Path $LocalDownloadRoot 'Kinect Remold\Downloads\dependencies'
}
$Cache=Join-Path ([IO.Path]::GetFullPath($CacheRoot)) 'build\windows\studio'
$Downloads=Join-Path ([IO.Path]::GetFullPath($DownloadRoot)) 'studio'

function Ensure-Directory([string]$Path){if(!(Test-Path -LiteralPath $Path -PathType Container)){New-Item -ItemType Directory -Path $Path -Force|Out-Null}}
function File-Sha256([string]$Path){(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()}
function Find-VerifiedJar([string]$Name,[string]$Sha256){
  $dirs=@((Join-Path $PublishedApp 'app'))
  foreach($homeDir in @($env:PROCESSING_HOME,(Join-Path $env:ProgramFiles 'Processing'))){
    if($homeDir){$dirs+=Join-Path $homeDir 'app'}
  }
  # Processing appends a content identifier before the .jar extension.
  $stem=[IO.Path]::GetFileNameWithoutExtension($Name)
  $pattern='^'+[regex]::Escape($stem)+'(?:-[a-f0-9]+)?\.jar$'
  foreach($dir in $dirs){
    foreach($file in Get-ChildItem -LiteralPath $dir -File -Filter "$stem*.jar" -ErrorAction SilentlyContinue){
      if($file.Name -match $pattern -and (File-Sha256 $file.FullName) -eq $Sha256){return $file.FullName}
    }
  }
}

function Test-HtmlResponse([string]$Path){
  $stream=[IO.File]::OpenRead($Path)
  try{
    $prefix=New-Object byte[] 128
    $n=$stream.Read($prefix,0,$prefix.Length)
    return [Text.Encoding]::ASCII.GetString($prefix,0,$n) -match '^\s*<(?:!doctype|html)'
  }finally{$stream.Dispose()}
}

function Get-PinnedFile([string]$Name,[string]$Url,[string]$Sha256){
  Ensure-Directory $Downloads
  $cached=Join-Path $Downloads $Name
  if((Test-Path -LiteralPath $cached -PathType Leaf) -and (File-Sha256 $cached) -eq $Sha256){return $cached}
  $tmp=$cached+'.'+[guid]::NewGuid().ToString('N')+'.download'
  try{
    $local=if($Name.EndsWith('.jar')){Find-VerifiedJar $Name $Sha256}
    if($local){
      Write-Host "Verified local dependency: $local"
      Copy-Item -LiteralPath $local -Destination $tmp
    }else{
      $attempts=5
      for($attempt=1;$attempt -le $attempts;$attempt++){
        try{
          Write-Host "Downloading $Name (attempt $attempt/$attempts)..." -ForegroundColor DarkCyan
          $curl=Join-Path $env:SystemRoot 'System32\curl.exe'
          if(Test-Path -LiteralPath $curl -PathType Leaf){
            & $curl --fail --location --silent --show-error --connect-timeout 30 --max-time 1800 --output $tmp $Url
            if($LASTEXITCODE){throw "curl failed with exit code $LASTEXITCODE"}
          }else{
            $ProgressPreference='SilentlyContinue'
            Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $tmp -TimeoutSec 1800
          }
          if(Test-HtmlResponse $tmp){
            throw [IO.InvalidDataException]::new("Server returned HTML instead of $Name.")
          }
          if((File-Sha256 $tmp) -ne $Sha256){throw [IO.InvalidDataException]::new("SHA-256 mismatch for $Name")}
          break
        }catch{
          if($attempt -lt $attempts -and $_.Exception -isnot [IO.InvalidDataException]){
            Start-Sleep -Seconds ([Math]::Min(8,$attempt*2))
            continue
          }
          throw "Cannot fetch $Name from $Url. $($_.Exception.Message)"
        }
      }
    }
    if((File-Sha256 $tmp) -ne $Sha256){throw "SHA-256 mismatch for $Name"}
    Move-Item -LiteralPath $tmp -Destination $cached -Force
    return $cached
  }finally{
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  }
}
function Stage-Dependency([hashtable]$Dep){
  if($Dep.ContainsKey('Url')){
    $source=Get-PinnedFile $Dep.Name $Dep.Url $Dep.Sha256
  }else{
    $source=Join-Path $RepoRoot ('third_party\jogamp\'+$Dep.Name)
    if(!(Test-Path -LiteralPath $source -PathType Leaf) -or (File-Sha256 $source) -ne $Dep.Sha256){
      throw "Missing or corrupt bundled library: $source"
    }
  }
  if($PrepareOnly){return}
  foreach($targetDir in $Dep.Targets){
    Ensure-Directory $targetDir
    Copy-Item -LiteralPath $source -Destination (Join-Path $targetDir $Dep.Name) -Force
  }
}


function Get-JdkFeature([string]$Javac){
  if([string]::IsNullOrWhiteSpace($Javac) -or !(Test-Path -LiteralPath $Javac -PathType Leaf)){return $null}
  $oldPreference=$ErrorActionPreference
  try{
    # javac writes its version to stderr on some builds. Keep that diagnostic
    # from becoming a terminating NativeCommandError under Windows PowerShell.
    $ErrorActionPreference='Continue'
    $versionText=(& $Javac -version 2>&1 | Select-Object -First 1).ToString().Trim()
  }catch{return $null}finally{$ErrorActionPreference=$oldPreference}
  $match=[regex]::Match($versionText,'(\d+)(?:\.(\d+))?')
  if(!$match.Success){return $null}
  $first=[int]$match.Groups[1].Value
  $feature=if($first -eq 1 -and $match.Groups[2].Success){[int]$match.Groups[2].Value}else{$first}
  [pscustomobject]@{Feature=$feature;VersionText=$versionText}
}
function Test-JdkHome([string]$CandidateHome){
  if([string]::IsNullOrWhiteSpace($CandidateHome)){return $null}
  $resolved=$CandidateHome
  try{$resolved=[IO.Path]::GetFullPath($CandidateHome)}catch{return $null}
  $javac=Join-Path $resolved 'bin\javac.exe'
  $jar=Join-Path $resolved 'bin\jar.exe'
  if(!(Test-Path -LiteralPath $javac -PathType Leaf) -or !(Test-Path -LiteralPath $jar -PathType Leaf)){return $null}
  $version=Get-JdkFeature $javac
  if($null -eq $version -or $version.Feature -lt $JavaFeature){return $null}
  $jlink=Join-Path $resolved 'bin\jlink.exe'
  $jmods=Join-Path $resolved 'jmods'
  $javaBase=Join-Path $jmods 'java.base.jmod'
  $runtimeReady=(Test-Path -LiteralPath (Join-Path $resolved 'bin\jpackage.exe') -PathType Leaf) -and (Test-Path -LiteralPath $jlink -PathType Leaf) -and (Test-Path -LiteralPath $javaBase -PathType Leaf)
  [pscustomobject]@{
    Home=$resolved
    Javac=$javac
    Jar=$jar
    Jlink=$jlink
    Jmods=$jmods
    RuntimeReady=$runtimeReady
    Feature=$version.Feature
    VersionText=$version.VersionText
  }
}
function Get-PublishedSha256([string]$Url,[string]$Name){
  Ensure-Directory $Downloads
  $tmp=Join-Path $Downloads ($Name+'.sha256.download')
  Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
  $last=$null
  for($attempt=1;$attempt -le 5;$attempt++){
    try{
      Write-Host "Downloading checksum for $Name (attempt $attempt/5)..." -ForegroundColor DarkCyan
      Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $tmp -TimeoutSec 120
      $text=[IO.File]::ReadAllText($tmp)
      $match=[regex]::Match($text,'(?i)\b[0-9a-f]{64}\b')
      if(!$match.Success){throw "Published SHA-256 was not found for $Name"}
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      return $match.Value.ToLowerInvariant()
    }catch{
      $last=$_
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      Start-Sleep -Seconds ([Math]::Min(8,$attempt*2))
    }
  }
  throw "Could not obtain the published SHA-256 for $Name. $($last.Exception.Message)"
}
function Install-PortableJdk {
  $archiveName="microsoft-jdk-$jdkVersion-windows-$JdkWindowsArch.zip"
  $archiveUrl=(Build-Setting 'REMOLD_MICROSOFT_JDK_BASE_URL').TrimEnd('/')+'/'+$archiveName
  $checksumUrl="$archiveUrl.sha256sum.txt"
  $jdkRoot=Join-Path $Cache 'jdk'
  $portableHome=Join-Path $jdkRoot ("microsoft-jdk-"+$jdkVersion)
  Ensure-Directory $jdkRoot

  $ready=Test-JdkHome $portableHome
  if($null -ne $ready -and $ready.RuntimeReady){
    Write-Host "Portable Microsoft OpenJDK ${jdkVersion}: READY (cached)" -ForegroundColor Green
    return $ready
  }

  $expected=Get-PublishedSha256 $checksumUrl $archiveName
  $archive=Get-PinnedFile $archiveName $archiveUrl $expected
  $extractRoot=Join-Path $jdkRoot ('.extract-'+[guid]::NewGuid().ToString('N'))
  Ensure-Directory $extractRoot
  try{
    Write-Host "Extracting portable Microsoft OpenJDK $jdkVersion..." -ForegroundColor DarkCyan
    Expand-Archive -LiteralPath $archive -DestinationPath $extractRoot -Force
    $javacCandidate=Get-ChildItem -LiteralPath $extractRoot -Filter 'javac.exe' -File -Recurse -ErrorAction Stop |
      Where-Object{(Split-Path -Leaf $_.DirectoryName) -ieq 'bin'} | Select-Object -First 1
    if($null -eq $javacCandidate){throw "javac.exe was not found inside $archiveName"}
    $extractedHome=Split-Path -Parent $javacCandidate.DirectoryName
    Remove-Item -LiteralPath $portableHome -Recurse -Force -ErrorAction SilentlyContinue
    Ensure-Directory $portableHome
    Get-ChildItem -LiteralPath $extractedHome -Force | Copy-Item -Destination $portableHome -Recurse -Force
  }finally{
    Remove-Item -LiteralPath $extractRoot -Recurse -Force -ErrorAction SilentlyContinue
  }

  $ready=Test-JdkHome $portableHome
  if($null -eq $ready -or !$ready.RuntimeReady){throw "Portable Microsoft OpenJDK $jdkVersion was extracted but does not provide the complete jlink module set."}
  Write-Host "Portable Microsoft OpenJDK ${jdkVersion}: READY ($($ready.VersionText))" -ForegroundColor Green
  return $ready
}
function Get-CompleteJdk {
  $installDir=Join-Path $env:ProgramFiles 'Microsoft'
  foreach($dir in Get-ChildItem -LiteralPath $installDir -Directory -Filter "jdk-$JavaFeature*" -ErrorAction SilentlyContinue){
    $candidate=Test-JdkHome $dir.FullName
    if($candidate -and $candidate.RuntimeReady){return $candidate}
  }
}

function Get-BuildJdk {
  $installed=Get-CompleteJdk
  if($installed){return $installed}
  try{return (Install-PortableJdk)}
  catch{
    Write-Warning "Portable JDK setup failed: $($_.Exception.Message)"
    . (Join-Path $PSScriptRoot 'Build-Tools.ps1')
    Install-BuildPackage "Microsoft.OpenJDK.$JavaFeature"
    $installed=Get-CompleteJdk
    if(!$installed){throw 'Microsoft OpenJDK installation did not provide javac, jar, jlink, jmods and jpackage.'}
    return $installed
  }
}

function Resolve-Jdk([string]$RequestedHome){
  $homes=New-Object System.Collections.Generic.List[string]
  foreach($candidate in @($RequestedHome,$env:JDK_HOME,$env:JAVA_HOME,(Join-Path $env:ProgramFiles 'Processing\app\resources\jdk'))){
    if(![string]::IsNullOrWhiteSpace([string]$candidate) -and !$homes.Contains([string]$candidate)){$homes.Add([string]$candidate)}
  }
  foreach($candidateHome in $homes){
    $ready=Test-JdkHome $candidateHome
    if($null -ne $ready){
      Write-Host "JDK $JavaFeature+ detected: $($ready.VersionText) [$($ready.Home)]" -ForegroundColor Green
      return $ready
    }
  }
  $pathJavac=Get-Command javac.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if($null -ne $pathJavac){
    $pathHome=Split-Path -Parent (Split-Path -Parent $pathJavac.Source)
    $ready=Test-JdkHome $pathHome
    if($null -ne $ready){
      Write-Host "JDK $JavaFeature+ detected: $($ready.VersionText) [$($ready.Home)]" -ForegroundColor Green
      return $ready
    }
  }
  Write-Host "JDK $JavaFeature+ was not found; bootstrapping a verified portable Microsoft OpenJDK..." -ForegroundColor Yellow
  return (Get-BuildJdk)
}

try {
  $processingBase=(Build-Setting 'REMOLD_PROCESSING_MAVEN_BASE_URL').TrimEnd('/')+'/'+$ProcessingVersion
  $OnnxRuntimeVersion=Build-Setting 'REMOLD_ONNXRUNTIME_VERSION'
  $onnxRuntimeBase=(Build-Setting 'REMOLD_ONNXRUNTIME_MAVEN_BASE_URL').TrimEnd('/')+'/'+$OnnxRuntimeVersion
  $onnxRuntimeName="onnxruntime-$OnnxRuntimeVersion.jar"
  $onnxRuntimeSha=Build-Setting 'REMOLD_ONNXRUNTIME_SHA256'
  $dependencies=@(
    @{Name="core-$ProcessingVersion.jar";Url="$processingBase/core-$ProcessingVersion.jar";Sha256=(Build-Setting 'REMOLD_PROCESSING_SHA256');Targets=@($WindowsLib)},
    @{Name="jogl-all-$JoglVersion.jar";Sha256=(Build-Setting 'REMOLD_JOGL_SHA256');Targets=@($WindowsLib)},
    @{Name="gluegen-rt-$GluegenVersion.jar";Sha256=(Build-Setting 'REMOLD_GLUEGEN_SHA256');Targets=@($WindowsLib)},
    @{Name="jogl-all-$JoglVersion-natives-windows-$JoglNativeArch.jar";Sha256=(Build-Setting 'REMOLD_JOGL_WINDOWS_NATIVE_SHA256');Targets=@($WindowsLib)},
    @{Name="gluegen-rt-$GluegenVersion-natives-windows-$JoglNativeArch.jar";Sha256=(Build-Setting 'REMOLD_GLUEGEN_WINDOWS_NATIVE_SHA256');Targets=@($WindowsLib)},
    @{Name=$onnxRuntimeName;Url="$onnxRuntimeBase/$onnxRuntimeName";Sha256=$onnxRuntimeSha;Targets=@($WindowsLib)}
  )
  foreach($dep in $dependencies){Stage-Dependency $dep}
  Write-Host 'Processing/JOGL/GlueGen/ONNX Runtime dependencies: READY' -ForegroundColor Green
  $models=@(
    @{Name='movenet.onnx';Key='REMOLD_MOVENET_MODEL'},
    @{Name='rtmpose-hand.onnx';Key='REMOLD_RTMPOSE_HAND_MODEL'}
  )
  foreach($model in $models){
    $model.Source=Get-PinnedFile $model.Name (Build-Setting ($model.Key+'_URL')) (Build-Setting ($model.Key+'_SHA256'))
  }
  $jdk=Resolve-Jdk $JdkHome
  $javac=$jdk.Javac
  $jar=$jdk.Jar
  $runtimeJdk=$jdk
  if(!$jdk.RuntimeReady){
    Write-Host "Detected JDK is missing jlink, jpackage or java.base.jmod." -ForegroundColor Yellow
    Write-Host 'Using the verified portable Microsoft OpenJDK for runtime generation.' -ForegroundColor Yellow
    $runtimeJdk=Get-BuildJdk
  }

  if($PrepareOnly){
    Write-Host 'Studio dependencies, models and Java build tools: READY' -ForegroundColor Green
    return
  }
  $publishedModules=Join-Path $PublishedApp 'modules'
  if(Test-Path -LiteralPath $publishedModules -PathType Container){
    Copy-Item -LiteralPath $publishedModules -Destination $WindowsModules -Recurse
  }else{Ensure-Directory $WindowsModules}
  Copy-Item -LiteralPath (Join-Path $ModuleSdk 'MODULES.txt') -Destination (Join-Path $WindowsModules 'README.txt') -Force
  New-Item -ItemType Directory -Path (Join-Path $work 'classes') -Force|Out-Null
  New-Item -ItemType Directory -Path (Join-Path $work 'module-api-classes') -Force|Out-Null
  $moduleApiSources=@(Get-ChildItem -LiteralPath $ModuleApiSrc -Filter '*.java' -File -Recurse | Sort-Object FullName | ForEach-Object FullName)
  if($moduleApiSources.Count -eq 0){throw "SynKinect Studio Module API sources were not found: $ModuleApiSrc"}
  $moduleApiCp=Join-Path $WindowsLib ("core-$ProcessingVersion.jar")
  $oldPreference=$ErrorActionPreference
  try{
    $ErrorActionPreference='Continue'
    & $javac -encoding UTF-8 --release $JavaFeature -Xlint:all -cp $moduleApiCp -d (Join-Path $work 'module-api-classes') @moduleApiSources
    $moduleApiJavacExit=$LASTEXITCODE
  }finally{$ErrorActionPreference=$oldPreference}
  if($moduleApiJavacExit -ne 0){throw "Module API javac failed: $moduleApiJavacExit"}
  $moduleApiManifest=Join-Path $work 'MODULE-API.MF'
  @('Manifest-Version: 1.0','Implementation-Title: SynKinect Studio Module API',('Implementation-Version: '+$ProjectVersion),'Automatic-Module-Name: org.synkinect.studio.moduleapi','')|Set-Content $moduleApiManifest -Encoding ASCII
  $moduleApiJar=Join-Path $work 'SynKinectStudio-module-api.jar'
  $oldPreference=$ErrorActionPreference
  try{
    $ErrorActionPreference='Continue'
    & $jar --create --file $moduleApiJar --manifest $moduleApiManifest -C (Join-Path $work 'module-api-classes') .
    $moduleApiJarExit=$LASTEXITCODE
  }finally{$ErrorActionPreference=$oldPreference}
  if($moduleApiJarExit -ne 0){throw "Module API jar failed: $moduleApiJarExit"}
  Copy-Item $moduleApiJar (Join-Path $WindowsLib 'SynKinectStudio-module-api.jar') -Force
  Write-Host 'SynKinect Studio Module API: READY' -ForegroundColor Green

  $sources=@(Join-Path $Sketch 'SynKinectStudio.pde') + @(Get-ChildItem $Sketch -Filter '*.pde'|Where-Object Name -ne 'SynKinectStudio.pde'|Sort-Object Name|ForEach-Object FullName)
  $imports=@('import processing.core.*;','import processing.data.*;','import processing.event.*;','import processing.opengl.*;')
  $body=New-Object System.Collections.Generic.List[string]
  foreach($sourceFile in $sources){foreach($line in Get-Content -LiteralPath $sourceFile -Encoding UTF8){if($line -like 'import *'){$imports += $line}else{$body.Add($line)}}}
  $java=Join-Path $work 'SynKinectStudio.java'
  $lines=@($imports|Select-Object -Unique)+@('public class SynKinectStudio extends PApplet {')+$body+@('public static void main(String[] args){PApplet.main(SynKinectStudio.class.getName());}','}')
  [IO.File]::WriteAllLines($java,$lines,(New-Object Text.UTF8Encoding($false)))
  $cp=(Join-Path $WindowsLib ("core-$ProcessingVersion.jar"))+';'+(Join-Path $WindowsLib ("jogl-all-$JoglVersion.jar"))+';'+(Join-Path $WindowsLib ("gluegen-rt-$GluegenVersion.jar"))+';'+(Join-Path $WindowsLib $onnxRuntimeName)+';'+$moduleApiJar
  $oldPreference=$ErrorActionPreference
  try{
    $ErrorActionPreference='Continue'
    & $javac -encoding UTF-8 --release $JavaFeature -Xlint:all -cp $cp -d (Join-Path $work 'classes') $java
    $javacExit=$LASTEXITCODE
  }finally{$ErrorActionPreference=$oldPreference}
  if($javacExit -ne 0){throw "javac failed: $javacExit"}
  Copy-Item (Join-Path $Sketch 'data\studio\resources\synkinect-studio-icon.png') (Join-Path $work 'classes\synkinect-studio-icon.png')
  $manifest=Join-Path $work 'MANIFEST.MF'; @('Manifest-Version: 1.0','Main-Class: SynKinectStudio','Implementation-Title: SynKinect Studio',('Implementation-Version: '+$ProjectVersion),'')|Set-Content $manifest -Encoding ASCII
  $out=Join-Path $work 'SynKinectStudio.jar'
  $oldPreference=$ErrorActionPreference
  try{
    $ErrorActionPreference='Continue'
    & $jar --create --file $out --manifest $manifest -C (Join-Path $work 'classes') .
    $jarExit=$LASTEXITCODE
  }finally{$ErrorActionPreference=$oldPreference}
  if($jarExit -ne 0){throw "jar failed: $jarExit"}
  Copy-Item $out (Join-Path $WindowsApp 'lib\SynKinectStudio.jar') -Force
  Copy-Item (Join-Path $Sketch 'data') (Join-Path $WindowsApp 'data') -Recurse
  foreach($model in $models){
    Copy-Item -LiteralPath $model.Source -Destination (Join-Path $WindowsApp ('data\skeleton\'+$model.Name)) -Force
  }

  # The Studio remains separate from the native runtime. System actions resolve
  # the sibling driver distribution at ../../drivers in the generated binaries tree.
  $driverDist=Join-Path $RepoRoot 'binaries\windows\drivers\kinect-xbox-360-remold'
  $driverControl=Join-Path $driverDist 'system\Kinect.ps1'
  $driverSetup=Join-Path $driverDist 'tools\Kinect360RemoldSetup.exe'
  $kinectOneDist=Join-Path $RepoRoot 'binaries\windows\drivers\kinect-one-remold'
  $kinectOneRequired=@(
    (Join-Path $kinectOneDist 'KinectOneRemoldService.exe'),
    (Join-Path $kinectOneDist 'KinectOneRemoldWinUSB.inf'),
    (Join-Path $kinectOneDist 'Install.ps1')
  )
  if($env:REMOLD_FULL_BUILD -eq '1'){
    if(!(Test-Path -LiteralPath $driverControl -PathType Leaf) -or !(Test-Path -LiteralPath $driverSetup -PathType Leaf)){
      throw "Full build requested but Windows Kinect 360 driver distribution is missing/incomplete: $driverDist"
    }
    foreach($artifact in $kinectOneRequired){if(!(Test-Path -LiteralPath $artifact -PathType Leaf)){throw "Full build requested but Windows Kinect One driver artifact is missing: $artifact"}}
  }

  $windowsHash=(Get-FileHash (Join-Path $WindowsLib 'SynKinectStudio.jar') -Algorithm SHA256).Hash.ToLowerInvariant()

  # The packaged runtime includes the standard JDK module set used by installed Studio modules.
  $runtimeBuilder=Join-Path $PSScriptRoot 'Build-ApplicationRuntime.ps1'
  if(!(Test-Path -LiteralPath $runtimeBuilder -PathType Leaf)){throw "Windows Java runtime builder not found: $runtimeBuilder"}
  $runtimePowerShell=Join-Path $PSHOME 'powershell.exe'
  if(!(Test-Path -LiteralPath $runtimePowerShell -PathType Leaf)){$runtimePowerShell='powershell.exe'}
  & $runtimePowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $runtimeBuilder -JdkHome $runtimeJdk.Home -AppRoot $WindowsApp
  if($LASTEXITCODE -ne 0){throw "Windows Java runtime build failed: $LASTEXITCODE"}

  # Build the Windows application image with a native launcher and bundled runtime.
  $jpackage=Join-Path $runtimeJdk.Home 'bin\jpackage.exe'
  if(!(Test-Path -LiteralPath $jpackage -PathType Leaf)){throw "jpackage.exe is required to create the Windows desktop launcher."}
  $nativeOut=Join-Path $work 'native-app'
  Remove-Item -LiteralPath $nativeOut -Recurse -Force -ErrorAction SilentlyContinue
  New-Item -ItemType Directory -Path $nativeOut -Force|Out-Null
  $oldPreference=$ErrorActionPreference
  try{
    $ErrorActionPreference='Continue'
    & $jpackage --type app-image --name SynKinectStudio --app-version $ProjectVersion --vendor "Douglas Santana" --description "SynKinect Studio" --dest $nativeOut --input $WindowsLib --main-jar SynKinectStudio.jar --main-class SynKinectStudio --runtime-image (Join-Path $WindowsApp 'java') --icon (Join-Path $Sketch 'SynKinectStudio.ico') --java-options '-Dfile.encoding=UTF-8' --java-options '-Dsun.java2d.uiScale=1.0' --java-options '-Dsun.java2d.dpiaware=true'
    $jpackageExit=$LASTEXITCODE
  }finally{$ErrorActionPreference=$oldPreference}
  if($jpackageExit -ne 0){throw "jpackage app-image failed: $jpackageExit"}
  $nativeImage=Join-Path $nativeOut 'SynKinectStudio'
  Copy-Item -LiteralPath (Join-Path $RepoRoot 'VERSION') -Destination (Join-Path $nativeImage 'VERSION.txt') -Force
  $nativeExe=Join-Path $nativeImage 'SynKinectStudio.exe'
  if(!(Test-Path -LiteralPath $nativeExe -PathType Leaf)){throw "jpackage did not create SynKinectStudio.exe"}

  # Keep the JVM and ONNX Runtime on one desktop x64 CRT. Some JDKs
  # ship older DLLs that shadow the system runtime when java.exe starts.
  $vswhere=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  $crt=$null
  if(Test-Path -LiteralPath $vswhere -PathType Leaf){
    $vs=& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1
    if($vs){
      $redist=Join-Path $vs 'VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT'
      $crt=Get-ChildItem -Path $redist -Directory -ErrorAction SilentlyContinue |
        Where-Object {Test-Path -LiteralPath (Join-Path $_.FullName 'msvcp140_1.dll') -PathType Leaf} |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
    }
  }
  if($crt){
    $runtimeBin=Join-Path $nativeImage 'runtime\bin'
    Get-ChildItem -LiteralPath $crt.FullName -Filter '*.dll' -File | Copy-Item -Destination $runtimeBin -Force
    Write-Host "Studio x64 runtime: $($crt.FullName)"
  }else{
    Write-Warning 'No Visual Studio x64 CRT redistributable directory found. Check ONNX inference with the packaged runtime.'
  }

  # Keep Studio resources and external modules beside the native executable.
  Copy-Item -LiteralPath (Join-Path $WindowsApp 'data') -Destination (Join-Path $nativeImage 'data') -Recurse -Force
  Copy-Item -LiteralPath (Join-Path $WindowsApp 'modules') -Destination (Join-Path $nativeImage 'modules') -Recurse -Force
  $previous=$PublishedApp+'.previous'
  if(Test-Path -LiteralPath $previous){throw "Check the previous Studio build before retrying: $previous"}
  if(Test-Path -LiteralPath $PublishedApp){[IO.Directory]::Move($PublishedApp,$previous)}
  try{
    [IO.Directory]::Move($nativeImage,$PublishedApp)
  }catch{
    if(Test-Path -LiteralPath $previous){[IO.Directory]::Move($previous,$PublishedApp)}
    throw
  }
  if(Test-Path -LiteralPath $previous){Remove-Item -LiteralPath $previous -Recurse -Force}

  Write-Host "Windows SynKinect Studio rebuilt. SHA-256: $windowsHash" -ForegroundColor Green
  Write-Host "Native Windows launcher: $(Join-Path $PublishedApp 'SynKinectStudio.exe')" -ForegroundColor Green
}finally{Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue}
