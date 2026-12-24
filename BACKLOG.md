# SidePointer backlog

Rules: features frozen (bug fixes allowed), headless work only, nothing signed for distribution, uploaded or published.

## Open (can be done without Marc)
- None.

## Done (pairing bypass fix, 2026-11-27)
- The first pairing window could be bypassed (found by another session's review). Fixed; failing-first tests.
- release.sh now runs the full headless self-test before packaging.
- Open: independent re-review of this fix.

## Done (security pass, 2026-11-27)
- Gyro pointer's far limit was one pixel past the screen edge (could reach a neighbouring display). Fixed; found
  because a test failed while the display was asleep. Multi-display behaviour itself is untested.
- A nearby stranger's device could connect and drive the mouse. Now needs a user-opened pairing window.
  New menu items: Pair New Controller, Forget Paired Controllers. See SECURITY.md.
- Data is accepted only from the connected controller. Debug output and unused receiver code removed.
- Local builds: ad-hoc signed with hardened runtime; no email in dist/. tests/hygiene_check.sh runs in release.sh.

## Done (supervisor review fixes, 2026-11-27)
- Zero Gyro pressed during Gyro Setup could leave setup stuck, or spoil a capture. Fixed; headless test.
- A setup failure no longer blames only the movement; the message also names a data pause. Text only, not tested.
- check_dist.sh also refuses zips holding more than one item, and finds UTF-16 text. Tests added.
- STORE.md no longer mentions a zip that does not exist.

## Known limitations (not changed; need hardware to judge)
- A Joy-Con that stays connected but sends nothing is not disconnected automatically; use Reconnect Joy-Con.
  Whether real hardware ever does this is unknown.
- A data pause over 0.5 s during a Gyro Setup capture fails that step; it must be started again. Not tested.
## Done (batch of 2026-11-26)
- Two buttons mapped to one key: key stays down until the last one is released. Headless test.
- Gyro Setup no longer waits forever when the Joy-Con drops; it ends with a message and can be restarted. Headless test.
- SIGTERM, SIGINT and SIGHUP release held clicks and keys. Headless test of the handler; the line that
  installs it at app launch is not covered. NOT coverable: force quit (SIGKILL), crashes, hangs, power loss.
- Bluetooth scanning stops once connected and restarts after disconnect. Also fixed: a Bluetooth reset
  could leave a stale connection entry that blocked scanning. Headless test with simulated Bluetooth.
- release.sh writes a zip only if tools/check_dist.sh accepts it (refuses development certificates, email
  addresses, /Users/ paths, broken signatures). Test: tests/dist_check_test.sh.
- Open at Login from the build folder: no code change; the checklist says to test it from /Applications.
- Privacy statement drafted (PRIVACY.md).

## Needs Marc
- FIRST: pair a real Joy-Con, then reconnect without pairing again. If its identifier changes, pairing needs rework.
- Confirm the new pairing step is acceptable. Each controller must be paired once after this update.
- Note: local rebuilds are now ad-hoc signed, so macOS may ask for Accessibility again after each rebuild
  (`LOCAL_DEV_SIGN=1 ./release.sh` keeps it; never share that build).
- Run TEST-CHECKLIST.md on real hardware (both Joy-Cons), including the hand checks. The current build has
  not been launched. Scanning changes especially need a real reconnect test.
- Menu tests (SIDEPOINTER_UI_TESTS=1) and any app launch: need his yes for that run.
- Choose a permanent bundle id of your own to replace com.example.sidepointer.
- Approve PRIVACY.md (contact address added).
- Check that the name SidePointer is available.
- Native-speaker check of the Dutch text (STORE.md, PRIVACY.md).
- Apple Developer Program, Developer ID certificate and notary login; then signing and notarization.
- Decide about publishing and the tip page.
