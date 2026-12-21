# Tracking resources

RGB mode combines MoveNet for the body with RTMPose for detailed hands. Both use registered depth for 3D positions. Depth mode uses the separately supplied `SynSkeleton.onnx` for body and hands.

For depth mode, place the trained model at the following path relative to the Studio root.

```text
data/skeleton/SynSkeleton.onnx
```

The packaged application carries this directory to its runtime `data/skeleton/` folder. The model must expose the same interface described by `SynSkeleton_layout.json`: input `depth_metric` shaped `1x1x240x320` and a first output containing 58 keypoints as normalized X, normalized Y, metric Z in millimetres, and confidence.

If the selected body model cannot be loaded, no valid pose is published. Check the model and mode before restarting.

Copy the exported DepthAutoLearn V1 `SynSkeleton.onnx` file into this directory, or specify its path using the `synkinect.synskeleton.model` JVM property. The runtime input must use invalid depth `-2.0`, valid depth normalization `(mm-2200)/1800` clamped to [-1, 1.8], and a median of valid 2x2 samples for 640x480 inputs. The optional SynHand.onnx is not executed by this backend.

See [tracking mode and model installation](../../../../../docs/TRACKING-MODES.md).
