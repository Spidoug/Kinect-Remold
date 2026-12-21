# Third-party notices

Project authorship: Douglas Santana / @spidoug.

This document identifies third-party projects and build-time/runtime components referenced by Kinect Remold. It is an attribution/index document, not a new project-wide license grant.

## AI-assisted development

This project was developed and reviewed with assistance from **OpenAI ChatGPT, GPT-5.6 Sol**.

The AI assistant was used as an engineering aid for source-code review, debugging, refactoring, documentation, build/runtime analysis, UI consistency work, and generation of implementation changes. AI assistance does not replace project authorship, maintainership, testing responsibility, licensing obligations, or hardware validation. AI-assisted code remains subject to the same project review, build, test, attribution, and license requirements as human-written changes.

The repository does not require ChatGPT, an OpenAI API, or any AI service at build time or runtime. No OpenAI model weights or proprietary AI runtime components are distributed with this project.

## Processing Core

SynKinect Studio builds against **Processing Core 4.4.6**. The repository does not commit the JAR; the Studio build downloads the specified artifact and verifies its SHA-256 before use.

Upstream: https://processing.org/

## JogAmp / JOGL / GlueGen

The third_party/jogamp directory includes JOGL 2.5.0 and GlueGen Runtime 2.5.0, with Windows and Linux AMD64 native JARs. The jogl and gluegen subdirectories contain their license notices.

Upstream: https://jogamp.org/

## Microsoft Windows Camera reference

The bundled Windows-Camera-MediaSource.zip contains VirtualCameraMediaSource files from Microsoft Windows Camera revision 790ac218eba8b6995393e9cc9537dfd7730fdb83 and the MIT license. A copy is also available here.

- `licenses/MIT-Microsoft-Windows-Camera.txt`

The Windows native toolchain bootstrap also includes text snapshots of Microsoft Windows Driver Samples WDK WinGet/Visual Studio configuration files under `drivers/modules/kinect-xbox-360-remold/windows/source/build/`. They are retained as build metadata so the build uses a deterministic toolchain configuration without downloading mutable configuration text.

## Microsoft Kinect UAC firmware

Microsoft Kinect UAC firmware is not committed as a binary redistribution in this repository. The Windows build obtains **UACFirmware 01.02.709.00** from Microsoft Kinect for Windows Runtime v1.8, validates the Runtime installer and embeds the extracted firmware into AudioBridge. The normal Linux build obtains and verifies the same Runtime v1.8 package and extracts the exact same raw firmware; `KINECT_UAC_FIRMWARE` is an optional build-time offline source for that already-validated image. The Linux installer never downloads firmware.

External dependency identities and integrity pins used by the Windows native build are centralized in:

- `drivers/modules/kinect-xbox-360-remold/windows/source/build/Product.psd1`

The Microsoft Kinect body/skeleton runtime is not linked or used by SynKinect Studio. The Runtime v1.8 package is used here only as the official source for the Kinect UAC audio firmware path described above.

## v4l2loopback

The Linux build verifies the bundled v4l2loopback 0.15.4 source archive and compiles the kernel module locally. The archive contains the license and complete source.

Source distribution from [Debian](https://deb.debian.org/debian/pool/main/v/v4l2loopback/).

## WiX Toolset v3 build-time extractor

The Windows source build downloads the `wix` 3.14.1 NuGet package only as a build-time tool and uses its portable `dark.exe` to unpack the Microsoft Kinect Runtime v1.8 Burn bundle. WiX is not installed system-wide and is not included in the repository or installed Remold runtime.



## Marching cubes lookup tables

`applications/processing/SynKinectStudio/MarchingCubes.pde` contains the standard marching cubes edge and triangle lookup tables (W. E. Lorensen and H. E. Cline, 1987) in the layout published by Paul Bourke, *Polygonising a scalar field* (public domain). The values were transcribed from the copy distributed with PyMCubes (BSD 3-Clause, © 2012-2015 P. M. Neila). No other PyMCubes code is used.

## Tracking dependencies

Studio uses Microsoft ONNX Runtime Java. The source archive contains no trained weights. The builders retrieve MoveNet Lightning and RTMPose Hand separately. The artifact URLs, runtime version and model digests are recorded in [build.env](config/build.env). A depth model, if used, is supplied separately by the operator. Review the upstream terms for each artifact before redistributing an assembled application.

## Microsoft Visual C++ runtime

Windows Studio builds can include desktop x64 runtime libraries from the installed Visual Studio VC Redist directory. Review the applicable Visual Studio redistribution terms before sharing a binary build. The source archive does not contain these DLLs.
