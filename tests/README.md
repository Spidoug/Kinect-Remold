# Regression tests

Run from the source root with Python 3.9+ and a JDK 17 or later. On Windows use PowerShell.

    python tests/test_project.py
    powershell -NoProfile -ExecutionPolicy Bypass -File tests/Run.ps1 -JdkHome "C:\jdk-17" -Lib "C:\Studio\app" -RuntimeHome "C:\Studio\runtime" -ModelHome "C:\Studio"

Replace the paths with the local JDK and Studio installation. Lib must contain Processing core, JOGL, GlueGen and ONNX Runtime as listed in config/build.env. The suite compiles SDK and Studio from source. RuntimeHome defaults to JdkHome. Use a compatible Java runtime with Microsoft VC++ x64 libraries available, including msvcp140_1.dll on PATH. ModelHome must contain data/skeleton/movenet.onnx and data/skeleton/rtmpose-hand.onnx matching the configured hashes. Omit ModelHome for a run without inference.

The launcher test uses stub files in a temporary directory. It does not install drivers or run Studio. The synthetic image and point tests do not establish actual sensor accuracy.

## What the suite checks

The Python suite checks local Markdown links, HTML image paths, heading fragments, fenced code blocks, configuration and consistency across VERSION, PROJECT_METADATA.json and Product.psd1. Both launchers are checked against the configured Java library versions. The Windows launcher rejects empty dependencies. The launcher test substitutes stub artifacts and a launch marker. On non-Windows hosts it is skipped.

The Java suite checks v3 calibration round trips, dimension checks, invalid and obsolete profiles, deletion, both fit paths, turntable coverage and image buffers. It also covers all six module registrations, surveillance reconnects, four-channel audio, WAV interleaving, AVI indexes, BVH export and gesture control recovery. With ModelHome it additionally checks model hashes, the hand-only filter, a missing RGB-D frame and both inference sessions. A SKIP line means inference was omitted. Synthetic inputs cannot establish landmark accuracy or physical tracking quality.

Run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/Test-Toolchain.ps1` for isolated native compiler setup scenarios. These tests simulate installer outcomes and do not modify the machine.

Run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/Test-Dependencies.ps1` to verify the six bundled JARs and the rejection of missing or corrupt dependencies without network access.

## Windows release verification

Build the complete source tree with setup.cmd --rebuild --build-only. From the project root run the following command.

    powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/Test-Release.ps1

The check reads the native resources, the launcher version, the INF directives, the catalog signer certificates, the SDK and package metadata files and both Java manifests. A signer certificate alone does not establish trust on another computer. Run device status checks separately on each supported sensor.

## Setup tests

Run powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/Test-Setup.ps1 to exercise staging, upgrades and installer failures using temporary files and simulated drivers. The launcher regression test in test_project.py substitutes a setup stub and verifies its exit status.

The setup fixtures also cover failed driver removal, residual driver packages, retries, shortcut removal, additional file backup and reinstallation. They never remove real drivers. The launcher tests check that `--uninstall` opens setup without building missing artifacts.

The launcher suite checks the flags supported by the root setup scripts and the resources required for all six built-in modules. The Studio tests exercise registration and sensor selection changes without opening hardware streams. The isolated setup test checks progress messages for both successful and failed driver operations.

## Windows virtual camera controls

Build the virtual camera using the Windows camera build script. In an x64 Visual Studio developer shell, compile the regression test against the generated headers in the prepared VirtualCameraMediaSource directory.

```cmd
cl /std:c++17 /EHsc /DNOMINMAX /I"%CAMERA_GENERATED_HEADERS%" tests\TiltTest.cpp /link ksuser.lib uuid.lib
TiltTest.exe
```

The test uses simulated face positions and motor feedback. It verifies automatic and manual tilt, zoom independence and motor direction without operating a device.
