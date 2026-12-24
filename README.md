# HardLight

Draw a snowflake with two pinches, fan out a deck of cards or fold a crystal between your hands. HardLight tracks your hands and renders the effects locally.

[Try Snowflake](https://takisakura.github.io/HardLight/snowflake/) · [Try Crystal](https://takisakura.github.io/HardLight/) · [Install on Mac](docs/installation.md) · [Gesture guide](native/README.md) · [Architecture](docs/architecture.md)

## Choose a version

| What you want to try | Where to start | Live input |
| --- | --- | --- |
| Snowflake and Crystal in a browser | [Snowflake](https://takisakura.github.io/HardLight/snowflake/) · [Crystal](https://takisakura.github.io/HardLight/) · [Controls](docs/web.md) | Webcam or interactive preview |
| The original Snowflake chain and Crystal on Mac | [`snowflake` branch](https://github.com/TakiSakura/HardLight/tree/snowflake) · [Build instructions](docs/installation.md#original-webcam-snowflake) | Webcam only |
| All seven native modes on Mac | [`main` · 1.6.5](docs/installation.md#build-the-mac-app) | Webcam for Stack and Duo. Wired iPhone for the other five modes. |

Both Mac versions require Apple silicon and macOS 14 or later. You can preview every native mode without a camera.

## Cards in 1.6.5

Spread your hands to open the fan. Turn either wrist to tilt the cards, then close your right fist to shatter them. Switch between **Blue** and **Pink** without interrupting the gesture.

| Blue | Pink |
| --- | --- |
| ![Three silver emblems on blue cards](docs/media/cards-1.6.png) | ![The same emblems on rose cards with glowing edges](docs/media/cards-pink-1.6.5.png) |

The Mac runs hand tracking and draws the scene in Metal. The iPhone sends color and LiDAR depth over USB so your fingers can pass in front of the cards. Use [latency monitoring and gesture replay](native/README.md#latency-and-gesture-replay) to inspect a frame or compare settings on the same motion.

## Build the current Mac app

Install Xcode, open it once, then run the following in a local folder outside iCloud Drive.

```sh
git clone https://github.com/TakiSakura/HardLight.git
cd HardLight
bash native/build.sh
open native/build/HardLight.app
```

For your first live session, choose **Stack** and click **Start camera**. To try **Cards**, [install the iPhone companion](docs/installation.md#install-the-iphone-companion) first. The USB launcher currently selects exactly one paired iPhone 16 Pro Max.

## Seven native modes on main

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
| [Web guide](docs/web.md) | Standalone Crystal and Snowflake build, camera permissions and browser tests |
| [Snowflake development log](docs/snowflake.md) | How the chain interaction evolved across 22 builds |

## Model and runtime credits

The browser demo includes Google MediaPipe Tasks Vision and its hand landmark model. The Mac app uses a [Core ML conversion](native/convert.py) of the bundled landmark model. See the [runtime metadata](src/package/package.json) and [Apache 2.0 license for these components](src/LICENSE).
