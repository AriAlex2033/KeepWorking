#include <stdint.h>
#include <stdbool.h>

// Opaque, process-local assertion. Neither a display configuration nor a
// persistent preference. Released at the end of each display session.
void * _Nullable KWAcquirePanelHold(uint32_t panel);
bool KWPanelHoldActive(void * _Nullable handle);
void KWReleasePanelHold(void * _Nullable handle);
bool KWPanelHoldSupported(void);
