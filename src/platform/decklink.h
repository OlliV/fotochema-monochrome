// Video devices from Blackmagic Design, such as the UltraStudio Monitor 3G.
// decklink.mm talks to them; it is only built where the DeckLink SDK is, and
// decklink_none.m takes its place where it isn't. What is shown, and how it is
// set up, is decided in monitoring.m. Main thread, unless it says otherwise.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char name[128];
    bool hdr;             // takes frames that say they are HDR, in Rec. 2020
} DlDevice;
typedef struct {
    uint32_t id;
    uint32_t width, height;
    double rate;          // frames in a second
} DlMode;
typedef struct {
    const char *device;
    uint32_t mode;        // the id of one
    bool rgb;             // 10-bit 4:4:4 RGB rather than 10-bit 4:2:2 YCbCr
    bool pq;              // HDR
    float peak;           // the brightest there is then, in nits
} DlSetup;
typedef enum { DL_OK, DL_NO_DEVICE, DL_IN_USE, DL_REFUSED } DlResult;

bool dl_built(void);      // the app was built with the SDK
// Loads Blackmagic's driver software, if it is installed, and calls `changed`
// whenever a device comes or goes. False if it isn't there. Only the first call
// that succeeds does anything.
bool dl_watch(void (*changed)(void));
size_t dl_devices(DlDevice *out, size_t max);
// Progressive ones from HD to 4K, up to 60 frames a second.
size_t dl_modes(const char *device, bool rgb, DlMode *out, size_t max);
// Ends what was going on before. `row` becomes the bytes in a row of pixels.
DlResult dl_start(const DlSetup *setup, uint32_t *row);
void dl_stop(void);
// Shows a frame, which stays until the next one. `pixels` have to be left alone
// until `done` is called, on the main thread; false if the device didn't take it.
void dl_show(const void *pixels, size_t size, void (^done)(bool ok));

#ifdef __cplusplus
}
#endif
