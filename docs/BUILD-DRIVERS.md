<div align="center">

# Build

### Reproducible native runtimes and SynKinect Studio from a clean source tree

[Documentation](README.md) · [Quick start](QUICKSTART.md) · [Installation](INSTALLATION.md)

</div>

The repository keeps generated binaries, downloaded toolchains and temporary build work outside the authored source tree. Platform launchers detect missing outputs, prepare dependencies, build native modules and then build SynKinect Studio as a separate stage.

## First release

The repository VERSION file sets the release to 1.0. PROJECT_METADATA.json identifies this as release 1. The Studio launcher, both Studio JAR manifests and the native Windows driver components carry this version. Windows fixed file version fields and INF packages use the four-part form 1.0.0.0. Installation dates, protocol numbers, calibration formats, firmware and third-party packages keep their own identifiers.

Windows driver, Studio and SDK bundles include VERSION.txt. Linux bundles include VERSION. The build does not add a release label to the application window. When replacing an older checkout, rebuild the application and drivers together so cached binaries receive the new metadata.

## Launcher options

Run the root `setup.cmd` or `setup.sh` launcher to open setup once the application and drivers are built. Use `--build-only` to exit before setup and `--rebuild` to force compilation. Combine both for a fresh build without installation. The installer never starts Studio automatically.

Both platforms stage the Studio module API, MoveNet and RTMPose Hand. See [tracking configuration](TRACKING-MODES.md) and [regression checks](../tests/README.md). Generated files live under `binaries/` and can be replaced during a rebuild.

## Windows

Run `setup.cmd` from the extracted project. On a first build, the launcher runs `scripts/windows/Prepare-Build.ps1` before either driver module. To prepare prerequisites separately, run the following from the project root.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/windows/Prepare-Build.ps1
```

1. The native setup checks MSBuild, x64 C++ tools and Windows SDK/WDK. If incomplete, it uses the WinGet configuration in `drivers/modules/kinect-xbox-360-remold/windows/source/build/wdk-vscommunity.dsc.yaml`. It can install Visual Studio Community or repair an existing installation. The Xbox One standalone build also requests this setup if its compiler is missing.
2. Windows reuses CMake 3.20 or later. Otherwise it downloads the CMake 4.4.4 x64 wheel from PyPI, verifies SHA-256 and extracts the native tools into the cache. Python is unnecessary. WinGet installs the x64 Visual C++ runtime if missing. The build attempts to register Microsoft App Installer if WinGet is unavailable.
3. Studio checks for a complete JDK or retrieves Microsoft OpenJDK, with WinGet as a fallback. It verifies the SHA-256 hashes of Processing core, JOGL, GlueGen, ONNX Runtime and both RGB models.
4. Studio packaging uses the Visual Studio x64 desktop CRT redistributable set when available. This prevents older JDK libraries from interfering with ONNX Runtime. Test the packaged runtime as described in [regression checks](../tests/README.md).
5. The full build then compiles the two driver modules, prepares firmware and catalogs, and packages the Studio application. The driver-only entry point skips Studio preparation. Driver installation remains a separate operation.

**Studio publication.** The Windows build prepares a separate application image, copies external modules, then swaps the image into place. If the final move fails, the builder restores the previous image. Both platforms stage downloaded models in the application bundle. Keep custom models and edited resources backed up before rebuilding.

**After a WinGet installation.** The launcher checks portable Kitware CMake packages directly when the current terminal has an older PATH. It also puts the Windows PowerShell module directories first for the build process so that a PowerShell 7 parent cannot hide the certificate provider. The parent environment remains unchanged.

A nonzero WinGet configuration code triggers a second native toolchain check, except on cancellation or a required restart. If a prerequisite still fails, the launcher stops before compiling drivers. The camera build extracts the verified media source from the bundled Microsoft sample archive. To shorten staging paths further, set `REMOLD_WORK_ROOT` to a short writable directory dedicated to this build.

**Bundled dependencies.** No build step requires a GitHub download. Keep the third_party directory intact. Windows and Linux verify the JOGL and GlueGen JARs in third_party/jogamp before copying them. The Windows camera uses third_party/Windows-Camera-MediaSource.zip. Linux builds its virtual camera from third_party/v4l2loopback-0.15.4.tar.gz. Restore missing or damaged files from the source package. Other prerequisites still need network access on a fresh system.

**Administrator prompt.** Launch normally. If the native toolchain is incomplete, only its setup script requests elevation before WinGet configures Visual Studio components and the WDK. A successful Community or SDK install alone does not satisfy the compiler check. If you cancel elevation or the installer (1223 or 1602), setup stops without attempting another repair. Run the launcher again when ready. Exit 3010 means Windows needs a restart. Existing components are checked again on the next run.

**System changes.** Setup uses WinGet configuration and package agreement acceptance flags. It may require internet, Windows elevation, trust prompts and a restart. Review the configuration and component licenses before launching. If Windows requires a restart, reboot and run the launcher again. The build does not bypass TLS or driver signature checks. For details see [Microsoft WDK setup](https://learn.microsoft.com/en-us/windows-hardware/drivers/install-the-wdk-using-winget) and [WinGet registration](https://learn.microsoft.com/en-us/windows/package-manager/winget).

To run the isolated preflight tests without installing any packages, run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/Test-Toolchain.ps1` from the project root.

Run:

```bat
setup.cmd --build-only
```

The Windows pipeline detects Visual Studio C++, the Windows SDK/WDK and required build tools; builds each driver module; validates INF/catalog generation; signs development packages where configured; publishes SDK/runtime outputs under `binaries\windows\`; and then builds SynKinect Studio.

A driver build and a Studio build are independent success boundaries. If the native runtime succeeds but `javac` fails, the driver package remains a separate artifact and the overall launcher correctly reports failure for the complete product build.

Generated paths:

```text
binaries\windows\drivers\<module-id>\
binaries\windows\sdk\<module-id>\
binaries\windows\applications\SynKinectStudio\
```

## Linux

Run:

```bash
bash ./setup.sh --build-only
```

The Linux build resolves required development packages, prepares the verified Kinect UAC firmware input, builds the native runtime and kernel-specific virtual-camera dependency, publishes generated driver/SDK outputs, and builds the Studio launcher/runtime bundle. Installation is performed later by the generated `INSTALL.sh` and does not repeat build-time downloads or compilation.

Generated paths:

```text
binaries/linux/drivers/<module-id>/
binaries/linux/sdk/<module-id>/
binaries/linux/applications/SynKinectStudio/
```

## Build isolation

Authored source remains under `applications/`, `drivers/`, `scripts/` and `docs/`. Generated outputs go to `binaries/`; caches, downloads, intermediate objects and logs use operating-system work/cache locations resolved at runtime. On Linux, the root launcher verifies that the repository `binaries/` publication tree is writable before compilation. The permission logic is account-independent: no username or group is hard-coded. If an extracted archive leaves `binaries/` read-only, the launcher first attempts a normal owner-mode repair with `u+rwX`; if the operating system denies that operation, the launcher stops and prints generic UID/GID-based repair commands for whichever account is actually running the build. It never silently changes ownership with elevated privileges.

This separation is intentional: a clean source archive should not need to contain downloaded Microsoft packages, extracted firmware, compiler outputs or generated driver catalogs.

## Kinect Remold — Xbox One

`kinect-one-remold` is built as its own module and publishes its own runtime/SDK paths. It shares the generation-neutral Studio discovery contract but not the Xbox 360 USB implementation.

## Clean-build preflight

Before treating a build as releasable, verify all of the following:

- native module compile/link completes;
- INF validation and catalog generation complete where applicable;
- generated package signing state is explicit;
- expected `binaries/` outputs are present;
- Studio compilation and runtime generation complete independently;
- no generated binary or downloaded dependency has leaked back into authored source directories.

Build results belong in the generated platform logs, not in the architecture documents. Keep the documentation focused on reproducible commands, expected outputs and stable runtime behavior.
