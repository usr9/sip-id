# SipID

**Face ID unlocks your Mac with your face. SipID unlocks it when you drink water.**

A native macOS (Apple Silicon) menu-bar app. On a timer it locks every display behind a frosted-glass,
Face ID–style HUD until the camera sees you take a real sip.

## How it works

1. **On-device tracking (Neural Engine, ~30 fps, nothing leaves the Mac)**
   - Apple Vision tracks your face, lips and hands.
   - A CoreML **YOLO26m** detector tracks the glass, cup, mug or bottle. Class scores are summed and averaged
     over time, so a clear glass doesn't flicker between CUP, GLASS and nothing.
   - One Euro filters keep the boxes steady when you're still and fast when you move.
2. **Sip detection is an episode, not a timer**
   - It starts when the vessel (or the hand holding it) reaches your mouth.
   - It keeps counting while the glass is hidden against your face, then ends when you lower it.
   - Touching your lips for under 0.8 s counts as "too quick". A bottle standing on the desk never triggers it.
   - Proof frames cover the whole sip: approach → 3 sip frames → lowering.
3. **AI judge (once per check)**
   - **Gemini Flash** (default) or **local Ollama** reviews the frames with the on-device evidence and returns
     a verdict, its observations and a one-line roast.
   - It retries once on rate limits, timeouts and garbled replies.
   - If the judge is down and the camera clearly saw a vessel at your mouth for over a second, SipID verifies
     on-device instead of locking you out (toggle in Settings). Otherwise you can retry with the same frames.
4. **A lock that actually locks**
   - Covers every display, including ones plugged in mid-lock.
   - Blocks ⌘Tab, ⌘Q, ⌘H and ⌘W, hides the Dock and menu bar, and grabs focus back if something steals it.
   - Hands focus back to your previous app when you're done.
   - After the minimum lock time you can hold to skip (this resets your streak).
   - Force Quit (⌥⌘⎋) stays available as an escape hatch.
   - The countdown pauses while the Mac sleeps or is locked, and checks are postponed during video calls.

## Quick start

```bash
./scripts/setup-and-run.sh
```

1. Exports `yolo26m` to CoreML (`Resources/yolo26m.mlpackage`, one time, via `uv` + Python 3.12).
2. Builds `build/SipID.app` (release, ad-hoc signed).
3. Launches it.

## Self-tests (headless, safe over SSH)

```bash
B=build/SipID.app/Contents/MacOS/SipID
$B --selftest-machine              # sip state machine scenarios
$B --selftest-detect <image-dir>   # CoreML + Vision detection on photos
$B --selftest-judge  <image-dir>   # one real call to the configured judge
```

## Settings

Click the droplet in the menu bar → **Settings…**: Gemini key/model or Ollama model (with **Test connection**),
lock behavior, minimum sip length, detection sensitivity, on-device fallback, and video-call postponing.
