// Modified from the original sources. Packet layout/parsing adapted from yujimny/Joycon2test
// (Apache-2.0), translated to Objective-C++. See LICENSES/.
#import "../include/Joycon2BLEReceiver.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <Foundation/Foundation.h>
#include <vector>
#include <map>
#include <string>
#include <time.h>

// Constants
const uint16_t JOYCON2_MANUFACTURER_ID = 0x0553; // Joy-Con manufacturer ID
NSString* const WRITE_CHARACTERISTIC_UUID = @"649D4AC9-8EB7-4E6C-AF44-1EA54FE5F005";
NSString* const SUBSCRIBE_CHARACTERISTIC_UUID = @"AB7DE9BE-89FE-49AD-828F-118F09DF7FD2";

// Counts through sleep and ignores changes to the Mac's clock, so a window can't be stretched.
static uint64_t MonotonicNs(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC); }

@implementation Joycon2BLEReceiver {
    uint64_t _pairingUntil;    // MonotonicNs() deadline, 0 = closed
    NSUInteger _attempt;       // so an old connect timeout can't cancel a newer attempt
}

- (instancetype)init {
    self = [super init];
    if (self) {
        self.centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:nil];
        self.connectingPeripherals = [[NSMutableSet alloc] init];
        self.connectedPeripherals = [[NSMutableSet alloc] init];
        self.deviceType = @"Unknown"; // デフォルト値を設定

        // データ受信タイムアウト用のタイマーを初期化
        self.dataTimeoutTimer = nil;

    }
    return self;
}

- (void)startScan {
    self.shouldScan = YES;
    if (self.connectedPeripherals.count > 0) return; // one controller at a time: nothing to look for
    if (self.centralManager.state == CBManagerStatePoweredOn) {
        [self.centralManager scanForPeripheralsWithServices:nil options:nil];
    }
}

#pragma mark - Pairing
// Nintendo's company id and the service ids are public, so any device can copy them.
// A new controller is only accepted while the user has a pairing window open; after
// that, only paired identifiers (CoreBluetooth's per-Mac peripheral ids) reconnect.
// shortcut: no cryptographic proof of identity; a device that clones a paired
// controller's Bluetooth address would still be accepted.

- (BOOL)pairing { return _pairingUntil != 0 && MonotonicNs() < _pairingUntil; }

// The one rule, checked when a device is seen, when it connects and when it sends data.
- (BOOL)admits:(CBPeripheral*)peripheral {
    NSString* identifier = peripheral.identifier.UUIDString;
    return identifier && (self.pairing || [self.trustedControllers containsObject:identifier]);
}

// Forget everything about the current and pending link (no Bluetooth calls).
- (void)resetLinkState {
    [self.connectingPeripherals removeAllObjects];
    [self.connectedPeripherals removeAllObjects];
    self.pendingPeripheral = nil;
    self.connectedPeripheral = nil;
    self.writeCharacteristic = nil;
    self.subscribeCharacteristic = nil;
    [self invalidateDataTimeoutTimer];
}

// Stop trusting the current and pending device right now, and cancel both.
- (void)dropConnection {
    CBPeripheral* pending = [[self.pendingPeripheral retain] autorelease];
    CBPeripheral* current = [[self.connectedPeripheral retain] autorelease];
    [self resetLinkState];
    if (pending) [self.centralManager cancelPeripheralConnection:pending];
    if (current) [self.centralManager cancelPeripheralConnection:current];
}

- (void)startPairing:(NSTimeInterval)seconds {
    [self dropConnection];
    _pairingUntil = MonotonicNs() + (uint64_t)(seconds * 1e9);
    [self startScan];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self endPairingIfExpired];
    });
}

// A device that never proved itself must not keep the link after the window closes.
- (void)endPairingIfExpired {
    if (self.pairing) return; // a newer window is open
    CBPeripheral* link = self.pendingPeripheral ?: self.connectedPeripheral;
    if (link && ![self.trustedControllers containsObject:link.identifier.UUIDString]) {
        [self dropConnection];
        [self startScan];
    }
}

- (void)forgetControllers {
    self.trustedControllers = [NSSet set];
    _pairingUntil = 0;
    [self dropConnection];
}

- (void)disconnect {
    if (self.pendingPeripheral) {
        CBPeripheral* pending = [[self.pendingPeripheral retain] autorelease];
        [self.connectingPeripherals removeAllObjects];
        self.pendingPeripheral = nil;
        [self.centralManager cancelPeripheralConnection:pending];
    }
    if (self.connectedPeripheral) {
        [self.centralManager cancelPeripheralConnection:self.connectedPeripheral];
    }
}

// CBCentralManagerDelegate methods
- (void)centralManagerDidUpdateState:(CBCentralManager*)central {
    switch (central.state) {
        case CBManagerStatePoweredOn:
        //Auto-start scanning if we were waiting for Bluetooth
        if (self.shouldScan) {
            [self startScan];
        }
        break;
        default: // off, resetting, unauthorized: links die without a disconnect callback
        [self resetLinkState];
        _pairingUntil = 0;
        break;
    }
}

- (void)centralManager:(CBCentralManager*)central didDiscoverPeripheral:(CBPeripheral*)peripheral advertisementData:(NSDictionary*)advertisementData RSSI:(NSNumber*)RSSI {
    id manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey];
    if (manufacturerData) {
        uint16_t companyId = 0;
        bool hasValidManufacturerId = false;

        if ([manufacturerData isKindOfClass:[NSDictionary class]]) {
            // NSDictionaryの場合
            NSNumber* companyIdNumber = [[manufacturerData allKeys] firstObject];
            if (companyIdNumber) {
                companyId = [companyIdNumber unsignedShortValue];
                companyId = CFSwapInt16LittleToHost(companyId);
                hasValidManufacturerId = true;
            }
        } else if ([manufacturerData isKindOfClass:[NSData class]]) {
            // NSDataの場合
            NSData* data = (NSData*)manufacturerData;
            if (data.length >= 2) {
                [data getBytes:&companyId length:sizeof(uint16_t)];
                companyId = CFSwapInt16LittleToHost(companyId);
                hasValidManufacturerId = true;
            }
        }

        if (hasValidManufacturerId && companyId == JOYCON2_MANUFACTURER_ID) {
            uint16_t pid = [Joycon2BLEReceiver switch2ProductId:manufacturerData];
            if (pid == 0x2069 /*Pro*/ || pid == 0x2073 /*GameCube*/) return; // unknown ids are allowed
            NSString* identifier = peripheral.identifier.UUIDString;
            if (!identifier) return;
            if (![self admits:peripheral]) return;

            // 既に接続中または接続済みでない場合のみ接続を試行
            // One controller at a time: two data streams would fight over the cursor.
            if (!self.pendingPeripheral && self.connectingPeripherals.count == 0 && self.connectedPeripherals.count == 0) {
                self.pendingPeripheral = peripheral;
                NSUInteger attempt = ++_attempt;
                self.advertisedSide = pid == 0x2067 ? @"L" : (pid == 0x2066 ? @"R" : nil);
                [self.connectingPeripherals addObject:peripheral.identifier];

                // 接続オプションを設定（接続維持を強化）
                NSDictionary* connectOptions = @{
                    CBConnectPeripheralOptionNotifyOnConnectionKey: @YES,
                    CBConnectPeripheralOptionNotifyOnDisconnectionKey: @YES,
                    CBConnectPeripheralOptionNotifyOnNotificationKey: @YES,
                    CBConnectPeripheralOptionStartDelayKey: @0  // 即時接続
                };
                [self.centralManager connectPeripheral:peripheral options:connectOptions];

                // 接続タイムアウトを設定（60秒）
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(60.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (attempt == _attempt && self.pendingPeripheral == peripheral) {
                        [self.connectingPeripherals removeObject:peripheral.identifier];
                        self.pendingPeripheral = nil;
                        [self.centralManager cancelPeripheralConnection:peripheral];
                    }
                });
            }
        }
    }
}

- (void)centralManager:(CBCentralManager*)central didConnectPeripheral:(CBPeripheral*)peripheral {
    if (peripheral == self.connectedPeripheral) return;
    // Only the device we asked for, and only if it is still allowed now.
    if (peripheral != self.pendingPeripheral || ![self admits:peripheral]) {
        if (peripheral == self.pendingPeripheral) {
            [self.connectingPeripherals removeObject:peripheral.identifier];
            self.pendingPeripheral = nil;
        }
        [self.centralManager cancelPeripheralConnection:peripheral];
        [self startScan];
        return;
    }

    // 接続状態を更新
    [self.connectingPeripherals removeObject:peripheral.identifier];
    [self.connectedPeripherals addObject:peripheral.identifier];
    [self.centralManager stopScan]; // saves radio and battery; disconnect starts it again

    self.connectedPeripheral = peripheral;
    self.connectedPeripheral.delegate = self;
    self.pendingPeripheral = nil;

    // デバイスの種類を判定して保存
    self.deviceType = self.advertisedSide ?: [Joycon2BLEReceiver determineDeviceType:peripheral];

    // データ受信タイムアウトタイマーを開始（30秒）
    [self startDataTimeoutTimer];

    [peripheral discoverServices:nil];
    
    if (self.onConnected) {
        self.onConnected();
    }
}

- (void)centralManager:(CBCentralManager*)central didFailToConnectPeripheral:(CBPeripheral*)peripheral error:(NSError*)error {

    if (peripheral != self.pendingPeripheral) return; // an old attempt
    // 接続状態をクリーンアップ
    [self.connectingPeripherals removeObject:peripheral.identifier];
    self.pendingPeripheral = nil;

    // 再接続を試行
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self startScan];
    });
}

- (void)centralManager:(CBCentralManager*)central didDisconnectPeripheral:(CBPeripheral*)peripheral error:(NSError*)error {
    // An old link ending must not touch the current one.
    if (peripheral != self.connectedPeripheral && peripheral != self.pendingPeripheral) return;
    [self resetLinkState];

    // 再接続を試行
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self startScan];
    });
}

// CBPeripheralDelegate methods
- (void)peripheral:(CBPeripheral*)peripheral didDiscoverServices:(NSError*)error {
    if (peripheral != self.connectedPeripheral) return;
    if (error) {
        return;
    }

    for (CBService* service in peripheral.services) {
        [peripheral discoverCharacteristics:nil forService:service];
    }
}

- (void)peripheral:(CBPeripheral*)peripheral didDiscoverCharacteristicsForService:(CBService*)service error:(NSError*)error {
    if (peripheral != self.connectedPeripheral) return;
    if (error) {
        return;
    }

    for (CBCharacteristic* characteristic in service.characteristics) {
        if ([characteristic.UUID.UUIDString isEqualToString:WRITE_CHARACTERISTIC_UUID]) {
            self.writeCharacteristic = characteristic;
        } else if ([characteristic.UUID.UUIDString isEqualToString:SUBSCRIBE_CHARACTERISTIC_UUID]) {
            self.subscribeCharacteristic = characteristic;
            [peripheral setNotifyValue:YES forCharacteristic:characteristic];
        } else {
            // 書き込み可能なキャラクタリスティックを探す
            if (characteristic.properties & CBCharacteristicPropertyWrite) {
                if (!self.writeCharacteristic) {
                    self.writeCharacteristic = characteristic;
                }
            }
            // 通知可能なキャラクタリスティックを探す
            if (characteristic.properties & CBCharacteristicPropertyNotify) {
                if ([characteristic.UUID.UUIDString isEqualToString:SUBSCRIBE_CHARACTERISTIC_UUID]) {
                    self.subscribeCharacteristic = characteristic;
                }
            }
        }
    }

    // すべてのサービスを探索し終わった後にチェック
    if (self.writeCharacteristic && self.subscribeCharacteristic) {

        // キャラクタリスティック発見後に初期化コマンドを送信
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.connectedPeripheral == peripheral && self.writeCharacteristic) [self sendInitializationCommandsOnce];
        });

        // キャラクタリスティック発見後に通知を有効化（2秒待機）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.connectedPeripheral == peripheral && self.subscribeCharacteristic)
                [peripheral setNotifyValue:YES forCharacteristic:self.subscribeCharacteristic];
        });
    }
}

- (void)peripheral:(CBPeripheral*)peripheral didUpdateValueForCharacteristic:(CBCharacteristic*)characteristic error:(NSError*)error {
    if (error) return;
    if (peripheral != self.connectedPeripheral || ![self.connectedPeripherals containsObject:peripheral.identifier]) return; // never from anyone else
    if (![characteristic.UUID.UUIDString isEqualToString:SUBSCRIBE_CHARACTERISTIC_UUID]) return;
    if (![self admits:peripheral]) { // the window closed before it proved itself
        [self dropConnection];
        [self startScan];
        return;
    }

    NSData* data = characteristic.value;
    if (data.length < 0x3C) return; // 60 bytes: the parser reads up to offset 0x3B

    NSString* identifier = peripheral.identifier.UUIDString;
    if (identifier && ![self.trustedControllers containsObject:identifier]) {
        // Admitted during a pairing window and it speaks the protocol: remember it.
        NSMutableSet* trusted = [NSMutableSet setWithSet:self.trustedControllers ?: [NSSet set]];
        [trusted addObject:identifier];
        self.trustedControllers = trusted;
        if (self.onTrusted) self.onTrusted(identifier);
    }
    _pairingUntil = 0; // one controller per pairing window

    [self resetDataTimeoutTimer];

    try {
        std::vector<uint8_t> dataVector((uint8_t*)data.bytes, (uint8_t*)data.bytes + data.length);
        auto parsedData = [Joycon2BLEReceiver parseJoycon2Data:dataVector];
        if (self.onDataReceived) {
            NSMutableDictionary* dict = [NSMutableDictionary dictionary];
            for (const auto& pair : parsedData) {
                [dict setObject:@(pair.second) forKey:[NSString stringWithUTF8String:pair.first.c_str()]];
            }
            dict[@"Buttons"] = @([Joycon2BLEReceiver toUint32:dataVector offset:3]); // exact, not float
            self.onDataReceived(dict);
        }
    } catch (const std::exception&) {
        // A packet that can't be parsed is dropped.
    }
}

- (void)sendInitializationCommandsOnce {
    // Joy-Con2の初期化コマンド
    NSArray* commands = @[
        // コマンド1: 0c91010200040000FF000000 ボタン通知有効化
        [NSData dataWithBytes:(uint8_t[]){0x0c, 0x91, 0x01, 0x02, 0x00, 0x04, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00} length:12],
        // コマンド2: 0c91010400040000FF000000 IMU,マウス通知有効化
        [NSData dataWithBytes:(uint8_t[]){0x0c, 0x91, 0x01, 0x04, 0x00, 0x04, 0x00, 0x00, 0xFF, 0x00, 0x00, 0x00} length:12]
    ];
    for (NSUInteger i = 0; i < commands.count; i++) {
        [self.connectedPeripheral writeValue:commands[i] forCharacteristic:self.writeCharacteristic
                                        type:CBCharacteristicWriteWithoutResponse];
        // 最後のコマンド以外は500ms待機
        if (i + 1 < commands.count) [NSThread sleepForTimeInterval:0.5];
    }
}

// Advert data: company id (2), 01 00 03, vendor 7E 05, product id (little endian). 0 = unknown.
+ (uint16_t)switch2ProductId:(id)adv {
    if (![adv isKindOfClass:[NSData class]] || [adv length] < 9) return 0;
    const uint8_t* b = (const uint8_t*)[adv bytes];
    if (b[5] != 0x7E || b[6] != 0x05) return 0;
    return b[7] | (b[8] << 8);
}

+ (NSString*)determineDeviceType:(CBPeripheral*)peripheral {
    if (!peripheral) {
        return @"Unknown";
    }

    // デバイス名から判定 (詳細化)
    NSString* deviceName = peripheral.name;
    if (deviceName) {
        if ([deviceName containsString:@"(L)"] || [deviceName containsString:@"Left"] || [deviceName containsString:@"Joy-Con2 (L)"]) {
            return @"L";
        } else if ([deviceName containsString:@"(R)"] || [deviceName containsString:@"Right"] || [deviceName containsString:@"Joy-Con2 (R)"]) {
            return @"R";
        } else if ([deviceName containsString:@"Pro Controller2"]) {
            return @"Pro";
        }
    }

    // デフォルトはUnknown
    return @"Unknown";
}

// C++ utility functions
+ (int16_t)toInt16:(const std::vector<uint8_t>&)data offset:(size_t)offset {
    // バッファチェック
    if (offset + 2 > data.size()) {
        return 0;
    }
    int16_t value;
    memcpy(&value, &data[offset], sizeof(int16_t));
    return CFSwapInt16LittleToHost(value);
}

+ (uint16_t)toUint16:(const std::vector<uint8_t>&)data offset:(size_t)offset {
    // バッファチェック
    if (offset + 2 > data.size()) {
        return 0;
    }
    uint16_t value;
    memcpy(&value, &data[offset], sizeof(uint16_t));
    return CFSwapInt16LittleToHost(value);
}

+ (uint32_t)toUint24:(const std::vector<uint8_t>&)data offset:(size_t)offset {
    // バッファチェック
    if (offset + 3 > data.size()) {
        return 0;
    }
    uint32_t value = 0;
    memcpy(&value, &data[offset], 3);
    return CFSwapInt32LittleToHost(value) & 0xFFFFFF;
}

+ (uint32_t)toUint32:(const std::vector<uint8_t>&)data offset:(size_t)offset {
    // バッファチェック
    if (offset + 4 > data.size()) {
        return 0;
    }
    uint32_t value;
    memcpy(&value, &data[offset], sizeof(uint32_t));
    return CFSwapInt32LittleToHost(value);
}

+ (std::pair<uint16_t, uint16_t>)parseStick:(const std::vector<uint8_t>&)data offset:(size_t)offset {
    std::vector<uint8_t> d(data.begin() + offset, data.begin() + offset + 3);
    uint32_t val = 0;
    memcpy(&val, d.data(), 3);
    uint16_t x = val & 0xFFF;
    uint16_t y = (val >> 12) & 0xFFF;
    return {x, y};
}

+ (std::map<std::string, float>)parseJoycon2Data:(const std::vector<uint8_t>&)data {
    std::map<std::string, float> parsed;

    // バッファサイズチェック
    if (data.size() < 0x3C) {
        return parsed; // 空のマップを返す
    }

    parsed["PacketID"] = (float) [Joycon2BLEReceiver toUint24:data offset:0];
    parsed["Buttons"] = (float) [Joycon2BLEReceiver toUint32:data offset:3];

    parsed["TriggerL"] = data.size() > 0x3C ? (float) data[0x3C] : 0.0f;
    parsed["TriggerR"] = data.size() > 0x3D ? (float) data[0x3D] : 0.0f;

    auto leftStick = [Joycon2BLEReceiver parseStick:data offset:0x0A];
    parsed["LeftStickX"] = (float) leftStick.first;
    parsed["LeftStickY"] = (float) leftStick.second;
    auto rightStick = [Joycon2BLEReceiver parseStick:data offset:0x0D];
    parsed["RightStickX"] = (float) rightStick.first;
    parsed["RightStickY"] = (float) rightStick.second;

    parsed["AccelX"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x30];
    parsed["AccelY"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x32];
    parsed["AccelZ"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x34];

    parsed["GyroX"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x36];
    parsed["GyroY"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x38];
    parsed["GyroZ"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x3A];

    parsed["MagX"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x18];
    parsed["MagY"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x1A];
    parsed["MagZ"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x1C];

    parsed["MouseX"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x10];
    parsed["MouseY"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x12];
    parsed["MouseUnk"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x14];
    parsed["MouseDistance"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x16];

    parsed["BatteryVoltageRaw"] = (float) [Joycon2BLEReceiver toUint16:data offset:0x1F];
    parsed["BatteryCurrentRaw"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x28];

    parsed["TemperatureRaw"] = (float) [Joycon2BLEReceiver toInt16:data offset:0x2E];

    // 計算値の追加
    parsed["BatteryVoltage"] = parsed["BatteryVoltageRaw"] / 1000.0f;
    parsed["BatteryCurrent"] = parsed["BatteryCurrentRaw"] / 100.0f;
    parsed["Temperature"] = 25.0f + parsed["TemperatureRaw"] / 127.0f;

    return parsed;
}

- (void)startDataTimeoutTimer {
    [self invalidateDataTimeoutTimer]; // 既存のタイマーを無効化
    self.dataTimeoutTimer = [NSTimer scheduledTimerWithTimeInterval:30.0
                                                             target:self
                                                           selector:@selector(dataTimeoutFired:)
                                                           userInfo:nil
                                                            repeats:NO];
}

- (void)resetDataTimeoutTimer {
    if (self.dataTimeoutTimer) {
        [self.dataTimeoutTimer invalidate];
        self.dataTimeoutTimer = nil;
    }
    // 新しいタイマーを開始
    [self startDataTimeoutTimer];
}

- (void)invalidateDataTimeoutTimer {
    if (self.dataTimeoutTimer) {
        [self.dataTimeoutTimer invalidate];
        self.dataTimeoutTimer = nil;
    }
}

- (void)dataTimeoutFired:(NSTimer*)timer {
    // No longer terminates the program. If we are not connected, make sure we
    // are scanning so the Joy-Con is picked up again; either way keep waiting.

    if (!self.connectedPeripheral || self.connectedPeripheral.state != CBPeripheralStateConnected) {
        [self startScan];
    }

    // Re-arm the (non-fatal) watchdog.
    [self startDataTimeoutTimer];
}

@end