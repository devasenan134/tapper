# How Tapper works

This is the design and engineering guide: how a tap is found and told apart from everything else, how calibration works, and how the code is laid out. For installing and using the app, see the [README](../README.md).

## Contents

- [The idea](#the-idea)
- [From a tap to a shortcut](#from-a-tap-to-a-shortcut)
- [Finding a tap](#finding-a-tap)
- [Filtering out everything else](#filtering-out-everything-else)
- [Left or right](#left-or-right)
- [Calibrated surfaces](#calibrated-surfaces)
- [The microphone](#the-microphone)
- [Double and triple taps](#double-and-triple-taps)
- [The app](#the-app)
- [Code layout](#code-layout)
- [Command-line tools](#command-line-tools)

## The idea

Apple silicon MacBooks have a motion sensor (accelerometer and gyroscope) inside the case. A light tap on a palm rest makes the whole chassis move a tiny amount, and the shape of that movement differs depending on where the tap lands. Tapper reads the sensor about 800 times a second, finds taps, works out which side they came from, and runs the shortcut you assigned.

The hard part isn't finding taps. It's ignoring everything that isn't one: typing, trackpad clicks, resting hands, knocks on the desk, moving the laptop and opening the lid all shake the chassis too.

## From a tap to a shortcut

```mermaid
flowchart LR
    IMU[Motion sensor<br/>~800 Hz] --> Find[Find a tap<br/>shock from stillness]
    Find --> Filter[Filters<br/>keys, clicks, trackpad,<br/>rotation, lid, sound]
    Mic[Microphone<br/>loudness only] --> Filter
    Lid[Lid angle] --> Filter
    Input[Key / click / touch<br/>timestamps] --> Filter
    Filter --> Side[Left or right?<br/>profile or rules]
    Side --> Group[Group into<br/>1×, 2×, 3×]
    Group --> Action[Run the shortcut]
```

Every decision is made 150 ms after the tap starts, so Tapper can see whether the laptop settles (a tap) or keeps moving (a bump or a lift).

## Finding a tap

`Sources/TapperCore/TapDetector.swift`

1. The accelerometer's quick-motion "shock" jumps above a threshold (0.035 g by default; a calibrated profile can learn a lower one, down to 0.012 g with the microphone on, or 0.018 g without it).
2. The 70 ms before it must be quiet, and the laptop must not already be rotating. This stops the rocking after a hard tap, or a laptop being moved, from counting.
3. Every measurement is timed from the first sample that reaches 30 % of the tap's own peak, so features don't shift with tap force or the trigger threshold.

## Filtering out everything else

A candidate is dropped if any of these is true:

| Filter | Window |
|---|---|
| A key was pressed | 0.25 s before to 60 ms after. Tapper's own shortcut key presses are ignored. |
| The trackpad was clicked | 0.15 s before to the decision (tap-to-click clicks on lift). |
| A finger touched the trackpad | ±0.15 s. Includes two- and three-finger gestures and scrolling. |
| The laptop was already rotating | limit learned per profile. |
| The lid angle changed | more than 2°. |
| No audible click | with the microphone on: the high-passed mic peak must be at least 4× the background. |

Key and trackpad events come from a listen-only event tap (`InputTap.swift`), which records *when* something happened, never which key.

## Left or right

### Without calibration (rules)

From recordings on a 14-inch MacBook Pro (M4):

1. **Is it a palm-rest tap?** Gyro x must swing positive: the front of the laptop tips down.
2. **Two independent votes:**
   - **Roll (gyro y):** negative means left, positive means right.
   - **Shock ÷ forward tilt (×1000):** 8.5 or less means left, 10.5 or more means right. This depends on how close the tap is to the motion sensor (which sits nearer the right), not on how hard you tap.
3. If both votes agree, it's a confident tap. If one abstains, the other decides. If they disagree, the tap is ignored. *Strict* mode requires both.

### With calibration (profiles)

See below. A calibrated profile replaces the rules with two small learned models.

## Calibrated surfaces

How the chassis rocks depends on what the laptop sits on: rules learned on a bed fail on a hard table, and the other way round. So each surface gets its own profile (`TapModel.swift`), learned in about two minutes, in the posture you actually use (hands on the keyboard, thumb dropping onto the palm rest).

**What calibration asks for**

1. Ten taps on each palm rest, mixing light and firm, thumb and other fingers.
2. Timed, skippable "not a tap" steps: rest and shift your hands and type a little, use the trackpad normally, knock the desk left and right of the laptop, move the laptop, move the lid. Every jolt that gets past the filters is kept as a counter-example.

**Two logistic regressions**

- **Side model** (left or right), on the tap's *shape*: the first 60 ms in 5 time bins for each accelerometer and gyroscope axis, divided by the peak shock so tap force cancels out (30 numbers). A tap counts only if the model is at least 75 % sure.
- **Tap model** (palm tap or not), on the shape plus 7 context numbers the normalisation throws away: shock strength, rotation per shock, rotation just before, tilt change, leftover shock and rotation 100–150 ms later, and lid angle change. Both classes are weighted equally; it needs at least 3 counter-examples.

Profiles are stored in `~/Library/Application Support/Tapper/profiles/<name>.json`. Each calibration session is also saved in `~/Library/Application Support/Tapper/calibrations/`, so `tapper-detect replay` and `train` can reuse it.

**Results.** On table recordings (trained on the position sessions plus half the desk-knock session, tested on the rest): 51 of 51 right-side palm taps found with the microphone (48 of 49 without), and no false taps from typing, clicks or the held-out desk knocks.

## The microphone

On by default (*Listen for Tap Sounds* in the menu). Only a per-millisecond loudness level is computed; no audio is kept. macOS shows the orange microphone indicator while it's on.

Besides the click check, it adds three numbers to the tap model (loudness, delay after the motion, loudness per shock) and two to the side model:

- The click reaches the microphone about 8 ms sooner, relative to the motion sensor, for left taps than for right ones.
- Left taps are about twice as loud. The microphones sit toward the left, the motion sensor toward the right.

Desk knocks are 5–8× louder than palm taps, and moving the laptop or the lid is quiet. If the microphone stream drops out, Tapper leaves the sound features out instead of treating the tap as silent.

## Double and triple taps

Taps on the same side less than 0.35 s apart make a double or triple tap (`GestureGrouper`).

- A side with only a single tap assigned fires at once.
- Otherwise a single tap waits 0.35 s for a follow-up.
- A follow-up that is clearly heard (mic at least 6× background) is accepted even if the chassis is still moving from the first tap.
- If the first tap of a pair was unsure about its side, the pair is kept when both taps together are at least 75 % sure.

Fast actions like switching desktops feel best on single taps.

## The app

`Sources/TapperApp/`

- **Window**: the sidebar lists *All Apps*, then each app with its own taps (added with Add App at the bottom: apps with ready-made taps, apps open now, or any app; removed from the context menu, the toolbar or Delete), then *Surfaces* and *General*. A taps page draws the deck from above with the three shortcuts for each side on the palm rest you tap (`PalmRestMap.swift`); click one to see and finish it below the map. The actions library sits in an inspector on the right, grouped by kind with the app's own actions first and a search field; drag an action onto a tap, or click it to give it to the selected tap. Custom actions ask for their app, address, Shortcut or keys right after they are placed. Starter sets (`StarterSets.swift`, with Undo), Test Taps and How to Tap are in the toolbar. An app's taps are stored by bundle ID and run while that app is in front; an empty one falls back to All Apps, and the wait for a double or triple tap follows the app in front. Known apps (`AppSuggestions.swift`: Zoom, Teams, browsers, Spotify, Music, Keynote, PowerPoint, Slack, VS Code, Finder) start with their usual shortcuts filled in; ones whose key types something else on the current keyboard layout are hidden. *Surfaces* picks, calibrates and deletes profiles; *General* has the switches, microphone, permissions and open at login.
- **First launch**: a welcome sheet asks for the three permissions in one place, asks for one real tap (no shortcut runs) so the first thing a new user does is succeed, then offers calibration. Nothing prompts before that.
- **Test Taps** (Taps page): while on, each gesture lights up the slot it maps to and nothing runs. The rhythm strip under it is always visible but dimmed until test mode is on: tap twice and see the gap against the 0.35 s double-tap window. Switches itself off when you leave the page.
- **General**: System, Light or Dark appearance; and whether ⌘Q quits Tapper or only closes the window (Quit buttons, logging out and shutting down still quit).
- **Surface hints** (`SurfaceHints.swift`): when three taps within 40 s pass the filters but come out unsure, Tapper checks them against your other saved surfaces. If one would have been sure about at least two thirds of them, it suggests switching to it; otherwise it suggests calibrating here. At most once every 10 minutes.
- **Menu bar**: on/off switch, last tap, surface picker, pop-up switch, Open Tapper, Calibrate, Settings, Quit. Closing the window leaves Tapper in the menu bar.
- **Pop-up (HUD)**: a slim glass capsule rises from the bottom edge on the side you tapped, says which shortcut ran, and sinks back the same way.
- **Actions** (`Actions.swift`): screenshots, media and volume keys, Mission Control, App Windows, Show Desktop, previous and next desktop, last app, Spotlight, lock screen, display off, open an app or website, run a Shortcut, or any recorded key combination.
- **Icon**: `swift scripts/make-icon.swift` draws `App/AppIcon.icns`.

**Updates** (`Updater.swift`): once a day (if enabled) Tapper asks the GitHub API for the latest release. "What's new" is the bullet list under a `## What's new` heading in the release notes, so write that part for users. Installing downloads `Tapper.zip`, unpacks it, and accepts the new app only if it satisfies the running app's designated requirement (same bundle id, same signing certificate). It then swaps the bundle in place, relaunches, and shows what's new once. Releases must therefore be signed with the same certificate as the previous one.

**Signing.** macOS ties permissions to the app's signature. An ad hoc signature changes with every build, so permissions would be lost on each rebuild. `scripts/make-signing-cert.sh` creates a local self-signed certificate once, and `build-app.sh` signs with it, so the identity stays stable.

## Code layout

```
Package.swift
App/                     Info.plist and icon for Tapper.app
Sources/TapperCore/      sensors (IMU, lid, mic, input), TapDetector, TapModel, live engine
Sources/TapperApp/       the app: window, menu bar, calibration, onboarding, actions, HUD
Sources/tapper-detect/   command-line classifier (live / replay / train)
scripts/                 build-app.sh, make-icon.swift, make-signing-cert.sh
```

## Command-line tools

Run from the repository root:

| Command | What it does |
|---|---|
| `scripts/build-app.sh --open` | Builds and opens `build/Tapper.app`. |
| `scripts/make-signing-cert.sh` | Run once: creates the local signing certificate. |
| `swift run -c release tapper-app` | The app without the bundle (permissions then belong to your terminal). `--calibrate` opens calibration straight away. |
| `swift run -c release tapper-detect live` | The classifier in the terminal, printing every measurement. |
| `swift run -c release tapper-detect replay <folders>` | Scores the classifier on recordings, such as saved calibration sessions. |
| `swift run -c release tapper-detect train --name Desk <folders>` | Learns a surface profile from tap recordings. |

Add `-v` to `tapper-detect` to see skipped candidates and why, and `--profile Desk` (a name or a `.json` path) to use a calibrated profile instead of the rules.
