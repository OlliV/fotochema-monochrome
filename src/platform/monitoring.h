// The picture on a video monitor; see monitoring.m. Main thread.
#pragma once
#import <Foundation/Foundation.h>
#import "decklink.h"
#import "platform.h"

// Something the Monitoring page shows is different.
extern NSNotificationName const FCMonitorChanged;

typedef struct {
    DlDevice device;
    DlMode mode;       // id 0 if there is no device
    bool rgb, pq;
    float gamma;       // 0 for the curve of sRGB
    float peak;        // nits, for HDR
} FcMonitorChoice;

// Looks for the driver software, and from then on for devices. False if there is none.
bool fc_monitor_look(void);
bool fc_monitor_on(void);                       // it is switched on in the settings
// What is chosen in the settings, or what comes nearest on the device. False
// without a device.
bool fc_monitor_choice(FcMonitorChoice *out);
NSArray<NSValue *> *fc_monitor_modes(const FcMonitorChoice *choice); // DlMode each, by size and rate
NSString *fc_monitor_state(void);               // in words

void fc_monitor_begin(void);                    // once there is a window
void fc_monitor_use(void);                      // the settings changed, or a device may be free again
void fc_monitor_end(void);

// The frames that are wanted, or null for none. `fresh` if the next has to be
// sent whatever is in it.
const FcVideo *fc_monitor_video(bool *fresh);
// `pixels` have to be left alone until `done` is called.
void fc_monitor_show(const void *pixels, size_t size, void (^done)(void));
