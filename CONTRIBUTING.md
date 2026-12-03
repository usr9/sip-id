# Contributing to SipID

Thanks for your interest in improving **SipID**!

> **Branch policy:** `main` is protected. Direct pushes to `main` are disabled — **every change must come through a Pull Request**, and new work should start with an **Issue**.

## Ways to Contribute

### 1. Report a Bug
- Check [existing issues](https://github.com/usr9/sip-id/issues) first to avoid duplicates.
- Open a new issue using the **Bug Report** template with your macOS version, chip, judge mode, and reproduction steps.
- **Security bugs:** Do **not** open a public issue. Follow [SECURITY.md](SECURITY.md) to report privately.

### 2. Request a Feature or Improvement
- Open an issue using the **Feature Request** template before investing time in a large pull request so we can align on design and scope.

### 3. Submit a Pull Request
1. **Fork** the repository on GitHub and clone your fork.
2. **Create a branch** off `main` with a clear name (e.g. `fix/camera-deferral` or `feat/keychain-storage`).
3. **Keep changes focused:** one bug fix or feature per PR, matching the project's native zero-dependency Swift style.
4. **Verify locally before opening the PR:**
   ```bash
   swift build -c release
   $(swift build -c release --show-bin-path)/SipID --selftest-machine
   ```
   If you changed HUD visuals, camera mirroring, or lock behavior, also test a live lock session:
   ```bash
   ./scripts/build-app.sh
   open build/SipID.app --args --lock-now
   ```
5. **Keep the repo clean:**
   - Never commit API keys, `.env` files, personal photos, `.DS_Store`, or exported CoreML/PyTorch weights (`*.mlpackage`, `*.mlmodelc`, `*.pt`).
   - Use a public or GitHub noreply email in your git commits.
6. **Open a Pull Request** targeting `main`, fill out the PR template, link the related issue (e.g. `Fixes #12`), and wait for CI checks (`Build & Self-Tests`) and maintainer approval.

## Code Principles

- **Zero third-party Swift dependencies:** SipID intentionally relies solely on Apple system frameworks (`AppKit`, `AVFoundation`, `CoreML`, `CoreImage`, `Vision`, `QuartzCore`, `SwiftUI`).
- **Privacy first:** Live webcam video must stay strictly on-device.
- **Never lock the user out permanently:** Preserve `⌥⌘⎋` Force Quit and fail-safe camera/judge fallbacks.
