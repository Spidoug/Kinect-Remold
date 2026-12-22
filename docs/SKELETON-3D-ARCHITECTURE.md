# Body and hand tracking architecture

RGB mode combines MoveNet for the body with RTMPose for detailed hands. Both use registered depth for 3D positions. Depth mode uses the separately supplied `SynSkeleton.onnx` for body and hands. See [tracking setup](TRACKING-MODES.md).

## RGB path

The Studio worker pairs color and metric depth. The default MoveNet accepts NHWC UINT8 RGBA with a dynamic batch and a 192 × 192 image. Studio sends one image with opaque alpha. A square INT32 RGB input is also supported. The expected output is FLOAT `[1,1,17,3]` in Y, X, confidence order.

The hand stage crops each eligible wrist region using forearm direction. RTMPose receives FLOAT `[1,3,256,256]` and returns horizontal and vertical SimCC distributions. The pinned model produces 21 landmarks with 512 bins per axis. The tracker searches for nearby registered depth before publishing metric points. A missing hand session does not disable MoveNet.

## Depth path

The model is stored at:

```text
applications/processing/SynKinectStudio/data/skeleton/SynSkeleton.onnx
```

Packaged builds copy the same file to `data/skeleton/SynSkeleton.onnx` beside the Studio runtime. The model interface is documented by `SynSkeleton_layout.json`.

Input:

- `depth_metric`
- shape `1 × 1 × 240 × 320`
- depth values use the same normalization as the KinectDepthAutoLearn trainer.

Primary output `keypoints` with shape `[1,58,4]`

- 58 landmarks
- each landmark is `[x_normalized, y_normalized, z_mm, confidence]`
- 16 head/body landmarks
- 21 left-hand landmarks
- 21 right-hand landmarks

The model may additionally expose structural `segments` and `endpoints`; the Studio pose API is driven by the landmark output.

## Processing path

`BodyTrackingSession` acquires the newest metric Depth frame and sends it to `SkeletonProcessingSession`. `SynSkeletonOnnx.pde` resizes the depth input to 320×240, runs ONNX Runtime, and converts every observed landmark back to the active device's depth geometry.

The output Z value is metric millimetres. XY is mapped to the current depth frame and deprojected with the selected Kinect's calibration. This produces the camera-space XYZ used by all Studio modules.

The model directly supplies head, shoulders, elbows, wrists, hips, knees, ankles and both 21-landmark hands. The Remold canonical API also needs shoulder-center, spine, hip-center, body-level hand, foot, hand-tip and thumb anchors. Those are derived only from currently observed SynSkeleton landmarks. They are topology adapters, not an independent pose estimator.

## No alternate pose fallback

If the selected body model fails, tracking cannot publish a valid pose. No geometric solver replaces it. Missing detailed fingers are not synthesized.

A light temporal filter may smooth a landmark that is observed in consecutive frames. It never turns an unobserved current-frame hand into a rendered hand.

## Body cloud

Depth still provides the metric 3D surface shown in Body3D. The presentation cloud is selected around the current neural skeleton using joint/bone support distances. The point cloud is diagnostic/presentation evidence only and does not solve or replace the pose.

## Consumers

The same `SkeletonPose3D` snapshot is consumed by:

- Body3D visualization;
- Interactivity and desktop control;
- Motion Capture, VMC/OSC/JSON/WebSocket and BVH;
- module SDK body-tracking subscribers.

The selected backend supplies a common pose format to these consumers.

## Build dependency

SynKinect Studio packages Microsoft ONNX Runtime Java. The Windows and Linux Studio build scripts download the pinned ONNX Runtime version declared in `config/build.env` and place the runtime JAR beside the Studio application JAR.
