# HardLight for Apple silicon · 120 FPS target

A standalone SwiftUI and Metal version of HardLight for macOS 14 or later. Built and tested on an M4 Mac mini. No browser, network service or Python runtime is needed to use the app.

## Use

Open HardLight.app and choose **Crystal** or **Snowflake** in the toolbar. The preview runs without the camera. Select a camera and click **Start camera**. Allow video access when macOS asks. Stop the camera to change devices. Switching modes during capture resets the gesture and keeps the camera running. Press Space to reset at any time.

### Snowflake

[Snowflake development log · 22 builds](../README.md#snowflake-development-log)

1. Bring both hands close together. Pinch each thumb and index finger.
2. Pull the pinches apart in any direction. The six branches grow with the length of the thread, pause when you pause and retract when you move closer. The center starts forming at about 0.65 palm widths. The inner diamonds and then the outer facets on the pinch axis open as the four side branches extend in staggered diagonal pairs. Each side spine extends as a bare filament to about two thirds of the current radius before its inner diamond starts opening. The outer facet follows at about three quarters. They meet at the same radius when fully open. Reversing the pull retraces the same growth. Pull to 4 palm widths for full size. The palm scale is fixed when you start pinching.
3. Once the snowflake is fully open, release the pinch and center either open palm behind it. Wait for **Sweep**. You can lower the other hand.
4. Start beside one shoulder and sweep across your chest. When **Chain** starts, the first flake turns in place as your palm travels horizontally. Pause to hold it mid-turn or move back to reverse the unfinished turn. Once it settles, the first flake and the arc stay fixed, even if you retract every other flake. Move horizontally to extend or retract along that arc. Raising or lowering your palm leaves it unchanged. Moving past the starting center keeps the chain folded. Press Space to begin a new arc in the other direction.
5. Once the first flake has settled, stop sweeping with at least half the second flake visible. Close the controlling hand into a fist to shatter the chain. The app checks at least three consecutive observations over 50 ms or more. Pinch with both hands again when the particles clear.

Each pinch endpoint is stabilized independently along the horizontal and vertical axes. Small movements are damped more than large pulls. During **Chain**, only the horizontal extension is smoothed, including during brief optical recovery. The gesture checks still use the original tracking signal.

During **Draw**, a brief dip in pinch confidence can still update the flake for up to 80 ms after a confirmed pair. If one hand drops out, the visible pinch continues to move while a local image patch checks the missing endpoint. Without a match that endpoint stays put. These frames cannot trigger **Bloom**. Both pinches must be detected to finish the draw.

Catch the flake within 72% of its radius. During **Sweep**, the palm must move horizontally beyond 90% of the radius for 45 ms. A fast sweep past 112% triggers immediately. The turn normally follows the palm from 0.90 to 2.25 radii from the original center. Short arcs finish the turn earlier to leave room near the edge of the frame. Each new flake begins as a thread with leaves along its axis. Four staggered side branches begin just before the thread reaches full length. They finish opening as the next thread reaches its far tip. A short pull past the last tip opens the final four branches. Stop to hold both in place or move back to fold them along the same arc. The pickup gate does not apply again.

The app estimates the midpoint between your shoulders locally during the draw and locks it when you catch the flake. If both shoulders are not visible, the arc defaults to the middle of the available span. Start a new draw after moving to a different part of the frame.

Curl your fingers into your palm. Your thumb can rest across the index finger. For a side-on fist, the app compares the fingertip positions with your recent open hand to account for the narrower view. An open palm moving toward the camera or a partial grip keeps the chain intact. Losing sight of the hand resets the hold.

### Crystal

1. Keep both wrists visible. The leading hand starts on the right of the mirrored image. **Swap hands** reverses this and resets the sequence.
2. Pinch with both hands. Lift the leading pinch, then spread the lower thumb and index finger to open a triangle.
3. Pinch again and bring the two pinches close. Pull apart, spreading thumb, middle finger and pinky on each hand.
4. Roll inward and bring the hands together until the crystal seals. Open the leading palm and withdraw the other hand.
5. Steer by moving and rotating the open hand. Close it into a fist to release. Pinch again or press Space to reset.

## Camera and performance

**Finger occlusion** is on by default. Toggle it in the toolbar during a gesture to compare the result. The app estimates which finger segments are in front of the light from the hand model and refines their outlines using the camera image. This uses relative depth from a single camera. Overlapping fingers, motion blur or backgrounds with similar colors can cause imperfect edges or depth ordering.

Video stays in memory. The app never requests audio. The camera menu previews the fastest available mode up to 120 FPS. A 720p120 option wins over 1080p60. The app never duplicates frames. The app reapplies the selected frame interval to the device and video connection after startup. The overlay reports independent measurements every second.

| Metric | Meaning |
| --- | --- |
| Target | Requested camera mode. Actual delivery depends on the device. |
| Capture | Video frames delivered by AVFoundation before inference. |
| Track | Completed tracking passes, including frames without detected hands. |
| Render | Frames presented by Metal, excluding dropped drawables. |
| Inference | Mean tracking and gesture processing time per frame, excluding capture and display. |

One frame may wait behind the current inference. If both slots are occupied, incoming frames are dropped. The display refresh rate may limit Render even when Capture and Track are higher.

## Rebuild

With Apple command line tools installed, run these commands in the native folder. Keep the sibling src/LICENSE in place. The included Core ML package contains converted weights from the MediaPipe hand landmark model in HardLight's src/hand.task. The Metal library compiles on the device.

```sh
./build.sh
build/HardLight.app/Contents/MacOS/HardLight --smoke-test
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Gesture.swift Tools/TestGestures.swift -o build/test
build/test
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Gesture.swift Renderer.swift Camera.swift Rate.swift Tools/TestRate.swift -o build/testRate
build/testRate
swiftc -O -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Gesture.swift Renderer.swift Tools/TestContact.swift -o build/testContact
build/testContact
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Gesture.swift Renderer.swift Tools/TestSnow.swift -o build/testSnow
build/testSnow
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --snow-preview
```

The build verifies a Core ML prediction and offscreen Metal rendering. The smoke test launches a preview window without camera capture. The gesture tests use synthetic data. The local build is ad hoc signed and has no Apple notarization.

To regenerate the bundled package, restore src/hand.task from the web repository, use Python 3.12 with coremltools 9.0, tflite 2.18.0 and numpy, then run convert.py. This step is optional.

## Implementation

- Camera.swift negotiates a camera format up to 120 fps with a preference for 1080p at equal frame rates and discards late frames. Actual rates depend on the camera.
- Tracking.swift uses Apple Vision for initial detection and recovery, Metal-backed Core Image for oriented crops, and Core ML for 21 landmarks per hand. Core ML chooses compute devices automatically.
- Fingertips.swift follows small patches around all ten fingertips at camera resolution. It blends local image motion with joint motion and suppresses isolated jumps. The resulting display points do not change the gesture thresholds.
- Gesture.swift matches hands over time and filters joints before evaluating the eight stages. Both cones share a moving tip during Weave and Fold. Once the hands stay close enough to seal, the shared tip opens into the two ends of the crystal.
- Gesture.swift samples shoulder landmarks with Vision on a background queue while drawing the first flake. Only one request can run at a time. The chain uses the saved horizontal position so the curve stays steady during the sweep.
- Fingertips.swift tracks the controlling palm using its center, wrist and motion. After the arc locks, a small local color patch can bridge missing landmarks for up to 320 ms. Weak matches hold the last length. Only a detected hand can start a chain or shatter one.
- Snow.swift builds the entire arc once at chain entry using the first center, the shoulder estimate, the entry direction and the available screen width. It projects up to nine equal-radius flakes and caches their poses. Horizontal palm travel controls the initial turn and then the visible length. The first flake eases back in size as it turns, then bends onto a 54-section mesh. Swift and Metal use the same rotation and scale at the shared tip. The next flake stays attached to the moving tip during this one-time transition. Each subsequent flake starts its side branches at 82% of its own axis and finishes them at 100% of the next axis. The final flake uses 0.24 seed radii of horizontal travel beyond the fixed tip in place of the next axis. The burst starts at the visible end.
- Renderer.swift and Light.metal draw the mirrored camera texture and translucent facets in a Metal pass. A second draw restores the original camera pixels where foreground fingers cover the facets. The web timeline and inspection modes are not included.

The two hands can become ambiguous under complete occlusion. Use Reset if they swap roles. If camera access is denied, enable HardLight under System Settings → Privacy & Security → Camera.
