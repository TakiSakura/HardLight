# Snowflake development log

[Build the webcam version](installation.md#original-webcam-snowflake) · [View the original source](https://github.com/TakiSakura/HardLight/tree/snowflake) · [See the current LiDAR version](../native/README.md#snowflake)

The original releases used 0.5.0–0.5.21. The [project timeline](../native/README.md#version-history) groups these same builds under 0.3.x.

**22 native builds · 0.3.0–0.3.21 · December 23, 2026**

Pinch with both hands to draw a snowflake. Open one palm and sweep it across your chest to grow a curved chain. Reverse the sweep to fold the chain back, or close your fist to shatter it.

The first build had the full gesture sequence. The next 21 iterations focused on what happens between gestures, especially when a hand pauses, changes direction or briefly disappears from view.

### 1. Drawing the first snowflake

| Version | Change |
| --- | --- |
| 0.3.0 | Added Snowflake alongside Crystal in the native app. The interaction runs through Pinch, Draw, Bloom, Sweep, Chain and Shatter. |
| 0.3.1 | Tied crystal growth to the distance between the two pinches. Holding still pauses growth and moving closer reverses it. Thickened the three central lines and softened their glow. |
| 0.3.2 | Anchored the first flake in place. As the palm moves away, each new flake opens from its own center along the thread. |
| 0.3.3 | Gave every flake the same underlying radius and placed the first flake on the same curved surface as its neighbors. Added a dead zone around the first flake so small palm adjustments would not start a chain. |

### 2. Wrapping the chain around the user

| Version | Change |
| --- | --- |
| 0.3.4 | Projected the chain into depth so distant flakes appear smaller. Once Chain begins, horizontal palm travel controls extension and retraction without another dead zone. |
| 0.3.5 | Used the estimated midpoint between the shoulders to position the arc. The nearest flakes pass in front of the torso while the ends recede on either side. |
| 0.3.6 | Fixed the arc, flake positions and orientations at chain entry. Moving the hand up or down no longer tilts the entire chain. |
| 0.3.7 | Replaced the abrupt change in size and angle with a 320 ms transition. The first flake turns onto the arc without moving its center. |

### 3. Keeping motion continuous

| Version | Change |
| --- | --- |
| 0.3.8 | Made the initial turn follow horizontal palm travel. An unfinished turn can pause or reverse. Once complete, it stays locked through retraction. Improved tracking of the controlling hand after brief interruptions. |
| 0.3.9 | Let neighboring flakes grow at the same time. The next thread can extend while the previous flake is still opening. |
| 0.3.10 | Let scale change slightly ahead of rotation and curvature during the transition from Sweep to Chain. This softened the turn while keeping the shared tip connected. |
| 0.3.11 | Bridged brief drops in pinch confidence for up to 80 ms during Draw. If one hand disappears, a local image patch helps track the missing endpoint. Both hands must return before Bloom can begin. |

### 4. Distinguishing intent from tracking noise

| Version | Change |
| --- | --- |
| 0.3.12 | Required a tight fist held for about 120 ms to prevent a partly closed hand from shattering the chain. This also made some deliberate fists hard to register. |
| 0.3.13 | Smoothed each pinch endpoint independently on both axes. Small movements receive more damping than large pulls, reducing visible jitter while keeping fast gestures responsive. |
| 0.3.14 | Recalibrated fist detection for frontal and side views. The revised check uses at least three consecutive observations spanning 50 ms or more and allows the thumb to rest across the index finger. |

### 5. Shaping individual branches

| Version | Change |
| --- | --- |
| 0.3.15 | Spread growth over a longer pull. The center begins forming at about 0.65 palm widths and the flake reaches full size at four palm widths. |
| 0.3.16 | Staggered the four side branches in diagonal pairs. Each grows at a different pace, but all four finish at the same radius. |
| 0.3.17 | Let each bare branch extend to roughly two thirds of its radius before its inner diamond opens. The outer facet follows at about three quarters. |
| 0.3.18 | Opened the leaves along the pinch axis while the four side branches extend. This gives the center a head start while the smaller facets are still forming. |

### 6. Synchronizing neighboring flakes

| Version | Change |
| --- | --- |
| 0.3.19 | Reused the first flake’s growth sequence for every flake in the chain. Each new thread stays connected to the previous tip as the crystal expands around its midpoint. |
| 0.3.20 | Separated the main axis from the four side branches. Only the axial leaves grew during the first diameter of travel. The branches then opened over the next 0.6 diameters. |
| 0.3.21 | Started the side branches at **82%** of the current axis. They now unfold over **1.18 flake diameters** and finish just as the next axis reaches full length. A short pull beyond the final tip completes the last flake. |

The [original Swift gesture and geometry code](https://github.com/TakiSakura/HardLight/blob/snowflake/native/Snow.swift) maps hand movement to growth. The [Metal shader](https://github.com/TakiSakura/HardLight/blob/snowflake/native/Light.metal) draws the branches and facets. [Snowflake tests](https://github.com/TakiSakura/HardLight/blob/snowflake/native/Tools/TestSnow.swift) check reversal, shared tips and the timing of branch growth using offscreen renders.
