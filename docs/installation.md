# Install HardLight

[Overview](../README.md) · [Gestures](../native/README.md) · [Technical guide](architecture.md)

Choose the simplest setup that supports the interaction you want.

| Goal | Requirements |
| --- | --- |
| [Try Snowflake or Crystal in a browser](web.md) | A recent desktop Chrome or Edge browser. Camera optional. |
| Preview all seven modes | Apple silicon Mac, macOS 14 or later, Xcode with the macOS SDK |
| [Original webcam Snowflake](#original-webcam-snowflake) | Apple silicon Mac, macOS 14 or later, Xcode and a webcam |
| Track hands in Stack or Duo | The Mac setup and an available video camera |
| Track hands in the five RGB-D modes | The Mac setup, iPhone 16 Pro Max, USB 3 data cable, Xcode with iOS support and an Apple account for development signing |

The iPhone project targets iOS 17 or later. Use an Xcode version that supports the iOS version on your device. The [device selector](../native/Spatial/SpatialUSB.swift) checks the exact phone model. Other LiDAR devices will fail that check.

## Build the Mac app

These instructions build `main`. For the original webcam chain, jump to [Original webcam Snowflake](#original-webcam-snowflake).

Open Xcode once to finish installing its components. In Terminal, use a local directory outside cloud-synced folders.

```sh
cd ~
git clone https://github.com/TakiSakura/HardLight.git
cd HardLight
xcrun --find swiftc
bash native/build.sh
open native/build/HardLight.app
```

Keep the full checkout. The [build script](../native/build.sh) copies the license from the sibling web source directory, compiles the bundled Core ML package, runs a prediction and an offscreen Metal render, then signs the app locally. It replaces the previous build in the same location. You do not need Python or a model download. The resulting app is ad hoc signed and has no Apple notarization.

The app opens in **Stack**. Switch to **Cards** to see the animated preview. For a live RGB test, return to **Stack**, select your camera, click **Start camera** and grant video access. Pinch with both hands and pull apart. Press **Space** to reset.

## Original webcam Snowflake

With Xcode installed, you can play the original pinch, sweep and shatter sequence with a webcam on the [`snowflake` branch](https://github.com/TakiSakura/HardLight/tree/snowflake). It also includes the webcam version of Crystal. This command builds it in a separate folder so your checkout of `main` stays intact.

```sh
cd ~
git clone --branch snowflake --single-branch https://github.com/TakiSakura/HardLight.git HardLight-Webcam
cd HardLight-Webcam
bash native/build.sh
open native/build/HardLight.app
```

Choose **Snowflake**, select a camera and click **Start camera**. See the [original gestures](https://github.com/TakiSakura/HardLight/blob/snowflake/native/README.md#snowflake) and [22-build development log](snowflake.md). The app reports its original version, 0.5.21. The project timeline lists the same build as 0.3.21.

## Install the iPhone companion

Skip this section for previews, the webcam branch, Stack and Duo. Run the following from the repository root.

```sh
xcrun --find devicectl
open native/iPhone/HardLightDiagnostics.xcodeproj
```

1. Connect the unlocked phone directly to the Mac. Trust the Mac on the phone. In Xcode, check **Window → Devices and Simulators** and wait for pairing to finish. Enable Developer Mode on the phone if prompted.
2. Add your Apple account in Xcode settings. Select the **HardLightDiagnostics** target, open **Signing & Capabilities**, enable automatic signing and select your team. Select the physical phone as the run destination.
3. **Match the bundle identifiers.** The project and the Mac launcher both use `io.hardlight.camera.diagnostics.hlc16a`. If that ID is unavailable to your team, choose a unique identifier in Xcode and replace the same string in [SpatialUSB.swift](../native/Spatial/SpatialUSB.swift). Rebuild the Mac app with `bash native/build.sh` and reopen it after quitting the old copy.
4. Use **Product → Run** to install **HardLight Test**. Allow the camera when prompted. Stop the Xcode run once installation succeeds. The Mac launches the companion with its session settings. The companion's standalone diagnostics screen includes Chinese labels. You can leave its test buttons untouched.

## Check the wired stream

1. Keep exactly one paired iPhone 16 Pro Max connected and unlocked. Mount it horizontally with the rear camera facing you. Keep both wrists in view.
2. Choose **Cards** on the Mac and click **Start USB**. Keep the companion in the foreground. Wait for camera warm-up and allow camera access if requested.
3. Open both palms and spread them apart. Turn one wrist to check the curve. Press **D** for the overhead view or **O** to toggle occlusion. Press **Space** to reset.
4. Click **Stop USB** to end capture. Changing between depth modes resets the gesture while keeping the stream open. Changing input types stops capture.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Xcode tools cannot find devicectl | Install full Xcode with iOS support and choose it under **Xcode → Settings → Locations → Command Line Tools**. |
| Signing reports “resource fork, Finder information, or similar detritus” | Clone into a fresh local directory outside synced Desktop or Documents folders and rebuild there. This occurred during verification in a synced checkout. |
| Mac camera is unavailable | Check **System Settings → Privacy & Security → Camera**, then reopen HardLight. |
| No matching wired device | Run `xcrun devicectl list devices`. Check pairing, unlock the phone and confirm a wired connection. A charging cable may lack the required data rate. |
| HardLight Test cannot launch | Run the companion from Xcode once. Check development signing and compare its bundle ID with the launcher in the rebuilt Mac app. |
| Capture stalls or starts slowly | Keep the companion in front, check camera permission and try a direct USB 3 connection. The stream carries about 264 MB/s of payload at 60 fps. |
| The hands swap or the curve turns unexpectedly | Uncross your wrists, show both palms and press **Space**. Edge-on hands and overlapping fingers leave less usable depth. |

For a camera-free regression run, follow the [test instructions](architecture.md#verification).
