<p align="center">
  <img src="App/AppIcon-1024.png" width="128" alt="Tapper icon">
</p>

<h1 align="center">Tapper</h1>

<p align="center">
  <b>Turn the palm rests beside your MacBook's trackpad into shortcut buttons.</b><br>
  Tap once, twice or three times, on the left or the right.
</p>

<p align="center">
  <a href="https://devasenan134.github.io/tapper/"><b>Website</b></a> ·
  <a href="../../releases/latest"><b>Download</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#how-to-tap">How to tap</a> ·
  <a href="docs/DESIGN.md">How it works</a>
</p>

<p align="center">
  <img src="docs/images/hero.svg" alt="A MacBook seen from above, with a tap on each palm rest. Left: 1 tap Screenshot, 2 taps Last App, 3 taps Spotlight. Right: 1 tap Next Desktop, 2 taps Previous Desktop, 3 taps Mission Control.">
</p>

## What it does

- **Six buttons, no hardware.** Single, double and triple taps on each side, so six shortcuts in total.
- **Any action you like.** Screenshots, switching desktops, Mission Control, media and volume, Spotlight, lock screen, opening an app or website, running a Shortcut, or any key combination.
- **Lives in the menu bar.** Small, quiet, and off with one click.

<p align="center">
  <img src="docs/images/how-it-works.svg" alt="1, Feel: the motion sensor inside your MacBook feels the tap. 2, Check: the microphone hears its click; typing, clicks and bumps are ignored. 3, Run: your shortcut runs.">
</p>

## Install

You need a MacBook with Apple silicon and macOS 14 or later.

1. **Download** `Tapper.zip` from the [latest release](../../releases/latest), unzip it, and drag **Tapper** into Applications.
2. **Open it.** Tapper isn't notarized by Apple yet, so the first time macOS blocks it. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.
3. **Allow three permissions** when the welcome screen asks (see [Privacy](#privacy) for why).
4. **Calibrate** — about two minutes of tapping, so Tapper learns how your taps feel.

Then pick your shortcuts on the **Taps** page. That's it.

## How to tap

| | |
|---|---|
| 👍 **Where** | On the flat aluminium left or right of the trackpad, where your palms rest. |
| ✋ **How** | A light tap with your thumb or a finger, like tapping a table to get attention. No need to hit hard. |
| ⏱ **Double and triple** | Like a relaxed double-click: about 0.15 to 0.3 seconds between taps. |
| 🛋 **New surface?** | Desk, lap and sofa feel different. Calibrate once on each and switch from the menu bar. |

## Privacy

Everything stays on your Mac. Nothing is recorded, stored or sent anywhere.

- **Microphone** — hears the *click* of a tap, to tell it from a bump. Only a loudness level is measured; no audio is kept.
- **Input Monitoring** — knows *when* you type or use the trackpad, so those don't count as taps. Never *which* keys.
- **Accessibility** — lets your shortcuts press keys for you.

## For developers

```sh
scripts/make-signing-cert.sh   # once: keeps permissions across rebuilds
scripts/build-app.sh --open    # build and open build/Tapper.app
```

How the detection, calibration and app are designed and built: **[docs/DESIGN.md](docs/DESIGN.md)**.

## License

Apache License 2.0. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
