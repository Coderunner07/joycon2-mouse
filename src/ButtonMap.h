// Which controller button does what. Pure logic so it can be tested without hardware.
#pragma once
#include <cstdint>

enum JCAction {
    kActNone, kActLeft, kActRight, kActMiddle, kActGyroLeft, kActGyroRight,
    kActPrecision, kActDragScroll,
    // from here on: keyboard / media actions
    kActBack, kActForward, kActCopy, kActPaste, kActUndo, kActReturn, kActEscape, kActSpace,
    kActLeftArrow, kActRightArrow, kActMissionControl, kActPlayPause, kActVolumeUp, kActVolumeDown,
    kActCount
};

static const char *const kJCActionTitles[kActCount] = {
    "Nothing", "Left Click", "Right Click", "Middle Click",
    "Left Click (gyro pointer only)", "Right Click (gyro pointer only)",
    "Hold: Precision Cursor", "Hold: Scroll by Moving",
    "Back (⌘[)", "Forward (⌘])", "Copy", "Paste", "Undo", "Return", "Escape", "Space",
    "Left Arrow", "Right Arrow", "Mission Control", "Play / Pause", "Volume Up", "Volume Down",
};

struct JCButton { const char *name; uint32_t mask; JCAction def; };
static const JCButton kJCButtons[] = {
    {"R", 0x00004000, kActLeft},          {"ZR", 0x00008000, kActRight},
    {"Stick Click", 0x00040000, kActMiddle},
    {"A", 0x00000800, kActGyroLeft},      {"B", 0x00000400, kActGyroRight},
    {"X", 0x00000200, kActNone},          {"Y", 0x00000100, kActDragScroll},
    {"SL", 0x00002000, kActPrecision},    {"SR", 0x00001000, kActNone},
    {"+", 0x00020000, kActNone},          {"Home", 0x00100000, kActMissionControl},
    {"C", 0x00400000, kActNone},
    // Left Joy-Con 2 (bits never overlap the right one, so one table serves both).
    // Defaults mirror the right side: D-pad left/down sit where A/B do.
    {"L", 0x40000000, kActLeft},          {"ZL", 0x80000000, kActRight},
    {"Left Stick Click", 0x00080000, kActMiddle},
    {"D-Pad ◀", 0x08000000, kActGyroLeft}, {"D-Pad ▼", 0x01000000, kActGyroRight},
    {"D-Pad ▲", 0x02000000, kActNone},    {"D-Pad ▶", 0x04000000, kActDragScroll},
    {"SL (left)", 0x20000000, kActPrecision}, {"SR (left)", 0x10000000, kActNone},
    {"−", 0x00010000, kActNone},          {"Capture", 0x00200000, kActMissionControl},
};
static const int kJCRightButtonCount = 12; // entries before the left Joy-Con's
static const int kJCButtonCount = sizeof(kJCButtons) / sizeof(kJCButtons[0]);

struct JCResolved { bool click[3]; bool precision; bool dragScroll; };

// gyroButton is the mask reserved by a gyro mode (0 = none); it does nothing else.
static inline JCResolved JCResolve(uint32_t buttons, const int *actions, bool gyroMode, uint32_t gyroButton) {
    JCResolved r = {};
    for (int i = 0; i < kJCButtonCount; i++) {
        uint32_t m = kJCButtons[i].mask;
        if (!(buttons & m) || (gyroMode && (m & gyroButton))) continue;
        int a = actions[i];
        if (a == kActLeft || (a == kActGyroLeft && gyroMode)) r.click[0] = true;
        else if (a == kActRight || (a == kActGyroRight && gyroMode)) r.click[1] = true;
        else if (a == kActMiddle) r.click[2] = true;
        else if (a == kActPrecision) r.precision = true;
        else if (a == kActDragScroll) r.dragScroll = true;
    }
    return r;
}
