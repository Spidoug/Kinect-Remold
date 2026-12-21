@echo off
setlocal EnableExtensions DisableDelayedExpansion

rem Resolve the launcher directory to an absolute path. Never depend on %%CD%%.
for %%I in ("%~dp0.") do set "SCRIPT_DIR=%%~fI"
set "ROOT="
set "ROOT_SCAN=%SCRIPT_DIR%"
set /a ROOT_DEPTH=0

:find_root_up
call :is_project_root "%ROOT_SCAN%"
if defined ROOT goto :root_found
if %ROOT_DEPTH% GEQ 8 goto :find_root_down
for %%I in ("%ROOT_SCAN%\..") do set "ROOT_PARENT=%%~fI"
if /I "%ROOT_PARENT%"=="%ROOT_SCAN%" goto :find_root_down
set "ROOT_SCAN=%ROOT_PARENT%"
set /a ROOT_DEPTH+=1
goto :find_root_up

:find_root_down
rem Recovery for archives that introduced wrapper directories around the tree.
for /f "delims=" %%V in ('dir /b /s /a:-d "%SCRIPT_DIR%\VERSION" 2^>nul') do if not defined ROOT call :root_from_version "%%~fV"
if not defined ROOT goto :root_missing

:root_found
for %%I in ("%ROOT%.") do set "ROOT=%%~fI\"
set "DRIVER_BUILD=%ROOT%scripts\windows\BUILD-DRIVER.cmd"
set "STUDIO_BUILD=%ROOT%scripts\windows\BUILD-STUDIO.cmd"
set "STUDIO_HOME=%ROOT%binaries\windows\applications\SynKinectStudio"
set "STUDIO_EXE=%STUDIO_HOME%\SynKinectStudio.exe"
set "FORCE_BUILD=0"
set "BUILD_ONLY=0"
set "SETUP_OPTION="

goto :parse_args

:is_project_root
set "CANDIDATE=%~1"
if not exist "%CANDIDATE%\VERSION" exit /b 0
if not exist "%CANDIDATE%\scripts\windows\BUILD-DRIVER.cmd" exit /b 0
if not exist "%CANDIDATE%\scripts\windows\BUILD-STUDIO.cmd" exit /b 0
if not exist "%CANDIDATE%\applications\processing\SynKinectStudio\" exit /b 0
if not exist "%CANDIDATE%\drivers\modules\" exit /b 0
set "ROOT=%CANDIDATE%"
exit /b 0

:root_from_version
for %%I in ("%~dp1.") do set "VERSION_DIR=%%~fI"
call :is_project_root "%VERSION_DIR%"
exit /b 0

:parse_args
if "%~1"=="" goto :args_done
if /I "%~1"=="--help" goto :help
if /I "%~1"=="-h" goto :help
if /I "%~1"=="--rebuild" (
  set "FORCE_BUILD=1"
) else if /I "%~1"=="--build-only" (
  set "BUILD_ONLY=1"
) else if /I "%~1"=="--uninstall" (
  set "SETUP_OPTION=-Uninstall"
) else (
  echo Unknown option. Use setup.cmd --help.
  exit /b 2
)
shift
goto :parse_args
:help
echo Usage: setup.cmd [--rebuild] [--build-only] ^| --uninstall
exit /b 0

:args_done
if defined SETUP_OPTION if "%BUILD_ONLY%%FORCE_BUILD%"=="00" goto :install
if defined SETUP_OPTION exit /b 2

call :check_artifacts
if "%FORCE_BUILD%"=="0" if not defined MISSING if "%BUILD_ONLY%"=="1" exit /b 0
if "%FORCE_BUILD%"=="0" if not defined MISSING goto :install

if not exist "%DRIVER_BUILD%" goto :incomplete
if not exist "%STUDIO_BUILD%" goto :incomplete

title Kinect Remold - Build
color 07
echo ============================================================
echo  Kinect Remold
echo  by Douglas Santana - @spidoug
echo ============================================================
echo.
echo Building Windows driver/runtime and SynKinect Studio
echo Project root: "%ROOT%"
echo.
echo One or more required binaries are missing, or a rebuild was requested.
echo The complete project will be compiled now.
echo.

set "REMOLD_BUILD_PARENT=1"
set "REMOLD_FULL_BUILD=1"
call "%DRIVER_BUILD%"
if not "%ERRORLEVEL%"=="0" goto :build_failed

call "%STUDIO_BUILD%"
if not "%ERRORLEVEL%"=="0" goto :build_failed

call :check_artifacts
if defined MISSING (
  echo ERROR: build completed without required artifact "%MISSING%"
  goto :build_failed
)

echo.
echo Build completed successfully.
if "%BUILD_ONLY%"=="1" exit /b 0

:install
set "PSModulePath=%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%PSModulePath%"
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File "%ROOT%scripts\windows\Setup.ps1" %SETUP_OPTION%
exit /b %ERRORLEVEL%

:root_missing
echo ============================================================
echo  Kinect Remold
echo ============================================================
echo.
echo ERROR: the Kinect Remold project root could not be located.
echo Launcher directory:
echo   "%SCRIPT_DIR%"
echo.
echo Extract the complete project before running it. Wrapper folders created
echo by repeated ZIP/7z compression are supported, but the project tree must
echo remain complete.
echo.
pause
exit /b 2

:incomplete
echo ============================================================
echo  Kinect Remold
echo ============================================================
echo.
echo ERROR: the project tree is incomplete or required build scripts are missing.
echo Project root:
echo   "%ROOT%"
echo Extract the complete project to a normal folder and run this launcher again.
echo.
pause
exit /b 2

:build_failed
echo.
echo ============================================================
echo  BUILD FAILED
echo ============================================================
echo.
echo Review the messages above. Build logs are normally under:
echo   %LOCALAPPDATA%\Kinect Remold\Work\windows\logs
echo.
pause
exit /b 1

:check_artifacts
set "MISSING="
for %%F in (
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\KINECT.cmd"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\camera\Kinect360RemoldCameraBridge.exe"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\device\Kinect360RemoldBroker.exe"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\audio\Kinect360RemoldAudioBridge.exe"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\webcam\Kinect360RemoldCameraSource.dll"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\webcam\Kinect360RemoldWebcam.exe"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\runtime\Kinect360RemoldCameraIp.exe"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\tools\Kinect360RemoldSetup.exe"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\system\Install.ps1"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\system\Uninstall.ps1"
  "%ROOT%binaries\windows\drivers\kinect-one-remold\Install.ps1"
  "%ROOT%binaries\windows\drivers\kinect-one-remold\KinectOneRemoldService.exe"
  "%ROOT%binaries\windows\drivers\kinect-one-remold\kinectoneremoldwinusb.cat"
  "%ROOT%binaries\windows\drivers\kinect-one-remold\KinectOneRemoldWinUSB.inf"
  "%ROOT%binaries\windows\drivers\kinect-one-remold\KinectRemoldDriver.cer"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\audio\kinect360remoldaudio.cat"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\audio\Kinect360RemoldAudio.inf"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\camera\kinect360remoldcamera.cat"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\camera\Kinect360RemoldCamera.inf"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\control1473\kinect360remold1473control.cat"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\control1473\Kinect360Remold1473Control.inf"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\control1517\kinect360remold1517control.cat"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\control1517\Kinect360Remold1517Control.inf"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\device\kinect360remolddevice.cat"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\device\Kinect360RemoldDevice.inf"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\nui\kinect360remoldnui.cat"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\drivers\nui\Kinect360RemoldNui.inf"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\Kinect360RemoldDevelopment.cer"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\system\Common.ps1"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\system\Kinect.ps1"
  "%ROOT%binaries\windows\drivers\kinect-xbox-360-remold\system\Product.psd1"
  "%STUDIO_EXE%"
  "%STUDIO_HOME%\app\SynKinectStudio.cfg"
  "%STUDIO_HOME%\app\SynKinectStudio.jar"
  "%STUDIO_HOME%\app\SynKinectStudio-module-api.jar"
  "%STUDIO_HOME%\app\core-4.4.6.jar"
  "%STUDIO_HOME%\app\gluegen-rt-2.5.0-natives-windows-amd64.jar"
  "%STUDIO_HOME%\app\gluegen-rt-2.5.0.jar"
  "%STUDIO_HOME%\app\jogl-all-2.5.0-natives-windows-amd64.jar"
  "%STUDIO_HOME%\app\jogl-all-2.5.0.jar"
  "%STUDIO_HOME%\app\onnxruntime-1.22.0.jar"
  "%STUDIO_HOME%\data\skeleton\movenet.onnx"
  "%STUDIO_HOME%\data\skeleton\rtmpose-hand.onnx"
  "%STUDIO_HOME%\data\scanner\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\data\acoustic\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\data\microphones\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\data\surveillance\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\data\interactivity\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\data\mocap\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\data\studio\resources\i18n\en-US.properties"
  "%STUDIO_HOME%\runtime\bin\javaw.exe"
) do (
  if not exist "%%~F" set "MISSING=%%~F"
  if "%%~zF"=="0" set "MISSING=%%~F"
)

exit /b 0
