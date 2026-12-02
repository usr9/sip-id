# SipID

**Face ID unlocks your Mac with your face. SipID unlocks your Mac when you drink water.**

A native macOS Apple Silicon menu-bar app that locks your screen(s) on a recurring timer behind an Apple VisionOS / Face ID–style frosted-glass HUD until you take a verified sip of water.

## How it works

1. **Live 60–120 fps HUD (100% local on Apple Neural Engine):**
   - **Apple Vision** (`VNDetectFaceLandmarksRequest`) tracks your face, eye markers, and exact lip contour with a pulsing mouth reticle.
   - **CoreML YOLO11n** (`VNCoreMLRequest`) tracks water bottles, cups, mugs, and glasses with smoothed sci-fi corner brackets and a live proximity tether to your mouth.
   - When the vessel reaches your mouth, a radial sip progress ring fills while **4 timestamped proof frames** snap into the bottom proof strip.
2. **AI Drinking Judge (runs once per break on the 4 frames):**
   - **Gemini Flash** (default) or **local Ollama** (e.g. `gemma4:12b`, `qwen3.5:latest`, `qwen3-vl:4b`) inspects the 4 frames to catch fake drinking and returns a verdict + short roast.
   - Includes a **Vision Only** mode and manual `Space` capture fallback for unusual mugs.
3. **Universal Lock across all AI tools:**
   - Locks *everything* across all connected displays (Claude Code, OpenBot, T3 Chat, browsers, terminals) at `.screenSaver` level with a configurable **15-second lock timer** (unlocks immediately the second your sip is verified).

## Quick Start (macOS 14+ / Apple Silicon)

```bash
./scripts/setup-and-run.sh
```

What this does:
1. Exports `yolo11n.pt` to CoreML (`Resources/yolo11n.mlpackage` with embedded NMS) using `uv` + Python 3.12 (one-time).
2. Compiles `SipID` in release mode and packages `build/SipID.app` with camera permissions and ad-hoc code signing.
3. Launches `SipID` in your menu bar (look for the water droplet icon).

## Configuring Gemini Flash or Ollama

Click the **SipID** droplet in your menu bar → **Settings…**

- **Gemini Flash:** Paste your Gemini API key (or launch with `GEMINI_API_KEY` set in your environment). Default model: `gemini-2.5-flash`.
- **Ollama (100% local):** Switch Judge to **Ollama** (works with `gemma4:12b`, `qwen3.5:latest`, `qwen3-vl:4b`, `gemma3:4b`, `moondream`).
- **Instant testing:** Click **Lock Screen & Verify Sip Now** in the menu bar popover.
