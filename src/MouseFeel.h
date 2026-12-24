// How the mouse feels. Pure logic so it can be tested without hardware.
// The constants are starting points: tune them on a real Joy-Con.
#pragma once
#include <cmath>

// Slider 0..1 -> cursor pixels per sensor count, 0.08..0.8, evenly spaced to the hand.
static inline double JCCursorScale(double slider) {
    return 0.08 * std::pow(10.0, std::fmax(0.0, std::fmin(1.0, slider)));
}
static const double kJCDefaultCursorSlider = 0.398; // = 0.2, the original speed

// Acceleration from hand speed (sensor counts per second, so packet rate doesn't matter):
// 1x when slow and precise, rising smoothly to 2.4x on fast flicks.
static inline double JCAccelGain(double countsPerSec) {
    double t = std::fmax(0.0, std::fmin(1.0, (countsPerSec - 600.0) / 4400.0));
    return 1.0 + 1.4 * t * t * (3.0 - 2.0 * t);
}

// Pressing a button bumps the mouse. Just after a press, small movement is held back
// so a click stays a click; a real drag breaks out and loses nothing.
struct JCClickGuard { bool active; double x, y, until; };
static const double kJCClickSlopPx = 5.0, kJCClickGuardSeconds = 0.25;

// Returns false to swallow this movement. May add held-back movement to mx/my.
static inline bool JCGuardFilter(JCClickGuard &g, double &mx, double &my, double now) {
    if (!g.active) return true;
    if (now >= g.until) { g.active = false; return true; } // jitter is dropped
    g.x += mx;
    g.y += my;
    if (std::hypot(g.x, g.y) < kJCClickSlopPx) return false;
    mx = g.x;
    my = g.y;
    g.active = false;
    return true;
}

// Momentum after a scroll-by-moving flick (pixels per second).
static const double kJCFlingMinStart = 150.0, kJCFlingStop = 30.0;
static inline double JCCoast(double v, double dt) { return v * std::exp(-dt / 0.325); }
