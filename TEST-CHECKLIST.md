# SidePointer hardware test

Quit any older JoyCon2Mouse copy first. Open `dist/SidePointer.app`. Mark each line pass or fail.
Record: Mac model, macOS version, packets/s shown in the menu.

## By hand (automated tests are headless and do not cover these)
- [ ] The menu bar icon shows, the menu opens by click and every submenu looks right
- [ ] Speed slider drags; Gyro Setup window and How to Connect open and close
- [ ] Quit from the menu: the icon disappears and the app is gone
- [ ] Mouse Control off: the Joy-Con no longer moves or clicks anything
- [ ] Hold a click, then run `pkill -TERM SidePointer`: the click is released and the app quits
- [ ] Gyro Setup, then turn the Joy-Con off mid-step: it reports the loss and Start works again
- [ ] After connecting, then disconnecting, the app finds the Joy-Con again

## Basics
- [ ] First launch: Bluetooth and Accessibility prompts appear; cursor works after allowing them
- [ ] Before pairing, the menu says no controller is paired and holding SYNC does nothing
- [ ] Pair New Controller, hold SYNC: menu shows "connected"
- [ ] IMPORTANT: quit, reopen, and reconnect WITHOUT pairing again (repeat after a Mac restart and after
      using the Joy-Con on the console). If it needs pairing every time, report it.
- [ ] Forget Paired Controllers disconnects, and the Joy-Con no longer reconnects
- [ ] The app launches and connects at all with the hardened runtime on
- [ ] Move on a desk: smooth, right direction; try the speed slider, Smooth Cursor, Pointer Acceleration
- [ ] Left click (R), right click (ZR), double-click, drag, middle click (stick click)
- [ ] Stick scroll: up/down, left/right, Invert, three speeds, stops on release

## Mouse feel (note numbers to tune in src/MouseFeel.h)
- [ ] Click 20 small targets while resting naturally: no accidental drags or misses
- [ ] Drag a window and select a few letters of text: drag starts without a noticeable snag
- [ ] Double-click and triple-click work reliably
- [ ] Click right after a fast move: lands where the cursor ends up
- [ ] Acceleration: slow moves are precise, a flick crosses the screen; compare with it off
- [ ] Speed slider: slowest and fastest are both usable; value survives relaunch
- [ ] Flick while holding the scroll button, let go: page glides; any button stops it
- [ ] Stop moving, then let go of the scroll button: no glide
- [ ] Lift the Joy-Con and set it down elsewhere: note any cursor jump
- [ ] Comfort: 15 minutes of normal use; note anything annoying

## Gyro
- [ ] Gyro Setup finishes; right and up move the cursor right and up
- [ ] Mode menu lists no Air Mouse; each remaining mode selects the matching item
- [ ] Pointer: follows aim; recenter button works; note how fast it drifts
- [ ] Left click (A) and right click (B) in Gyro Pointer, on small targets
- [ ] R and ZR also click in Gyro Pointer

## Left Joy-Con 2 (repeat Basics and Gyro with it, then check these)
- [ ] Menu shows "Left Joy-Con 2 connected"
- [ ] L = left click, ZL = right click, stick click = middle click, left stick scrolls
- [ ] Optical sensor moves the cursor in the right direction
- [ ] Gyro Setup works and is remembered separately from the right Joy-Con
- [ ] D-Pad left/down click in Gyro Pointer; D-Pad right scrolls by moving; SL slows; Capture = Mission Control
- [ ] Each button name matches the physical button (D-Pad, SL, SR, minus, Capture)
- [ ] Right Joy-Con: B and X are not swapped (the two reference projects disagree)

## Remapping and extras
- [ ] Hold Y and move: scrolls instead of moving the cursor
- [ ] Hold SL: cursor slows down
- [ ] Home opens Mission Control
- [ ] Each keyboard and media action works; nothing stays stuck after release
- [ ] Each button name matches the physical button (X, Y, SL, SR, +, Home, C)
- [ ] Remaps survive quit and reopen; Reset to Defaults works
- [ ] How to Connect and About open; About text is correct
- [ ] Open at Login works after log out and in (app in /Applications, macOS 13+)

## Connection
- [ ] Sleep the Mac, wake it: reconnects (note whether SYNC was needed)
- [ ] Controller out of range and back: reconnects, no stuck button
- [ ] Disconnect while holding a click or mapped key: it is released
- [ ] Quit cleanly: nothing stuck, process gone, Joy-Con works on the console again
- [ ] Pro Controller in pairing mode nearby: SidePointer ignores it
- [ ] Both Joy-Cons in pairing mode at once: only one connects, cursor behaves normally
- [ ] Switch right to left and back with Reconnect Joy-Con; Bluetooth off then on: reconnects

Known limitations are listed in STORE.md; security notes in SECURITY.md.
