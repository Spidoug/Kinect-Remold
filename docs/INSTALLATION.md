<div align="center">

# Installation

> Windows and Linux installation differ internally but converge on the same device-health semantics. See [Unified Kinect device contract](UNIFIED-DEVICE-CONTRACT.md).

### Install generated Kinect Remold runtimes without mixing build artifacts into the source tree

[Documentation](README.md) · [Quick start](QUICKSTART.md) · [Build](BUILD-DRIVERS.md) · [Compatibility](KINECT-COMPATIBILITY-MATRIX.md)

</div>

Kinect Remold separates **building** from **installing**. Build tools may download verified dependencies into user cache/work locations, while installation consumes only the generated bundle under `binaries/`.

The root entry points are `setup.cmd` on Windows and `bash ./setup.sh` on Linux. Run either with `--help` to list options. The `--rebuild` and `--build-only` options can be combined. Use `--uninstall` on its own. Driver control menus inside the individual driver folders remain separate.

## Windows

1. Run `setup.cmd`. It opens setup, including when all binaries are ready. Close Studio before updating.
2. Select **Install** for a new installation or **Update or repair** for an existing installation, then approve UAC. Setup copies Studio and both complete driver bundles to `%ProgramFiles%\Kinect Remold\Desktop` and creates a Start menu shortcut. Both installers run and can add local development certificates, services and device bindings. Check `%ProgramFiles%\Kinect Remold\Setup.log` if setup reports an error.
3. Follow the component status for Studio and each driver. **View log** opens the latest setup log. When setup finishes, open **SynKinect Studio** from the Start menu. Use **Kinect system and drivers** for later maintenance. For individual driver installation, run `setup.cmd --build-only` and use the controls in the generated module bundles.

Generated module bundles are published at:

```text
binaries\windows\drivers\kinect-xbox-360-remold\
binaries\windows\drivers\kinect-one-remold\
```

Persistent runtimes use one product root:

```text
C:\Program Files\Kinect Remold\kinect-xbox-360-remold\
C:\Program Files\Kinect Remold\kinect-one-remold\
```

Shared machine state uses `%ProgramData%\Kinect Remold\`, while build cache/work data uses `%LOCALAPPDATA%\Kinect Remold\`. The installer does not disable Secure Boot or Windows signature enforcement. The Xbox 360 runtime uses Microsoft inbox WinUSB and USB Audio facilities together with Remold user-mode services; Windows 11 uses the Media Foundation virtual-camera path and Windows 10 build 19041 or newer uses the local MJPEG image backend. The Xbox One module owns its separate WinUSB image transport.


## Linux

The combined x64 archive includes the Windows and Linux versions of Studio and both driver bundles. Linux user-space executables target Debian 12 x86-64 with glibc, libusb, ALSA, libjpeg and OpenCV 4.6. The archive includes a Linux Java 17 runtime. Extract the entire archive to a writable folder with permissions preserved and run `bash ./setup.sh` as your normal user.

On first use, setup builds the bundled v4l2loopback source for the running kernel. This step requires matching kernel headers and build tools. Setup can request administrator access and network access for missing distribution packages. If the native libraries are incompatible, setup rebuilds the drivers locally. Use `bash ./setup.sh --rebuild` for a full local build. The source archive contains no generated platform bundles.

1. Run `bash ./setup.sh`. Setup uses Zenity, KDialog or a terminal. Confirm and authorize installation through polkit or sudo. It installs the desktop bundle in `/opt/kinect-remold` and runs both driver installers. The setup log is `/var/log/kinect-remold-setup.log`.
2. Open **SynKinect Studio** from the applications menu. The Studio launcher writes logs to the user state directory. For individual driver installation instead, run `bash ./setup.sh --build-only` and choose the matching command below.

```bash
sudo binaries/linux/drivers/kinect-xbox-360-remold/INSTALL.sh
sudo binaries/linux/drivers/kinect-one-remold/INSTALL.sh
```

On both platforms, setup replaces managed application files and retains existing external modules unless the bundle supplies the same name. Back up custom changes before updating. An installation failure may leave Studio or one driver installed. Review the log and rerun setup to retry.

Installation paths are discovered from the host and may be overridden with `REMOLD_*` variables. The generated installers are offline installation boundaries: dependency resolution and compilation happen before installation. Linux keeps stable technical module paths such as `/usr/libexec/kinect360-remold` and `/usr/libexec/kinect-one-remold`; user cache/state/data folders use the `Kinect Remold` product directory below the applicable XDG root.

### Linux maintenance output

Linux maintenance uses one presentation layer at a time. When an action is started from SynKinect Studio, the Studio owns the action header and the module scripts run without a second banner. When a module control script is executed directly, it shows one `Kinect Remold - Linux control panel` header.

`Status` is informational: an installed runtime with no Kinect attached reports `Device: NOT DETECTED` without treating that absence as a driver failure. A resident module SDK endpoint may remain `READY` because the service is installed and waiting for hot-plug. After uninstall, the service/SDK endpoint are expected to be absent. Xbox One and Xbox 360 status commands therefore distinguish runtime availability from physical-device presence.

## Generation modules

**Kinect Remold — Xbox 360** covers Kinect 1414, 1473 and Kinect for Windows 1517, including its generation-specific audio, tilt, LED and accelerometer capabilities.

**Kinect Remold — Xbox One** covers Kinect v2 / Kinect for Xbox One imaging through its own WinUSB/libusb transport. It advertises only capabilities implemented by that runtime; Xbox 360-only controls are never exposed as cross-generation guarantees.

The source/build repository may be moved or deleted after installation because persistent services run only from installed operating-system locations, never from the repository tree.

## Reinstall and recovery

A reinstall should be performed through the generated platform installer rather than by manually replacing individual binaries. This keeps driver package, service, endpoint and certificate state synchronized.

For build-stage failures, use the [Build guide](BUILD-DRIVERS.md) before changing installed device state. Build logs are kept outside the authored source tree under the platform work directory.


## Reference console output

<table>
<tr>
<td align="center"><strong>Windows</strong><br>Driver setup and status are available in the Studio control panel.</td>
<td align="center"><img src="images/kinect-remold-install-linux.png" alt="Kinect Remold installation on Linux"><br><strong>Linux</strong></td>
</tr>
</table>

A successful first-generation installation is expected to finish with core, physical control, image output, Scanner transport and raw microphone transport operational. The optional IP camera may remain `DISABLED` by secure default. Kinect v2 is judged only against the capabilities its module actually advertises.

## Studio modules

The default folder for trusted module JARs is `modules` beside the Studio launcher. On Windows use `%ProgramFiles%\Kinect Remold\Desktop\applications\SynKinectStudio\modules`. On Linux use `/opt/kinect-remold/applications/SynKinectStudio/modules`. Copy JARs directly into this directory with administrator privileges and restart Studio. The installer preserves additional modules during updates unless a packaged file has the same name. Recordings, calibration and module output remain in writable user storage.

## Uninstall Studio and both drivers

Close Studio and reopen setup. On Windows, select **Uninstall**. On Linux, choose **Uninstall** in the dialog or enter `u` in the terminal. Confirm the removal and authorize administrator access. To go straight to this prompt without building or downloading dependencies, run `setup.cmd --uninstall` or `bash ./setup.sh --uninstall` from the extracted project. Use the same release for older installations that lack a file list.

Removal runs both driver uninstallers, including their service and system configuration cleanup. If either reports failure, setup retains the installed desktop bundle for another attempt. Check the setup log, restart if files are in use and retry. If an installed uninstaller is missing, reinstall the bundle first.

After successful driver removal, setup removes the menu shortcut and installed desktop files. It leaves personal profile folders, the extracted project, build tools and caches in place. Files added to the installed bundle are backed up under `%ProgramFiles%\Kinect Remold\Saved-*` or `/opt/kinect-remold-saved.*`. The setup log records the backup path. Back up any edits to bundled files yourself before removal.
