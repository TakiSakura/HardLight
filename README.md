# HardLight

[Run the macOS app](native/README.md) · [Snowflake development log](#snowflake-development-log) · [Try Crystal in your browser](https://takisakura.github.io/HardLight/)

## Snowflake development log

**22 native builds · 0.5.0–0.5.21 · December 23, 2026**

Pinch with both hands to draw a snowflake. Open one palm and sweep it across your chest to grow a curved chain. Reverse the sweep to fold the chain back, or close your fist to shatter it.

The first build had the full gesture sequence. The next 21 iterations focused on what happens between gestures, especially when a hand pauses, changes direction or briefly disappears from view.

### 1. Drawing the first snowflake

| Version | Change |
| --- | --- |
| 0.5.0 | Added Snowflake alongside Crystal in the native app. The interaction runs through Pinch, Draw, Bloom, Sweep, Chain and Shatter. |
| 0.5.1 | Tied crystal growth to the distance between the two pinches. Holding still pauses growth and moving closer reverses it. Thickened the three central lines and softened their glow. |
| 0.5.2 | Anchored the first flake in place. As the palm moves away, each new flake opens from its own center along the thread. |
| 0.5.3 | Gave every flake the same underlying radius and placed the first flake on the same curved surface as its neighbors. Added a dead zone around the first flake so small palm adjustments would not start a chain. |

### 2. Wrapping the chain around the user

| Version | Change |
| --- | --- |
| 0.5.4 | Projected the chain into depth so distant flakes appear smaller. Once Chain begins, horizontal palm travel controls extension and retraction without another dead zone. |
| 0.5.5 | Used the estimated midpoint between the shoulders to position the arc. The nearest flakes pass in front of the torso while the ends recede on either side. |
| 0.5.6 | Fixed the arc, flake positions and orientations at chain entry. Moving the hand up or down no longer tilts the entire chain. |
| 0.5.7 | Replaced the abrupt change in size and angle with a 320 ms transition. The first flake turns onto the arc without moving its center. |

### 3. Keeping motion continuous

| Version | Change |
| --- | --- |
| 0.5.8 | Made the initial turn follow horizontal palm travel. An unfinished turn can pause or reverse. Once complete, it stays locked through retraction. Improved tracking of the controlling hand after brief interruptions. |
| 0.5.9 | Let neighboring flakes grow at the same time. The next thread can extend while the previous flake is still opening. |
| 0.5.10 | Let scale change slightly ahead of rotation and curvature during the transition from Sweep to Chain. This softened the turn while keeping the shared tip connected. |
| 0.5.11 | Bridged brief drops in pinch confidence for up to 80 ms during Draw. If one hand disappears, a local image patch helps track the missing endpoint. Both hands must return before Bloom can begin. |

### 4. Distinguishing intent from tracking noise

| Version | Change |
| --- | --- |
| 0.5.12 | Required a tight fist held for about 120 ms to prevent a partly closed hand from shattering the chain. This also made some deliberate fists hard to register. |
| 0.5.13 | Smoothed each pinch endpoint independently on both axes. Small movements receive more damping than large pulls, reducing visible jitter while keeping fast gestures responsive. |
| 0.5.14 | Recalibrated fist detection for frontal and side views. The revised check uses at least three consecutive observations spanning 50 ms or more and allows the thumb to rest across the index finger. |

### 5. Shaping individual branches

| Version | Change |
| --- | --- |
| 0.5.15 | Spread growth over a longer pull. The center begins forming at about 0.65 palm widths and the flake reaches full size at four palm widths. |
| 0.5.16 | Staggered the four side branches in diagonal pairs. Each grows at a different pace, but all four finish at the same radius. |
| 0.5.17 | Let each bare branch extend to roughly two thirds of its radius before its inner diamond opens. The outer facet follows at about three quarters. |
| 0.5.18 | Opened the leaves along the pinch axis while the four side branches extend. This gives the center a head start while the smaller facets are still forming. |

### 6. Synchronizing neighboring flakes

| Version | Change |
| --- | --- |
| 0.5.19 | Reused the first flake’s growth sequence for every flake in the chain. Each new thread stays connected to the previous tip as the crystal expands around its midpoint. |
| 0.5.20 | Separated the main axis from the four side branches. Only the axial leaves grew during the first diameter of travel. The branches then opened over the next 0.6 diameters. |
| 0.5.21 | Started the side branches at **82%** of the current axis. They now unfold over **1.18 flake diameters** and finish just as the next axis reaches full length. A short pull beyond the final tip completes the last flake. |

The [Swift gesture and geometry code](native/Snow.swift) maps hand movement to growth. The [Metal shader](native/Light.metal) draws the branches and facets. [Snowflake tests](native/Tools/TestSnow.swift) check reversal, shared tips and the timing of branch growth using offscreen renders.

## Crystal for the web

[**Try HardLight in your browser**](https://takisakura.github.io/HardLight/)

Pinch a thread of light between your fingers, stretch it into a triangle, then turn your wrists to fold it into a translucent blue crystal. Balance it on your palm and close your fist to make it disappear.

![A translucent cyan crystal with softly glowing edges in the HardLight preview](preview.png)

## Try it

Open the [live demo](https://takisakura.github.io/HardLight/) in a recent desktop version of Chrome or Edge. The first load downloads about 24 MB, including the hand tracking model.

- **Preview without a camera** — Select **Preview**. Drag to rotate the crystal and scroll to zoom. Use the timeline to study the gestures.
- **Use your hands** — Select **Start camera** and allow camera access. Choose a camera in the side panel and keep both hands and wrists in view. Select **Stop camera** to release the camera.
- **Run offline** — Choose **Code → Download ZIP**, extract it and open `HardLight.html`. The model and runtime are embedded in that file.

## Gesture guide

In the mirrored view, the hand on the right starts as **A** and the hand on the left as **B**. Select **Swap A / B** to swap roles. Press **Space** to restart.

| Stage | What to do |
| --- | --- |
| Draw a thread | Pinch thumb and index finger on each hand. Keep B low and lift A. |
| Stretch a face | Keep A pinched. Spread B’s thumb and index finger to move the two lower corners. |
| Change grip | Pinch B again and bring the two pinches close together. Wait for the guide to advance. |
| Weave | Move your hands apart. On each hand, use the thumb, middle finger and little finger to control three corners. |
| Fold | Turn your wrists inward and bring your hands together. Interlace your fingers until the two cones lock into place. |
| Hold and release | Open A and slowly move B away. Move or turn A to control the crystal. Close your fist to dismiss it. |

## Camera and privacy

MediaPipe processes video locally in your browser. HardLight requests video only and does not record or upload camera frames. It asks for 1080p at 60 fps when available and falls back to supported camera settings. Tracking tries the GPU first and can fall back to the CPU.

If tracking jumps, enable **Hand skeleton** to inspect the landmarks. Keep your wrists in frame and avoid prolonged finger overlap. The camera panel shows input, detection and rendering rates separately. Live tracking requires Web Workers and WebAssembly SIMD.

If the browser blocks the camera or worker when opening a local file, run the following command from the repository root and open [HardLight on localhost](http://localhost:8000/HardLight.html). On Windows, use `py` in place of `python3`. Use HTTPS when hosting remotely.

```sh
python3 -m http.server 8000 --bind 127.0.0.1
```

## Build and test

Edit the files in `src/`. Python 3 builds the standalone HTML, and Node.js 18 or later runs the simulated camera and gesture tests. No npm install is needed.

```sh
python3 src/build.py
node src/test-camera.cjs
node src/test-tracking.cjs
```

The build overwrites `HardLight.html`. Commit the rebuilt file with your source changes. GitHub Pages serves the root of `main`, where `index.html` opens the standalone demo.

| Files in `src/` | Purpose |
| --- | --- |
| `template.html`, `camera.css`, `panel` | Preview, controls and camera panel |
| `capture.js`, `worker.js` | Frame capture, scheduling and inference |
| `camera.js`, `contacts.js` | Hand assignment, gesture transitions, fingertip stabilization and recovery |
| `prism.js`, `optics.js` | Crystal facets, edge glow and finger occlusion |

## Third-party components

HardLight bundles Google MediaPipe Tasks Vision 0.10.22-rc.20250304 and the hand landmark model in `src/hand.task`. See the [runtime package metadata](src/package/package.json) and [Apache License 2.0](src/LICENSE).
