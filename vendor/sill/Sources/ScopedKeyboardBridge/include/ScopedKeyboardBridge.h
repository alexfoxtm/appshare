#include <ApplicationServices/ApplicationServices.h>
#include <stdbool.h>

AXError AppSharePostAppKey(AXUIElementRef application, pid_t expectedPID,
                           CGCharCode character, CGKeyCode key, bool down);
