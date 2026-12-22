<div align="center">

# Quick start

### From source tree to a running Kinect Remold environment

[Documentation](README.md) · [Unified device contract](UNIFIED-DEVICE-CONTRACT.md) · [Installation](INSTALLATION.md) · [Build](BUILD-DRIVERS.md)

</div>

> **Target hardware:** first-generation Kinect 1414, 1473 and Kinect for Windows 1517, plus Kinect v2 / Kinect for Xbox One through the separate Kinect Remold — Xbox One runtime.

## Windows

1. Extract the source ZIP to a normal writable directory; wrapper directories and spaces in the path are supported.
2. Run `setup.cmd` from the extracted root. Missing components are built first.
3. Close Studio, choose **Install** or **Update or repair**, then approve administrator access to copy Studio and install both driver packages.
4. Open **SynKinect Studio** from the Start menu. For build-only and per-module options see [Installation](INSTALLATION.md).

The resident runtime reconciles hot-plugged Kinects by stable device identity. For first-generation Xbox 360 Kinects, Windows 11 can expose a Media Foundation virtual camera per device and Windows 10 build 19041 or newer uses the loopback-only local MJPEG image backend. Kinect One/v2 imaging is currently exposed through the Remold SDK/Studio transport rather than an operating-system virtual camera. Audio and control endpoints remain capability-driven per device.

> **Build note:** the native runtime and SynKinect Studio are built as separate stages. If a stage fails, fix that stage and rerun the root launcher; successfully generated native artifacts remain available for diagnosis and reinstall.

## Linux

1. Extract the source ZIP/TAR.GZ to a normal writable directory; wrapper directories and spaces in the path are supported.
2. Run `bash ./setup.sh` from the extracted root.
3. Close Studio, confirm the graphical or terminal prompt and authorize installation of Studio and both drivers.
4. Open **SynKinect Studio** from the applications menu.

Linux installation is performed only by the generated scripts. The source tree does not generate native package-manager packages.

## First tracking session

A standard build prepares MoveNet and RTMPose. Start with color and depth enabled and verify the selected sensor. See [Tracking modes](TRACKING-MODES.md) for the optional depth model and error messages.

## Device lifecycle

The Studio discovers devices through every registered driver-module SDK endpoint and merges them into one selector using the qualified identity `module-id + deviceId`. A Kinect remains represented while it is `Booting` or `Reconnecting`; controls are enabled only when their required endpoint reports ready.

## Studio preferences

The language selected in the Studio top bar is stored per operating-system user and restored on the next launch. Packaged locale and configuration files are not modified.

## Next steps

- Need a clean install/reinstall path? Continue with [Installation](INSTALLATION.md).
- Need to understand the Broker, CameraBridge and AudioBridge boundaries? Read [Architecture](ARCHITECTURE.md).
- Need exact model behavior? Read the [Compatibility matrix](KINECT-COMPATIBILITY-MATRIX.md).
