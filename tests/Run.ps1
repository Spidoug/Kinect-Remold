param(
  [Parameter(Mandatory=$true)][string]$JdkHome,
  [Parameter(Mandatory=$true)][string]$Lib,
  [string]$RuntimeHome=$JdkHome,
  [string]$ModelHome
)
$ErrorActionPreference='Stop'
$jdk=Join-Path (Resolve-Path $JdkHome) 'bin'
$dependencies=@(Get-ChildItem $Lib -Filter '*.jar' | Where-Object Name -Match '^(core-|jogl-all-|gluegen-rt-|onnxruntime-)' | ForEach-Object FullName)
if($ModelHome){$ModelHome=(Resolve-Path $ModelHome).Path}
$work=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $work | Out-Null
Push-Location (Split-Path $PSScriptRoot)
try{
  $Sketch='applications/processing/SynKinectStudio'
  $sdk=@(Get-ChildItem applications/studio-module-sdk -Recurse -Filter *.java | ForEach-Object FullName)
  $cp=(@($work)+$dependencies) -join ';'
  $sources=@(Join-Path $Sketch 'SynKinectStudio.pde') + @(Get-ChildItem $Sketch -Filter '*.pde'|Where-Object Name -ne 'SynKinectStudio.pde'|Sort-Object Name|ForEach-Object FullName)
  $imports=@('import processing.core.*;','import processing.data.*;','import processing.event.*;','import processing.opengl.*;')
  $body=New-Object System.Collections.Generic.List[string]
  foreach($sourceFile in $sources){foreach($line in Get-Content -LiteralPath $sourceFile -Encoding UTF8){if($line -like 'import *'){$imports += $line}else{$body.Add($line)}}}
  $java=Join-Path $work 'SynKinectStudio.java'
  $lines=@($imports|Select-Object -Unique)+@('public class SynKinectStudio extends PApplet {')+$body+@('public static void main(String[] args){PApplet.main(SynKinectStudio.class.getName());}','}')
  [IO.File]::WriteAllLines($java,$lines,(New-Object Text.UTF8Encoding($false)))
  & "$jdk/javac.exe" --release 17 -encoding UTF-8 -Xlint:all -cp $cp -d $work @sdk $java tests/StudioTests.java
  if($LASTEXITCODE){throw 'Compilation failed'}
  $opts=@()
  if($ModelHome){$opts+="-Dsynkinect.app.home=$ModelHome"}
  & "$RuntimeHome/bin/java.exe" @opts -cp $cp StudioTests
  if($LASTEXITCODE){throw 'Studio tests failed'}
}finally{
  Pop-Location
  if((Split-Path $work -Leaf) -match '^[0-9a-f-]{36}$' -and (Split-Path $work) -eq [IO.Path]::GetTempPath().TrimEnd('\')){
    Remove-Item -LiteralPath $work -Recurse -Force
  }
}
