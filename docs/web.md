# Snowflake and Crystal for the web

[**Grow a snowflake**](https://takisakura.github.io/HardLight/snowflake/) · [**Fold a crystal**](https://takisakura.github.io/HardLight/)

Switch between **Snowflake** and **Crystal** at the top of the page. You can change effects while the camera is running. Each switch starts a fresh gesture.

![A translucent cyan crystal with softly glowing edges in the HardLight preview](../preview.png)

## Try it

Open the [live demo](https://takisakura.github.io/HardLight/) in a recent desktop version of Chrome or Edge. The first load downloads about 24 MB, including the hand tracking model.

- **Preview without a camera** — Select **Play demo** or scrub the timeline. Drag across Snowflake to replay the growth and shatter. In Crystal, drag to rotate and scroll to zoom.
- **Use your hands** — Select **Start camera** and allow camera access. Choose a camera in the side panel and keep both hands and wrists in view. Select **Stop camera** to release the camera.
- **Run offline** — Choose **Code → Download ZIP**, extract it and open `HardLight.html`. The model and runtime are embedded in that file.

## Snowflake

This is the original [0.5.21 webcam sequence](https://github.com/TakiSakura/HardLight/tree/snowflake), the 22nd iteration. Stand near the center and start with your hands near one side of the picture to leave room for the chain.

1. **Pinch** your thumb and index finger together on each hand.
2. **Draw** by pulling the two pinches apart. The branches grow with the distance between your hands. Bring them closer to reverse the growth.
3. **Bloom** completes when the two pinches are about four palm widths apart. Release and hold one open palm over the center of the snowflake.
4. **Sweep** that palm sideways past the edge. The first snowflake turns onto the arc as you move.
5. **Chain** the snowflakes by continuing across the frame. Once the arc locks, moving back retracts the chain along the same path. Each flake finishes growing its side branches as the next axis reaches full length.
6. **Shatter** by pausing with the chain extended and making a tight fist. The sequence resets automatically. Press **Space** to restart at any time.

The browser uses the center of the frame as a proxy for the torso. It relies on MediaPipe hand landmarks and briefly holds a missing contact during a draw. It does not use the Mac app’s image patch tracker or iPhone depth data. WebGL 2 renders the facets and glow. A simpler Canvas 2D version runs when WebGL 2 is unavailable.

## Crystal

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
node src/test-snow.cjs
```

The build overwrites `HardLight.html`. Commit the rebuilt file with your source changes. GitHub Pages serves the root of `main`, where `index.html` opens the standalone demo.

| Files in `src/` | Purpose |
| --- | --- |
| `template.html`, `camera.css`, `panel` | Preview, controls and camera panel |
| `capture.js`, `worker.js` | Frame capture, scheduling and inference |
| `camera.js`, `contacts.js` | Hand assignment, gesture transitions, fingertip stabilization and recovery |
| `snow.js`, `snow-ui.js`, `snow.css` | Snowflake gestures, arc geometry, demo timeline and controls |
| `snow-render.js`, `snow.vert`, `snow.frag` | Instanced WebGL 2 rendering, growth, glow and Canvas fallback |
| `prism.js`, `optics.js` | Crystal facets, edge glow and finger occlusion |

## Third-party components

HardLight bundles Google MediaPipe Tasks Vision 0.10.22-rc.20250304 and the hand landmark model in `src/hand.task`. See the [runtime package metadata](../src/package/package.json) and [Apache License 2.0](../src/LICENSE).
