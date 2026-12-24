// Packet sizes come from the radio: the parser must survive short ones.
#import "Joycon2BLEReceiver.h"
#include <cassert>
int main() {
    for (size_t n : {0u, 59u}) assert([Joycon2BLEReceiver parseJoycon2Data:std::vector<uint8_t>(n)].empty());
    for (size_t n : {60u, 61u, 62u, 64u}) {
        std::vector<uint8_t> v(n, 0);
        v[3] = 0x00; v[4] = 0x40;                 // R button
        auto p = [Joycon2BLEReceiver parseJoycon2Data:v];
        assert(p.at("Buttons") == 0x4000);
    }
    puts("parser check ok");
    return 0;
}
