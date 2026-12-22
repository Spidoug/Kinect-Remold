# Configure body and hand tracking

[Quick start](QUICKSTART.md) · [Model contracts](SKELETON-3D-ARCHITECTURE.md) · [Tests](../tests/README.md)

Interactivity, Motion Capture and SDK subscribers use the same tracking configuration. Choose the mode before opening the session.

| Mode | Sensor input | Files under `data/skeleton/` | How to obtain them |
|---|---|---|---|
| `rgb` (default) | Synchronized RGB and registered metric depth | `movenet.onnx` for 17 body landmarks and `rtmpose-hand.onnx` for 21 landmarks per detected hand | Both Studio builders fetch and verify the pinned models in `config/build.env`. |
| `depth` | Metric depth | `SynSkeleton.onnx` for 58 landmarks | Supply a compatible Kinect DepthAutoLearn export. |

## Configure the source before packaging

Run these commands from the project root. Use Python 3.9 or newer. On Linux the interpreter may be named `python3`. Replace the example model path with a real file.

```sh
python scripts/configure_tracking.py --mode depth --model "/path/to/SynSkeleton.onnx"
```

To return to RGB after a successful Studio build, run the following command.

```sh
python scripts/configure_tracking.py --mode rgb
```

The helper edits `applications/processing/SynKinectStudio/data/skeleton/config/config.properties` and checks that the selected body model exists at its default location. It checks the extension and size of supplied files. Studio checks the model interface at load time. The helper does not install RTMPose or modify an existing packaged application.

Rebuild with `setup.cmd --rebuild --build-only` on Windows or `bash ./setup.sh --rebuild --build-only` on Linux. Restart the newly built Studio. The builders stage both pinned RGB models even for a depth configuration. They can replace a local file named `movenet.onnx`. For a custom body model, use a distinct filename and set `tracking.rgbModel` or `tracking.depthModel` relative to the Studio root. The helper targets the default names only.

## Diagnose a missing pose

1. Check the active package under `binaries/<platform>/applications/SynKinectStudio/data/skeleton/`. Confirm the mode in `config/config.properties` and check model filenames and case.
2. If a JVM property named `synkinect.synskeleton.model` points to an existing file, it overrides the body model for either mode. Remove unintended overrides.
3. If loading fails, compare tensor names, shapes and types with the [model contracts](SKELETON-3D-ARCHITECTURE.md). On Windows check the x64 Visual C++ runtime, including `msvcp140_1.dll`. A successful Java compilation alone does not confirm native inference.
4. For `waiting_for_synchronized_rgbd`, check both streams and registration. Missing depth can suppress individual 3D landmarks. A missing hand session can leave body tracking available without detailed fingers.
5. Test with the [regression suite](../tests/README.md) before evaluating live performance. The tracker does not switch automatically to the other backend.
