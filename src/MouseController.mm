#import "MouseController.h"
#import "ButtonMap.h"
#include "MouseFeel.h"
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#include <cmath>


// Cursor pixels per sensor count (the original code used 1/5 = 0.2).
// Scroll pixels per second at full stick deflection.
static const double kScrollPxPerSec[]  = {600.0, 1400.0, 2800.0};

// ---- Gyro ----
// Side buttons / face buttons usable as the "gyro button" (index matches the
// gyroButtonIndex property; 6 = none).
// Each entry covers the right and left Joy-Con equivalents.
static const uint32_t kGyroButtonMask[] = {
    0x00001000 | 0x10000000 /*SR*/,        0x00002000 | 0x20000000 /*SL*/,
    0x00000800 | 0x08000000 /*A, D-left*/, 0x00000400 | 0x01000000 /*B, D-down*/,
    0x00000200 | 0x02000000 /*X, D-up*/,   0x00000100 | 0x04000000 /*Y, D-right*/, 0};
// ASSUMPTION: 1 raw gyro unit = 0.07 deg/s (+-2000 dps over 16 bits). If the
// real scale differs, the Gyro Speed setting compensates; the Gyro Setup panel
// shows deg/s so the scale can be checked by turning the Joy-Con a known angle.
static const double kGyroDpsPerLSB = 0.07;
static const double kGyroDeadDps   = 1.5;                 // ignore slower rotation
// Pointer: half-width of the aiming window in degrees (smaller = more sensitive).
static const double kGyroPointerHalfDeg[] = {30.0, 22.0, 14.0};

// Click stabilising in the gyro modes (seconds).
static const double kClickRewind           = 0.10; // click where the cursor was this long ago
static const double kClickLockAfterPress   = 0.35; // then hold the cursor still this long
static const double kClickLockAfterRelease = 0.12; // and again after letting go

// Raw sticks are 12-bit (0..4095) with a resting position near 2048.
static const double kStickCenter = 2048.0;
static const double kStickDead   = 150.0;   // ignore small drift
static const double kStickFull   = 1200.0;  // deflection treated as "full"

static CGPoint CurrentCursor(void) {
    CGEventRef e = CGEventCreate(NULL);
    CGPoint p = CGEventGetLocation(e);
    CFRelease(e);
    return p;
}

// Keep the cursor on a display. Moving onto another display is allowed.
static CGPoint ClampToDisplays(CGPoint p, CGPoint current) {
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetActiveDisplayList(16, ids, &n) != kCGErrorSuccess || n == 0) return p;

    CGRect home = CGDisplayBounds(CGMainDisplayID());
    for (uint32_t i = 0; i < n; i++) {
        CGRect r = CGDisplayBounds(ids[i]);
        if (CGRectContainsPoint(r, p)) return p;
        if (CGRectContainsPoint(r, current)) home = r;
    }
    p.x = fmax(home.origin.x, fmin(p.x, CGRectGetMaxX(home) - 1));
    p.y = fmax(home.origin.y, fmin(p.y, CGRectGetMaxY(home) - 1));
    return p;
}

@implementation MouseController {
    // cursor
    BOOL    _haveLast;
    int16_t _lastMX, _lastMY;
    BOOL    _havePos;
    CGPoint _pos;

    // buttons: 0 = left, 1 = right, 2 = middle
    BOOL           _down[3];
    CFAbsoluteTime _lastClickT[3];
    CGPoint        _lastClickP[3];
    int            _clickCount[3];

    // stick / scroll
    BOOL           _stickCal;
    double         _baseX[2], _baseY[2]; // [0] = left slot, [1] = right slot
    BOOL           _valid[2];
    CFAbsoluteTime _lastScrollT;
    double         _accV, _accH;

    // scroll timer (turns stick speed into events at 120 Hz)
    NSTimer       *_scrollTick;
    CFAbsoluteTime _lastScrollTick;
    double         _velV, _velH;

    // cursor smoothing
    NSTimer       *_tick;
    CFAbsoluteTime _lastTick;
    double         _pendX, _pendY;

    // packet rate measurement
    CFAbsoluteTime _rateWindowStart;
    int            _rateWindowCount;
    double         _rate;

    // gyro
    BOOL           _biasValid;
    double         _bias[3];
    double         _bSum[3], _bMin[3], _bMax[3];
    int            _bN;
    CFAbsoluteTime _bStart, _bFirst;
    void         (^_biasBlock)(void);
    CFAbsoluteTime _lastGyroT;
    int            _hAxis, _vAxis;       // gyro axis for horizontal / vertical
    int            _hSign, _vSign;       // sign so that right / up are positive
    BOOL           _axesSet;
    BOOL           _gyroBtnWas;
    int            _capStage;            // 0 idle, 2 horizontal, 3 vertical
    CFAbsoluteTime _capEnd;
    double         _capSum[3];
    void         (^_capBlock)(BOOL);
    double         _angH, _angV;         // pointer angle (deg), + = right / up
    double         _ptrPxX, _ptrPxY;     // pointer position relative to centre (px)
    double         _ptrPPD, _ptrMaxH, _ptrMaxV; // pixels/deg, max angles
    BOOL           _ptrReady;
    NSArray<NSNumber *> *_live;
    NSDictionary   *_latestPacket;
    int            _tmpHAxis, _tmpHSign; // wizard: horizontal result held until vertical succeeds

    // mouse feel
    JCClickGuard   _guard;
    NSTimer       *_fling;
    CFAbsoluteTime _flingLast, _lastDragMove;
    double         _flingVX, _flingVY; // scroll velocity, px/s
    uint32_t       _lastButtons;

    // button mapping
    int            _actions[kJCButtonCount];
    int            _heldKey[kJCButtonCount]; // key action currently held down, 0 = none
    BOOL           _precision, _dragScroll;
    double         _dragV, _dragH;

    // click stabilising (gyro modes): recent cursor positions + movement lock
    CFAbsoluteTime _histT[48];
    CGPoint        _histP[48];
    int            _histN;       // number of valid entries (<= 48)
    int            _histHead;    // index of next write
    CFAbsoluteTime _lockUntil;   // gyro movement ignored until this time
}

- (double)packetsPerSecond {
    // Report 0 once packets stop arriving.
    if (_lastPacketTime <= 0 || CFAbsoluteTimeGetCurrent() - _lastPacketTime > 2.0) return 0;
    return _rate;
}

- (instancetype)init {
    if ((self = [super init])) {
        _mouseEnabled = YES;
        _scrollEnabled = YES;
        _smoothCursor = YES;
        _cursorSpeed = kJCDefaultCursorSlider;
        _scrollSpeedIndex = 1;
        _gyroSpeedIndex = 1;
        for (int i = 0; i < kJCButtonCount; i++) _actions[i] = kJCButtons[i].def;
        _gyroButtonIndex = 0;
        // Guess until the wizard has run: Z = turning left/right, X = tilting up/down.
        _hAxis = 2; _hSign = 1;
        _vAxis = 0; _vSign = 1;
    }
    return self;
}

- (void)setMode:(NSInteger)mode {
    if (mode != 2) mode = 0; // only desk (0) and gyro pointer (2); saved settings may hold others
    if (_mode == mode) return;
    [self releaseAllButtons]; // nothing from the old mode may stay held
    [self stopScrolling];
    _mode = mode;
    _haveLast = NO;
    _ptrReady = NO;
    _gyroBtnWas = NO;
    [self stopSmoothing];
}

- (void)setGyroSpeedIndex:(NSInteger)i {
    _gyroSpeedIndex = i;
    _ptrReady = NO; // pointer window size changed; re-centre on next packet
}

- (NSDictionary *)latestPacket { return _latestPacket; }
- (NSArray<NSNumber *> *)liveGyroDPS { return _live; }
- (BOOL)gyroAxesSet { return _axesSet; }

- (NSString *)gyroMappingDescription {
    static const char *names = "XYZ";
    return [NSString stringWithFormat:@"Right/left = gyro %c (%@), Up/down = gyro %c (%@)%@",
            names[_hAxis], _hSign > 0 ? @"+" : @"−",
            names[_vAxis], _vSign > 0 ? @"+" : @"−",
            _axesSet ? @"" : @"  [guess, not set up]"];
}

- (NSDictionary *)gyroMappingDictionary {
    return @{@"h": @(_hAxis), @"hs": @(_hSign), @"v": @(_vAxis), @"vs": @(_vSign)};
}

- (void)setGyroMappingFromDictionary:(NSDictionary *)m {
    // Start from the guess, so one Joy-Con's saved axes never carry over to the other.
    _hAxis = 2; _hSign = 1; _vAxis = 0; _vSign = 1; _axesSet = NO;
    if (![m isKindOfClass:[NSDictionary class]]) return;
    // Saved settings can be damaged or hand-edited: a non-number here would crash every launch.
    for (NSString *key in @[@"h", @"v", @"hs", @"vs"])
        if (![m[key] isKindOfClass:[NSNumber class]]) return;
    int h = [m[@"h"] intValue], v = [m[@"v"] intValue];
    if (h < 0 || h > 2 || v < 0 || v > 2 || h == v) return;
    _hAxis = h; _vAxis = v;
    _hSign = [m[@"hs"] intValue] >= 0 ? 1 : -1;
    _vSign = [m[@"vs"] intValue] >= 0 ? 1 : -1;
    _axesSet = YES;
}

#pragma mark - Public

- (void)resetMotionState {
    _haveLast = NO;
    _havePos = NO;
    _stickCal = NO;
    _biasValid = NO;
    _bN = 0;
    _ptrReady = NO;
    _gyroBtnWas = NO;
    if (_capStage) { // connection lost mid-wizard
        void (^b)(BOOL) = _capBlock;
        _capStage = 0;
        _capBlock = nil;
        if (b) b(NO);
    }
    [self stopScrolling];
    [self stopSmoothing];
}

- (void)recalibrateStick {
    _stickCal = NO;
    [self stopScrolling];
}

- (BOOL)isGyroMode { return self.mode == 2; }

- (void)releaseAllButtons {
    for (int i = 0; i < 3; i++) [self setButton:i down:NO];
    for (int i = 0; i < kJCButtonCount; i++) {
        [self releaseKeyOfButton:i];
    }
    _precision = _dragScroll = NO;
    [self stopFling]; // disconnect, pause, mode change and quit all end the glide
    _guard.active = false;
}

- (NSArray<NSNumber *> *)buttonActions {
    NSMutableArray *a = [NSMutableArray array];
    for (int i = 0; i < kJCButtonCount; i++) [a addObject:@(_actions[i])];
    return a;
}

- (void)setButtonActions:(NSArray<NSNumber *> *)list {
    [self releaseAllButtons]; // never leave an old action stuck down
    BOOL ok = [list isKindOfClass:[NSArray class]]; // shorter lists keep defaults for the rest
    for (int i = 0; i < kJCButtonCount; i++) {
        int v = (ok && i < (int)list.count && [list[i] isKindOfClass:[NSNumber class]]) ? [list[i] intValue] : -1;
        _actions[i] = (v >= 0 && v < kActCount) ? v : kJCButtons[i].def;
    }
}

- (void)handleButtons:(uint32_t)buttons {
    BOOL gyro = [self isGyroMode];
    uint32_t gyroBtn = gyro ? kGyroButtonMask[MAX(0, MIN(self.gyroButtonIndex, 6))] : 0;
    JCResolved r = JCResolve(buttons, _actions, gyro, gyroBtn);

    if (buttons & ~_lastButtons) [self stopFling]; // any new press catches the page
    _lastButtons = buttons;
    if (r.dragScroll && !_dragScroll) { [self stopSmoothing]; _dragV = _dragH = _flingVX = _flingVY = 0; }
    if (!r.dragScroll && _dragScroll) [self startFling];
    _precision = r.precision;
    _dragScroll = r.dragScroll;
    for (int i = 0; i < 3; i++) [self setButton:i down:r.click[i]];

    for (int i = 0; i < kJCButtonCount; i++) {
        uint32_t m = kJCButtons[i].mask;
        BOOL down = (buttons & m) && !(m & gyroBtn) && _actions[i] >= kActBack;
        if (down && !_heldKey[i]) {
            BOOL alreadyDown = [self isKeyActionHeld:_actions[i]];
            _heldKey[i] = _actions[i];
            if (!alreadyDown) [self postKeyAction:_heldKey[i] down:YES];
        } else if (!down) {
            [self releaseKeyOfButton:i];
        }
    }
}

// Several buttons may be mapped to one key: it stays down while any of them holds it.
- (BOOL)isKeyActionHeld:(int)action {
    for (int i = 0; i < kJCButtonCount; i++) if (_heldKey[i] == action) return YES;
    return NO;
}

- (void)releaseKeyOfButton:(int)i {
    int action = _heldKey[i];
    if (!action) return;
    _heldKey[i] = 0;
    if (![self isKeyActionHeld:action]) [self postKeyAction:action down:NO];
}

- (void)postKeyAction:(int)action down:(BOOL)down {
    int media = action == kActVolumeUp ? 0 : action == kActVolumeDown ? 1 : action == kActPlayPause ? 16 : -1;
    if (media >= 0) { // media keys are "system defined" events, not key codes
        NSEvent *ev = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint
                                    modifierFlags:(down ? 0xA00 : 0xB00) timestamp:0 windowNumber:0
                                          context:nil subtype:8
                                            data1:(media << 16) | ((down ? 0xA : 0xB) << 8) data2:-1];
        if (ev.CGEvent) CGEventPost(kCGHIDEventTap, ev.CGEvent);
        return;
    }
    CGKeyCode key;
    CGEventFlags flags = 0;
    switch (action) { // shortcut: US-layout key positions; map by character if other layouts need it
        case kActBack:           key = 33;  flags = kCGEventFlagMaskCommand; break;
        case kActForward:        key = 30;  flags = kCGEventFlagMaskCommand; break;
        case kActCopy:           key = 8;   flags = kCGEventFlagMaskCommand; break;
        case kActPaste:          key = 9;   flags = kCGEventFlagMaskCommand; break;
        case kActUndo:           key = 6;   flags = kCGEventFlagMaskCommand; break;
        case kActReturn:         key = 36;  break;
        case kActEscape:         key = 53;  break;
        case kActSpace:          key = 49;  break;
        case kActLeftArrow:      key = 123; break;
        case kActRightArrow:     key = 124; break;
        case kActMissionControl: key = 126; flags = kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn; break;
        default: return;
    }
    CGEventRef e = CGEventCreateKeyboardEvent(NULL, key, down);
    if (!e) return;
    CGEventSetFlags(e, flags);
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}

- (void)handleData:(NSDictionary *)d {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    // After a pause (reconnect, Joy-Con asleep) the old baselines are stale.
    if (_lastPacketTime > 0 && now - _lastPacketTime > 0.5) [self resetMotionState];
    _lastPacketTime = now;
    _latestPacket = d;

    if (_rateWindowStart == 0 || now - _rateWindowStart > 3.0) { _rateWindowStart = now; _rateWindowCount = 0; }
    _rateWindowCount++;
    if (now - _rateWindowStart >= 1.0) {
        _rate = _rateWindowCount / (now - _rateWindowStart);
        _rateWindowStart = now;
        _rateWindowCount = 0;
    }

    uint32_t buttons = (uint32_t)[d[@"Buttons"] doubleValue];

    // Always process the gyro (keeps the live readout, bias and setup wizard
    // working); it only moves the cursor in the gyro modes while mouse control
    // is on and no wizard step is capturing.
    [self handleGyro:d now:now buttons:buttons];

    if (!self.mouseEnabled) {
        [self releaseAllButtons];
        [self stopSmoothing];
        [self stopScrolling];
        _haveLast = NO;
        return;
    }

    if (self.mode == 0) {
        [self handleMovement:d];
    } else {
        _haveLast = NO; // optical sensor ignored in gyro modes; no jump when switching back
    }
    [self handleButtons:buttons];

    if (self.scrollEnabled) {
        [self handleScroll:d now:now];
    } else {
        [self stopScrolling];
    }
}

#pragma mark - Movement

- (void)handleMovement:(NSDictionary *)d {
    NSNumber *nx = d[@"MouseX"], *ny = d[@"MouseY"];
    if (!nx || !ny) return;

    int16_t mx = (int16_t)[nx intValue];
    int16_t my = (int16_t)[ny intValue];
    if (!_haveLast) {
        _lastMX = mx; _lastMY = my; _haveLast = YES;
        return;
    }
    // int16 subtraction so a wrapping counter still gives a small delta.
    int16_t dx = (int16_t)(mx - _lastMX);
    int16_t dy = (int16_t)(my - _lastMY);
    _lastMX = mx; _lastMY = my;
    if (dx == 0 && dy == 0) return;

    double s = JCCursorScale(self.cursorSpeed);
    if (self.pointerAcceleration && self.mode == 0) {
        double rate = [self packetsPerSecond];
        s *= JCAccelGain(hypot(dx, dy) * (rate > 5 ? rate : 60.0));
    }
    [self queueMoveX:dx * s y:dy * s];
}

// Move the cursor by (mx, my) pixels, through the smoothing queue if enabled.
- (void)queueMoveX:(double)mx y:(double)my {
    if (_dragScroll) { // movement becomes scrolling while the button is held
        double dir = self.invertScroll ? 1.5 : -1.5;
        double rate = [self packetsPerSecond], hz = rate > 5 ? rate : 60.0;
        _flingVX = 0.6 * _flingVX + 0.4 * (mx * dir * hz);
        _flingVY = 0.6 * _flingVY + 0.4 * (my * dir * hz);
        _lastDragMove = CFAbsoluteTimeGetCurrent();
        [self scrollByX:mx * dir y:my * dir];
        return;
    }
    if (self.mode == 0 && !JCGuardFilter(_guard, mx, my, CFAbsoluteTimeGetCurrent())) return;
    if (_precision) { mx *= 0.35; my *= 0.35; }
    if (!self.smoothCursor) {
        [self emitMoveX:mx y:my];
        return;
    }

    // Smoothing: queue the movement and let a ~120 Hz timer release it
    // gradually, so a 30-60 packet/s sensor doesn't make the cursor step.
    _pendX += mx;
    _pendY += my;
    if (!_tick) {
        _lastTick = CFAbsoluteTimeGetCurrent();
        _tick = [NSTimer timerWithTimeInterval:1.0 / 120.0 target:self
                                      selector:@selector(smoothTick:)
                                      userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_tick forMode:NSRunLoopCommonModes];
    }
}

// Pixel scroll with sub-pixel remainder kept.
- (void)scrollByX:(double)x y:(double)y {
    _dragH += x;
    _dragV += y;
    int32_t v = (int32_t)_dragV, h = (int32_t)_dragH;
    _dragV -= v; _dragH -= h;
    if (!v && !h) return;
    CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, v, h);
    if (e) { CGEventPost(kCGHIDEventTap, e); CFRelease(e); }
}

// Let go mid-flick and the page keeps gliding, like a trackpad.
- (void)startFling {
    // Not if the hand had already stopped, or was barely moving.
    if (CFAbsoluteTimeGetCurrent() - _lastDragMove > 0.08 || hypot(_flingVX, _flingVY) < kJCFlingMinStart) return;
    _flingLast = CFAbsoluteTimeGetCurrent();
    _fling = [NSTimer timerWithTimeInterval:1.0 / 120.0 target:self
                                   selector:@selector(flingTick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_fling forMode:NSRunLoopCommonModes];
}

- (void)stopFling {
    [_fling invalidate];
    _fling = nil;
}

- (void)flingTick:(NSTimer *)t {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double dt = fmin(fmax(now - _flingLast, 0.0), 0.05);
    _flingLast = now;
    _flingVX = JCCoast(_flingVX, dt);
    _flingVY = JCCoast(_flingVY, dt);
    if (hypot(_flingVX, _flingVY) < kJCFlingStop) { [self stopFling]; return; }
    [self scrollByX:_flingVX * dt y:_flingVY * dt];
}

- (void)stopSmoothing {
    [_tick invalidate];
    _tick = nil;
    _pendX = _pendY = 0;
}

- (void)smoothTick:(NSTimer *)t {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double dt = fmin(fmax(now - _lastTick, 0.0), 0.05);
    _lastTick = now;

    // Time constant follows the packet rate: ~0.6 of a packet interval.
    double rate = [self packetsPerSecond];
    double tau = rate > 5 ? fmin(fmax(0.6 / rate, 0.008), 0.045) : 0.015;
    double f = 1.0 - exp(-dt / tau);

    double ex = _pendX * f, ey = _pendY * f;
    _pendX -= ex;
    _pendY -= ey;

    if (fabs(_pendX) < 0.05 && fabs(_pendY) < 0.05) {
        // Basically drained: flush the remainder and sleep until more input.
        ex += _pendX; ey += _pendY;
        [self stopSmoothing];
    }
    [self emitMoveX:ex y:ey];
}

// Move the cursor by (mx, my) pixels, tracking sub-pixel position.
- (void)emitMoveX:(double)mx y:(double)my {
    CGPoint cur = CurrentCursor();
    // If something else (a real mouse) moved the cursor, follow it.
    if (!_havePos || hypot(cur.x - _pos.x, cur.y - _pos.y) > 3.0) {
        _pos = cur;
        _havePos = YES;
    }

    CGPoint np = CGPointMake(_pos.x + mx, _pos.y + my);
    np = ClampToDisplays(np, cur);
    _pos = np;
    [self pushHistory:np];

    long ddx = lround(np.x - cur.x);
    long ddy = lround(np.y - cur.y);
    if (ddx == 0 && ddy == 0) return;

    // Use "dragged" events while a button is held so drags work in apps.
    CGEventType type = kCGEventMouseMoved;
    CGMouseButton button = kCGMouseButtonLeft;
    if (_down[0])      { type = kCGEventLeftMouseDragged;  button = kCGMouseButtonLeft; }
    else if (_down[1]) { type = kCGEventRightMouseDragged; button = kCGMouseButtonRight; }
    else if (_down[2]) { type = kCGEventOtherMouseDragged; button = kCGMouseButtonCenter; }

    CGEventRef e = CGEventCreateMouseEvent(NULL, type, np, button);
    if (!e) return;
    CGEventSetIntegerValueField(e, kCGMouseEventDeltaX, ddx);
    CGEventSetIntegerValueField(e, kCGMouseEventDeltaY, ddy);
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}

#pragma mark - Gyro

- (void)cancelGyroSetup {
    _capStage = 0;
    _capBlock = nil;
    _biasBlock = nil;
}

- (void)zeroGyroWithCompletion:(void (^)(void))block {
    // The Zero Gyro button passes no block: it must not discard a setup step that is
    // waiting on one, or restart the gyro in the middle of an axis capture.
    if (!block && _capStage) return;
    _biasValid = NO;
    _bN = 0;
    _bFirst = 0;
    if (block) _biasBlock = [block copy];
}

- (void)captureAxisHorizontal:(BOOL)horizontal
                     duration:(NSTimeInterval)duration
                   completion:(void (^)(BOOL))block {
    _capStage = horizontal ? 2 : 3;
    _capEnd = CFAbsoluteTimeGetCurrent() + duration;
    _capSum[0] = _capSum[1] = _capSum[2] = 0;
    _capBlock = [block copy];
}

// Average the resting gyro readings. Waits for a short stretch of steady
// readings; after 3 s it accepts whatever it has.
- (void)feedBias:(const double *)raw now:(CFAbsoluteTime)now {
    if (_bN == 0) {
        _bStart = now;
        if (_bFirst == 0) _bFirst = now;
        for (int i = 0; i < 3; i++) { _bSum[i] = 0; _bMin[i] = _bMax[i] = raw[i]; }
    }
    for (int i = 0; i < 3; i++) {
        _bSum[i] += raw[i];
        _bMin[i] = fmin(_bMin[i], raw[i]);
        _bMax[i] = fmax(_bMax[i], raw[i]);
    }
    _bN++;
    if (now - _bStart < 0.6 || _bN < 10) return;

    BOOL stable = YES;
    for (int i = 0; i < 3; i++) if (_bMax[i] - _bMin[i] > 250) stable = NO;
    BOOL giveUp = (now - _bFirst) > 3.0;
    if (stable || giveUp) {
        for (int i = 0; i < 3; i++) _bias[i] = _bSum[i] / _bN;
        _biasValid = YES;
        _bFirst = 0;
        void (^b)(void) = _biasBlock;
        _biasBlock = nil;
        if (b) b();
    }
    _bN = 0;
}

- (void)finishCapture {
    int stage = _capStage;
    int exclude = (stage == 3) ? _tmpHAxis : -1;
    int best = -1;
    double bestAbs = 0;
    for (int i = 0; i < 3; i++) {
        if (i == exclude) continue;
        if (fabs(_capSum[i]) > bestAbs) { bestAbs = fabs(_capSum[i]); best = i; }
    }
    BOOL ok = (best >= 0 && bestAbs >= 15.0); // needs at least ~15 degrees of turn
    if (ok) {
        int sign = _capSum[best] > 0 ? 1 : -1;
        if (stage == 2) {
            _tmpHAxis = best; _tmpHSign = sign;
        } else {
            _hAxis = _tmpHAxis; _hSign = _tmpHSign;
            _vAxis = best;      _vSign = sign;
            _axesSet = YES;
        }
    }
    void (^b)(BOOL) = _capBlock;
    _capStage = 0;
    _capBlock = nil;
    if (b) b(ok);
}

- (void)handleGyro:(NSDictionary *)d now:(CFAbsoluteTime)now buttons:(uint32_t)buttons {
    NSNumber *gx = d[@"GyroX"], *gy = d[@"GyroY"], *gz = d[@"GyroZ"];
    if (!gx || !gy || !gz) return;
    double raw[3] = {gx.doubleValue, gy.doubleValue, gz.doubleValue};

    if (!_biasValid) {
        [self feedBias:raw now:now];
        _live = @[@0, @0, @0];
        return;
    }

    // Remove the resting offset, and keep refining it while the Joy-Con is still.
    double dev[3];
    BOOL still = YES;
    for (int i = 0; i < 3; i++) {
        dev[i] = raw[i] - _bias[i];
        if (fabs(dev[i]) > 40) still = NO;
    }
    if (still) {
        for (int i = 0; i < 3; i++) { _bias[i] += dev[i] * 0.01; dev[i] = raw[i] - _bias[i]; }
    }
    double w[3]; // deg/s
    for (int i = 0; i < 3; i++) w[i] = dev[i] * kGyroDpsPerLSB;
    _live = @[@(w[0]), @(w[1]), @(w[2])];

    // Integrate with the average packet interval; arrival times are bursty.
    double rate = [self packetsPerSecond];
    double dt = rate > 5 ? 1.0 / rate : fmin(fmax(now - _lastGyroT, 0.0), 0.05);
    _lastGyroT = now;

    if (_capStage) { // axis wizard: measure, don't move the cursor
        for (int i = 0; i < 3; i++) _capSum[i] += w[i] * dt;
        if (now >= _capEnd) [self finishCapture];
        return;
    }

    if (![self isGyroMode] || !self.mouseEnabled) return;
    if (now < _lockUntil) return; // cursor held still around a click

    double wh = _hSign * w[_hAxis]; // + = turning right
    double wv = _vSign * w[_vAxis]; // + = tilting up
    if (hypot(wh, wv) < kGyroDeadDps) wh = wv = 0;

    NSInteger bi = MAX(0, MIN(self.gyroButtonIndex, 6));
    uint32_t mask = kGyroButtonMask[bi];
    BOOL pressed = (mask != 0) && (buttons & mask) != 0;
    NSInteger sp = MAX(0, MIN(self.gyroSpeedIndex, 2));

    // Pointer: integrate the angle, clamp it to the aiming window, and move
    // the cursor by the change in the angle's screen position.
    if (!_ptrReady || (pressed && !_gyroBtnWas)) [self recenterPointer];
    _gyroBtnWas = pressed;

    _angH = fmax(-_ptrMaxH, fmin(_ptrMaxH, _angH + wh * dt));
    _angV = fmax(-_ptrMaxV, fmin(_ptrMaxV, _angV + wv * dt));
    // The last pixel is width-1: exactly +half-width would already be off this screen.
    double tx = fmin(_angH * _ptrPPD, _ptrMaxH * _ptrPPD - 1.0);
    double ty = fmin(-_angV * _ptrPPD, _ptrMaxV * _ptrPPD - 1.0);
    double dx = tx - _ptrPxX, dy = ty - _ptrPxY;
    _ptrPxX = tx; _ptrPxY = ty;
    if (dx != 0 || dy != 0) [self queueMoveX:dx y:dy];
}

- (void)pushHistory:(CGPoint)p {
    _histT[_histHead] = CFAbsoluteTimeGetCurrent();
    _histP[_histHead] = p;
    _histHead = (_histHead + 1) % 48;
    if (_histN < 48) _histN++;
}

// Where the cursor was `ago` seconds back; the oldest known position if the
// history doesn't reach that far; NO if there is no history at all.
- (BOOL)positionAgo:(double)ago into:(CGPoint *)out {
    if (_histN == 0) return NO;
    CFAbsoluteTime target = CFAbsoluteTimeGetCurrent() - ago;
    int idx = (_histHead - 1 + 48) % 48;
    // Cursor hasn't been moved by us lately (or someone else moved it): nothing to undo.
    if (CFAbsoluteTimeGetCurrent() - _histT[idx] > 0.5) return NO;
    CGPoint found = _histP[idx];
    for (int k = 0; k < _histN; k++) {
        idx = (_histHead - 1 - k + 96) % 48;
        found = _histP[idx];
        if (_histT[idx] <= target) break;
    }
    *out = found;
    return YES;
}

- (void)rewindForClick {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    _lockUntil = now + kClickLockAfterPress;
    [self stopSmoothing]; // drop movement that was queued but not yet shown

    CGPoint cur = CurrentCursor();
    CGPoint t;
    if ([self positionAgo:kClickRewind into:&t]) {
        double dist = hypot(t.x - cur.x, t.y - cur.y);
        if (dist > 0.5 && dist < 300.0) {
            if (self.mode == 2 && _ptrPPD > 0) { // keep the pointer's angle in step
                double ddx = t.x - cur.x, ddy = t.y - cur.y;
                _angH += ddx / _ptrPPD;
                _angV -= ddy / _ptrPPD;
                _ptrPxX += ddx;
                _ptrPxY += ddy;
            }
            CGEventRef e = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, t, kCGMouseButtonLeft);
            if (e) { CGEventPost(kCGHIDEventTap, e); CFRelease(e); }
            _pos = t;
            _havePos = YES;
        }
    }
    _histN = 0; // don't rewind past this click next time
}

- (void)recenterPointer {
    CGPoint cur = CurrentCursor();
    CGRect r = CGDisplayBounds(CGMainDisplayID());
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    if (CGGetActiveDisplayList(16, ids, &n) == kCGErrorSuccess) {
        for (uint32_t i = 0; i < n; i++) {
            CGRect b = CGDisplayBounds(ids[i]);
            if (CGRectContainsPoint(b, cur)) r = b;
        }
    }
    NSInteger sp = MAX(0, MIN(self.gyroSpeedIndex, 2));
    double halfDeg = kGyroPointerHalfDeg[sp];
    _ptrPPD  = (r.size.width / 2.0) / halfDeg;
    _ptrMaxH = halfDeg;
    _ptrMaxV = (r.size.height / 2.0) / _ptrPPD;
    _angH = _angV = 0;
    _ptrPxX = _ptrPxY = 0;
    [self stopSmoothing];

    CGPoint c = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
    _havePos = NO; // re-read the real cursor position
    [self emitMoveX:c.x - cur.x y:c.y - cur.y];
    _ptrReady = YES;
}

#pragma mark - Buttons

- (void)setButton:(int)i down:(BOOL)down {
    if (_down[i] == down) return;

    // Smoothing may still hold movement: apply it before the press, while the button
    // still counts as up, so the click isn't left behind and it isn't sent as a drag.
    // (The posted move isn't readable yet, so click at the tracked position.)
    BOOL flushed = NO;
    if (down && _tick && self.mode == 0) {
        double x = _pendX, y = _pendY;
        [self stopSmoothing];
        [self emitMoveX:x y:y];
        flushed = _havePos;
    }
    _down[i] = down;

    // Pressing a button on a hand-held Joy-Con jostles it. In the gyro modes,
    // click where the cursor was just before the press and hold the cursor
    // still for a moment so the click lands on target.
    if ([self isGyroMode]) {
        if (down) [self rewindForClick];
        else      _lockUntil = fmax(_lockUntil, CFAbsoluteTimeGetCurrent() + kClickLockAfterRelease);
    }

    static const CGEventType downType[3] = {kCGEventLeftMouseDown, kCGEventRightMouseDown, kCGEventOtherMouseDown};
    static const CGEventType upType[3]   = {kCGEventLeftMouseUp,   kCGEventRightMouseUp,   kCGEventOtherMouseUp};
    static const CGMouseButton btn[3]    = {kCGMouseButtonLeft, kCGMouseButtonRight, kCGMouseButtonCenter};

    if (self.mode == 0 && i < 2) _guard = {down ? true : false, 0, 0, CFAbsoluteTimeGetCurrent() + kJCClickGuardSeconds};

    CGPoint p = flushed ? _pos : CurrentCursor();
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (down) {
        // Count rapid clicks so double/triple click works.
        if (now - _lastClickT[i] <= [NSEvent doubleClickInterval] &&
            hypot(p.x - _lastClickP[i].x, p.y - _lastClickP[i].y) <= 5.0) {
            _clickCount[i]++;
        } else {
            _clickCount[i] = 1;
        }
        _lastClickT[i] = now;
        _lastClickP[i] = p;
    }

    CGEventRef e = CGEventCreateMouseEvent(NULL, down ? downType[i] : upType[i], p, btn[i]);
    if (!e) return;
    CGEventSetIntegerValueField(e, kCGMouseEventClickState, MAX(1, _clickCount[i]));
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}

#pragma mark - Scrolling

// Deflection of the stick from rest. NO on the calibration reading.
- (BOOL)readStick:(NSDictionary *)d dx:(double *)outX dy:(double *)outY left:(BOOL *)outLeft {
    double sx[2] = {[d[@"LeftStickX"] doubleValue],  [d[@"RightStickX"] doubleValue]};
    double sy[2] = {[d[@"LeftStickY"] doubleValue],  [d[@"RightStickY"] doubleValue]};

    if (!_stickCal) {
        // Take the first reading as the resting position. A slot whose
        // reading is far from centre is not a usable stick (or it was held
        // off-centre), so it is ignored until the next recalibration.
        for (int s = 0; s < 2; s++) {
            _baseX[s] = sx[s];
            _baseY[s] = sy[s];
            _valid[s] = fabs(sx[s] - kStickCenter) < 600 && fabs(sy[s] - kStickCenter) < 600;
        }
        _stickCal = YES;
        return NO;
    }

    // Use whichever stick slot is deflected the most (the Joy-Con's single
    // stick may be reported in either slot).
    double dx = 0, dy = 0, best = 0;
    int slot = _valid[0] ? 0 : 1;
    for (int s = 0; s < 2; s++) {
        if (!_valid[s]) continue;
        double ddx = sx[s] - _baseX[s];
        double ddy = sy[s] - _baseY[s];
        double mag = hypot(ddx, ddy);
        if (mag > best) { best = mag; dx = ddx; dy = ddy; slot = s; }
    }
    *outX = dx;
    *outY = dy;
    *outLeft = (slot == 0);
    return YES;
}

#pragma mark - Scrolling input

- (void)handleScroll:(NSDictionary *)d now:(CFAbsoluteTime)now {
    double dx, dy;
    BOOL leftStick;
    if (![self readStick:d dx:&dx dy:&dy left:&leftStick]) {
        [self stopScrolling];
        return;
    }

    // Lock to the dominant axis so a mostly-vertical push doesn't drift sideways.
    BOOL vertical = fabs(dy) >= fabs(dx);
    double m = vertical ? fabs(dy) : fabs(dx);
    double n = (m - kStickDead) / (kStickFull - kStickDead);
    if (n <= 0) { _velV = _velH = 0; return; }
    [self stopFling];
    if (n > 1) n = 1;

    NSInteger idx = MAX(0, MIN(self.scrollSpeedIndex, 2));
    double speed = pow(n, 1.6) * kScrollPxPerSec[idx]; // pixels per second

    double dir = ((vertical ? dy : dx) > 0) ? 1.0 : -1.0;
    if (self.invertScroll) dir = -dir;

    // Vertical: stick up (larger raw Y) -> positive wheel value (view content above).
    // Horizontal: stick right -> negative wheel value (view content to the right).
    if (vertical) { _velV = dir * speed;  _velH = 0; }
    else          { _velH = -dir * speed; _velV = 0; }

    // The stick only gives us a speed; a 120 Hz timer turns it into scroll
    // events, so scrolling is smooth regardless of the Joy-Con's packet rate.
    if (!_scrollTick) {
        _lastScrollTick = CFAbsoluteTimeGetCurrent();
        _scrollTick = [NSTimer timerWithTimeInterval:1.0 / 120.0 target:self
                                            selector:@selector(scrollTickFired:)
                                            userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_scrollTick forMode:NSRunLoopCommonModes];
    }
}

- (void)stopScrolling {
    [_scrollTick invalidate];
    _scrollTick = nil;
    _velV = _velH = 0;
    _accV = _accH = 0;
}

- (void)scrollTickFired:(NSTimer *)t {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double dt = fmin(fmax(now - _lastScrollTick, 0.0), 0.05);
    _lastScrollTick = now;

    // No fresh packet for a moment (stick released, Joy-Con gone): stop.
    if (now - _lastPacketTime > 0.15) { [self stopScrolling]; return; }
    if (_velV == 0 && _velH == 0) { [self stopScrolling]; return; }

    _accV += _velV * dt;
    _accH += _velH * dt;

    int32_t v = (int32_t)_accV;
    int32_t h = (int32_t)_accH;
    if (v == 0 && h == 0) return;
    _accV -= v;
    _accH -= h;

    CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, v, h);
    if (!e) return;
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}

@end
