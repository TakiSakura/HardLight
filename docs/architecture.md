# How HardLight turns a hand pose into light

[System diagram](../README.md#system-architecture) · [Installation](installation.md) · [Gestures](../native/README.md)

The Mac owns hand tracking, interaction state and rendering. The iPhone supplies synchronized color, depth and calibration for the modes that need metric distance. This division lets the same renderer work with a regular Mac camera, a wired depth stream or a simulated preview.

## Capture and transport

**Stack and Duo** use [AVFoundation](../native/Camera.swift). The camera selector favors frame rate up to 120 fps. A Metal depth buffer orders virtual surfaces, while the hand model provides relative depth cues.

**Crystal, Snowflake, Spatial, Cards and Spin** use [ARKit scene depth](../native/iPhone/Diagnostics.swift). The phone takes the image, depth map, camera intrinsics and timestamp from one AR frame. Frames without depth are skipped. A delivered depth map can contain uncertain or missing samples.

[SpatialUSB.swift](../native/Spatial/SpatialUSB.swift) launches the companion through Xcode's devicectl, matches its device identifier through the Mac USB multiplexing service and connects to port 49236. The two processes exchange a per-launch token and the KCF1 marker, transfer three warm-up buffers and exchange timing messages. The live stream has no Wi-Fi fallback. This integration depends on the device tools and the local USB service.

### Live frame layout

After warm-up the receiver reads an 80-byte header containing ten Double values, including sequence, capture timestamp, format and depth dimensions. The [decoder](../native/Spatial/SpatialSession.swift) expects these payload fields in order.

| Field | Representation | Bytes |
| --- | --- | ---: |
| Color | 1920 × 1440 full-range NV12 | 4,147,200 |
| Optical depth | 256 × 192 Float32, meters | 196,608 |
| Intrinsics | Four Float32 values, fx, fy, cx, cy | 16 |
| Confidence | 256 × 192 UInt8, first byte 255 indicates unavailable | 49,152 |
| **Payload** | | **4,392,976** |

At the target of 60 frames per second, payload alone is 263.58 MB/s. Headers, acknowledgments and USB overhead add traffic. This calculation describes the required data rate. Actual delivery varies with the device and connection.

The receiver acknowledges a complete packet before handing it to the processing queue. Two slots bound work in flight. If both are occupied, the session skips the incoming frame so old poses cannot accumulate in a long queue. Video stays in memory during live use. The phone's separate diagnostics can retain test summaries.

## From pixels to a palm

1. [Tracking.swift](../native/Tracking.swift) uses Vision to find or recover a hand. Core Image prepares oriented crops. A [converted MediaPipe model](../native/convert.py) predicts 21 landmarks per hand with Core ML. Core ML selects the compute devices.
2. [Fingertips.swift](../native/Fingertips.swift) follows small image patches around the fingertips to refine display positions. Gesture thresholds use the underlying joints.
3. [PalmFit.swift](../native/Spatial/PalmFit.swift) fits a palm surface using depth samples. [Metric.swift](../native/Spatial/Metric.swift) converts a pixel and its optical depth into a point in camera space. The overlay mirrors X, so the solver mirrors the principal point as well.
4. [WholeHand.swift](../native/Spatial/WholeHand.swift) and [EdgePalm.swift](../native/Spatial/EdgePalm.swift) use wrist and knuckle geometry to infer the palm side when the camera sees the back or edge of the hand. [PalmOrigin.swift](../native/Spatial/PalmOrigin.swift) places the contact point on the estimated palm surface.

For a mirrored pixel (u, v) and optical depth Z, the local coordinates in meters are

```text
X = (u - (1920 - cx)) * Z / fx
Y = (v - cy) * Z / fy
Z = optical depth
```

A hidden palm is an estimate. Hands crossing, fingers covering one another and edge-on silhouettes can make the direction ambiguous. Brief gaps can use recent motion. Sustained loss requires a new observation.

## Interaction geometry

**Cards and Spatial.** [SpatialGesture.swift](../native/Spatial/SpatialGesture.swift) constructs a cubic Bézier curve from two palm contacts and their directions. [PalmBlend.swift](../native/Spatial/PalmBlend.swift) smooths rotation and control handles while [MotionLock.swift](../native/Spatial/MotionLock.swift) handles changes in motion. Sampling by distance along the curve keeps neighboring objects evenly spaced through bends. Cards reserves a gap at each palm, uses finger direction to orient the long edges and interpolates the intermediate rotations. Separating the bend from the end positions limits jitter amplification across a wide fan.

**Card faces.** [Renderer.swift](../native/Renderer.swift) rasterizes the common frame and the three centre outlines into separate layers of a single-channel mipmapped texture. [Light.metal](../native/Light.metal) selects the centre from each card’s persistent deal layer modulo three. Rotating a card reveals the original interlaced back. All four masks are created at renderer startup.

**Snowflake.** [SnowBody.swift](../native/Spatial/SnowBody.swift) estimates the body position. [SnowOrbit.swift](../native/Spatial/SnowOrbit.swift) uses it to locate a circular path. After the sweep transition, the chain grows along a fixed arc. A raised shoulder does not continuously reshape the orbit.

**Crystal and Spin.** [CrystalDepth.swift](../native/Spatial/CrystalDepth.swift) handles contact between the fingers and the folding panels. [PalmSpin.swift](../native/Spatial/PalmSpin.swift) turns successive wrist twists into angular motion and lets the flake coast after the hand stops.

## Visibility and rendering

[Renderer.swift](../native/Renderer.swift) submits geometry and camera textures to [Light.metal](../native/Light.metal). Virtual depth testing orders the overlapping meshes. For real hands, [Occlusion.swift](../native/Spatial/Occlusion.swift) and [HandShield.swift](../native/Spatial/HandShield.swift) combine depth and hand geometry so foreground fingers can cover the effect. Temporal stabilization reduces rapid changes at nearly equal depths. Narrow gaps remain difficult because one depth pixel spans several color pixels.

To inspect the mask, hold a pose in Spatial and press **O**. Comparing Stack with Spatial also changes the gesture logic and geometry, so that comparison cannot isolate the effect of depth alone.

## Verification

After [building the app](installation.md), run these commands from the repository root in a graphical Mac session. Neither check needs a phone or camera.

```sh
cd native
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --cards-preview
swiftc -O -target arm64-apple-macos14.0 -parse-as-library \
  Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift \
  Gesture.swift Renderer.swift Camera.swift Rate.swift Spatial/*.swift \
  Tools/Spatial/*.swift -o build/testSpatial
build/testSpatial
```

The smoke test opens a preview window. The [spatial suite](../native/Tools/Spatial/TestSpatial.swift) exercises synthetic trajectories, edge-on palms, finger masks, card alignment, orbit stability and spin inertia. See the [native test guide](../native/README.md#rebuild) for additional checks and live device commands.

Run the clock, take file and replay tests in native/ with the following commands.

```sh
swiftc -target arm64-apple-macos14.0 -parse-as-library \
  Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift \
  Gesture.swift Renderer.swift Camera.swift Rate.swift Spatial/*.swift \
  Tools/TestReplay.swift -o build/testReplay
build/testReplay
```

**Latency and replay.** [Rate.swift](../native/Rate.swift) matches each trace to its drawable. [GestureTape.swift](../native/Spatial/GestureTape.swift) stores timestamped solver inputs after hand tracking. The same SpatialSolver handles live and replay frames in depth modes. Replay passes only the last 245,776 bytes of the metric payload. The RGB pipeline uses the original Gesture state machine without camera pixels. See [controls, timing definitions and privacy](../native/README.md#latency-and-gesture-replay).

**Reading the counters.** Capture, tracking and rendering can run at different rates. A 60 fps stream has a 16.7 ms frame interval. Measuring motion-to-display latency separately requires observing a physical movement and its displayed response against a shared clock.
