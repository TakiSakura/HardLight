# HardLight for Apple silicon · RGB and Spatial

A standalone SwiftUI and Metal version of HardLight for macOS 14 or later. Built and tested on an M4 Mac mini. No browser, network service or Python runtime is needed to use the app.

[Installation](../docs/installation.md) · [Architecture](../docs/architecture.md) · [Project overview](../README.md)

## Use

Version 1.6.5 opens in **Stack**. **Crystal**, **Snowflake**, **Spatial**, **Cards** and **Spin** use the paired iPhone's RGB and LiDAR stream. **Stack** and **Duo** use the selected RGB camera.

The preview runs without the camera. Choose **Start USB** for Crystal, Snowflake, Spatial, Cards or Spin. For the other two modes select a camera and choose **Start camera**. Allow video access if prompted. Switching between modes that use the same source resets the gesture and keeps capture running. Switching sources stops capture. Start the new source when ready. Press Space to reset the gesture at any time.

### Spin · upright snowflake

1. Choose **Spin**, connect your iPhone and click **Start USB**. The camera-free preview shows the full sequence.
2. Pinch each thumb and index finger, then pull your hands apart until the snowflake blooms. Release both pinches and bring either open palm to the flake. Lower that hand slightly to leave room for the flake to hover above your fingertips. You can drop the other hand.
3. Keep your fingers spread and twist your forearm to show your palm, then the back of the same hand. Both strokes spin the flake counterclockwise as viewed from above. Each return twist builds momentum, so the flake coasts longer when you stop. Speed tops out at 15 rad/s.
4. Hold a fist briefly to shatter it. Pinch again to start over. Press Space for an immediate reset.

The snowflake stays centred above your fingertips as you move. Its rotation axis stays vertical on screen even when you tilt your wrist.

### Cards · wired RGB and LiDAR

Choose **Cards** beside **Spatial**. Select **Blue** or **Pink** beside **Bend**. The setting is saved on this Mac. You can switch during a preview, a live session or a paused replay without moving the cards. Pink adds rose foil, drifting light along the edges, corner glints and matching fragments.

The preview opens with five card backs. They turn to reveal three emblems as the fan opens to eighteen cards. New cards cycle through a hollow diamond, a kite above curved wings and a spear above a swallowtail. Each card retains its emblem as the fan moves. For live tracking, connect the iPhone as described below and select **Start USB**. Turn your palms away from the camera to reveal the interlaced rings and diamonds.

1. Show both palms and wrists. Spread your hands to fan out 3 to 18 cards. The first and last cards float the same distance from their respective palms in 3D, typically about 7 cm from palm to card centre. Both gaps narrow as you bring your hands together. New cards slide out from behind the right end card and reverse along the same path as you close the fan.
2. Turn each wrist to change the tilt. As you turn your palms toward each other, the inner cards follow both wrist angles. Each card leans more with the nearer hand. Use the arrow keys to adjust the bend and the bracket keys to change the size. Press **D** for the overhead view or **O** to compare depth occlusion.
3. Keep the left hand open and close the right hand into a fist to shatter the cards. Reopen both hands for a new fan. Space resets the gesture.

The long edges of the end cards align with your extended fingers. The cards between them turn gradually from one hand's direction to the other. When the fingers curl or the hand turns edge-on, the wrist and knuckles guide the alignment.

Small wrist movements leave the bend steady. At rest, the fan holds its spacing through about 1.2 cm of change in the distance between your palms. The two end cards keep following your hands. Turn your wrists steadily to change the bend. Fast pulls engage the fan immediately and several cards can fade in or out together.

If a hand briefly disappears, Cards holds the fan, then fades it. When the hand returns during the fade, the fan resumes from the last visible shape and opacity over 120 ms. Continuous tracking keeps the normal pull speed.

**Spatial** keeps its snowflakes. Switching between Cards and Spatial resets the gesture and keeps the wired stream open.

### Spatial · wired RGB and LiDAR

1. Connect one paired, unlocked iPhone 16 Pro Max by USB. The Mac needs Xcode device tools. The phone needs the development-signed **HardLight Test 1.6** companion from [iPhone](iPhone/). Follow the [signing and bundle ID instructions](../docs/installation.md#install-the-iphone-companion) before building. Camera access is requested on the iPhone.
2. Choose **Spatial** and click **Start USB**. This launches the companion, waits for a private paired USB connection and warms up the rear camera for three seconds. Keep the phone app in front and place it horizontally.
3. Show both open palms and wrists, then spread your hands. Move toward or away from the lens and turn each wrist independently. The inset shows the curve from above. Make a right fist to shatter the row. Open both palms to restart.
4. Click **Stop USB**, switch back to **Stack**, quit, unplug, or stop in the phone app to finish. The companion pauses ARKit on disconnect or backgrounding. This mode runs until stopped. The separate diagnostic timers still work.

| Spatial control | Action |
|---|---|
| Space | Reset hands, pose and curve history |
| [ / ] | Resize the entire row by 5 percentage points, from 80% to 150%. Default 125% |
| Left / Right | Decrease or increase bend by 0.25, from 0 to 2.5 |
| D | Toggle the top view |
| T | Compare rapid following with the earlier position smoother |
| O | Toggle depth occlusion. Depth is still used for hand position in Spatial |

**For comparison**, Stack uses the selected RGB camera and the original pinch sequence. It estimates relative hand geometry from the image. It never opens the USB depth stream, runs ARKit or samples a LiDAR texture. The Metal depth buffer in Stack only orders virtual mesh surfaces. To compare hand tracking use Stack and Spatial. To compare just the effect of occlusion, stay in Spatial and press O.

Spin, Cards, Spatial, Snowflake and Crystal use 1920 × 1440 NV12 with same-frame 256 × 192 optical depth, intrinsics and available confidence at a target of 60 fps. The Swift receiver uses Xcode's device launcher and the local USB multiplexing service. Only a wired device is selected. There is no network fallback, Python interpreter or external model service. Gesture recording is opt-in. Two frame slots limit the backlog. Low-confidence views may use a brief motion estimate. At an edge-on pose the near rim and the hand model help estimate palm direction. For ambiguous upright silhouettes the solver favors palms facing each other. Keep hands uncrossed for a reliable left/right assignment.

### Stack · palm-controlled snowflake fan

1. Bring both hands close together. Pinch each thumb and index finger, then pull the pinches apart until the first snowflake opens fully.
2. Open your left palm behind the center of the flake. Open your right palm beside it and pull to the right. Keep the two wrists in view and uncrossed in the mirrored image.
3. Keep your palms parallel for a straight row. Raise one hand to rotate the row, or turn both palms toward the camera to reveal more of the crystals.
4. Tilt your fingertips outward to bow the row upward. Tilt one hand farther to move the crest toward it and fan out the flakes on that side. Move your palms closer together to retract the row.
5. Pause with the row extended and close your **right** hand into a fist to shatter it.

[Stack](Stack.swift) measures each wrist-to-finger direction against the shoulder line. Leaning with both hands together keeps the row straight. The screen horizontal serves as a fallback when the shoulders disappear. During a brief tracking gap the last reliable tilt is held.

The center flake stays perpendicular to the estimated 3D line between the palms. Palm width, relative hand size and position across the shoulders provide visual depth cues from one camera. These cues are approximate. The outer flakes rotate independently on a smooth arch. Each flake remains rigid as new pairs grow. Near the top of the image, the arch flattens to keep more of the fan visible.

Metal builds six ridged arms per flake, including the front faces, rear faces and side walls. It resolves visibility with a multisampled depth buffer and softens the glow at quarter resolution before applying the finger mask. The layout supplies depth without a depth camera.

### Duo · two moving hands

1. Pinch with both hands and draw the first flake as in Snowflake mode. Keep both hands visible and uncrossed in the mirrored view.
2. Open your left palm behind the center. Bring your open right palm near the right edge of the flake, then pull outward. The left hand carries the first flake.
3. Move the hands together to translate the chain. Vary their relative heights to tilt it, and bring them closer to retract it. Extend farther to grow extra flakes toward the right palm.
4. Pause with at least half of the second flake visible and close your **right** fist. The chain breaks from right to left. Space resets the interaction.

Duo assigns roles by wrist position in the mirrored view. Keep your left wrist on the left. During a fast sweep, each palm has its own tracking window. If a hand briefly disappears, its recent motion and a small patch of the camera image guide its endpoint. The chain pauses after 220 ms without a usable pair. When the palm returns, the endpoint eases back into place. Shattering always requires fresh observations of both hands. After 2.4 seconds without a usable pair, the gesture resets.

[Duo](Duo.swift) uses the 0.3.21 perspective curve to size the flakes at pickup. The shoulder midpoint determines which flakes appear closest. If shoulders are unavailable, the largest flakes sit near the middle. The projection sets the diameter of each rigid crystal, leaving its sixfold symmetry intact.

The first flake settles into the left palm and turns toward the nearest spoke. A short thread leaves that spoke almost straight. As the chain grows, it hangs more deeply, then tightens on a wide pull. The last thread shares the tension of the chain. Raising one palm shifts the low point toward the lower hand. Lifting both hands briefly deepens the arc before it settles.

Duo uses 58% of the camera width as the reference span for its perspective curve. A wide pull can grow two to four additional flakes from the thread near the right palm. Their diameters taper toward the hand and stay fixed once grown. The original flakes keep their size and growth timing. The new flakes follow the same 0.3.21 sequence, so the next axis can appear while the previous crystal opens its side branches.

The solver balances vertical loads at the joints and finds the length that reaches the right palm. The partly drawn flake supplies the remaining length. This is a quasi-static model with a damped response to changes in tension. Gravity acts downward in the camera image. Tension is estimated from palm separation, and the app does not measure physical forces.

<a id="snowflake"></a>

### Snowflake · wired RGB and LiDAR

1. Connect the phone as described under Spatial. Choose **Snowflake** and **Start USB**. Keep both shoulders, your upper chest and your hands in the frame. The camera-free preview shows the gesture sequence.
2. Pinch both thumbs and index fingers on one side of your body. Pull them apart about four palm widths, vertically or diagonally, until **Bloom**. Bringing the pinches back together reverses the growth.
3. Open either palm behind the centre of the snowflake. When **Sweep** appears, move that palm horizontally past the edge. You can lower the other hand. A thin line follows the palm along the arc immediately. You can extend or retract it while the first snowflake turns for a third of a second. The next branches grow along the line over the following 0.2 seconds. The transition plays once per pickup.
4. In **Chain**, slide your open palm sideways. Move back toward the first flake to retract. The inset shows the percentage of the chain you have pulled out. The dotted line in the overhead view shows the full path. The solid line shows the section you have revealed. Shoulder movement, torso rotation and raising the hand leave the circle in place.
5. After at least half the second flake is visible, pause and make a fist with the controlling hand to shatter the chain. Pinch again once the fragments clear. Space resets at any time.

**D** toggles the inset. **T** toggles fast tracking. **O** toggles occlusion while keeping the same 3D geometry.

At the start of Chain, the Mac uses the shoulders and chest depth to place a horizontal circle through the first flake. It locks the centre, radius, height and camera projection for that gesture. Horizontal palm position in the mirrored image sets the revealed length. LiDAR measures contact and occlusion independently of this control. At full extension the last flake opens all its branches. Each flake grows on the same surface, including its outermost tip. LiDAR continues to control real hand and body occlusion throughout the gesture.

Keep the iPhone stationary. The dashed guide and shoulder outline show the initial placement. Once the inset reads **Fixed**, the sequence works even when the shoulders leave the frame. Use Space to reset and choose a new position, or start a fresh draw after shattering the chain.

### Crystal · wired RGB and LiDAR

Use the same wired phone setup as Spatial. Select **Crystal** and click **Start USB**. Press **O** to compare with depth occlusion off. **T** switches rapid tracking on or off.

When the two fans open, the thumb, middle finger and little finger of each hand guide the six faces. To inspect **Fold**, spread the hands more than four palm widths apart, then keep them about three widths apart. Move each hand toward the camera and back. The three gripping fingertips stay attached where their depth matches a panel. Other fingers occlude the light as they move in front of it. The finger mask tapers toward each tip to keep the gaps open. Thin gaps can still be hard to resolve when fingers cross or the phone sees a hand edge-on. During brief depth gaps it uses the current finger positions with the last reliable range. Longer gaps fade the panels until depth returns.

1. Keep both wrists visible. The leading hand starts on the right of the mirrored image. **Swap hands** reverses this and resets the sequence.
2. Pinch with both hands. Lift the leading pinch, then spread the lower thumb and index finger to open a triangle.
3. Pinch again and bring the two pinches close. Pull apart, spreading thumb, middle finger and pinky on each hand.
4. Roll inward and bring the hands together until the crystal seals. Open the leading palm and withdraw the other hand.
5. Steer by moving and rotating the open hand. Close it into a fist to release. Pinch again or press Space to reset.

## Camera and performance

For the two RGB modes, **Finger occlusion** is on by default. Toggle it in the toolbar during a gesture to compare the result. The app estimates which finger segments are in front of the light from the hand model and refines their outlines using the camera image. This uses relative depth from a single camera. Overlapping fingers, motion blur or backgrounds with similar colors can cause imperfect edges or depth ordering.

Video stays in memory. The app never requests audio. The camera menu previews the fastest available mode up to 120 FPS. A 720p120 option wins over 1080p60. The app never duplicates frames. The app reapplies the selected frame interval to the device and video connection after startup. The overlay reports independent measurements every second.

| Metric | Meaning |
| --- | --- |
| Target | Requested camera mode. Actual delivery depends on the device. |
| Capture | RGB video frames delivered by AVFoundation or paired USB frames in Spin, Cards, Spatial, Snowflake or Crystal before inference. |
| Track | Completed tracking passes, including frames without detected hands. |
| Render | Frames presented by Metal, excluding dropped drawables. |
| Inference | Mean elapsed time inside the hand tracker, excluding gesture processing and display. |

One frame may wait behind the current inference. If both slots are occupied, incoming frames are dropped. The display refresh rate may limit Render even when Capture and Track are higher.

## Latency and gesture replay

Press **L** during live capture for the latency panel. It shows median and 95th percentile milliseconds for frames actually presented in each reporting interval, usually about a second. Each stage is summarized separately. Read **Total** for the distribution of complete frames.

| Row | Measurement |
|---|---|
| Total | Camera frame timestamp to the Metal drawable's presentation time |
| Capture | Frame timestamp to the ARKit or AVFoundation callback |
| Phone queue | ARKit callback to the start of the send operation |
| USB | Start of sending to receipt of the full payload, including socket and protocol overhead |
| Queue + prep | Mac receipt to tracker entry, including pixel conversion |
| Inference | Hand tracker call, including any full-image Vision search |
| Gesture | Pose estimation, depth processing and scene construction after tracking |
| Main queue | Completed scene to draw entry, including upload and UI handoff |
| Render → display | Draw entry to presentation, including waiting for the drawable and display refresh |

USB mode estimates the offset between the two host clocks from the shortest of 100 startup round trips. Sync RTT is that round trip. One-way estimates can drift over a long session. Reconnecting calibrates again. USB gaps count missing sequence numbers, including skips on the phone. Busy counts Mac handoffs rejected when both slots are full. Invalid counts presented traces with unusable timestamps. Stack and Duo use the AVFoundation session clock converted to host time and omit the two phone rows. Physical motion to visible light can differ from these timestamp estimates.

1. Start a live mode, click **Record** and perform the gesture from its beginning. This resets gesture state. Click **Finish** before 15 seconds. Takes stop at 900 depth frames or 1,800 RGB-mode frames, whichever limit applies.
2. **Replay** stops capture and feeds the recorded inputs into a fresh solver. The mint skeleton shows the input landmarks. Select 1×, 0.5× or 0.25×, pause, step a frame, restart or loop. Slow motion changes presentation speed while preserving capture intervals.
3. To compare two runs, change **Fast follow** or the available geometry controls during replay and press the restart button. Starting a new replay from outside playback restores the original settings.
4. **Save** writes a local .hltake file. **Open** loads a take without starting a camera. The trash button clears the in-memory take and enables a new recording or Open. Save first to keep a copy.

No audio or RGB images are included. A take contains relative timestamps, hand landmarks, available shoulder samples and starting settings. LiDAR modes also store optical depth, intrinsics and confidence, up to about 222 MB per take. Depth can reveal people and surroundings. Keep these files private. The default is memory only. Replay tests the algorithms downstream of hand detection. It cannot reproduce RGB-based fingertip refinement, camera-based finger masking or a different detector.

## Version history

The table includes local experiments as well as public builds. Transfer and Deck were retired. Each new feature series starts at patch zero. The original macOS build numbers stay unchanged.

The [webcam branch](https://github.com/TakiSakura/HardLight/tree/snowflake) preserves build 27 under its original label, 0.5.21. Follow the [webcam instructions](../docs/installation.md#original-webcam-snowflake) to run it. The [1.2.3 animation](../docs/media/cards.gif) shows the earlier Cards design before the three emblems were introduced.

| Series | Milestone | Previous release labels | Build numbers |
|---|---|---|---|
| 0.1.0–0.1.14 | Web | M1, M4 v1–v11, three web revisions | — |
| 0.2.0–0.2.4 | Metal | 0.1.0–0.4.1 | 1–5 |
| 0.3.0–0.3.21 | Snowflake | 0.5.0–0.5.21 | 6–27 |
| 0.4.0–0.4.4 | Duo | 0.5.22–0.5.26 | 28–32 |
| 0.5.0–0.5.2 | Stack | 0.5.27–0.5.29 | 33–35 |
| 1.0.0–1.0.6 | LiDAR and Spatial | 0.5.30–0.5.36 | 36–42 |
| 1.1.0–1.1.6 | Cards | 0.5.37–0.5.43 | 43–49 |
| 1.2.0–1.2.2 | Spin | 0.5.44–0.5.46 | 50–52 |
| 1.2.3 | Cards follow finger direction | — | 53 |
| 1.2.4 | Cards ease back after hand occlusion | — | 54 |
| 1.3.0 | Lab · Latency monitor and gesture replay | — | 55 |
| 1.4.0 | Transfer · Retired | — | 56 |
| 1.5.0 | Deck · Retired | — | 57 |
| 1.6.0 | Cards · Three emblems in one silver frame | — | 58 |
| 1.6.1 | Cards · Slightly darker fronts | — | 59 |
| 1.6.2 | Cards · Keep the fan aligned when both wrists turn over | — | 60 |
| 1.6.3 | Cards · Parallel edges between side-on hands | — | 61 |
| 1.6.4 | Cards · Continuous interpolation between palm planes | — | 62 |
| 1.6.5 | Cards · Blue and Pink finishes | — | 63 |

## Rebuild

With Apple command line tools installed, run these commands in the native folder. Keep the sibling src/LICENSE in place. The included Core ML package contains converted weights from the MediaPipe hand landmark model in HardLight's src/hand.task. The Metal library compiles on the device.

```sh
./build.sh
build/HardLight.app/Contents/MacOS/HardLight --smoke-test
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Tools/TestGestures.swift -o build/test
build/test
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Renderer.swift Spatial/Occlusion.swift Camera.swift Rate.swift Tools/TestRate.swift -o build/testRate
build/testRate
swiftc -O -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Renderer.swift Spatial/Occlusion.swift Tools/TestContact.swift -o build/testContact
build/testContact
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Renderer.swift Spatial/Occlusion.swift Tools/TestSnow.swift -o build/testSnow
build/testSnow
swiftc -target arm64-apple-macos14.0 Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Renderer.swift Spatial/Occlusion.swift Tools/TestStack.swift -o build/testStack
build/testStack
swiftc -O -target arm64-apple-macos14.0 -parse-as-library Tracking.swift Fingertips.swift Snow.swift Duo.swift Stack.swift Gesture.swift Renderer.swift Camera.swift Rate.swift Spatial/*.swift Tools/Spatial/*.swift -o build/testSpatial
build/testSpatial
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --spatial-preview
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --cards-preview
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --pink-preview
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --spin-preview
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --snow-preview
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --duo-preview
build/HardLight.app/Contents/MacOS/HardLight --smoke-test --crystal-preview
```

The optional `--spin-test`, `--cards-test`, `--spatial-test`, `--snow-test` and `--crystal-test` flags start the wired iPhone camera. Snowflake runs for 60 seconds and reports counts for torso tracking, visible geometry, Chain frames, maximum travel and depth span. Spatial and Cards run for 30 seconds after the first frame. Cards reports the fan frame count, how many had depth masking enabled, the highest card count and the lowest count held for at least six tracked frames. Crystal runs for 45 seconds and includes separate counts for Fold. Spin runs for 45 seconds and reports held frames, occlusion, peak counterclockwise speed, cumulative rotation and reverse frames. All five tests switch back to Stack to check that the USB session and spatial renderer have been released. The logs contain performance and aggregate counts.

The build verifies a Core ML prediction and offscreen Metal rendering. The smoke test launches a preview window without camera capture. The gesture tests use synthetic data. The local build is ad hoc signed and has no Apple notarization.

To regenerate the bundled package, use the included ../src/hand.task, use Python 3.12 with coremltools 9.0, tflite 2.18.0 and numpy, then run convert.py. This step is optional.

## Implementation

- Camera.swift negotiates a camera format up to 120 fps with a preference for 1080p at equal frame rates and discards late frames. Actual rates depend on the camera.
- Tracking.swift uses Apple Vision for initial detection and recovery, Metal-backed Core Image for oriented crops, and Core ML for 21 landmarks per hand. Core ML chooses compute devices automatically.
- Fingertips.swift follows small patches around all ten fingertips at camera resolution. It blends local image motion with joint motion and suppresses isolated jumps. The resulting display points do not change the gesture thresholds.
- Gesture.swift matches hands over time and filters joints before evaluating the eight stages. Both cones share a moving tip during Weave and Fold. Once the hands stay close enough to seal, the shared tip opens into the two ends of the crystal.
- Gesture.swift samples shoulder landmarks with Vision on a background queue. Only one request can run at a time. Snowflake and Duo use the saved midpoint at pickup. Stack continues sampling the shoulder line about three times per second and smooths it between observations.
- Fingertips.swift tracks the controlling palm using its center, wrist and motion. After the arc locks, a small local color patch can bridge missing landmarks for up to 320 ms. Weak matches hold the last length. Only a detected hand can start a chain or shatter one.
- Snow.swift builds the entire arc once at chain entry using the first center, the shoulder estimate, the entry direction and the available screen width. It projects up to nine equal-radius flakes and caches their poses. Horizontal palm travel controls the initial turn and then the visible length. The first flake eases back in size as it turns, then bends onto a 54-section mesh. Swift and Metal use the same rotation and scale at the shared tip. The next flake stays attached to the moving tip during this one-time transition. Each subsequent flake starts its side branches at 82% of its own axis and finishes them at 100% of the next axis. The final flake uses 0.24 seed radii of horizontal travel beyond the fixed tip in place of the next axis. The burst starts at the visible end.
- Renderer.swift and Light.metal draw the mirrored camera texture and translucent facets in a Metal pass. A second draw restores the original camera pixels where foreground fingers cover the facets. The web timeline and inspection modes are not included.

The two hands can become ambiguous under complete occlusion. Use Reset if they swap roles. If camera access is denied, enable HardLight under System Settings → Privacy & Security → Camera.
