#import <Foundation/Foundation.h>

// Turns Joy-Con 2 (right) data packets into macOS mouse events.
//
//   Optical sensor  -> cursor movement
//   R               -> left click   (hold to drag)
//   ZR              -> right click
//   Stick click     -> middle click
//   Stick           -> scrolling (vertical, or horizontal when pushed sideways)
//
// All methods must be called on the main thread (CoreBluetooth delivers its
// callbacks there because the receiver is created with queue:nil).
@interface MouseController : NSObject

@property (nonatomic) BOOL mouseEnabled;          // master on/off
@property (nonatomic) BOOL scrollEnabled;         // stick scrolling on/off
@property (nonatomic) BOOL invertScroll;          // flip scroll direction
@property (nonatomic) BOOL pointerAcceleration;   // desk mode: fast moves travel further
// One JCAction per entry of kJCButtons (ButtonMap.h). Invalid input = defaults.
@property (nonatomic, copy) NSArray<NSNumber *> *buttonActions;
@property (nonatomic) BOOL smoothCursor;          // spread movement between packets
@property (nonatomic) double cursorSpeed;         // slider 0..1 (see JCCursorScale)
@property (nonatomic) NSInteger scrollSpeedIndex; // 0 Slow ... 2 Fast

// How the cursor is driven:
//   0 = Desk sensor (optical, Joy-Con on a surface)
//   2 = Gyro pointer (angle -> screen position; gyro button recenters)
//   Any other value is treated as 0.
@property (nonatomic) NSInteger mode;
@property (nonatomic) NSInteger gyroSpeedIndex;   // 0 Slow ... 2 Fast
// Recenter button for the gyro pointer: 0 SR, 1 SL, 2 A, 3 B, 4 X, 5 Y, 6 none.
@property (nonatomic) NSInteger gyroButtonIndex;

// Most recent packet and the gyro rates in deg/s after bias removal (for the
// Gyro Setup panel). liveGyroDPS is @[x, y, z].
@property (nonatomic, readonly) NSDictionary *latestPacket;
@property (nonatomic, readonly) NSArray<NSNumber *> *liveGyroDPS;

// YES once the axis wizard has run (or a saved mapping was loaded).
@property (nonatomic, readonly) BOOL gyroAxesSet;
- (NSString *)gyroMappingDescription;
- (NSDictionary *)gyroMappingDictionary;
- (void)setGyroMappingFromDictionary:(NSDictionary *)m;

// Move the pointer to the middle of the screen and zero the pointing angle.
- (void)recenterPointer;

// Drop any pending zero or axis-capture step without calling its block.
- (void)cancelGyroSetup;

// Re-measure the gyro's resting offset. Needs the Joy-Con held still; calls
// the block when it succeeded.
- (void)zeroGyroWithCompletion:(void (^)(void))block;

// Axis wizard step: for `duration` seconds, work out which gyro axis moves most
// (user swings RIGHT for horizontal, UP for vertical). ok=NO if too little motion.
- (void)captureAxisHorizontal:(BOOL)horizontal
                     duration:(NSTimeInterval)duration
                   completion:(void (^)(BOOL ok))block;

// CFAbsoluteTime of the last packet (0 if none yet).
@property (nonatomic, readonly) double lastPacketTime;

// Packets received per second, averaged over the last ~1 s (0 if idle).
@property (nonatomic, readonly) double packetsPerSecond;

// Feed one parsed packet (the dictionary built by Joycon2BLEReceiver).
- (void)handleData:(NSDictionary *)data;

// Forget cursor/stick baselines (call on (re)connect).
- (void)resetMotionState;

// Re-read the stick's resting position. Keep the stick untouched when calling.
- (void)recalibrateStick;

// Release any mouse button we are holding down (disconnect, disable, quit).
- (void)releaseAllButtons;

@end
