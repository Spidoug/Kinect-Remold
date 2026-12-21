# Hands and fingers

RGB mode combines MoveNet for the body with RTMPose for detailed hands. Both use registered depth for 3D positions. Depth mode uses the separately supplied `SynSkeleton.onnx` for body and hands. See [tracking modes](TRACKING-MODES.md).

Each hand has 21 landmarks, one wrist and four points on each finger. RGB landmarks need valid depth for conversion to camera-space XYZ.

## Visibility rule

Detailed hand tracking depends on current observations. In RGB mode the hand crop requires a usable wrist and elbow. A body-level wrist alone cannot provide finger positions.

Derived palm/body-hand anchors are created only from currently observed model landmarks. If the hand leaves the field of view or the model stops observing it, detailed hand rendering stops.

## Stability

For landmarks observed in consecutive frames, the Studio applies a light confidence-aware temporal smoothing. Large intentional motion is released quickly; sub-centimetre jitter is damped. Missing current-frame landmarks are not recreated by the filter.

## Interactivity

Interactivity consumes the same hand data used by Body3D and Motion Capture. `Body / hands` uses body-level hand anchors derived from the neural hand/wrist evidence. `Hands & fingers` exposes the detailed 21-landmark hand when available. `Auto` selects the appropriate representation without switching to another detector.
