#import <Cocoa/Cocoa.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import "Joycon2BLEReceiver.h"
#import "MouseController.h"
#import "ButtonMap.h"
#include "MouseFeel.h"
#import <ServiceManagement/ServiceManagement.h>

static NSString *const kDefMouse      = @"mouseEnabled";
static NSString *const kDefScroll     = @"scrollEnabled";
static NSString *const kDefInvert     = @"invertScroll";
static NSString *const kDefSmooth     = @"smoothCursor";
static NSString *const kDefCursorSpd  = @"cursorSpeed";
static NSString *const kDefScrollSpd  = @"scrollSpeedIndex";
static NSString *const kDefMode       = @"mode";
static NSString *const kDefGyroSpd    = @"gyroSpeedIndex";
static NSString *const kDefGyroBtn    = @"gyroButtonIndex";
static NSString *const kDefGyroMap    = @"gyroMapping";
static NSString *const kDefGyroMapL   = @"gyroMappingLeft"; // each side is held differently
static NSString *const kDefTrusted    = @"trustedControllers";
static NSString *const kDefButtons    = @"buttonActions";
static NSString *const kDefAccel      = @"pointerAcceleration";

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate>
@property (strong) NSStatusItem *statusItem;
@property (strong) Joycon2BLEReceiver *receiver;
@property (strong) MouseController *controller;
@property (strong) NSTimer *refreshTimer;

@property (strong) NSMenuItem *statusLine;
@property (strong) NSMenuItem *mouseItem;
@property (strong) NSMenuItem *scrollItem;
@property (strong) NSMenuItem *invertItem;
@property (strong) NSMenuItem *smoothItem;
@property (strong) NSSlider *speedSlider;
@property (strong) NSMenu *scrollMenu;
@property (strong) NSMenuItem *accessItem;

@property (strong) NSMenu *buttonsMenu;
@property (strong) NSMutableArray<NSMenuItem *> *buttonItems;
@property (strong) NSMenuItem *accelItem;
@property (strong) NSMenuItem *loginItem;

// gyro
@property (strong) NSMenu *modeMenu;
@property (strong) NSMenu *gyroSpeedMenu;
@property (strong) NSMenu *gyroButtonMenu;
@property (strong) NSMenuItem *gyroHint;
@property (strong) NSPanel *gyroPanel;
@property (strong) NSTextField *gyroLive;
@property (strong) NSTextField *gyroStatus;
@property (strong) NSButton *gyroStartButton;
@property (strong) NSTimer *gyroPanelTimer;
@property (assign) BOOL wizardRunning;
@property (strong) NSArray *signalSources;
@property (assign) NSInteger wizardRun; // lets an old countdown notice it was replaced
@end

@implementation AppDelegate

#pragma mark - Lifecycle

// Separate from launch so tests can load settings without starting Bluetooth.
- (void)loadSettings {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud registerDefaults:@{kDefMouse: @YES, kDefScroll: @YES, kDefInvert: @NO, kDefSmooth: @YES,
                           kDefCursorSpd: @(kJCDefaultCursorSlider), kDefScrollSpd: @1, kDefAccel: @YES,
                           kDefMode: @0, kDefGyroSpd: @1, kDefGyroBtn: @0}];

    self.controller = [[MouseController alloc] init];
    self.controller.mouseEnabled     = [ud boolForKey:kDefMouse];
    self.controller.scrollEnabled    = [ud boolForKey:kDefScroll];
    self.controller.invertScroll     = [ud boolForKey:kDefInvert];
    self.controller.smoothCursor     = [ud boolForKey:kDefSmooth];
    self.controller.cursorSpeed      = [ud doubleForKey:kDefCursorSpd];
    self.controller.scrollSpeedIndex = [ud integerForKey:kDefScrollSpd];
    self.controller.mode             = [ud integerForKey:kDefMode];
    self.controller.gyroSpeedIndex   = [ud integerForKey:kDefGyroSpd];
    self.controller.gyroButtonIndex  = [ud integerForKey:kDefGyroBtn];
    [self.controller setGyroMappingFromDictionary:[ud dictionaryForKey:kDefGyroMap]];

    self.controller.pointerAcceleration = [ud boolForKey:kDefAccel];
    self.controller.buttonActions    = [ud arrayForKey:kDefButtons];
}

// Paired controller ids from settings. Anything that isn't a UUID string is ignored.
- (NSSet *)storedControllers {
    NSMutableSet *ids = [NSMutableSet set];
    for (id v in [[NSUserDefaults standardUserDefaults] arrayForKey:kDefTrusted])
        if ([v isKindOfClass:[NSString class]] && [[NSUUID alloc] initWithUUIDString:v]) [ids addObject:v];
    return ids;
}

- (void)bindPairingStore {
    self.receiver.trustedControllers = [self storedControllers];
    __weak AppDelegate *ws = self;
    self.receiver.onTrusted = ^(NSString *identifier) {
        NSMutableSet *ids = [[ws storedControllers] mutableCopy];
        [ids addObject:identifier];
        [[NSUserDefaults standardUserDefaults] setObject:ids.allObjects forKey:kDefTrusted];
    };
}

- (void)pairController:(id)sender {
    [self.controller releaseAllButtons];
    [self.receiver startPairing:60.0];
}

- (void)forgetControllers:(id)sender {
    [self.controller releaseAllButtons];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kDefTrusted];
    [self.receiver forgetControllers];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self loadSettings];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];

    [self buildStatusItem];

    // Ask for Accessibility access (needed to post mouse events). macOS shows
    // its own prompt the first time.
    NSDictionary *opts = @{(__bridge id)kAXTrustedCheckOptionPrompt: @YES};
    AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts);

    MouseController *ctl = self.controller;
    self.receiver = [[Joycon2BLEReceiver alloc] init];
    self.receiver.onDataReceived = ^(NSDictionary *data) { [ctl handleData:data]; };
    __weak AppDelegate *weakSelf = self;
    self.receiver.onConnected    = ^{
        [ctl resetMotionState];
        [ctl setGyroMappingFromDictionary:[ud dictionaryForKey:[weakSelf gyroMapKey]]];
    };
    [self bindPairingStore];
    [self.receiver startScan];
    [self installSignalHandlersThen:^{ [NSApp terminate:nil]; }];

    NSNotificationCenter *workspace = [NSWorkspace sharedWorkspace].notificationCenter;
    [workspace addObserver:self selector:@selector(willSleep:) name:NSWorkspaceWillSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(didWake:) name:NSWorkspaceDidWakeNotification object:nil];

    // Safety net: if packets stop (Joy-Con slept / disconnected) don't leave a
    // mouse button stuck down. Also keeps the menu bar icon state fresh.
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.5
                                                         target:self
                                                       selector:@selector(refresh:)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)willSleep:(NSNotification *)n {
    [self.controller releaseAllButtons];
    [self.controller resetMotionState];
}

- (void)didWake:(NSNotification *)n {
    [self.receiver startScan];
}

// kill, Ctrl-C and a closing terminal skip applicationWillTerminate, so release held
// input ourselves. Force quit (SIGKILL), crashes, hangs and power loss cannot be covered.
- (void)installSignalHandlersThen:(void (^)(void))finish {
    NSMutableArray *sources = [NSMutableArray array];
    for (NSNumber *n in @[@(SIGTERM), @(SIGINT), @(SIGHUP)]) {
        signal(n.intValue, SIG_IGN); // delivery moves to the dispatch source
        dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, n.intValue, 0,
                                                     dispatch_get_main_queue());
        __weak AppDelegate *ws = self;
        dispatch_source_set_event_handler(s, ^{
            [ws.controller releaseAllButtons];
            finish();
        });
        dispatch_resume(s);
        [sources addObject:s];
    }
    self.signalSources = sources;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [self.controller releaseAllButtons];
    [self.receiver disconnect];
}

#pragma mark - Status item and menu

- (void)buildStatusItem {
    self.statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = self.statusItem.button;
    NSImage *img = nil;
    if (@available(macOS 11.0, *)) {
        img = [NSImage imageWithSystemSymbolName:@"computermouse" accessibilityDescription:@"SidePointer"];
    }
    if (img) { [img setTemplate:YES]; button.image = img; }
    else     { button.title = @"JC"; }

    NSMenu *menu = [[NSMenu alloc] init];
    menu.delegate = self;
    menu.autoenablesItems = NO;

    self.statusLine = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
    self.statusLine.enabled = NO;
    [menu addItem:self.statusLine];

    self.gyroHint = [[NSMenuItem alloc] initWithTitle:@"⚠ Gyro not set up: choose “Gyro Setup…”"
                                               action:nil keyEquivalent:@""];
    self.gyroHint.enabled = NO;
    [menu addItem:self.gyroHint];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *modeParent = [[NSMenuItem alloc] initWithTitle:@"Mode" action:nil keyEquivalent:@""];
    self.modeMenu = [self speedMenuWithTitles:@[@"Desk Sensor (on a surface)",
                                                @"Gyro Pointer"]
                                       action:@selector(setMode:)];
    static const NSInteger modeNumbers[] = {0, 2}; // menu tags are mode numbers
    for (NSMenuItem *it in self.modeMenu.itemArray) it.tag = modeNumbers[it.tag];
    modeParent.submenu = self.modeMenu;
    [menu addItem:modeParent];

    NSMenuItem *gSpeedParent = [[NSMenuItem alloc] initWithTitle:@"Gyro Speed" action:nil keyEquivalent:@""];
    self.gyroSpeedMenu = [self speedMenuWithTitles:@[@"Slow", @"Normal", @"Fast"]
                                            action:@selector(setGyroSpeed:)];
    gSpeedParent.submenu = self.gyroSpeedMenu;
    [menu addItem:gSpeedParent];

    NSMenuItem *gBtnParent = [[NSMenuItem alloc] initWithTitle:@"Gyro Recenter Button"
                                                        action:nil keyEquivalent:@""];
    self.gyroButtonMenu = [self speedMenuWithTitles:@[@"SR", @"SL", @"A / D-Pad ◀", @"B / D-Pad ▼", @"X / D-Pad ▲", @"Y / D-Pad ▶",
                                                      @"None"]
                                             action:@selector(setGyroButton:)];
    gBtnParent.submenu = self.gyroButtonMenu;
    [menu addItem:gBtnParent];

    [menu addItem:[self itemWithTitle:@"Recenter Pointer" action:@selector(recenterPointer:)]];
    [menu addItem:[self itemWithTitle:@"Zero Gyro (set Joy-Con down)" action:@selector(zeroGyro:)]];
    [menu addItem:[self itemWithTitle:@"Gyro Setup…" action:@selector(showGyroSetup:)]];
    [menu addItem:[NSMenuItem separatorItem]];

    self.mouseItem = [self itemWithTitle:@"Mouse Control" action:@selector(toggleMouse:)];
    [menu addItem:self.mouseItem];
    self.scrollItem = [self itemWithTitle:@"Scroll with Stick" action:@selector(toggleScroll:)];
    [menu addItem:self.scrollItem];
    self.invertItem = [self itemWithTitle:@"Invert Scroll Direction" action:@selector(toggleInvert:)];
    [menu addItem:self.invertItem];
    self.smoothItem = [self itemWithTitle:@"Smooth Cursor" action:@selector(toggleSmooth:)];
    [menu addItem:self.smoothItem];

    self.accelItem = [self itemWithTitle:@"Pointer Acceleration (desk)" action:@selector(toggleAccel:)];
    [menu addItem:self.accelItem];

    NSMenuItem *buttonsParent = [[NSMenuItem alloc] initWithTitle:@"Button Actions" action:nil keyEquivalent:@""];
    self.buttonsMenu = [[NSMenu alloc] init];
    self.buttonsMenu.autoenablesItems = NO;
    NSMutableArray<NSString *> *actionTitles = [NSMutableArray array];
    for (int a = 0; a < kActCount; a++) [actionTitles addObject:@(kJCActionTitles[a])];
    self.buttonItems = [NSMutableArray array];
    for (int b = 0; b < kJCButtonCount; b++) {
        if (b == 0 || b == kJCRightButtonCount) {
            if (b) [self.buttonsMenu addItem:[NSMenuItem separatorItem]];
            NSMenuItem *head = [[NSMenuItem alloc] initWithTitle:(b ? @"Left Joy-Con" : @"Right Joy-Con")
                                                          action:nil keyEquivalent:@""];
            head.enabled = NO;
            [self.buttonsMenu addItem:head];
        }
        NSMenuItem *one = [[NSMenuItem alloc] initWithTitle:@(kJCButtons[b].name) action:nil keyEquivalent:@""];
        one.submenu = [self speedMenuWithTitles:actionTitles action:@selector(setButtonAction:)];
        for (NSMenuItem *it in one.submenu.itemArray) it.tag += b * 100; // tag = button*100 + action
        [self.buttonsMenu addItem:one];
        [self.buttonItems addObject:one];
    }
    [self.buttonsMenu addItem:[NSMenuItem separatorItem]];
    [self.buttonsMenu addItem:[self itemWithTitle:@"Reset to Defaults" action:@selector(resetButtons:)]];
    buttonsParent.submenu = self.buttonsMenu;
    [menu addItem:buttonsParent];

    NSView *speedView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 250, 48)];
    NSTextField *speedLabel = [NSTextField labelWithString:@"Cursor Speed"];
    speedLabel.font = [NSFont menuFontOfSize:0];
    speedLabel.frame = NSMakeRect(20, 26, 210, 18);
    [speedView addSubview:speedLabel];
    self.speedSlider = [NSSlider sliderWithValue:self.controller.cursorSpeed minValue:0 maxValue:1
                                          target:self action:@selector(speedChanged:)];
    self.speedSlider.frame = NSMakeRect(20, 4, 210, 22);
    self.speedSlider.accessibilityLabel = @"Cursor speed";
    [speedView addSubview:self.speedSlider];
    NSMenuItem *speedItem = [[NSMenuItem alloc] init];
    speedItem.view = speedView;
    [menu addItem:speedItem];

    NSMenuItem *scrollParent = [[NSMenuItem alloc] initWithTitle:@"Scroll Speed" action:nil keyEquivalent:@""];
    self.scrollMenu = [self speedMenuWithTitles:@[@"Slow", @"Normal", @"Fast"]
                                         action:@selector(setScrollSpeed:)];
    scrollParent.submenu = self.scrollMenu;
    [menu addItem:scrollParent];

    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItem:[self itemWithTitle:@"Recalibrate Stick (leave it centered)" action:@selector(recalibrate:)]];
    [menu addItem:[self itemWithTitle:@"Reconnect Joy-Con" action:@selector(reconnect:)]];
    [menu addItem:[self itemWithTitle:@"Pair New Controller (60 seconds)" action:@selector(pairController:)]];
    [menu addItem:[self itemWithTitle:@"Forget Paired Controllers" action:@selector(forgetControllers:)]];

    self.accessItem = [self itemWithTitle:@"Grant Accessibility Access…" action:@selector(openAccessibility:)];
    [menu addItem:self.accessItem];

    [menu addItem:[NSMenuItem separatorItem]];
    if (@available(macOS 13.0, *)) {
        self.loginItem = [self itemWithTitle:@"Open at Login" action:@selector(toggleLogin:)];
        [menu addItem:self.loginItem];
    }
    [menu addItem:[self itemWithTitle:@"How to Connect…" action:@selector(showHelp:)]];
    [menu addItem:[self itemWithTitle:@"About SidePointer" action:@selector(showAbout:)]];
    NSMenuItem *quit = [self itemWithTitle:@"Quit SidePointer" action:@selector(quit:)];
    quit.keyEquivalent = @"q";
    [menu addItem:quit];

    self.statusItem.menu = menu;
}

- (NSMenuItem *)itemWithTitle:(NSString *)title action:(SEL)action {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.enabled = YES;
    return item;
}

- (NSMenu *)speedMenuWithTitles:(NSArray<NSString *> *)titles action:(SEL)action {
    NSMenu *m = [[NSMenu alloc] init];
    m.autoenablesItems = NO;
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSMenuItem *it = [self itemWithTitle:titles[i] action:action];
        it.tag = (NSInteger)i;
        [m addItem:it];
    }
    return m;
}

- (NSString *)gyroMapKey {
    return [self.receiver.deviceType isEqualToString:@"L"] ? kDefGyroMapL : kDefGyroMap;
}

- (BOOL)joyconConnected {
    CBPeripheral *p = self.receiver.connectedPeripheral;
    return p && p.state == CBPeripheralStateConnected;
}

- (BOOL)receivingData {
    double last = self.controller.lastPacketTime;
    return last > 0 && (CFAbsoluteTimeGetCurrent() - last) < 2.0;
}

- (void)refresh:(NSTimer *)t {
    if (![self receivingData]) {
        [self.controller releaseAllButtons];
        if (self.wizardRunning) { // no packets means no step can ever finish
            [self.controller cancelGyroSetup];
            [self endWizardWithMessage:@"Lost the Joy-Con during setup. Reconnect it, then press Start Setup again."];
        }
    }
    self.statusItem.button.appearsDisabled = ![self receivingData] || !self.controller.mouseEnabled;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    BOOL trusted = AXIsProcessTrusted();
    NSString *status;
    if (!trusted) {
        status = @"⚠️ Needs Accessibility permission";
    } else if ([self receivingData]) {
        NSString *side = self.receiver.deviceType;
        NSString *name = [side isEqualToString:@"L"] ? @"Left Joy-Con 2"
                       : [side isEqualToString:@"R"] ? @"Right Joy-Con 2"
                       : (self.receiver.connectedPeripheral.name ?: @"Joy-Con 2");
        status = [NSString stringWithFormat:@"● %@ connected (%.0f packets/s)", name, self.controller.packetsPerSecond];
    } else if ([self joyconConnected]) {
        status = @"Connected, waiting for data…";
    } else if (self.receiver.centralManager.state == CBManagerStateUnauthorized) {
        status = @"⚠️ Allow Bluetooth in System Settings → Privacy & Security";
    } else if (self.receiver.centralManager.state == CBManagerStatePoweredOff) {
        status = @"⚠️ Bluetooth is turned off";
    } else if (self.receiver.pairing) {
        status = @"Pairing… hold SYNC on your controller";
    } else if (self.receiver.trustedControllers.count == 0) {
        status = @"No controller paired: choose Pair New Controller";
    } else {
        status = @"Looking for your paired controller… hold SYNC";
    }
    self.statusLine.title = status;
    self.accessItem.hidden = trusted;

    self.mouseItem.state  = self.controller.mouseEnabled  ? NSControlStateValueOn : NSControlStateValueOff;
    self.scrollItem.state = self.controller.scrollEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.invertItem.state = self.controller.invertScroll  ? NSControlStateValueOn : NSControlStateValueOff;
    self.smoothItem.state = self.controller.smoothCursor  ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSMenuItem *it in self.modeMenu.itemArray)
        it.state = (it.tag == self.controller.mode) ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSMenuItem *it in self.gyroSpeedMenu.itemArray)
        it.state = (it.tag == self.controller.gyroSpeedIndex) ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSMenuItem *it in self.gyroButtonMenu.itemArray)
        it.state = (it.tag == self.controller.gyroButtonIndex) ? NSControlStateValueOn : NSControlStateValueOff;
    self.accelItem.state = self.controller.pointerAcceleration ? NSControlStateValueOn : NSControlStateValueOff;
    if (@available(macOS 13.0, *)) {
        self.loginItem.state = SMAppService.mainAppService.status == SMAppServiceStatusEnabled
            ? NSControlStateValueOn : NSControlStateValueOff;
    }
    NSArray<NSNumber *> *actions = self.controller.buttonActions;
    for (int b = 0; b < kJCButtonCount; b++) {
        NSMenuItem *one = self.buttonItems[b];
        one.title = [NSString stringWithFormat:@"%@  →  %@", @(kJCButtons[b].name), @(kJCActionTitles[actions[b].intValue])];
        for (NSMenuItem *it in one.submenu.itemArray)
            it.state = (it.tag % 100 == actions[b].intValue) ? NSControlStateValueOn : NSControlStateValueOff;
    }
    self.gyroHint.hidden = !(self.controller.mode == 2 && !self.controller.gyroAxesSet);
    self.speedSlider.doubleValue = self.controller.cursorSpeed;
    for (NSMenuItem *it in self.scrollMenu.itemArray)
        it.state = (it.tag == self.controller.scrollSpeedIndex) ? NSControlStateValueOn : NSControlStateValueOff;
}

#pragma mark - Actions

- (void)toggleMouse:(id)sender {
    self.controller.mouseEnabled = !self.controller.mouseEnabled;
    if (!self.controller.mouseEnabled) [self.controller releaseAllButtons];
    [[NSUserDefaults standardUserDefaults] setBool:self.controller.mouseEnabled forKey:kDefMouse];
}

- (void)toggleScroll:(id)sender {
    self.controller.scrollEnabled = !self.controller.scrollEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:self.controller.scrollEnabled forKey:kDefScroll];
}

- (void)toggleInvert:(id)sender {
    self.controller.invertScroll = !self.controller.invertScroll;
    [[NSUserDefaults standardUserDefaults] setBool:self.controller.invertScroll forKey:kDefInvert];
}

- (void)toggleSmooth:(id)sender {
    self.controller.smoothCursor = !self.controller.smoothCursor;
    [[NSUserDefaults standardUserDefaults] setBool:self.controller.smoothCursor forKey:kDefSmooth];
}

- (void)speedChanged:(NSSlider *)sender {
    self.controller.cursorSpeed = sender.doubleValue;
    [[NSUserDefaults standardUserDefaults] setDouble:sender.doubleValue forKey:kDefCursorSpd];
}

- (void)setScrollSpeed:(NSMenuItem *)sender {
    self.controller.scrollSpeedIndex = sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:sender.tag forKey:kDefScrollSpd];
}

- (void)recalibrate:(id)sender {
    [self.controller recalibrateStick];
}

- (void)reconnect:(id)sender {
    [self.controller releaseAllButtons];
    [self.controller resetMotionState];
    [self.receiver disconnect];
    [self.receiver startScan];
}

- (void)openAccessibility:(id)sender {
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    [[NSWorkspace sharedWorkspace] openURL:url];
}

#pragma mark - Gyro actions

- (void)setMode:(NSMenuItem *)sender {
    self.controller.mode = sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:sender.tag forKey:kDefMode];
}

- (void)setGyroSpeed:(NSMenuItem *)sender {
    self.controller.gyroSpeedIndex = sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:sender.tag forKey:kDefGyroSpd];
}

- (void)setGyroButton:(NSMenuItem *)sender {
    self.controller.gyroButtonIndex = sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:sender.tag forKey:kDefGyroBtn];
}

- (void)recenterPointer:(id)sender {
    [self.controller recenterPointer];
}

- (void)zeroGyro:(id)sender {
    [self.controller zeroGyroWithCompletion:nil];
}

#pragma mark - Gyro Setup window

- (void)showGyroSetup:(id)sender {
    if (!self.gyroPanel) {
        NSPanel *p = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 460, 330)
                                                styleMask:(NSWindowStyleMaskTitled |
                                                           NSWindowStyleMaskClosable |
                                                           NSWindowStyleMaskUtilityWindow)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
        p.title = @"Gyro Setup";
        p.floatingPanel = YES;
        p.releasedWhenClosed = NO;
        p.delegate = self;
        NSView *v = p.contentView;

        NSTextField *live = [NSTextField labelWithString:@""];
        live.frame = NSMakeRect(20, 150, 420, 160);
        live.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
        live.maximumNumberOfLines = 0;
        [v addSubview:live];
        self.gyroLive = live;

        NSTextField *status = [NSTextField labelWithString:@""];
        status.frame = NSMakeRect(20, 64, 420, 76);
        status.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
        status.maximumNumberOfLines = 0;
        status.lineBreakMode = NSLineBreakByWordWrapping;
        status.preferredMaxLayoutWidth = 420;
        [v addSubview:status];
        self.gyroStatus = status;

        NSButton *start = [NSButton buttonWithTitle:@"Start Setup" target:self action:@selector(startWizard:)];
        start.frame = NSMakeRect(20, 18, 130, 32);
        [v addSubview:start];
        self.gyroStartButton = start;

        NSButton *zero = [NSButton buttonWithTitle:@"Zero Gyro" target:self action:@selector(zeroGyro:)];
        zero.frame = NSMakeRect(160, 18, 110, 32);
        [v addSubview:zero];

        self.gyroPanel = p;
        [p center];
    }
    self.gyroStatus.stringValue = @"Press Start Setup. It teaches the app which way your Joy-Con turns (takes about 15 seconds). It needs the Joy-Con connected.";
    self.gyroStartButton.enabled = !self.wizardRunning;
    [self updateGyroLive:nil];
    if (!self.gyroPanelTimer) {
        self.gyroPanelTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 target:self
                                                             selector:@selector(updateGyroLive:)
                                                             userInfo:nil repeats:YES];
    }
    [NSApp activateIgnoringOtherApps:YES];
    [self.gyroPanel makeKeyAndOrderFront:nil];
}

- (void)windowWillClose:(NSNotification *)n {
    if (n.object != self.gyroPanel) return;
    [self.gyroPanelTimer invalidate];
    self.gyroPanelTimer = nil;
    self.wizardRunning = NO;
    [self.controller cancelGyroSetup];
}

- (void)updateGyroLive:(NSTimer *)t {
    NSArray<NSNumber *> *g = self.controller.liveGyroDPS;
    NSDictionary *pk = self.controller.latestPacket;
    NSString *text;
    if (![self receivingData] || !g) {
        text = @"No Joy-Con data yet.\nHold SYNC on the Joy-Con to connect it.";
    } else {
        double x = g[0].doubleValue, y = g[1].doubleValue, z = g[2].doubleValue;
        const char *names = "XYZ";
        int top = 0;
        double a[3] = {fabs(x), fabs(y), fabs(z)};
        for (int i = 1; i < 3; i++) if (a[i] > a[top]) top = i;
        NSString *strongest = a[top] > 3 ? [NSString stringWithFormat:@"%c", names[top]] : @"-";
        text = [NSString stringWithFormat:
                @"Packets: %.0f / s\n\n"
                @"Gyro (deg/s):   X %+8.1f   Y %+8.1f   Z %+8.1f\n"
                @"Strongest axis: %@\n"
                @"Accel (raw):     X %6.0f   Y %6.0f   Z %6.0f\n\n"
                @"%@",
                self.controller.packetsPerSecond, x, y, z, strongest,
                [pk[@"AccelX"] doubleValue], [pk[@"AccelY"] doubleValue], [pk[@"AccelZ"] doubleValue],
                [self.controller gyroMappingDescription]];
    }
    self.gyroLive.stringValue = text;
}

- (void)setWizardStatus:(NSString *)s {
    self.gyroStatus.stringValue = s;
}

- (void)endWizardWithMessage:(NSString *)s {
    self.wizardRunning = NO;
    self.gyroStartButton.enabled = YES;
    [self setWizardStatus:s];
}

// Show "<prefix> 3…2…1" one second apart, then run block (unless cancelled).
- (void)countdown:(int)n prefix:(NSString *)prefix then:(void (^)(void))block {
    if (!self.wizardRunning) return;
    if (n == 0) { block(); return; }
    [self setWizardStatus:[NSString stringWithFormat:@"%@\n\nStarting in %d…", prefix, n]];
    __weak AppDelegate *ws = self;
    NSInteger run = self.wizardRun;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (ws.wizardRun == run) [ws countdown:n - 1 prefix:prefix then:block];
    });
}

- (void)startWizard:(id)sender {
    if (self.wizardRunning) return;
    if (![self receivingData]) {
        [self setWizardStatus:@"No Joy-Con data. Connect the Joy-Con first (hold SYNC), then try again."];
        return;
    }
    self.wizardRunning = YES;
    self.wizardRun += 1;
    self.gyroStartButton.enabled = NO;
    [self setWizardStatus:@"Step 1 of 3: put the Joy-Con down and keep it perfectly still…"];

    __weak AppDelegate *ws = self;
    [self.controller zeroGyroWithCompletion:^{
        AppDelegate *s = ws;
        if (!s || !s.wizardRunning) return;
        [s countdown:3
              prefix:@"Step 2 of 3: pick the Joy-Con up and hold it like a wand, pointing at your screen."
                then:^{
            AppDelegate *s2 = ws;
            if (!s2 || !s2.wizardRunning) return;
            [s2 setWizardStatus:@"SWING IT TO THE RIGHT and keep it there!"];
            [s2.controller captureAxisHorizontal:YES duration:1.6 completion:^(BOOL ok) {
                AppDelegate *s3 = ws;
                if (!s3 || !s3.wizardRunning) return;
                if (!ok) {
                    [s3 endWizardWithMessage:@"Not enough turning was recorded (about 15° or more is needed), or the Joy-Con's data paused. Press Start Setup and try again, swinging further."];
                    return;
                }
                [s3 countdown:3
                       prefix:@"Step 3 of 3: bring it back to the middle, pointing at the screen."
                         then:^{
                    AppDelegate *s4 = ws;
                    if (!s4 || !s4.wizardRunning) return;
                    [s4 setWizardStatus:@"TILT THE FRONT UP and keep it there!"];
                    [s4.controller captureAxisHorizontal:NO duration:1.6 completion:^(BOOL ok2) {
                        AppDelegate *s5 = ws;
                        if (!s5 || !s5.wizardRunning) return;
                        if (!ok2) {
                            [s5 endWizardWithMessage:@"Not enough tilting was recorded, or the Joy-Con's data paused. Press Start Setup and tilt further (keep turning and tilting separate)."];
                            return;
                        }
                        [[NSUserDefaults standardUserDefaults] setObject:[s5.controller gyroMappingDictionary]
                                                                  forKey:[s5 gyroMapKey]];
                        [s5 endWizardWithMessage:
                         [NSString stringWithFormat:@"Done! %@\n\nNow pick Mode → Gyro Pointer in the menu.",
                          [s5.controller gyroMappingDescription]]];
                    }];
                }];
            }];
        }];
    }];
}

- (void)toggleAccel:(id)sender {
    self.controller.pointerAcceleration = !self.controller.pointerAcceleration;
    [[NSUserDefaults standardUserDefaults] setBool:self.controller.pointerAcceleration forKey:kDefAccel];
}

- (void)setButtonAction:(NSMenuItem *)sender {
    NSMutableArray<NSNumber *> *a = [self.controller.buttonActions mutableCopy];
    a[sender.tag / 100] = @(sender.tag % 100);
    self.controller.buttonActions = a;
    [[NSUserDefaults standardUserDefaults] setObject:a forKey:kDefButtons];
}

- (void)resetButtons:(id)sender {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kDefButtons];
    self.controller.buttonActions = nil;
}

- (void)toggleLogin:(id)sender {
    if (@available(macOS 13.0, *)) {
        SMAppService *s = SMAppService.mainAppService;
        NSError *err = nil;
        BOOL ok = s.status == SMAppServiceStatusEnabled ? [s unregisterAndReturnError:&err]
                                                        : [s registerAndReturnError:&err];
        if (!ok) {
            [NSApp activateIgnoringOtherApps:YES];
            [[NSAlert alertWithError:err] runModal];
        }
    }
}

- (void)showHelp:(id)sender {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Connect a Joy-Con 2 (left or right)";
    a.informativeText = @"1. Allow Bluetooth and Accessibility when macOS asks.\n"
        @"2. Choose Pair New Controller (needed once per controller), then hold the small SYNC button "
        @"until its lights move. Pair only when your own controller is the one nearby.\n"
        @"3. Wait for “connected” at the top of this menu.\n"
        @"4. Rest the sensor edge on a flat surface to use it as a mouse.\n\n"
        @"One controller works at a time. To switch, choose Reconnect Joy-Con, then hold SYNC on the other one.\n\n"
        @"To use it with your console again, quit SidePointer and attach the Joy-Con to the console.";
    [NSApp activateIgnoringOtherApps:YES];
    [a runModal];
}

- (void)showAbout:(id)sender {
    [NSApp activateIgnoringOtherApps:YES];
    [NSApp orderFrontStandardAboutPanel:nil];
}

- (void)quit:(id)sender {
    [NSApp terminate:nil];
}

@end

static AppDelegate *gDelegate; // NSApplication holds its delegate weakly

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory]; // menu bar only, no Dock icon
        gDelegate = [[AppDelegate alloc] init];
        app.delegate = gDelegate;
        [app run];
    }
    return 0;
}
