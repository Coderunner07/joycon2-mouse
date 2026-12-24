# SidePointer

A macOS menu bar app that lets you use a left or right Joy-Con 2 controller, one at a time, as a mouse.
Made by Marc Yeung.

> **Status: not yet tested on real hardware.** The automated checks pass with simulated Bluetooth, but
> pairing, movement and clicking have not been confirmed with a real controller in this version.
> There is no download; you build it yourself.

## What it is built to do

- Move the cursor with the controller's optical sensor on a flat surface, or by aiming it (gyro pointer mode)
- Click with the buttons and scroll with the stick
- Hold a button to slow the cursor, or to scroll by moving the controller
- Change what each button does

## Build

You need a Mac with Apple's command line tools (`xcode-select --install`).

```bash
./release.sh
```

This runs the tests, then creates `dist/SidePointer.app`. It deletes the existing `dist` folder first.
Without a Developer ID certificate the result is a test build for your own Mac. The app targets
macOS 11 or later on Apple silicon and Intel, but only macOS 27 on Apple silicon has been used.

## Use

1. Open the app and allow Bluetooth.
2. Choose **Grant Accessibility Access…** in its menu. The app needs this to move the pointer and click.
3. Choose **Pair New Controller (60 seconds)**, then hold the controller's sync button until its lights move.
4. Rest the sensor edge on a flat surface to use it as a mouse. For the gyro pointer, run **Gyro Setup…** first.

To use the controller with your console again, quit SidePointer and attach it to the console.

### Default buttons

| Action | Right Joy-Con 2 | Left Joy-Con 2 |
|---|---|---|
| Left click | R | L |
| Right click | ZR | ZL |
| Middle click | Stick click | Stick click |
| Slow the cursor (hold) | SL | SL |
| Scroll by moving (hold) | Y | D-pad right |
| Mission Control | Home | Capture |

In gyro pointer mode, A and B (right) or D-pad left and down (left) also left-click and right-click.
Change any of these under **Button Actions**.

## Security and privacy

The app can control your Mac, so pair only when no stranger's controller is nearby: the first matching
device seen in the 60 seconds is accepted. See [SECURITY.md](SECURITY.md) for the known risks. The app has
no network features; see the draft [privacy statement](PRIVACY.md).

## Tests

```bash
tests/selftest.sh
```

The tests use simulated Bluetooth and send no real clicks or keys. The checks that need a real controller are in
[TEST-CHECKLIST.md](TEST-CHECKLIST.md).

## License

SidePointer is made by Marc Yeung. Its own code is under the [MIT License](LICENSE). The third-party code below keeps its own licenses.

## Credits

Includes or adapts code from [Joycon2forMac](https://github.com/seitanmen/Joycon2forMac) (MIT),
joycon2cpp by TheFrano (MIT) and Joycon2test by yujimny (Apache 2.0). Their licenses are in
[LICENSES](LICENSES).

SidePointer is not affiliated with, endorsed by or supported by Nintendo or Apple. Joy-Con and Nintendo
Switch are trademarks of Nintendo.
