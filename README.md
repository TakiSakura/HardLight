# HardLight

**Snowflake · macOS 0.5.21** — [Build and run the native app](native/README.md) on Apple silicon. Pinch to draw a snowflake, sweep your palm to grow a curved chain, then close your fist to shatter it. The browser demo below features Crystal mode.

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
