#include "MouseFeel.h"
#include <cassert>
#include <cstdio>
int main() {
    assert(std::fabs(JCCursorScale(kJCDefaultCursorSlider) - 0.2) < 0.001);
    assert(JCCursorScale(-1) == JCCursorScale(0) && JCCursorScale(2) == JCCursorScale(1));
    assert(JCAccelGain(0) == 1.0 && JCAccelGain(600) == 1.0);
    assert(std::fabs(JCAccelGain(99999) - 2.4) < 1e-9);
    for (double v = 0; v < 6000; v += 100) assert(JCAccelGain(v + 100) >= JCAccelGain(v)); // no dips

    JCClickGuard g = {true, 0, 0, 10.25};
    double x = 2, y = 0;
    assert(!JCGuardFilter(g, x, y, 10.0));            // bump swallowed
    x = 6; y = 0;
    assert(JCGuardFilter(g, x, y, 10.1) && x == 8);   // drag breaks out, nothing lost
    assert(!g.active);
    g = {true, 0, 0, 10.25}; x = 2; y = 0;
    JCGuardFilter(g, x, y, 10.0);
    x = 1; y = 0;
    assert(JCGuardFilter(g, x, y, 10.3) && x == 1);   // expired: held jitter dropped

    double v = 2000; int steps = 0;
    while (std::fabs(v) > kJCFlingStop) { v = JCCoast(v, 1.0 / 120); steps++; assert(steps < 1000); }
    assert(steps > 100);                              // coasts for a while, then stops
    puts("feel check ok");
}
