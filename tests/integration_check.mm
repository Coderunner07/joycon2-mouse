// Replay, fuzz, connection-state, settings and menu tests without hardware.
// MouseController is compiled with CGEventPost/CGEventCreate redirected here, so
// NOTHING is ever posted to the real system (selftest.sh verifies that).
// Packets are CONSTRUCTED from the layout the parser assumes. They are not recordings,
// so they cannot prove that real hardware uses that layout.
#import <Cocoa/Cocoa.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import "Joycon2BLEReceiver.h"
#import "MouseController.h"
#import "ButtonMap.h"
#include <vector>
#include <cstdio>
#include <cstdlib>

static int gFail = 0, gPass = 0;
// Menu tests put a temporary icon in the menu bar, so they are opt-in. Everything else is headless.
static bool gUI = false;
#define EXPECT(cond, ...) do { if (cond) gPass++; else { gFail++; \
    fprintf(stderr, "  FAIL (line %d): ", __LINE__); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); } } while (0)
#define SECTION(name) fprintf(stderr, "== %s\n", name)

// ---------------------------------------------------------------- event capture
struct Ev { CGEventType type; CGPoint at; long dx, dy, clicks, key, sv, sh; };
static std::vector<Ev> gEvents;
static CGPoint gCursor;

extern "C" void JCTestPost(CGEventTapLocation, CGEventRef e) {
    Ev v = {CGEventGetType(e), CGEventGetLocation(e),
            (long)CGEventGetIntegerValueField(e, kCGMouseEventDeltaX),
            (long)CGEventGetIntegerValueField(e, kCGMouseEventDeltaY),
            (long)CGEventGetIntegerValueField(e, kCGMouseEventClickState),
            (long)CGEventGetIntegerValueField(e, kCGKeyboardEventKeycode),
            (long)CGEventGetIntegerValueField(e, kCGScrollWheelEventPointDeltaAxis1),
            (long)CGEventGetIntegerValueField(e, kCGScrollWheelEventPointDeltaAxis2)};
    if (v.type == kCGEventMouseMoved || v.type == kCGEventLeftMouseDragged ||
        v.type == kCGEventRightMouseDragged || v.type == kCGEventOtherMouseDragged) gCursor = v.at;
    gEvents.push_back(v);
}
extern "C" CGEventRef JCTestEventCreate(CGEventSourceRef s) {
    CGEventRef e = CGEventCreate(s);
    CGEventSetLocation(e, gCursor);
    return e;
}
static int countType(CGEventType t) { int n = 0; for (auto &e : gEvents) if (e.type == t) n++; return n; }
static void resetCursor() {
    CGRect r = CGDisplayBounds(CGMainDisplayID());
    gCursor = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
}

// ---------------------------------------------------------------- CoreBluetooth fakes
@interface FakeCentral : NSObject
@property NSInteger state; @property int connects, scans, cancels, stops; @property NSMutableArray *cancelled;
@end
@implementation FakeCentral
- (void)connectPeripheral:(id)p options:(id)o { self.connects++; }
- (void)scanForPeripheralsWithServices:(id)s options:(id)o { self.scans++; }
- (void)stopScan { self.stops++; }
- (void)cancelPeripheralConnection:(id)p { self.cancels++; if (!self.cancelled) self.cancelled = [NSMutableArray array]; [self.cancelled addObject:p]; }
- (NSArray *)retrieveConnectedPeripheralsWithServices:(id)s { return @[]; }
@end
@interface FakePeripheral : NSObject
@property (copy) NSString *name; @property NSUUID *identifier; @property NSInteger state; @property (weak) id delegate;
@property int nilNotifies, notifies;
@end
@implementation FakePeripheral
- (instancetype)init { if ((self = [super init])) { _identifier = [NSUUID UUID]; _state = CBPeripheralStateConnected; } return self; }
- (void)discoverServices:(id)s {}
- (void)setNotifyValue:(BOOL)v forCharacteristic:(id)c { if (c) self.notifies++; else self.nilNotifies++; }
- (void)writeValue:(id)d forCharacteristic:(id)c type:(NSInteger)t {}
@end
@interface FakeCharacteristic : NSObject
@property CBUUID *UUID; @property NSData *value; @property NSUInteger properties;
@end
@interface FakeService : NSObject
@property NSArray *characteristics; @property CBUUID *UUID;
@end
@implementation FakeService
@end
@implementation FakeCharacteristic
@end

// ---------------------------------------------------------------- app delegate (from main_app.mm)
@interface AppDelegate : NSObject
@property (strong) NSStatusItem *statusItem;
@property (strong) Joycon2BLEReceiver *receiver;
@property (strong) MouseController *controller;
- (void)loadSettings;
- (void)buildStatusItem;
- (void)menuNeedsUpdate:(NSMenu *)m;
- (void)refresh:(NSTimer *)t;
- (void)willSleep:(NSNotification *)n;
- (void)didWake:(NSNotification *)n;
- (void)setButtonAction:(NSMenuItem *)i;
- (void)resetButtons:(id)s;
- (void)startWizard:(id)s;
- (void)zeroGyro:(id)s;
- (void)bindPairingStore;
- (void)pairController:(id)s;
- (void)forgetControllers:(id)s;
- (NSSet *)storedControllers;
- (void)installSignalHandlersThen:(void (^)(void))finish;
@property (assign) BOOL wizardRunning;
@end

// ---------------------------------------------------------------- packets
struct Pkt {
    uint32_t buttons = 0;
    int lx = 0, ly = 0, rx = 2048, ry = 2048; // right Joy-Con: left stick slot empty (assumed)
    int16_t mx = 0, my = 0, gx = 0, gy = 0, gz = 0;
    size_t size = 63;
    NSData *data() const {
        std::vector<uint8_t> d(64, 0);
        for (int i = 0; i < 4; i++) d[3 + i] = buttons >> (8 * i);
        auto stick = [&](int o, int x, int y) { d[o] = x & 0xFF; d[o+1] = ((x >> 8) & 0x0F) | ((y & 0x0F) << 4); d[o+2] = y >> 4; };
        stick(0x0A, lx, ly); stick(0x0D, rx, ry);
        auto put = [&](int o, int16_t v) { d[o] = v & 0xFF; d[o+1] = (v >> 8) & 0xFF; };
        put(0x10, mx); put(0x12, my); put(0x36, gx); put(0x38, gy); put(0x3A, gz);
        d.resize(size, 0);
        return [NSData dataWithBytes:d.data() length:d.size()];
    }
};

static FakeCentral *gCentral;
static FakeCharacteristic *gChar;
static int gCallbacks = 0;

static Joycon2BLEReceiver *makeReceiver() {
    Joycon2BLEReceiver *r = [Joycon2BLEReceiver alloc]; // no -init: that would start real Bluetooth
    gCentral = [FakeCentral new];
    gCentral.state = CBManagerStatePoweredOn;
    r.centralManager = (CBCentralManager *)gCentral;
    r.connectingPeripherals = [NSMutableSet set];
    r.connectedPeripherals = [NSMutableSet set];
    [r startPairing:3600]; // ordinary tests: the user is pairing. spoofTests() uses makeUnpaired().
    gCentral.cancels = 0; gCentral.scans = 0;
    return r;
}
static Joycon2BLEReceiver *makeUnpaired() {
    Joycon2BLEReceiver *r = makeReceiver();
    [r forgetControllers];
    gCentral.cancels = 0; gCentral.scans = 0;
    return r;
}
static NSData *advert(uint16_t pid, uint16_t company = 0x0553) {
    uint8_t b[9] = {(uint8_t)company, (uint8_t)(company >> 8), 1, 0, 3, 0x7E, 0x05, (uint8_t)pid, (uint8_t)(pid >> 8)};
    return [NSData dataWithBytes:b length:9];
}
static void discover(Joycon2BLEReceiver *r, FakePeripheral *p, id mfg) {
    NSDictionary *ad = mfg ? @{CBAdvertisementDataManufacturerDataKey: mfg} : @{};
    [r centralManager:r.centralManager didDiscoverPeripheral:(CBPeripheral *)p advertisementData:ad RSSI:@-40];
}
static void connect(Joycon2BLEReceiver *r, FakePeripheral *p) {
    [r centralManager:r.centralManager didConnectPeripheral:(CBPeripheral *)p];
}
static void disconnect(Joycon2BLEReceiver *r, FakePeripheral *p) {
    [r centralManager:r.centralManager didDisconnectPeripheral:(CBPeripheral *)p error:nil];
}
static void raw(Joycon2BLEReceiver *r, FakePeripheral *p, NSData *d) {
    gChar.value = d;
    [r peripheral:(CBPeripheral *)p didUpdateValueForCharacteristic:(CBCharacteristic *)gChar error:nil];
}
static void feed(Joycon2BLEReceiver *r, FakePeripheral *p, const Pkt &k) { raw(r, p, k.data()); }
static void spin(double s) { [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:s]]; }
static void pump(Joycon2BLEReceiver *r, FakePeripheral *p, const Pkt &k, int n) {
    for (int i = 0; i < n; i++) { feed(r, p, k); spin(0.016); }
}

struct Rig {
    Joycon2BLEReceiver *r; FakePeripheral *p; MouseController *c;
    Rig() {
        r = makeReceiver(); p = [FakePeripheral new]; p.name = @"Joy-Con 2 (R)";
        c = [MouseController new];
        c.smoothCursor = NO; c.pointerAcceleration = NO;
        MouseController *ctl = c;
        r.onDataReceived = ^(NSDictionary *d) { gCallbacks++; [ctl handleData:d]; };
        r.onConnected = ^{ [ctl resetMotionState]; };
        discover(r, p, advert(0x2066)); connect(r, p);
        resetCursor(); gEvents.clear();
    }
    ~Rig() { [c releaseAllButtons]; [c resetMotionState]; }
};
static long sumDX() { long n = 0; for (auto &e : gEvents) n += e.dx; return n; }
static long sumDY() { long n = 0; for (auto &e : gEvents) n += e.dy; return n; }
static long sumSV() { long n = 0; for (auto &e : gEvents) if (e.type == kCGEventScrollWheel) n += e.sv; return n; }
static long sumSH() { long n = 0; for (auto &e : gEvents) if (e.type == kCGEventScrollWheel) n += e.sh; return n; }

// ---------------------------------------------------------------- replay
static void replayTests() {
    SECTION("replay: idle, movement, wrap-around");
    { Rig g; Pkt k; pump(g.r, g.p, k, 30);
      EXPECT(gEvents.empty(), "idle produced %zu events", gEvents.size()); }
    { Rig g; Pkt k; feed(g.r, g.p, k);
      for (int i = 0; i < 5; i++) { k.mx += 100; k.my -= 50; feed(g.r, g.p, k); }
      EXPECT(labs(sumDX() - 100) <= 1, "dx %ld, want 100", sumDX());
      EXPECT(labs(sumDY() + 50) <= 1, "dy %ld, want -50", sumDY()); }
    { Rig g; Pkt k; k.mx = 32760; feed(g.r, g.p, k); k.mx = -32766; feed(g.r, g.p, k);
      EXPECT(labs(sumDX() - 2) <= 1, "counter wrap gave dx %ld, want 2", sumDX()); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.mx = 400; feed(g.r, g.p, k); gEvents.clear();
      spin(0.6); k.mx = 9000; feed(g.r, g.p, k);
      EXPECT(gEvents.empty(), "cursor jumped after a 0.6 s gap (%ld px)", sumDX()); }
    { Rig g; g.c.smoothCursor = YES; Pkt k; feed(g.r, g.p, k); k.mx = 500; feed(g.r, g.p, k); spin(0.4);
      EXPECT(labs(sumDX() - 100) <= 2, "smoothing delivered %ld px of 100", sumDX()); }

    SECTION("replay: every button, desk and gyro pointer (default actions)");
    for (int mode : {0, 2}) for (int i = 0; i < kJCButtonCount; i++) {
        Rig g; g.c.mode = mode;
        Pkt k; pump(g.r, g.p, k, 3); gEvents.clear();
        k.buttons = kJCButtons[i].mask; feed(g.r, g.p, k); feed(g.r, g.p, k);
        std::vector<Ev> pressed = gEvents;
        k.buttons = 0; feed(g.r, g.p, k);
        int a = kJCButtons[i].def;
        bool reserved = mode == 2 && (kJCButtons[i].mask & 0x10001000u); // SR is the recenter button
        bool left = !reserved && (a == kActLeft || (a == kActGyroLeft && mode == 2));
        bool right = !reserved && (a == kActRight || (a == kActGyroRight && mode == 2));
        bool middle = !reserved && a == kActMiddle;
        const char *n = kJCButtons[i].name;
        EXPECT(countType(kCGEventLeftMouseDown) == left && countType(kCGEventLeftMouseUp) == left, "%s mode %d: left down/up %d/%d", n, mode, countType(kCGEventLeftMouseDown), countType(kCGEventLeftMouseUp));
        EXPECT(countType(kCGEventRightMouseDown) == right && countType(kCGEventRightMouseUp) == right, "%s mode %d: right", n, mode);
        EXPECT(countType(kCGEventOtherMouseDown) == middle && countType(kCGEventOtherMouseUp) == middle, "%s mode %d: middle", n, mode);
        int keys = a == kActMissionControl ? 1 : 0;
        EXPECT(countType(kCGEventKeyDown) == keys && countType(kCGEventKeyUp) == keys, "%s mode %d: keys %d/%d", n, mode, countType(kCGEventKeyDown), countType(kCGEventKeyUp));
    }

    SECTION("replay: double click, click guard, drag, holds");
    { Rig g; Pkt k; feed(g.r, g.p, k);
      for (int i = 0; i < 2; i++) { k.buttons = 0x4000; feed(g.r, g.p, k); k.buttons = 0; feed(g.r, g.p, k); }
      long last = 0; for (auto &e : gEvents) if (e.type == kCGEventLeftMouseDown) last = e.clicks;
      EXPECT(last == 2, "second click has click state %ld", last); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.buttons = 0x4000; feed(g.r, g.p, k); k.mx = 10; feed(g.r, g.p, k);
      EXPECT(countType(kCGEventLeftMouseDragged) == 0, "2 px bump during a click became a drag");
      k.mx = 110; feed(g.r, g.p, k);
      EXPECT(countType(kCGEventLeftMouseDragged) >= 1 && labs(sumDX() - 22) <= 1, "drag lost movement: %ld px of 22", sumDX());
      k.buttons = 0; feed(g.r, g.p, k); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.buttons = 0x0100 /*Y: scroll by moving*/; feed(g.r, g.p, k); gEvents.clear();
      for (int i = 0; i < 6; i++) { k.my += 200; feed(g.r, g.p, k); spin(0.016); }
      EXPECT(sumSV() < 0 && countType(kCGEventMouseMoved) == 0, "scroll-by-moving: sv %ld, moves %d", sumSV(), countType(kCGEventMouseMoved));
      gEvents.clear(); k.buttons = 0; feed(g.r, g.p, k); pump(g.r, g.p, k, 10);
      EXPECT(sumSV() < 0, "no glide after letting go mid-flick");
      k.buttons = 0x4000; feed(g.r, g.p, k); gEvents.clear(); spin(0.15);
      EXPECT(countType(kCGEventScrollWheel) == 0, "a button press did not stop the glide"); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.buttons = 0x2000 /*SL: precision*/; feed(g.r, g.p, k); k.mx = 500; feed(g.r, g.p, k);
      EXPECT(labs(sumDX() - 35) <= 2, "precision moved %ld px, want 35", sumDX()); }

    SECTION("replay: stick sweep");
    auto stickRun = [](int x, int y, bool invert, long &v, long &h) {
        Rig g; g.c.invertScroll = invert; Pkt k; pump(g.r, g.p, k, 3); gEvents.clear();
        k.rx = x; k.ry = y; pump(g.r, g.p, k, 20); v = sumSV(); h = sumSH();
        k.rx = k.ry = 2048; pump(g.r, g.p, k, 3); gEvents.clear(); pump(g.r, g.p, k, 10);
        EXPECT(countType(kCGEventScrollWheel) == 0, "scroll continued after stick release");
    };
    long v, h;
    stickRun(2048, 3300, false, v, h); EXPECT(v > 0 && h == 0, "up: v %ld h %ld", v, h);
    stickRun(2048, 800, false, v, h);  EXPECT(v < 0 && h == 0, "down: v %ld h %ld", v, h);
    stickRun(3300, 2048, false, v, h); EXPECT(h < 0 && v == 0, "right: v %ld h %ld", v, h);
    stickRun(800, 2048, false, v, h);  EXPECT(h > 0 && v == 0, "left: v %ld h %ld", v, h);
    stickRun(2048, 3300, true, v, h);  EXPECT(v < 0, "inverted up: v %ld", v);
    stickRun(2100, 2100, false, v, h); EXPECT(v == 0 && h == 0, "dead zone scrolled %ld/%ld", v, h);
    { Rig g; Pkt k; k.lx = k.ly = 2048; k.rx = k.ry = 0; pump(g.r, g.p, k, 3); gEvents.clear(); // left Joy-Con slots
      k.ly = 3300; pump(g.r, g.p, k, 15); EXPECT(sumSV() > 0, "left-slot stick did not scroll"); }
    { Rig g; Pkt k; pump(g.r, g.p, k, 3); k.ry = 3300; pump(g.r, g.p, k, 5); gEvents.clear(); spin(0.4);
      int late = 0; spin(0.01); size_t before = gEvents.size(); spin(0.3); late = (int)(gEvents.size() - before);
      EXPECT(late == 0, "scroll ran on %d events after packets stopped", late); }

    SECTION("replay: gyro pointer motion");
    { Rig g; g.c.mode = 2; Pkt k; pump(g.r, g.p, k, 90); // lets the resting offset and packet rate settle
      gEvents.clear(); CGPoint start = gCursor;
      k.gz = 400; pump(g.r, g.p, k, 15); CGPoint right = gCursor;
      EXPECT(right.x > start.x + 20 && fabs(right.y - start.y) < 3, "yaw: moved %.0f,%.0f", right.x - start.x, right.y - start.y);
      k.gz = 0; k.gx = 400; pump(g.r, g.p, k, 15);
      EXPECT(gCursor.y < right.y - 20, "pitch up: y moved %.0f", gCursor.y - right.y);
      k.gx = 0; k.gz = 32767; pump(g.r, g.p, k, 60);
      CGRect s = CGDisplayBounds(CGMainDisplayID());
      EXPECT(gCursor.x < CGRectGetMaxX(s) && gCursor.x >= CGRectGetMinX(s), "pointer left the screen: x %.2f", gCursor.x); // strict: also holds with displays asleep
      k.gz = 0; pump(g.r, g.p, k, 5); k.buttons = 0x1000 /*SR recenter*/; feed(g.r, g.p, k); spin(0.1);
      EXPECT(fabs(gCursor.x - CGRectGetMidX(s)) < 3 && fabs(gCursor.y - CGRectGetMidY(s)) < 3, "recenter landed at %.0f,%.0f", gCursor.x, gCursor.y); }

    SECTION("replay: malformed, short and oversized packets");
    { Rig g;
      for (size_t n = 0; n <= 80; n++) {
          Pkt k; k.size = n <= 64 ? n : 64;
          NSData *d = k.data();
          if (n > 64) { NSMutableData *m = [d mutableCopy]; [m setLength:n]; d = m; }
          int before = gCallbacks; raw(g.r, g.p, d);
          EXPECT((gCallbacks > before) == (n >= 60), "length %zu: delivered=%d", n, gCallbacks > before);
      }
      raw(g.r, g.p, [NSMutableData dataWithLength:4096]); raw(g.r, g.p, nil);
      gChar.UUID = [CBUUID UUIDWithString:@"0000"]; int before = gCallbacks; feed(g.r, g.p, Pkt());
      EXPECT(gCallbacks == before, "data from another characteristic was parsed");
      gChar.UUID = [CBUUID UUIDWithString:SUBSCRIBE_CHARACTERISTIC_UUID]; }
}

// ---------------------------------------------------------------- fuzz
static NSData *randomData(size_t maxLen) {
    size_t n = arc4random_uniform((uint32_t)maxLen + 1);
    NSMutableData *d = [NSMutableData dataWithLength:n];
    if (n) arc4random_buf(d.mutableBytes, n);
    return d;
}
static void fuzzTests() {
    SECTION("fuzz: 30000 random notification packets through parser");
    { Rig g; g.r.onDataReceived = ^(NSDictionary *d) { gCallbacks++; };
      for (int i = 0; i < 30000; i++) @autoreleasepool { raw(g.r, g.p, randomData(i % 3 ? 70 : 600)); }
      EXPECT(true, "unreached"); }
    SECTION("fuzz: 20000 random full packets through parser + mouse mapping");
    { Rig g;
      for (int i = 0; i < 20000; i++) @autoreleasepool {
          if (i % 97 == 0) {
              g.c.mode = arc4random_uniform(2) ? 2 : 0;
              g.c.smoothCursor = arc4random_uniform(2); g.c.pointerAcceleration = arc4random_uniform(2);
              g.c.mouseEnabled = arc4random_uniform(8) != 0;
              NSMutableArray *a = [NSMutableArray array];
              for (int b = 0; b < kJCButtonCount; b++) [a addObject:@(arc4random_uniform(kActCount))];
              g.c.buttonActions = a; g.c.gyroButtonIndex = arc4random_uniform(7);
          }
          NSMutableData *d = [NSMutableData dataWithLength:60 + arc4random_uniform(5)];
          arc4random_buf(d.mutableBytes, d.length);
          raw(g.r, g.p, d);
          if (i % 500 == 0) spin(0.02);
          if (gEvents.size() > 5000) gEvents.erase(gEvents.begin(), gEvents.end() - 100);
      }
      gEvents.clear(); g.c.mouseEnabled = YES;
      CGRect all = CGDisplayBounds(CGMainDisplayID());
      EXPECT(std::isfinite(gCursor.x) && std::isfinite(gCursor.y), "cursor became non-finite (%f)", all.size.width); }
    { // after random input, releasing everything must leave nothing held
      Rig g; int downs[3] = {0}; gEvents.clear();
      for (int i = 0; i < 3000; i++) @autoreleasepool { Pkt k; k.buttons = arc4random(); feed(g.r, g.p, k); }
      [g.c releaseAllButtons];
      EXPECT(countType(kCGEventLeftMouseDown) == countType(kCGEventLeftMouseUp), "left unbalanced");
      EXPECT(countType(kCGEventRightMouseDown) == countType(kCGEventRightMouseUp), "right unbalanced");
      EXPECT(countType(kCGEventOtherMouseDown) == countType(kCGEventOtherMouseUp), "middle unbalanced");
      EXPECT(countType(kCGEventKeyDown) == countType(kCGEventKeyUp), "keys unbalanced %d/%d", countType(kCGEventKeyDown), countType(kCGEventKeyUp));
      (void)downs; }
    SECTION("fuzz: 10000 random advertisements");
    { Joycon2BLEReceiver *r = makeReceiver();
      for (int i = 0; i < 10000; i++) @autoreleasepool {
          FakePeripheral *p = [FakePeripheral new];
          if (i % 2) p.name = @"x";
          NSMutableData *d = [randomData(24) mutableCopy];
          if (i % 3 == 0 && d.length >= 2) { uint16_t c = 0x0553; [d replaceBytesInRange:NSMakeRange(0, 2) withBytes:&c]; }
          discover(r, p, i % 11 ? d : nil);
          [r.connectingPeripherals removeAllObjects];
      }
      EXPECT(true, "unreached"); }
}

// ---------------------------------------------------------------- connection state
static AppDelegate *makeApp(Rig &g) {
    AppDelegate *app = [NSClassFromString(@"AppDelegate") new];
    app.controller = g.c; app.receiver = g.r;
    return app;
}
static void stateTests() {
    SECTION("state: disconnect while holding a click and a key");
    { Rig g; AppDelegate *app = makeApp(g); Pkt k; feed(g.r, g.p, k);
      k.buttons = 0x4000 | 0x00100000 /*R + Home*/; feed(g.r, g.p, k);
      disconnect(g.r, g.p);
      NSDate *t0 = [NSDate date];
      while (-t0.timeIntervalSinceNow < 4.0 && countType(kCGEventLeftMouseUp) == 0) { spin(0.5); [app refresh:nil]; }
      double held = -t0.timeIntervalSinceNow;
      EXPECT(countType(kCGEventLeftMouseUp) == 1, "mouse button stuck after disconnect");
      EXPECT(countType(kCGEventKeyUp) == 1, "key stuck after disconnect");
      EXPECT(held <= 3.0, "released only after %.1f s", held);
      fprintf(stderr, "  note: held input released %.1f s after disconnect\n", held); }

    SECTION("state: reconnect");
    { Rig g; Pkt k; feed(g.r, g.p, k); k.mx = 300; feed(g.r, g.p, k);
      disconnect(g.r, g.p);
      EXPECT(g.r.connectedPeripherals.count == 0 && g.r.writeCharacteristic == nil, "stale state after disconnect");
      int scans = gCentral.scans; spin(3.3);
      EXPECT(gCentral.scans > scans, "no rescan after disconnect");
      int c = gCentral.connects; discover(g.r, g.p, advert(0x2066));
      EXPECT(gCentral.connects == c + 1, "did not reconnect to the returning controller");
      connect(g.r, g.p); gEvents.clear(); k.mx = -20000; feed(g.r, g.p, k);
      EXPECT(sumDX() == 0, "cursor jumped %ld px on reconnect", sumDX()); }

    SECTION("state: sleep/wake, pause, mode change, remap while held");
    { Rig g; AppDelegate *app = makeApp(g); Pkt k; feed(g.r, g.p, k); k.buttons = 0x4000; feed(g.r, g.p, k);
      [app willSleep:nil];
      EXPECT(countType(kCGEventLeftMouseUp) == 1, "sleep left the button down");
      int scans = gCentral.scans; [app didWake:nil];
      EXPECT(gCentral.scans == scans, "wake started scanning while still connected");
      disconnect(g.r, g.p); scans = gCentral.scans; [app didWake:nil];
      EXPECT(gCentral.scans == scans + 1, "wake did not rescan when disconnected"); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.buttons = 0x4000; feed(g.r, g.p, k);
      g.c.mouseEnabled = NO; feed(g.r, g.p, k);
      EXPECT(countType(kCGEventLeftMouseUp) == 1, "pausing Mouse Control left the button down"); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.buttons = 0x8000; feed(g.r, g.p, k); g.c.mode = 2;
      EXPECT(countType(kCGEventRightMouseUp) == 1, "mode change left the button down"); }
    { Rig g; Pkt k; feed(g.r, g.p, k); k.buttons = 0x00100000; feed(g.r, g.p, k);
      g.c.buttonActions = nil;
      EXPECT(countType(kCGEventKeyUp) == 1, "remap left a key down"); }

    SECTION("fix a: two buttons on one key");
    { Rig g; NSMutableArray *a = [g.c.buttonActions mutableCopy];
      a[3] = @(kActSpace); a[4] = @(kActSpace); g.c.buttonActions = a; // A and B
      Pkt k; feed(g.r, g.p, k);
      k.buttons = 0x0800; feed(g.r, g.p, k); k.buttons = 0x0C00; feed(g.r, g.p, k);
      k.buttons = 0x0400; feed(g.r, g.p, k);
      EXPECT(countType(kCGEventKeyDown) == 1 && countType(kCGEventKeyUp) == 0, "released while still held: down %d up %d", countType(kCGEventKeyDown), countType(kCGEventKeyUp));
      k.buttons = 0; feed(g.r, g.p, k);
      EXPECT(countType(kCGEventKeyUp) == 1, "key up count %d", countType(kCGEventKeyUp));
      gEvents.clear(); k.buttons = 0x0800; feed(g.r, g.p, k); k.buttons = 0x0400; feed(g.r, g.p, k); // hand-over in one packet
      [g.c releaseAllButtons];
      EXPECT(countType(kCGEventKeyDown) == countType(kCGEventKeyUp), "hand-over unbalanced %d/%d", countType(kCGEventKeyDown), countType(kCGEventKeyUp)); }

    SECTION("fix b: setup wizard when the Joy-Con drops");
    { Rig g; AppDelegate *app = makeApp(g); Pkt k; feed(g.r, g.p, k);
      [app startWizard:nil];
      EXPECT(app.wizardRunning, "wizard did not start");
      disconnect(g.r, g.p); spin(2.3); [app refresh:nil];
      EXPECT(!app.wizardRunning, "wizard still waiting after the Joy-Con dropped");
      spin(1.2); gEvents.clear();
      discover(g.r, g.p, advert(0x2066)); connect(g.r, g.p); // data only counts from a connected controller
      pump(g.r, g.p, k, 60); // the dropped zeroing step must not come back to life
      EXPECT(!app.wizardRunning, "cancelled wizard restarted itself");
      [app startWizard:nil];
      EXPECT(app.wizardRunning, "wizard cannot be started again"); }

    SECTION("fix f: Zero Gyro pressed during setup");
    { Rig g; AppDelegate *app = makeApp(g); Pkt k; feed(g.r, g.p, k);
      [app startWizard:nil];
      [app zeroGyro:nil]; // pressed during step 1
      pump(g.r, g.p, k, 420); // still controller: step 1, countdown, then a capture with no motion
      EXPECT(!app.wizardRunning, "setup stuck after Zero Gyro in step 1"); }
    { Rig g; Pkt k; pump(g.r, g.p, k, 60); __block int result = -1;
      [g.c captureAxisHorizontal:YES duration:0.8 completion:^(BOOL ok) { result = ok; }];
      k.gz = 600; pump(g.r, g.p, k, 10); [g.c zeroGyroWithCompletion:nil]; pump(g.r, g.p, k, 55);
      EXPECT(result == 1, "Zero Gyro during a capture spoiled it (result %d)", result); }

    SECTION("fix d: SIGTERM / SIGINT / SIGHUP release held input");
    { Rig g; AppDelegate *app = makeApp(g); __block int finished = 0;
      [app installSignalHandlersThen:^{ finished++; }];
      int n = 0;
      for (int sig : {SIGTERM, SIGINT, SIGHUP}) {
          Pkt k; feed(g.r, g.p, k); k.buttons = 0x4000 | 0x00100000; feed(g.r, g.p, k); gEvents.clear();
          kill(getpid(), sig); spin(0.3); n++;
          EXPECT(countType(kCGEventLeftMouseUp) == 1 && countType(kCGEventKeyUp) == 1, "signal %d: mouse up %d, key up %d", sig, countType(kCGEventLeftMouseUp), countType(kCGEventKeyUp));
          EXPECT(finished == n, "signal %d did not finish", sig);
          k.buttons = 0; feed(g.r, g.p, k);
      }
      for (int sig : {SIGTERM, SIGINT, SIGHUP}) signal(sig, SIG_DFL); }

    SECTION("fix e: scanning stops once connected, resumes after disconnect");
    { Joycon2BLEReceiver *r = makeReceiver(); FakePeripheral *p = [FakePeripheral new];
      [r startScan]; discover(r, p, advert(0x2066)); connect(r, p);
      EXPECT(gCentral.stops == 1, "stopScan calls: %d", gCentral.stops);
      int scans = gCentral.scans; [r startScan];
      EXPECT(gCentral.scans == scans, "scanned while connected");
      disconnect(r, p); spin(3.3);
      EXPECT(gCentral.scans > scans, "did not scan again after disconnect");
      discover(r, p, advert(0x2066)); connect(r, p); gCentral.state = CBManagerStateResetting; [r centralManagerDidUpdateState:r.centralManager];
      gCentral.state = CBManagerStatePoweredOn; scans = gCentral.scans; [r centralManagerDidUpdateState:r.centralManager];
      EXPECT(gCentral.scans > scans, "stuck without scanning after a Bluetooth reset"); }

    SECTION("state: other Nintendo devices");
    { Joycon2BLEReceiver *r = makeReceiver();
      FakePeripheral *a = [FakePeripheral new], *b = [FakePeripheral new];
      discover(r, a, advert(0x2066)); discover(r, b, advert(0x2067));
      EXPECT(gCentral.connects == 1, "second device while connecting: %d connects", gCentral.connects);
      connect(r, a); discover(r, b, advert(0x2067)); discover(r, a, advert(0x2066));
      EXPECT(gCentral.connects == 1, "second device while connected: %d connects", gCentral.connects);
      EXPECT([r.deviceType isEqualToString:@"R"], "side is %s", r.deviceType.UTF8String); }
    struct { uint16_t pid, company; int want; const char *what; } cases[] = {
        {0x2066, 0x0553, 1, "right Joy-Con 2"}, {0x2067, 0x0553, 1, "left Joy-Con 2"},
        {0x2069, 0x0553, 0, "Pro Controller 2"}, {0x2073, 0x0553, 0, "GameCube"},
        {0x1234, 0x0553, 1, "unknown Nintendo product (documented limitation)"}, {0x2066, 0x004C, 0, "other company"}};
    for (auto &t : cases) {
        Joycon2BLEReceiver *r = makeReceiver(); discover(r, [FakePeripheral new], advert(t.pid, t.company));
        EXPECT(gCentral.connects == t.want, "%s: connects %d, want %d", t.what, gCentral.connects, t.want);
    }
    { Joycon2BLEReceiver *r = makeReceiver(); FakePeripheral *a = [FakePeripheral new];
      discover(r, a, advert(0x2066)); connect(r, a); feed(r, a, Pkt()); // paired before Bluetooth goes off
      gCentral.state = CBManagerStatePoweredOff; [r centralManagerDidUpdateState:r.centralManager];
      gCentral.state = CBManagerStatePoweredOn; [r centralManagerDidUpdateState:r.centralManager];
      discover(r, a, advert(0x2066));
      EXPECT(gCentral.connects == 2, "no reconnect after Bluetooth off/on"); }
}

// ---------------------------------------------------------------- spoofing
// A stranger's device advertising Nintendo's company id and sending well-formed packets.
// The user has not asked to pair anything.
static void spoofTests() {
    SECTION("spoof: unknown nearby device must not control the Mac");
    {   Joycon2BLEReceiver *r = makeUnpaired(); MouseController *c = [MouseController new];
        c.smoothCursor = NO; r.onDataReceived = ^(NSDictionary *d) { [c handleData:d]; };
        FakePeripheral *attacker = [FakePeripheral new]; attacker.name = @"Joy-Con 2 (R)";
        resetCursor(); gEvents.clear();
        for (uint16_t pid : {0x2066, 0x2067, 0x1234, 0}) discover(r, attacker, advert(pid));
        EXPECT(gCentral.connects == 0, "app connected to an unknown device by itself");
        if (gCentral.connects) connect(r, attacker);
        // even if its data reached the delegate, it is not the connected controller
        Pkt k; feed(r, attacker, k); k.mx = 1000; feed(r, attacker, k);
        k.buttons = 0x4000; feed(r, attacker, k); k.buttons = 0; feed(r, attacker, k);
        EXPECT(gEvents.empty(), "stranger injected input: %zu events (moved %ld px, left down %d, up %d)",
               gEvents.size(), sumDX(), countType(kCGEventLeftMouseDown), countType(kCGEventLeftMouseUp));
        EXPECT(r.trustedControllers.count == 0, "stranger became trusted");
        [c releaseAllButtons];
    }
    SECTION("spoof: pairing window, trust and impostors");
    {   Joycon2BLEReceiver *r = makeUnpaired(); __block int saved = 0; r.onTrusted = ^(NSString *i) { saved++; };
        FakePeripheral *mine = [FakePeripheral new], *other = [FakePeripheral new];
        [r startPairing:60]; discover(r, mine, advert(0x2066));
        EXPECT(gCentral.connects == 1, "pairing window did not admit the controller");
        connect(r, mine);
        EXPECT(r.trustedControllers.count == 0, "trusted before sending any valid data");
        raw(r, mine, [NSMutableData dataWithLength:10]);
        EXPECT(r.trustedControllers.count == 0, "trusted after a malformed packet");
        gEvents.clear(); int cb = gCallbacks; __block int delivered = 0;
        r.onDataReceived = ^(NSDictionary *d) { delivered++; };
        Pkt k; feed(r, other, k);
        EXPECT(delivered == 0, "data accepted from a device that is not connected");
        feed(r, mine, k);
        EXPECT(delivered == 1 && saved == 1 && [r.trustedControllers containsObject:mine.identifier.UUIDString], "own controller not trusted");
        EXPECT(!r.pairing, "pairing window stayed open after pairing");
        (void)cb;
        disconnect(r, mine);
        int c0 = gCentral.connects; discover(r, other, advert(0x2066));
        EXPECT(gCentral.connects == c0, "impostor admitted while the paired controller was away");
        discover(r, mine, advert(0x2066));
        EXPECT(gCentral.connects == c0 + 1, "paired controller could not reconnect without pairing");
    }
    {   Joycon2BLEReceiver *r = makeUnpaired(); [r startPairing:0.2]; spin(0.4);
        discover(r, [FakePeripheral new], advert(0x2066));
        EXPECT(gCentral.connects == 0 && !r.pairing, "expired pairing window still admits devices"); }
    {   Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *mine = [FakePeripheral new];
        __block int delivered = 0; r.onDataReceived = ^(NSDictionary *d) { delivered++; };
        [r startPairing:60]; discover(r, mine, advert(0x2066)); connect(r, mine); feed(r, mine, Pkt());
        [r forgetControllers]; feed(r, mine, Pkt()); // a packet still in flight
        EXPECT(delivered == 1 && r.trustedControllers.count == 0, "forgotten controller still accepted or re-trusted");
        int c0 = gCentral.connects; discover(r, mine, advert(0x2066));
        EXPECT(gCentral.connects == c0, "forgotten controller reconnected"); }

    SECTION("spoof: stored pairing list, round trip and tampering");
    {   NSUserDefaults *ud = [NSUserDefaults standardUserDefaults]; [ud removeObjectForKey:@"trustedControllers"];
        Joycon2BLEReceiver *r = makeUnpaired(); AppDelegate *app = [NSClassFromString(@"AppDelegate") new];
        app.controller = [MouseController new]; app.receiver = r; [app bindPairingStore];
        FakePeripheral *mine = [FakePeripheral new];
        [app pairController:nil]; discover(r, mine, advert(0x2067)); connect(r, mine); feed(r, mine, Pkt());
        EXPECT([[app storedControllers] containsObject:mine.identifier.UUIDString], "pairing not saved");
        Joycon2BLEReceiver *r2 = makeUnpaired(); app.receiver = r2; [app bindPairingStore];
        discover(r2, mine, advert(0x2067));
        EXPECT(gCentral.connects == 1, "saved pairing not honoured after restart");
        [app forgetControllers:nil];
        EXPECT([app storedControllers].count == 0, "forget did not clear storage");
        for (id junk in @[@"x", @5, @{}, @[@5, @"nope", @[], @{}], [NSDate date]]) {
            [ud setObject:junk forKey:@"trustedControllers"];
            EXPECT([app storedControllers].count == 0, "junk accepted as a paired controller"); }
        [ud removeObjectForKey:@"trustedControllers"]; }
}

// Admission must hold at every step, not only when a device is first seen.
static void characteristics(Joycon2BLEReceiver *r, FakePeripheral *p) {
    FakeCharacteristic *w = [FakeCharacteristic new], *s = [FakeCharacteristic new];
    w.UUID = [CBUUID UUIDWithString:WRITE_CHARACTERISTIC_UUID]; s.UUID = [CBUUID UUIDWithString:SUBSCRIBE_CHARACTERISTIC_UUID];
    FakeService *svc = [FakeService new]; svc.characteristics = @[w, s];
    [r peripheral:(CBPeripheral *)p didDiscoverCharacteristicsForService:(CBService *)svc error:nil];
}
static void attackTests() {
    SECTION("attack A: connect completes after the window closed");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      [r startPairing:0.2]; discover(r, d, advert(0x2066)); spin(0.4); connect(r, d); feed(r, d, Pkt());
      EXPECT(got == 0 && r.trustedControllers.count == 0, "A: delivered %d trusted %lu", got, r.trustedControllers.count);
      EXPECT([gCentral.cancelled containsObject:d], "A: late connection not cancelled"); }
    SECTION("attack B: silent device, first data after the window");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      [r startPairing:0.3]; discover(r, d, advert(0x2066)); connect(r, d); spin(0.6);
      EXPECT([gCentral.cancelled containsObject:d], "B: silent unpaired device keeps the only slot");
      feed(r, d, Pkt());
      EXPECT(got == 0 && r.trustedControllers.count == 0, "B: delivered %d trusted %lu", got, r.trustedControllers.count); }
    SECTION("attack A/B with the expiry timer late (e.g. after sleep): usleep() never runs the main queue");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new];
      [r startPairing:0.2]; discover(r, d, advert(0x2066)); usleep(400000); connect(r, d);
      EXPECT(r.connectedPeripheral == nil && [gCentral.cancelled containsObject:d], "late connect accepted before the timer ran"); }
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      [r startPairing:0.2]; discover(r, d, advert(0x2066)); connect(r, d); usleep(400000); feed(r, d, Pkt());
      EXPECT(got == 0 && r.trustedControllers.count == 0, "data trusted after the window, before the timer ran: %d", got);
      EXPECT([gCentral.cancelled containsObject:d], "unproven device not disconnected"); }
    SECTION("attack C: Forget while a connect is pending");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      [r startPairing:60]; discover(r, d, advert(0x2066)); [r forgetControllers];
      EXPECT([gCentral.cancelled containsObject:d], "C: pending connect not cancelled");
      connect(r, d); feed(r, d, Pkt());
      EXPECT(got == 0 && r.trustedControllers.count == 0, "C: delivered %d trusted %lu", got, r.trustedControllers.count); }
    SECTION("attack D: Pair pressed again while a connect is pending");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *a = [FakePeripheral new], *b = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      [r startPairing:60]; discover(r, a, advert(0x2066)); [r startPairing:60]; discover(r, b, advert(0x2066));
      connect(r, a); connect(r, b); feed(r, a, Pkt());
      EXPECT(got == 0, "D: superseded device delivered data");
      feed(r, b, Pkt());
      EXPECT(got == 1 && r.connectedPeripherals.count == 1 && r.trustedControllers.count == 1, "D: got %d, live %lu, trusted %lu", got, r.connectedPeripherals.count, r.trustedControllers.count); }
    SECTION("attack E: connect callback for a device never admitted");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      connect(r, d); feed(r, d, Pkt());
      EXPECT(got == 0 && r.trustedControllers.count == 0, "E: delivered %d trusted %lu", got, r.trustedControllers.count);
      [r startPairing:60]; connect(r, d); feed(r, d, Pkt()); // open window, but we never asked for this one
      EXPECT(got == 0 && r.trustedControllers.count == 0, "E2: unrequested connection accepted during a window"); }
    SECTION("attack: Forget and Pair really disconnect");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *d = [FakePeripheral new];
      [r startPairing:60]; discover(r, d, advert(0x2066)); connect(r, d); feed(r, d, Pkt());
      [gCentral.cancelled removeAllObjects]; [r forgetControllers];
      EXPECT([gCentral.cancelled containsObject:d], "Forget did not cancel the live connection");
      [r startPairing:60]; discover(r, d, advert(0x2066)); connect(r, d); feed(r, d, Pkt());
      [gCentral.cancelled removeAllObjects]; [r startPairing:60];
      EXPECT([gCentral.cancelled containsObject:d], "Pair did not cancel the live connection"); }
    SECTION("stale callbacks and delayed work");
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *a = [FakePeripheral new], *b = [FakePeripheral new]; __block int got = 0;
      r.onDataReceived = ^(NSDictionary *x) { got++; };
      [r startPairing:60]; discover(r, a, advert(0x2066)); connect(r, a); feed(r, a, Pkt());
      [r startPairing:60]; discover(r, b, advert(0x2066)); connect(r, b); characteristics(r, b); feed(r, b, Pkt());
      id kept = r.subscribeCharacteristic; disconnect(r, a); characteristics(r, a);
      EXPECT(r.subscribeCharacteristic == kept && r.dataTimeoutTimer != nil, "late callbacks from the old device changed the new one");
      got = 0; feed(r, b, Pkt()); EXPECT(got == 1, "new controller stopped working after the old one's callback"); }
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *a = [FakePeripheral new];
      [r startPairing:60]; discover(r, a, advert(0x2066)); connect(r, a); characteristics(r, a); disconnect(r, a);
      spin(2.5);
      EXPECT(a.nilNotifies == 0, "delayed block subscribed with a nil characteristic %d time(s)", a.nilNotifies); }
    { Joycon2BLEReceiver *r = makeUnpaired(); FakePeripheral *a = [FakePeripheral new];
      [r startPairing:60]; discover(r, a, advert(0x2066)); connect(r, a); characteristics(r, a);
      gCentral.state = CBManagerStateResetting; [r centralManagerDidUpdateState:r.centralManager];
      EXPECT(!r.pairing && r.connectedPeripheral == nil && r.subscribeCharacteristic == nil, "Bluetooth reset left a window or handles behind"); }
}

// ---------------------------------------------------------------- settings and menu
static NSString *domain() { return NSProcessInfo.processInfo.processName; }
static void wipe() { [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:domain()]; }
static NSMenuItem *findItem(NSMenu *m, NSString *title) {
    for (NSMenuItem *i in m.itemArray) if ([i.title isEqualToString:title]) return i;
    return nil;
}
static void collect(NSMenu *m, NSMutableArray *out) {
    for (NSMenuItem *i in m.itemArray) { if (i.title.length) [out addObject:i.title]; if (i.submenu) collect(i.submenu, out); }
}
static void settingsTests() {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    SECTION("settings: first launch defaults");
    wipe();
    { AppDelegate *app = [NSClassFromString(@"AppDelegate") new]; [app loadSettings]; MouseController *c = app.controller;
      EXPECT(c.mouseEnabled && c.scrollEnabled && !c.invertScroll && c.smoothCursor && c.pointerAcceleration, "toggle defaults");
      EXPECT(fabs(c.cursorSpeed - 0.398) < 1e-6 && c.scrollSpeedIndex == 1, "speed defaults %f/%ld", c.cursorSpeed, (long)c.scrollSpeedIndex);
      EXPECT(c.mode == 0 && c.gyroSpeedIndex == 1 && c.gyroButtonIndex == 0 && !c.gyroAxesSet, "mode/gyro defaults");
      for (int i = 0; i < kJCButtonCount; i++) EXPECT(c.buttonActions[i].intValue == kJCButtons[i].def, "default for %s", kJCButtons[i].name); }

    SECTION("settings: corrupt stored values");
    NSArray *junk = @[@"garbage", @-5, @999999999, @(NAN), @(INFINITY), @[], @[@"a", @{}, @-1, @10000],
                      @{}, @{@"h": @"x", @"v": @"y"}, @{@"h": @[], @"v": @{}}, @{@"h": @0, @"v": @1, @"hs": @[], @"vs": @{}},
                      @{@"h": @7, @"v": @-2}, [NSData dataWithBytes:"\x00\x01" length:2], [NSDate date]];
    NSArray *keys = @[@"mouseEnabled", @"scrollEnabled", @"invertScroll", @"smoothCursor", @"cursorSpeed",
                      @"scrollSpeedIndex", @"mode", @"gyroSpeedIndex", @"gyroButtonIndex", @"gyroMapping",
                      @"gyroMappingLeft", @"buttonActions", @"pointerAcceleration"];
    int crashed = 0;
    for (NSString *key in keys) for (NSUInteger j = 0; j < junk.count; j++) @autoreleasepool {
        wipe();
        @try {
            if (junk[j] == (id)nil) continue;
            [ud setObject:junk[j] forKey:key];
            AppDelegate *app = [NSClassFromString(@"AppDelegate") new]; [app loadSettings];
            Rig g; app.controller.smoothCursor = NO; app.receiver = g.r;
            if (gUI) { [app buildStatusItem]; [app menuNeedsUpdate:app.statusItem.menu]; }
            MouseController *c = app.controller;
            g.r.onDataReceived = ^(NSDictionary *d) { [c handleData:d]; };
            Pkt k; for (int i = 0; i < 4; i++) { k.mx += 50; k.ry = i > 1 ? 3300 : 2048; k.buttons = i == 2 ? 0x4000 : 0; feed(g.r, g.p, k); }
            [c releaseAllButtons]; [c resetMotionState];
            EXPECT(c.mode == 0 || c.mode == 2, "%s=%lu gave mode %ld", key.UTF8String, j, (long)c.mode);
            EXPECT(std::isfinite(gCursor.x) && std::isfinite(gCursor.y), "%s=%lu broke the cursor", key.UTF8String, j);
            if (gUI) [[NSStatusBar systemStatusBar] removeStatusItem:app.statusItem];
        } @catch (NSException *ex) {
            crashed++;
            fprintf(stderr, "  FAIL: stored %s = %s throws %s\n", key.UTF8String,
                    [[junk[j] description] stringByReplacingOccurrencesOfString:@"\n" withString:@""].UTF8String, ex.name.UTF8String);
        }
    }
    EXPECT(crashed == 0, "%d corrupt-setting cases threw (these would break app launch)", crashed);

    SECTION("settings: remap round trip");
    wipe();
    { AppDelegate *a = [NSClassFromString(@"AppDelegate") new]; [a loadSettings];
      for (int b = 0; b < kJCButtonCount; b++) { NSMenuItem *it = [NSMenuItem new]; it.tag = b * 100 + (b % kActCount); [a setButtonAction:it]; }
      AppDelegate *b2 = [NSClassFromString(@"AppDelegate") new]; [b2 loadSettings];
      for (int b = 0; b < kJCButtonCount; b++) EXPECT(b2.controller.buttonActions[b].intValue == b % kActCount, "remap of %s not restored", kJCButtons[b].name);
      [b2 resetButtons:nil];
      AppDelegate *c = [NSClassFromString(@"AppDelegate") new]; [c loadSettings];
      EXPECT(c.controller.buttonActions[0].intValue == kActLeft, "reset did not persist");
      [ud setObject:@[@(kActRight)] forKey:@"buttonActions"]; [c loadSettings];
      EXPECT(c.controller.buttonActions[0].intValue == kActRight && c.controller.buttonActions[1].intValue == kActRight, "short saved list"); }

    if (!gUI) { fprintf(stderr, "== menu: SKIPPED (set SIDEPOINTER_UI_TESTS=1 to run; shows a menu bar icon)\n"); wipe(); return; }
    SECTION("menu: builds, updates, and safe items work");
    wipe();
    { Rig g; AppDelegate *app = [NSClassFromString(@"AppDelegate") new]; [app loadSettings]; app.receiver = g.r;
      [app buildStatusItem]; NSMenu *menu = app.statusItem.menu; [app menuNeedsUpdate:menu];
      NSMutableArray *titles = [NSMutableArray array]; collect(menu, titles);
      NSString *all = [titles componentsJoinedByString:@"|"];
      for (NSString *want in @[@"Mouse Control", @"Scroll with Stick", @"Mode", @"Button Actions", @"Gyro Setup…", @"About SidePointer", @"How to Connect…", @"Quit SidePointer"])
          EXPECT([titles containsObject:want], "menu is missing %s", want.UTF8String);
      EXPECT([all containsString:@"Mission Control"] && [all containsString:@"Back (⌘[)"], "action titles are garbled");
      for (NSString *bad in @[@"Virtual", @"Gamepad", @"Air Mouse"]) EXPECT(![all containsString:bad], "menu mentions %s", bad.UTF8String);
      EXPECT(findItem(menu, @"Mode").submenu.numberOfItems == 2, "mode menu size");
      NSSet *skip = [NSSet setWithArray:@[@"quit:", @"showAbout:", @"showHelp:", @"openAccessibility:", @"toggleLogin:", @"showGyroSetup:", @"startWizard:"]];
      __block int clicked = 0;
      __block void (^walk)(NSMenu *);
      walk = ^(NSMenu *m) {
          for (NSMenuItem *i in [m.itemArray copy]) {
              if (i.submenu) walk(i.submenu);
              else if (i.action && i.target && ![skip containsObject:NSStringFromSelector(i.action)]) {
                  [NSApp sendAction:i.action to:i.target from:i]; [app menuNeedsUpdate:menu]; clicked++;
              }
          }
      };
      walk(menu); walk = nil;
      EXPECT(clicked > 400, "only %d menu items exercised", clicked);
      fprintf(stderr, "  note: %d menu actions invoked (modal dialogs, login item, quit skipped)\n", clicked);
      [[NSStatusBar systemStatusBar] removeStatusItem:app.statusItem]; }
    wipe();
}

int main(int argc, char **argv) {
    @autoreleasepool {
        gUI = getenv("SIDEPOINTER_UI_TESTS") != NULL;
        if (gUI) {
            [NSApplication sharedApplication];
            [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        }
        gChar = [FakeCharacteristic new];
        gChar.UUID = [CBUUID UUIDWithString:SUBSCRIBE_CHARACTERISTIC_UUID];
        NSString *only = argc > 1 ? @(argv[1]) : @"all";
        if ([only isEqualToString:@"all"] || [only isEqualToString:@"replay"]) replayTests();
        if ([only isEqualToString:@"all"] || [only isEqualToString:@"fuzz"]) fuzzTests();
        if ([only isEqualToString:@"all"] || [only isEqualToString:@"state"]) stateTests();
        if ([only isEqualToString:@"all"] || [only isEqualToString:@"settings"]) settingsTests();
        if ([only isEqualToString:@"all"] || [only isEqualToString:@"spoof"]) { spoofTests(); attackTests(); }
        fprintf(stderr, "\n%d checks passed, %d failed\n", gPass, gFail);
        return gFail ? 1 : 0;
    }
}
