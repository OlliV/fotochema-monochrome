// In place of decklink.mm in an app built without the DeckLink SDK.
#import <Foundation/Foundation.h>
#import "decklink.h"

bool dl_built(void) { return false; }
bool dl_watch(void (*changed)(void)) { return false; }
size_t dl_devices(DlDevice *out, size_t max) { return 0; }
size_t dl_modes(const char *device, bool rgb, DlMode *out, size_t max) { return 0; }
DlResult dl_start(const DlSetup *setup, uint32_t *row) { return DL_NO_DEVICE; }
void dl_stop(void) {}
void dl_show(const void *pixels, size_t size, void (^done)(bool ok)) { done(false); }
