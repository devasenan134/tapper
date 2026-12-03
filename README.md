# Tapper

Turn the empty aluminium beside a MacBook's trackpad into shortcut buttons. Tap the palm rest left or right of the trackpad (once, twice or three times) to take a screenshot, switch desktops, open an app, run a Shortcut or press any key combo. Tapper feels taps with the MacBook's built-in motion sensor, checks them against the microphone and lid sensor, and learns how taps feel on each surface you use.

## Install

Needs a MacBook with Apple silicon and macOS 14 or later. Tested on a 14-inch MacBook Pro with M4; other models have the same motion sensor but may need their own calibration.

1. Download `Tapper.zip` from the [latest release](../../releases/latest), unzip it and move **Tapper.app** to Applications.
2. Open it. Tapper isn't notarized by Apple yet, so macOS says it can't verify it. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Tapper. You only do this once.
3. The welcome sheet asks for three permissions. Each one is used only on this Mac; nothing is recorded or sent anywhere:
   - **Microphone**: hears the click of a tap, to tell taps from bumps. Only a loudness level is computed.
   - **Input Monitoring**: ignores jolts from typing and the trackpad. Tapper only sees *when* a key was pressed, never which.
   - **Accessibility**: lets shortcuts press keys for you.
4. Calibrate (about two minutes): rest your hands on the keyboard as if typing and follow the hints. Calibrate again for each surface (desk, lap, sofa).
5. Assign actions on the *Taps* page. *How to Tap…* there explains double and triple taps.

## Build from source

Everything is one Swift package. Run commands from this folder:

| Command | What it is |
|---|---|
| `scripts/build-app.sh --open` | Builds and opens **Tapper.app** (`build/Tapper.app`): main window for shortcuts, surfaces and settings; closing it keeps Tapper in the menu bar. |
| `scripts/make-signing-cert.sh` | Run once: creates a local self-signed certificate that `build-app.sh` signs with, so macOS keeps Tapper's permissions across rebuilds (ad hoc signatures change every build). |
| `swift run -c release tapper-app` | The same app without the bundle (permissions then belong to your terminal). `--calibrate` opens calibration straight away. |
| `swift run -c release tapper-detect live` | The same classifier in the terminal, with every measurement printed. |
| `swift run -c release tapper-detect replay <folders>` | Scores the classifier on recordings, such as the calibration sessions Tapper saves. |
| `swift run -c release tapper-detect train --name Desk <folders>` | Learns a surface profile from left/right tap recordings. |

Add `-v` to `tapper-detect` to also see candidates it skipped and why, and `--profile Desk` (a name or a `.json` path) to use a calibrated profile instead of the rules.

## The app

- **Window** (opens on launch, or when you open Tapper again): *Taps* assigns an action to single / double / triple taps on each side and shows taps live; *Surfaces* picks, calibrates and deletes surface profiles; *General* has the switches, microphone, permissions and open-at-login.
- **First launch**: a welcome sheet asks for Microphone, Input Monitoring and Accessibility in one place, then offers calibration. Nothing prompts before that; *General* keeps a Permissions section for changing them later.
- **Menu bar**: on/off switch, last tap, surface picker, pop-up switch, Open Tapper, Calibrate, Settings, Quit. Closing the window turns Tapper into a menu-bar-only app. *General → Show Tapper in the menu bar* hides the icon; opening Tapper again brings the window back.
- **Gestures**: taps on one side less than 0.35 s apart make a double or triple tap. A side with only a single tap bound fires at once; otherwise a single tap waits 0.35 s. Fast actions like switching desktops feel best on single taps.
- **Actions** (`Sources/TapperApp/Actions.swift`): screenshots (toolbar, selection, selection to clipboard, screen), media and volume keys, Mission Control, App Windows, Show Desktop, previous / next desktop, switch to last app, Spotlight, lock screen, display off, open an app, open a website, run a Shortcuts shortcut, or any recorded keyboard shortcut. Actions that press keys need Accessibility permission.
- A side with only a single tap assigned reacts instantly; with a double or triple tap assigned, single taps there wait up to 0.4 s for a follow-up.
- Icon: `swift scripts/make-icon.swift` redraws `App/AppIcon.icns`.

## Calibrated surfaces (recommended)

How the chassis rocks depends on what the laptop sits on: rules learned on a bed fail on a hard table and the other way round. So each surface gets a profile (`Sources/TapperCore/TapModel.swift`), learned in about two minutes, in the posture you use it in (hands on the keyboard, thumb dropping onto the palm rest):

1. 10 taps on each palm rest (light and firm mixed).
2. Timed, skippable "not a tap" steps: rest and shift your hands on the palm rests and type a little, use the trackpad normally, knock the desk left and right of the laptop, move the laptop around, move the lid. Every jolt that gets past the filters is kept as a counter-example.

Two small logistic regressions:

- **Side model** (left / right), on the tap's *shape*: the first 60 ms in 5 time bins, for each accel and gyro axis, divided by the peak shock so tap force cancels out (30 numbers). A tap counts only if it is at least 75 % sure.
- **Tap model** (palm tap / not), on the shape plus 7 context numbers the normalisation throws away: shock strength, rotation per shock, rotation just before, tilt change, leftover shock and rotation 100–150 ms later, and lid angle change. Trained with both classes weighted equally; needs at least 3 counter-examples.

Hard filters before both: stillness before the tap, no key press (0.25 s before to 60 ms after; Tapper's own shortcut key presses are ignored), trackpad click (up to the decision, since tap-to-click clicks on lift) or finger landing on the trackpad (±0.1 s) nearby, laptop not already rotating (limit learned per profile), lid angle unchanged (< 2°), and — when the microphone is on — an audible click (high-passed mic peak ≥ 4× the background). Palm taps measured 10–50× background; moving the laptop or the lid is quiet.

**Microphone** (menu: *Listen for Tap Sounds*, on by default). Only a per-millisecond loudness level is computed; no audio is kept. macOS shows the orange mic indicator while it's on. Besides the click check it adds three numbers to the tap model (loudness, delay after the motion, loudness per shock) and two to the side model: the click reaches the mic ~8 ms sooner (relative to the motion sensor) for left taps than right ones, and left taps are about twice as loud — the mics sit toward the left, the motion sensor toward the right. Desk knocks are 5–8× louder than palm taps. With the mic on, the learned tap threshold can go down to 0.012 g for light taps. Every measurement is timed from the first sample reaching 30 % of the tap's own peak, so it doesn't shift with the trigger threshold or tap force. The decision waits 150 ms after a tap to see the laptop settle.

Profiles live in `~/Library/Application Support/Tapper/profiles/<name>.json`. Each calibration is also saved as recordings in `~/Library/Application Support/Tapper/calibrations/` (recorder format), so `tapper-detect replay` / `train` can use them.

On the table recordings (train on the position sessions plus half the desk-knock session, test on the rest): 51 / 51 palm taps on the right side with the mic (48 / 49 without), 0 false taps from typing, clicks or the held-out desk knocks.

## How left / right is decided without calibration

`Sources/TapperCore/TapDetector.swift`, from recordings on a MacBook Pro 14" M4:

1. **Find a tap.** The accelerometer's quick-motion "shock" jumps above 0.035 g, *starting from stillness*: the 70 ms before it must be quiet, and the laptop must not already be rotating. This stops the rocking after a hard tap, or a moving laptop, from counting.
2. **Skip typing and clicks.** Any key press within 0.25 s, or trackpad click within 0.15 s (the Taptic engine shakes the case).
3. **Check it's a palm-rest tap.** Gyro x must swing positive (the front of the laptop tips down).
4. **Two independent votes:**
   - **Gyro y (roll):** negative → left, positive → right.
   - **Shock ÷ forward tilt (×1000):** ≤ 8.5 → left, ≥ 10.5 → right. This doesn't depend on how hard you tap, only on how close the tap is to the motion sensor (which sits nearer the right).
5. If both votes agree it's a confident tap. If one abstains, the other decides. If they **disagree**, the tap is ignored. "Strict" mode (app menu) or `--both` requires both.

Same-side taps within 0.4 s are grouped into double / triple taps.

## Layout

```
Package.swift
Sources/TapperCore/      sensor reader (IMUReader), clock, TapDetector, TapModel (profiles), live engine
Sources/TapperApp/       the app: window, menu-bar panel, actions, HUD, calibration
App/                     Info.plist and icon for Tapper.app
scripts/                 build-app.sh, make-icon.swift, make-signing-cert.sh
Sources/tapper-detect/   command-line classifier (live / replay / train)
```

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
