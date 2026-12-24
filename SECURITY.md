# SidePointer security notes

SidePointer has Accessibility permission (it can control the Mac) and reads data from Bluetooth devices.
Checked headless against a simulated Bluetooth layer and by reading code and build output (2026-11-27).
Nothing was tested over real radio or on real hardware.

## Could any nearby device drive the mouse?
Before this pass: **yes**. An unknown device sending Nintendo's public company id was connected
automatically and could move and click (reproduced by `tests/selftest.sh spoof`).
First fix (2026-11-27): a 60 s pairing window. **It could be bypassed**: it was only checked when a device was
first seen. An independent review reproduced it (a pending or silent connection trusted after the window,
Forget undone by a pending connect, two controllers at once, no check at connect).

Second fix: one admission rule (paired, or window open) checked at discovery, at connect and before data;
only the one requested device may connect; closing the window, Forget and Pair cancel pending and live
links; one link at a time; the deadline uses a monotonic clock; callbacks and delayed work from old links
are ignored. Each review case failed as a test before this fix. Removing any one of these checks makes a
test or the hygiene check fail, except the old-connect-timeout guard (needs 60 s, **untested**).
The second fix has **not been re-reviewed** yet. Real CoreBluetooth callback ordering is untested.

Remaining risk:
- During the pairing window, the first matching device wins, which could be someone else's.
- There is no cryptographic proof of identity (no Bluetooth bonding). A device that clones a paired
  controller's Bluetooth address would be accepted. Not tested.
- It is unknown whether a real Joy-Con 2 keeps the same identifier on macOS. If not, it must be paired
  again each time (fails closed). **Must be checked on hardware.**

## Other items
| Area | Finding | State |
|---|---|---|
| Packet parser | Length checked; random-data tests under Address and UB sanitizers found nothing | tested |
| Diagnostics | The receiver printed device names and ids to standard output | removed; release fails if output calls return |
| Personal data in builds | The local app was signed with a development certificate containing the owner's email | local builds are ad-hoc by default; `LOCAL_DEV_SIGN=1` opts back in (never share that build) |
| Hardened runtime | Local builds lacked it, so injected code could have used the app's permission (not demonstrated) | on for every build; effect and app launch with it not tested |
| Entitlements | None | checked on the local build |
| Saved settings | Another program running as the same user can edit them, including adding a paired id or remapping buttons | damaged values rejected; deliberate edits are not detectable |
| Stop signals | Release held input. Because they are handled on the main thread, a hung app ignores SIGTERM; force quit still works | handler tested, hung case not |
| Open at Login | Registers this app only, only when the user turns it on | code reading only |
| Init commands | If the expected write characteristic is missing, the app writes its two setup commands to another writable one on the connected controller (inherited behaviour) | unchanged; needs hardware to remove safely |
