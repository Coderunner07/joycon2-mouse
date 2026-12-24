# SidePointer by Marc Yeung: store text (DRAFT)

**Do not publish yet.** The hardware test in TEST-CHECKLIST.md has not passed. The descriptions say what
the app is built to do. Remove any feature that fails the test.

Free. Optional tip, unlocks nothing.

## Description (English)

SidePointer by Marc Yeung is a menu bar app that lets you use a left or right Joy-Con 2 controller, one at a time, as a
mouse for your Mac. Set the controller on a flat surface and its optical sensor moves the cursor, while its
buttons click and its stick scrolls. You can change what the buttons do, hold a button to slow the cursor or
to scroll by moving the controller, and use a gyro pointer mode to move the cursor by aiming the controller.
SidePointer needs Bluetooth and Accessibility permission. These features do not require turning off macOS
security protections.

SidePointer is not affiliated with, endorsed by or supported by Nintendo or Apple. Joy-Con and Nintendo
Switch are trademarks of Nintendo.

## Beschrijving (Nederlands)

SidePointer by Marc Yeung is een menubalk-app waarmee je een linker of rechter Joy-Con 2-controller, één tegelijk, als
muis voor je Mac kunt gebruiken. Leg de controller op een vlakke ondergrond: de optische sensor beweegt de
cursor, met de knoppen klik je en met de stick scrol je. Je kunt instellen wat de knoppen doen, een knop
ingedrukt houden om de cursor te vertragen of om te scrollen door de controller te bewegen, en met de
gyro-aanwijsmodus de cursor bewegen door met de controller te richten. SidePointer heeft toestemming nodig
voor Bluetooth en Toegankelijkheid. Voor deze functies hoef je geen beveiligingen van macOS uit te schakelen.

SidePointer is niet verbonden aan Nintendo of Apple en wordt niet door hen goedgekeurd of ondersteund.
Joy-Con en Nintendo Switch zijn handelsmerken van Nintendo.

Gratis. Een fooi is optioneel en ontgrendelt niets.

## System requirements

| | |
|---|---|
| macOS | The app is built for macOS 11.0 or later. Only macOS 27.0 has been used so far (see below). "Open at Login" needs macOS 13 or later. |
| Processor | Universal app: Apple silicon and Intel. Intel has not been run. |
| Bluetooth | Required (the app connects over Bluetooth Low Energy). |
| Controller | A left or right Joy-Con 2. Not included. |
| Permissions | Bluetooth and Accessibility. |

Before publishing, narrow the macOS and processor lines to what has actually been tested.

## What was tested and what was not (version 1.0, as of 2026-11-26)

**Tested without a controller**
- The app builds for Apple silicon and Intel with a minimum version of macOS 11.0.
- Automated checks on made-up controller data pass: reading data packets (including damaged ones), mouse
  movement, clicks, scrolling, gyro pointer logic, button mapping, saved settings, menu actions, and
  releasing held buttons on disconnect, sleep and pause. Bluetooth was simulated. The test data was
  constructed, not recorded from a controller.
- An earlier build started and quit cleanly on an Apple silicon Mac with macOS 27.0, with no crash report,
  and the owner saw its menu bar icon. The current build has not been launched. The menu tests were last
  run on an earlier build.

**Not tested**
- No hardware test result has been recorded for SidePointer. No line in TEST-CHECKLIST.md is ticked.
- Pairing, movement, clicks, scrolling, button remapping, gyro pointer, left Joy-Con, switching
  controllers, sleep/wake and out-of-range reconnect, Open at Login.
- Intel Macs, and any macOS version other than 27.0.
- Developer ID signing and notarization. There is no release zip: the only build is a local test app.

(Earlier development copies, not SidePointer, were tried by the owner on a right Joy-Con 2: the cursor
moved, and smoothing was reported as "a bit better". That does not count as a test of this app.)

**Known limitations:** Pair a new controller only when no stranger's controller is nearby: during the
60-second pairing window the first matching device is accepted. If SidePointer is force quit, crashes or
hangs while a button is held, it cannot release it. After a disconnect, a held button is released about
2 seconds later. Pairing has not been tried with a real controller.

## Do not advertise
- Anything about speed, latency, accuracy or game compatibility.
