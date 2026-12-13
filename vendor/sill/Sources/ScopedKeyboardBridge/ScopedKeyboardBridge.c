#include "ScopedKeyboardBridge.h"

AXError AppSharePostAppKey(AXUIElementRef application, pid_t expectedPID,
                           CGCharCode character, CGKeyCode key, bool down) {
    pid_t actualPID = 0;
    if (expectedPID <= 0 || !application ||
        AXUIElementGetPid(application, &actualPID) != kAXErrorSuccess || actualPID != expectedPID) {
        return kAXErrorInvalidUIElement;
    }
    // The app-targeted AX API is unavailable through Swift. Keep the bridge on the exact app.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    return AXUIElementPostKeyboardEvent(application, character, key, down);
#pragma clang diagnostic pop
}
