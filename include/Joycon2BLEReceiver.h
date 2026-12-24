 #pragma once

#import <CoreBluetooth/CoreBluetooth.h>
#import <Foundation/Foundation.h>

#include <vector>
#include <map>
#include <string>
#include <utility>

@interface Joycon2BLEReceiver : NSObject<CBCentralManagerDelegate, CBPeripheralDelegate>

@property (strong, nonatomic) CBCentralManager* centralManager;
@property (strong, nonatomic) CBPeripheral* connectedPeripheral;
@property (strong, nonatomic) CBPeripheral* pendingPeripheral; // asked to connect, not connected yet
@property (strong, nonatomic) CBCharacteristic* writeCharacteristic;
@property (strong, nonatomic) CBCharacteristic* subscribeCharacteristic;
@property (assign, nonatomic) BOOL shouldScan;
@property (strong, nonatomic) NSMutableSet* connectingPeripherals; // 接続中のデバイスを追跡
@property (strong, nonatomic) NSMutableSet* connectedPeripherals; // 接続済みのデバイスを追跡
@property (strong, nonatomic) NSString* advertisedSide; // L/R from the advert, nil if unknown
@property (strong, nonatomic) NSString* deviceType; // 接続されたデバイスの種類 (L/R/Unknown)
@property (strong, nonatomic) NSTimer* dataTimeoutTimer; // データ受信タイムアウト用タイマー

// Constants
extern const uint16_t JOYCON2_MANUFACTURER_ID;
extern NSString* const WRITE_CHARACTERISTIC_UUID;
extern NSString* const SUBSCRIBE_CHARACTERISTIC_UUID;

- (instancetype)init;
- (void)startScan;
- (void)disconnect;

// Pairing: only identifiers in trustedControllers connect, except during a pairing window.
@property (copy, nonatomic) NSSet* trustedControllers; // peripheral identifier strings
@property (readonly, nonatomic) BOOL pairing;
- (void)startPairing:(NSTimeInterval)seconds; // drops the current controller, then looks for any
- (void)forgetControllers;

// Callbacks
@property (copy, nonatomic) void (^onConnected)(void);
@property (copy, nonatomic) void (^onDataReceived)(NSDictionary* data);
@property (copy, nonatomic) void (^onTrusted)(NSString* identifier); // newly paired: persist it

// Utility methods
+ (uint16_t)switch2ProductId:(id)advertisementData;
+ (NSString*)determineDeviceType:(CBPeripheral*)peripheral;
+ (int16_t)toInt16:(const std::vector<uint8_t>&)data offset:(size_t)offset;
+ (uint16_t)toUint16:(const std::vector<uint8_t>&)data offset:(size_t)offset;
+ (uint32_t)toUint24:(const std::vector<uint8_t>&)data offset:(size_t)offset;
+ (uint32_t)toUint32:(const std::vector<uint8_t>&)data offset:(size_t)offset;
+ (std::pair<uint16_t, uint16_t>)parseStick:(const std::vector<uint8_t>&)data offset:(size_t)offset;
+ (std::map<std::string, float>)parseJoycon2Data:(const std::vector<uint8_t>&)data;

@end
