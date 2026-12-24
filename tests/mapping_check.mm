#include "ButtonMap.h"
#include <cassert>
#include <cstdio>
int main() {
    int a[kJCButtonCount];
    for (int i = 0; i < kJCButtonCount; i++) a[i] = kJCButtons[i].def;
    assert(JCResolve(0x4000, a, false, 0).click[0]);            // R = left
    assert(JCResolve(0x8000, a, false, 0).click[1]);            // ZR = right
    assert(!JCResolve(0x0800, a, false, 0).click[0]);           // A idle on desk
    assert(JCResolve(0x0800, a, true, 0x1000).click[0]);        // A = left in gyro
    assert(JCResolve(0x0400, a, true, 0x1000).click[1]);        // B = right in gyro
    assert(!JCResolve(0x0800, a, true, 0x0800).click[0]);       // gyro button never clicks
    assert(JCResolve(0x0100, a, false, 0).dragScroll);
    assert(JCResolve(0x2000, a, false, 0).precision);
    JCResolved none = JCResolve(0, a, true, 0);
    assert(!none.click[0] && !none.click[1] && !none.click[2] && !none.precision && !none.dragScroll);
    // left Joy-Con: mirrored defaults, and its side buttons work as gyro button
    assert(JCResolve(0x40000000u, a, false, 0).click[0]);              // L = left
    assert(JCResolve(0x80000000u, a, false, 0).click[1]);              // ZL = right
    assert(JCResolve(0x08000000u, a, true, 0x10001000u).click[0]);     // D-left = left in gyro
    assert(JCResolve(0x01000000u, a, true, 0x10001000u).click[1]);     // D-down = right in gyro
    assert(!JCResolve(0x08000000u, a, true, 0x08000800u).click[0]);    // reserved as gyro button
    assert(JCResolve(0x04000000u, a, false, 0).dragScroll);
    assert(JCResolve(0x20000000u, a, false, 0).precision);
    uint32_t seen = 0;                                                 // no two buttons share a bit
    for (int i = 0; i < kJCButtonCount; i++) { assert(!(seen & kJCButtons[i].mask)); seen |= kJCButtons[i].mask; }
    assert(kJCButtons[kJCRightButtonCount].mask == 0x40000000u);
    puts("mapping check ok");
}
