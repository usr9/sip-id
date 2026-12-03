<p align="center">
  <img src="assets/hero-banner.svg" alt="SipID — Face ID for drinking water" width="100%" />
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-0B1626?style=for-the-badge&logo=apple&logoColor=4DDBFF" alt="macOS 14+ Apple Silicon" />
  <img src="https://img.shields.io/badge/Swift-5.10%20%C2%B7%200%20Deps-0B1626?style=for-the-badge&logo=swift&logoColor=33F0A8" alt="Swift 5.10 Zero Dependencies" />
  <img src="https://img.shields.io/badge/CoreML-YOLO26m%20%C2%B7%20ANE-0B1626?style=for-the-badge" alt="CoreML YOLO26m on Apple Neural Engine" />
  <img src="https://img.shields.io/badge/Judge-Gemini%20Flash%20%7C%20Ollama-0B1626?style=for-the-badge" alt="Gemini Flash or Local Ollama" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-PolyForm%20Noncommercial%201.0-0B1626?style=for-the-badge" alt="PolyForm Noncommercial License 1.0.0" /></a>
</p>

<p align="center">
  <a href="#why-this-exists">Why This Exists</a> &nbsp;·&nbsp;
  <a href="#the-hud">The HUD</a> &nbsp;·&nbsp;
  <a href="#how-it-works">How It Works</a> &nbsp;·&nbsp;
  <a href="#quick-start">Quick Start</a> &nbsp;·&nbsp;
  <a href="#judge-modes--benchmarks">Benchmarks</a> &nbsp;·&nbsp;
  <a href="#settings--controls">Settings</a> &nbsp;·&nbsp;
  <a href="#contributing">Contributing</a> &nbsp;·&nbsp;
  <a href="#security--privacy">Security</a>
</p>

<br />

> **A native macOS menu-bar app that freezes every display behind a frosted-glass, Face ID–style biometric HUD until your webcam verifies you actually took a sip of water.**
>
> No smart bottle. No Electron bloat. Pure native SwiftUI, Apple Vision, CoreML on the Neural Engine, and an AI judge that roasts fake sips.

---

## Why This Exists

I have a very modern problem: **I'm hopelessly addicted to working on my computer with AI — and completely incapable of remembering to drink water while doing it.**

Six hours disappear into *"just one more prompt"*, coding agents, and terminal tabs, while a full glass of water sits 30 cm from my keyboard, completely untouched, slowly becoming a permanent desk ornament.

Hydration notifications don't work — you dismiss them on autopilot in 0.2 seconds. Smart bottles still let you ignore them. So I went with the only reasonable fix: **a full-screen biometric hostage situation.**

Every 45 minutes, SipID hijacks every monitor on my Mac, blocks `⌘Tab` and `⌘Q`, turns on the webcam, runs an on-device Neural Engine detector plus a vision LLM judge, and refuses to give my prompts back until I drink real water on camera — roasting me if I try to fake it.

---

## The HUD

<!-- HERO_DEMO_ASSET: swap to assets/sipid-demo.gif once the looping Rive GIF lands -->
<p align="center">
  <img src="assets/hud-preview.svg" alt="SipID biometric lock overlay HUD in sipping state with YOLO26m brackets, 24-tick mouth intake ring, 5-frame proof strip, and AI judge verdicts" width="100%" />
  <br />
  <sub>Biometric lock overlay HUD in live sipping state — Face ID–style 24-tick mouth ring, YOLO26m clear-glass tracking &amp; 5-frame proof strip.</sub>
</p>

<p align="center">
  <img src="assets/state-palette.svg" alt="SipID five biometric HUD states: Scanning, Vessel Locked, Sipping, Verified, Not Verified" width="100%" />
</p>

### Why it doesn't feel like a toy

| Capability | What actually happens under the hood |
| :--- | :--- |
| **Private ~30 fps live tracking** | Apple Vision tracks your face, lip contour, and hands while CoreML **YOLO26m** runs on the Neural Engine (~21 ms/frame). Live video never leaves your Mac. |
| **Clear-glass stability** | Vision's per-class probabilities for `cup`, `wine glass`, and `bottle` are summed and smoothed with an exponential moving average + **One Euro filters**, eliminating label flicker and jitter. |
| **Survives face occlusion** | Clear glasses vanish the moment they touch your face. SipID pairs the vessel to your hand (ignoring bottles parked on your desk) and tracks a ghost box through occlusion until you lower it. |
| **Anti-spoof AI judge + roasts** | Once per sip, 5 keyframes (`APPROACH`, 3× `SIP`, `LOWER`) go to **Gemini Flash** (~3 s) or **local Ollama**. Miming or holding a glass near your chin gets rejected with a shake and a one-line roast. |
| **A lock that holds** | Covers every display — including monitors plugged in mid-lock — swallows `⌘Tab`, `⌘Q`, `⌘H`, `⌘W`, hides Dock & menu bar, reclaims stolen focus, and hands focus back to your previous app on unlock. |
| **Respects real life** | Pauses the timer while your Mac sleeps or is locked, postpones checks by 2 minutes during video calls (when another app holds the camera), and keeps `⌥⌘⎋` Force Quit available as an escape hatch. |

---

## How It Works

<p align="center">
  <img src="assets/pipeline-architecture.svg" alt="SipID 3-stage architecture: On-Device Tracking, Episode Engine, AI Judge and Multi-Display Lock" width="100%" />
</p>

1. **On-device tracking (`~21 ms / frame` on Apple Neural Engine)**
   `AVCaptureSession` feeds mirrored 30 fps frames into Apple Vision (face landmarks, lip polygon, hand pose) and a compiled `YOLO26m` CoreML detector. ByteTrack-style hysteresis (`0.30` start / `0.10` keep) locks onto the vessel in your hand and ignores stationary bottles on the desk. SwiftUI `Canvas` interpolates every box and radial tick at display refresh rate (**60–120 Hz**) without per-frame view diffing.
2. **Event-driven sip episodes (not a blind timer)**
   A sip starts only when the tracked vessel (or the hand holding it) reaches your mouth, stays active while the glass disappears against your face, and completes when you lower it. Contact shorter than **0.8 s** is rejected locally as too quick. Five frames spanning the full arc — `APPROACH → SIP → SIP → SIP → LOWER` — are selected automatically.
3. **Fail-safe AI judging (1 call per check)**
   The 5 frames plus compact tracker hints are sent once to your configured judge, returning a strict JSON verdict. Transient rate limits, timeouts, or malformed responses retry automatically once. If the judge is down and on-device tracking recorded strong mouth contact (> 1 s), SipID can verify locally instead of locking you out — or let you **Retry judge** on the exact same 5 frames so you never have to drink twice.

<details>
<summary><strong>Inspect a real structured AI verdict &amp; sample roasts</strong></summary>

```json
{
  "observations": "Person raises a clear glass of water to lips, tilts it back across three frames, then lowers the glass.",
  "vessel": "clear water glass",
  "vessel_at_lips": true,
  "sip_probability": 0.98,
  "verified": true,
  "confidence": 0.98,
  "roast": "Proper hydration form worthy of an exhibition."
}
```

Real one-liners produced by the judge in testing:
- **Verified:** *"Proper hydration form worthy of an exhibition."*
- **Verified:** *"Now that is what I call absolute hydration perfection."*
- **Fake sip caught:** *"Nice slideshow but nobody actually took a sip here."*

</details>

---

## Quick Start

### Requirements

- **macOS 14.0+ (Sonoma or newer)** on **Apple Silicon** (recommended for Neural Engine speed)
- **Swift 5.10+** (Xcode or Xcode Command Line Tools)
- **Python 3.12** (or [`uv`](https://docs.astral.sh/uv/)) for the one-time CoreML export of `yolo26m`
- A **Gemini API key** (`GEMINI_API_KEY` or entered in Settings), **Ollama** running locally, or **On-device only** mode

### Build & Run in One Command

```bash
git clone https://github.com/usr9/sip-id.git
cd sip-id
./scripts/setup-and-run.sh
```

What `setup-and-run.sh` does:
1. Exports `yolo26m` with embedded NMS to `Resources/yolo26m.mlpackage` (one time, via `uv` or `python3` venv).
2. Builds `build/SipID.app` in release mode, compiles the CoreML package when `coremlcompiler` is available, and ad-hoc signs the bundle.
3. Launches **SipID** (opens the frosted-glass Dashboard window and adds the droplet icon to your menu bar).

### Jump Straight Into a Live Lock Check

```bash
open build/SipID.app --args --lock-now
```

> [!TIP]
> On first launch, macOS asks for **Camera permission** before any lock engages. SipID runs natively from `build/SipID.app` with zero background daemons or login-item surprises.

---

## Judge Modes & Benchmarks

### Choosing a Verification Mode

Switch anytime from the menu-bar droplet → **Settings…** (or directly on the Dashboard):

| Feature | Gemini Flash *(Default)* | Ollama *(Local)* | On-Device Only |
| :--- | :---: | :---: | :---: |
| **Catches miming / fake sips** | ✓ | ✓ | — |
| **Custom one-line roasts** | ✓ | ✓ | — |
| **100% offline / zero cloud traffic** | — | ✓ | ✓ |
| **No API key required** | — | ✓ | ✓ |
| **Typical verdict speed** | ~2.5–3 s | Hardware-dependent | Instant |
| **Default model** | `gemini-3.5-flash` | `gemma4:12b` | `YOLO26m` + Vision |

> [!NOTE]
> `gemini-3.5-flash` is the default because across 6 tested Flash variants it matched accuracy on real vs. fake drinking sets while responding in **~3 s** (compared to 20–27 s on `gemini-3.8-flash`). The API key is always sent via the `x-goog-api-key` header, never in the URL.

### Measured On-Device Performance *(Apple M5 Pro)*

| Benchmark | Result | Notes |
| :--- | :--- | :--- |
| **Vessel detection recall** | **30 / 45** real drinking photos | `YOLO26m` outperformed `YOLO11m` (`27 / 45`) with stronger clear-glass confidence |
| **Full vision pipeline latency** | **~21 ms / frame** | CoreML `YOLO26m` on Neural Engine + Apple Vision face, lip & hand tracking |
| **HUD animation smoothness** | **60–120 Hz** | `HUDDisplayAnimator` interpolates geometry independently of 30 fps camera ticks |
| **Sip state machine suite** | **10 / 10 passing** | Headless scenarios covering occlusion, desk bottles, 6 s chugs, quick touches & malformed JSON |

---

## Settings & Controls

### Lock-Screen Controls

| Control | Action |
| :--- | :--- |
| **`Space`** | Manual 5-frame capture (handy for unusual vessels like dark thermoses or straws) |
| **Hold to skip** | Unlocks after the minimum lock countdown (`15 s` default) — **resets your streak to 0** |
| **Retry judge** | Re-submits the exact same 5 proof frames if the network or API hiccupped |
| **`⌘Tab` `⌘Q` `⌘H` `⌘W`** | Blocked while locked |
| **`⌥⌘⎋` (Force Quit)** | Always left open as an OS-level escape hatch |

### Configurable Preferences *(Menu bar droplet → Settings…)*

| Setting | Default | Description |
| :--- | :--- | :--- |
| **Break interval** | `45 min` | Countdown between hydration locks (auto-pauses on sleep / screen lock) |
| **Minimum lock timer** | `15 s` | Time before the hold-to-skip button unlocks |
| **Lock enforcement** | Strict w/ hold-to-skip | Stay locked until verified, or auto-unlock when the timer ends |
| **Judge provider** | `Gemini Flash` | Switch between Gemini Flash, local Ollama (`http://127.0.0.1:11434`), or On-device only, with **Test connection** |
| **Minimum sip length** | `0.8 s` | Shortest mouth-contact duration accepted as a real sip |
| **Detector sensitivity** | `0.30` | Starting confidence threshold for vessel acquisition (`0.10` hysteresis keep) |
| **Postpone during calls** | `On` | Defers checks by 2 minutes whenever another app is actively using the camera |
| **On-device fallback** | `On` | Auto-verifies locally if the AI judge fails after strong on-device sip evidence |
| **Sound effects** | `On` | Synthesized `AVAudioEngine` chimes for lock-on, shutter capture, verified & rejected states |

---

## Architecture

SipID is **20 native Swift files (~5,260 lines)** with **zero third-party Swift package dependencies** — linking solely against `AppKit`, `AVFoundation`, `CoreML`, `CoreImage`, `Vision`, `QuartzCore`, and `SwiftUI`.

<details>
<summary><strong>Explore the repository layout</strong></summary>

```text
sip-id/
├── Package.swift                             # Swift 5.10 executable target, zero SPM deps
├── Config/Info.plist                         # Bundle metadata (v0.2.0, macOS 14.0+, camera usage)
├── LICENSE                                   # PolyForm Noncommercial License 1.0.0
├── SECURITY.md                               # Vulnerability reporting & privacy model
├── CONTRIBUTING.md                           # PR & issue contribution workflow
├── .github/                                  # CODEOWNERS, CI workflow, Dependabot & PR/issue templates
├── assets/                                   # Repo SVG & visual showcase assets
├── scripts/
│   ├── setup-and-run.sh                      # One-command model export, release build & launch
│   ├── build-app.sh                          # Release build, CoreML compilation & ad-hoc signing
│   └── export-yolo-coreml.py                 # Exports Ultralytics YOLO26m -> CoreML w/ NMS
└── Sources/SipID/
    ├── App/
    │   ├── SipIDApp.swift                    # @main entry, --lock-now / --selftest routing, ⌘Q guard
    │   ├── AppState.swift                    # Timer, sleep/call deferral, streaks, lock orchestration
    │   ├── SettingsStore.swift               # UserDefaults persistence & judge factory
    │   ├── SoundFX.swift                     # Procedural AVAudioEngine chimes
    │   └── SelfTest.swift                    # Headless CLI test runner (machine, detect, judge)
    ├── Vision/
    │   ├── CameraPipeline.swift              # 30 fps AVCaptureSession + Vision/CoreML dispatch
    │   ├── VesselTracker.swift               # Class-sum EMA, ByteTrack hysteresis, hand-ghost box
    │   ├── SipDetector.swift                 # Event-driven sip episode state machine & keyframing
    │   ├── OneEuroFilter.swift               # Speed-adaptive low-latency box smoothing
    │   └── CoordinateMapper.swift            # Vision <-> mirrored screen coordinate transforms
    ├── Judge/
    │   ├── HydrationJudge.swift              # Prompt, JSON schema, lenient parser & retry logic
    │   ├── GeminiJudge.swift                 # Gemini generateContent client (header auth + thinking config)
    │   └── OllamaJudge.swift                 # Local Ollama /api/chat client + prewarm & health check
    └── UI/
        ├── LockOverlayView.swift             # Frosted-glass HUD, top island, stepper, proof strip, verdict
        ├── VisionHUDCanvas.swift             # 60–120 Hz Metal-backed biometric Canvas overlay
        ├── OverlayWindowController.swift     # Multi-display .screenSaver panels & shortcut guards
        ├── CameraPreviewView.swift           # Deterministically mirrored AVCaptureVideoPreviewLayer
        ├── DashboardWindowView.swift         # Launch dashboard with stats, countdown & quick test
        ├── MenuBarPopoverView.swift          # Compact droplet menu-bar popover
        └── SettingsView.swift                # Judge setup, Test connection & lock tuning UI
```

</details>

---

## Self-Tests

SipID ships with a built-in **headless test harness** that runs straight from the compiled binary — safe over SSH with no GUI needed:

```bash
B=build/SipID.app/Contents/MacOS/SipID

$B --selftest-machine              # 10 sip episode & verdict parser scenarios
$B --selftest-detect <image-dir>   # CoreML YOLO26m + Vision detection benchmark on stills
$B --selftest-judge  <image-dir>   # Live end-to-end call against the configured AI judge
```

<details>
<summary><strong>Sample output from <code>--selftest-machine</code> (10 / 10 passing)</strong></summary>

```text
PASS  normal sip through occlusion         contact=2.07s captures=6 strong=true
PASS  quick touch rejected locally         tooShort=true
PASS  desk bottle + hand at face ignored   sipStarted=false
PASS  glass invisible at mouth (no hand)   contact=2.37s
PASS  long 6s chug                         contact=6.03s
PASS  manual capture                       manual=true
PASS  weak detection is not strong evidence strong=false
PASS  proof frame selection                roles=APPROACH,SIP,SIP,SIP,LOWER offsets=["-0.5", "0.4", "1.8", "2.7", "4.0"]
PASS  lenient verdict parsing              verdict=Optional(true)
PASS  truncated JSON is an error, not a verdict
SELFTEST PASS
```

</details>

---

## Contributing

**`main` is protected — direct pushes are disabled.** Everyone is welcome to help make SipID better, and all changes go through GitHub's issue and pull-request workflow:

- **Bugs & feature ideas:** Open an [Issue](https://github.com/usr9/sip-id/issues/new/choose) using the Bug Report or Feature Request template before starting large changes.
- **Code, HUD, or docs changes:** Fork the repo, create a branch off `main`, verify `swift build -c release` and `--selftest-machine` pass, and open a [Pull Request](https://github.com/usr9/sip-id/pulls) against `main`.

See [`CONTRIBUTING.md`](CONTRIBUTING.md) for the full checklist and code guidelines.

---

## Security & Privacy

- **On-device live vision:** Your 30 fps webcam feed stays strictly on your Mac (`Apple Vision` + `CoreML YOLO26m`). Raw video is never recorded or uploaded.
- **Minimal judge payload:** With Gemini Flash, only 5 resized proof JPEGs are sent once per sip over HTTPS with the API key in the `x-goog-api-key` header (never in the URL). Switch to **Ollama (Local)** or **On-Device Only** for 100% offline use.
- **Reporting vulnerabilities:** Please **do not** open a public issue for security bugs. Report them privately via [GitHub Security Advisories](https://github.com/usr9/sip-id/security/advisories/new) — see [`SECURITY.md`](SECURITY.md) for full details.

---

## License

Licensed under the **[PolyForm Noncommercial License 1.0.0](LICENSE)** — free to use, study, modify, and share for **personal, educational, and noncommercial purposes**. Commercial use is not permitted without explicit permission.

---

<p align="center">
  <sub>Built with SwiftUI, Apple Vision, CoreML, and a healthy distrust of developers remembering to drink water.</sub>
</p>
