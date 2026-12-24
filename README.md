# HardLight

Spread your hands to draw a fan of cards. Turn one wrist and the cards twist along a curve between your palms. Close your right fist to shatter the fan.

HardLight is a real-time hand tracking and rendering project for Apple silicon. The Mac runs hand inference and draws the scene in Metal. For five of the seven modes, an iPhone supplies color and LiDAR depth over USB so your hands can pass in front of virtual objects.

**1.6.5 · macOS 14+**  [Install](docs/installation.md) · [Architecture](docs/architecture.md) · [Gesture guide](native/README.md) · [Try Crystal in a browser](https://takisakura.github.io/HardLight/)

Use [Latency and gesture replay](native/README.md#latency-and-gesture-replay) to time each stage and compare solver settings on the same motion.

![Three silver emblems on matching blue cards](docs/media/cards-1.6.png)

*Three card faces rendered by Metal. All three share the same frame and reverse. Switch between Blue and Pink in the Cards controls.*

## Try it

- **Browser** — Open the [Crystal demo](https://takisakura.github.io/HardLight/) and select **Preview**. Drag to rotate, scroll to zoom, or use the timeline to inspect a gesture.
- **Mac** — Build from source with Xcode installed. Select any mode to see its preview without granting camera access.

```sh
git clone https://github.com/TakiSakura/HardLight.git
cd HardLight
bash native/build.sh
open native/build/HardLight.app
```

For your first live session, choose **Stack** and click **Start camera**. To try **Cards**, [install the iPhone companion](docs/installation.md#install-the-iphone-companion) first. The USB launcher currently selects exactly one paired iPhone 16 Pro Max.

## Seven native modes

| Mode | Live input | Gesture |
| --- | --- | --- |
| Stack | Mac camera | Tilt both hands to bow a row of snowflakes. |
| Duo | Mac camera | Carry one end of a chain and pull the other to change its length. |
| Crystal | iPhone RGB-D | Stretch a thread into panels, fold them together and balance the crystal on one palm. |
| Snowflake | iPhone RGB-D | Catch a flake and sweep it into an arc anchored around your body. |
| Spatial | iPhone RGB-D | Steer both ends of a 3D snowflake curve with your palms. |
| Cards | iPhone RGB-D | Spread 3–18 cards. The outer cards follow your fingers and the inner cards interpolate between them. |
| Spin | iPhone RGB-D | Twist your wrist to accelerate a hovering snowflake, then let it coast. |

## System architecture

```mermaid
flowchart TD
    A["iPhone · ARKit color + scene depth"] -->|USB| B["Mac · RGB-D receiver"]
    C["Mac camera · AVFoundation"] --> D["Vision + Core ML · 21 landmarks per hand"]
    B -->|Color| D
    B -->|Depth, confidence, intrinsics| E["3D palm pose and contact"]
    D --> E
    D -->|Stack and Duo| F["Gesture state and geometry"]
    E -->|Five spatial modes| F
    F --> G["Metal · geometry, occlusion and glow"]
    B -->|Depth and video| G
    C -->|Video| G
    G --> H["Mirrored live view"]
```

A small change in wrist angle can move the middle of a long fan by several centimeters. Cards filters the bend separately from the endpoints so the fan can stay steady while the outer cards follow your hands. The [technical guide](docs/architecture.md) traces a frame from capture to display and explains where this approach can fail.

## Explore the project

| Guide | Contents |
| --- | --- |
| [Installation](docs/installation.md) | Mac build, iPhone signing, USB pairing and troubleshooting |
| [Technical guide](docs/architecture.md) | Frame layout, tracking, pose estimation, occlusion and tests |
| [Native guide](native/README.md) | Gestures, shortcuts, performance counters and [version history](native/README.md#version-history) |
| [Web guide](docs/web.md) | Standalone Crystal build, camera permissions and browser tests |
| [Snowflake development log](docs/snowflake.md) | How the chain interaction evolved across 22 builds |

## Model and runtime credits

The browser demo includes Google MediaPipe Tasks Vision and its hand landmark model. The Mac app uses a [Core ML conversion](native/convert.py) of the bundled landmark model. See the [runtime metadata](src/package/package.json) and [Apache 2.0 license for these components](src/LICENSE).
