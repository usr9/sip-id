## Summary

<!-- Briefly describe what this PR changes and why. -->

## Related Issue

<!-- Link the issue this addresses, e.g. Fixes #12 or Relates to #12 -->

## Type of Change

- [ ] Bug fix
- [ ] New feature
- [ ] Visual / HUD polish
- [ ] Documentation / repo hygiene
- [ ] Refactor / performance

## Verification

- [ ] `swift build -c release` succeeds with no warnings/errors
- [ ] `$(swift build -c release --show-bin-path)/SipID --selftest-machine` passes (`SELFTEST PASS`)
- [ ] Tested live lock behavior on macOS (if UI, Vision, or lock code changed)
- [ ] Confirmed no secrets, API keys, personal images, `.DS_Store`, or model weights (`*.mlpackage`, `*.pt`) are committed
