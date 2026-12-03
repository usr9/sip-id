# Security Policy

## Supported Versions

Security fixes are applied to the latest commit on `main` (`0.2.x`).

| Version | Supported |
| :--- | :---: |
| `0.2.x` (`main`) | ✓ |
| `< 0.2.0` | — |

## Reporting a Vulnerability

**Please do not report security vulnerabilities through public GitHub issues, discussions, or pull requests.**

Instead, use GitHub's Private Vulnerability Reporting:

- Open a private report at: **[Security Advisories → New](https://github.com/usr9/sip-id/security/advisories/new)**

Include as much detail as possible:
- What the vulnerability affects (file/component, macOS version, Swift/Python version).
- Clear reproduction steps or a minimal proof of concept.
- Potential impact and any suggested remediation.

This is a personal open-source project maintained on a best-effort basis; reports will be reviewed and acknowledged as promptly as possible.

## Security & Privacy Model

To help evaluate what is and is not in scope:

- **On-device camera processing:** Live 30 fps face, lip, hand, and vessel tracking (`Apple Vision` + `CoreML YOLO26m`) runs locally on your Mac. Raw camera streams never leave your machine.
- **AI judge traffic:** When **Gemini Flash** is enabled, only 5 resized JPEG proof frames per drinking episode (plus short tracker notes) are sent over HTTPS to Google's Generative Language API. Switching the judge to **Ollama (Local)** or **On-Device Only** keeps all data off the network.
- **API key handling:** Gemini API keys are always transmitted in the `x-goog-api-key` HTTPS request header, never in URL query parameters. Keys entered in the Settings window are currently persisted locally in `UserDefaults` (`~/Library/Preferences/com.usr9.sipid.plist`); if you prefer not to store keys in preferences, pass `GEMINI_API_KEY` via the environment or use a local judge mode.
- **Lock screen scope:** SipID's full-screen overlay (`⌘Tab`, `⌘Q`, `⌘H`, `⌘W` blocking and multi-display cover) is a self-imposed hydration reminder — not an OS security boundary. `⌥⌘⎋` (Force Quit) is intentionally left available as an escape hatch.
- **No secrets in contributions:** Never include API keys, private hostnames/emails, personal camera snapshots, or local preference plists in issues or pull requests.
