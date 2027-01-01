// The picture on a video monitor: which device it goes to and how it is set up,
// from the choices on the Monitoring page of the Settings window. decklink.h
// talks to the device; macos.m draws the frames.
#import <AppKit/AppKit.h>
#import "monitoring.h"

NSNotificationName const FCMonitorChanged = @"FCMonitorChanged";

static bool installed;       // the driver software, once it was looked for
static bool runs;            // there is a window, so what is chosen is carried out
static bool showing;         // a device takes frames
static bool again;           // the next frame has to be sent, even if it is the same
static DlResult result = DL_NO_DEVICE;
static NSUInteger changes;    // of the devices
static FcVideo video;
static FcMonitorChoice shown; // what `video` was made for

static NSString *setting(const char *key) {
    char value[128];
    fc_get_setting(key, value, sizeof value);
    return @(value) ?: @"";
}

bool fc_monitor_hdr(void) { return showing ? video.peak > 0 : [setting("monitorRange") isEqualToString:@"pq"]; }

bool fc_monitor_on(void) { return [setting("monitor") isEqualToString:@"1"]; }

// ---- what is chosen, as far as the device can do it

static NSArray<NSValue *> *modesOf(const char *device, bool rgb) {
    static NSMutableDictionary<NSString *, NSArray *> *known; // asking takes a while
    static NSUInteger at;
    if (!known || at != changes) known = [NSMutableDictionary new];
    at = changes;
    NSString *key = [NSString stringWithFormat:@"%d%s", rgb, device];
    if (known[key]) return known[key];
    DlMode modes[128];
    const size_t n = dl_modes(device, rgb, modes, 128);
    NSMutableArray *list = [NSMutableArray new];
    for (size_t i = 0; i < n; i++) [list addObject:[NSValue valueWithBytes:&modes[i] objCType:@encode(DlMode)]];
    [list sortUsingComparator:^(NSValue *a, NSValue *b) {
        DlMode x, y;
        [a getValue:&x size:sizeof x];
        [b getValue:&y size:sizeof y];
        const double d = x.width != y.width ? (double)x.width - y.width : x.rate - y.rate;
        return d < 0 ? NSOrderedAscending : d > 0 ? NSOrderedDescending : NSOrderedSame;
    }];
    return known[key] = list;
}

NSArray<NSValue *> *fc_monitor_modes(const FcMonitorChoice *c) { return modesOf(c->device.name, c->rgb); }

bool fc_monitor_choice(FcMonitorChoice *c) {
    memset(c, 0, sizeof *c);
    c->rgb = [setting("monitorSignal") isEqualToString:@"rgb"];
    c->pq = [setting("monitorRange") isEqualToString:@"pq"];
    NSString *gamma = setting("monitorGamma");
    c->gamma = [gamma isEqualToString:@"srgb"] ? 0 : [gamma isEqualToString:@"2.2"] ? 2.2f : 2.4f;
    const float peak = setting("monitorPeak").floatValue;
    c->peak = peak >= 300 && peak <= 10000 ? peak : 1000;
    NSString *size = setting("monitorSize");
    uint32_t w = 1920, h = 1080;
    if (sscanf(size.UTF8String, "%ux%u", &w, &h) != 2) { w = 1920; h = 1080; }
    double rate = setting("monitorRate").doubleValue;
    if (rate <= 0) rate = 60;
    c->mode = (DlMode){0, w, h, rate};

    DlDevice devices[16];
    const size_t n = dl_devices(devices, 16);
    if (!n) return false;
    NSString *name = setting("monitorDevice");
    c->device = devices[0];
    for (size_t i = 0; i < n; i++) if ([name isEqualToString:@(devices[i].name) ?: @""]) c->device = devices[i];
    if (!c->device.hdr) c->pq = false;
    // The nearest there is: first by size, then by rate.
    double best = INFINITY;
    const DlMode wanted = c->mode;
    for (NSValue *v in fc_monitor_modes(c)) {
        DlMode m;
        [v getValue:&m size:sizeof m];
        const double off = fabs((double)m.width - wanted.width) * 1000 + fabs(m.rate - wanted.rate);
        if (off < best) { best = off; c->mode = m; }
    }
    return true;
}

// ---- carrying it out

static bool sameChoice(const FcMonitorChoice *a, const FcMonitorChoice *b) {
    return !strcmp(a->device.name, b->device.name) && a->mode.id == b->mode.id && a->rgb == b->rgb && a->pq == b->pq && a->gamma == b->gamma && a->peak == b->peak;
}

static void use(void) {
    if (!runs) return;
    FcMonitorChoice c;
    const bool there = fc_monitor_on() && fc_monitor_choice(&c) && c.mode.id;
    if (there && showing && sameChoice(&c, &shown)) return;
    if (showing) dl_stop();
    showing = false;
    result = DL_NO_DEVICE;
    if (there) {
        uint32_t row = 0;
        result = dl_start(&(DlSetup){c.device.name, c.mode.id, c.rgb, c.pq, c.peak}, &row);
        showing = result == DL_OK;
        shown = c;
        video = (FcVideo){.width = c.mode.width, .height = c.mode.height, .row = row, .rgb = c.rgb, .gamma = c.gamma, .peak = c.pq ? c.peak : 0};
        again = true;
        fc_request_redraw();
    }
    [NSNotificationCenter.defaultCenter postNotificationName:FCMonitorChanged object:nil];
    fc_app_colors_chosen();
}

static void devicesChanged(void) {
    changes++;
    // It may be another one by the same name.
    if (showing) {
        DlDevice d[16];
        const size_t n = dl_devices(d, 16);
        bool still = false;
        for (size_t i = 0; i < n; i++) still |= !strcmp(d[i].name, shown.device.name);
        if (!still) showing = false;
    }
    use();
    [NSNotificationCenter.defaultCenter postNotificationName:FCMonitorChanged object:nil];
    fc_app_colors_chosen();
}

bool fc_monitor_look(void) {
    if (!installed) installed = dl_watch(devicesChanged);
    return installed;
}

void fc_monitor_begin(void) {
    runs = true;
    // Nobody else needs their software in the app.
    if (fc_monitor_on()) fc_monitor_look();
    use();
}

void fc_monitor_end(void) {
    if (showing) dl_stop(); // the monitor goes black rather than keep the last picture
    showing = runs = false;
}

void fc_monitor_use(void) { use(); }

NSString *fc_monitor_state(void) {
    if (!dl_built()) return @"This copy of the app was built without support for it.";
    if (!installed) return @"Needs Desktop Video, the driver software from Blackmagic Design, which isn’t installed.";
    DlDevice d;
    if (!dl_devices(&d, 1)) return @"No device is connected.";
    if (!fc_monitor_on()) return @"Off.";
    if (showing) {
        return [NSString stringWithFormat:@"On. %u × %u at %.4g frames a second.", shown.mode.width, shown.mode.height, shown.mode.rate];
    }
    if (!runs) return @"On, once there is a window."; // script runs leave the device alone
    return result == DL_IN_USE ? @"Another program is using the device. Quit it, then come back to this app." : @"The device doesn’t accept these settings.";
}

// ---- frames

const FcVideo *fc_monitor_video(bool *fresh) {
    if (!showing) return NULL;
    *fresh = again;
    again = false;
    return &video;
}

void fc_monitor_show(const void *pixels, size_t size, void (^done)(void)) {
    dl_show(pixels, size, ^(bool ok) {
        // Unplugged, most likely; `devicesChanged` will tell. The next change
        // of the picture tries again.
        if (!ok) again = true;
        done();
    });
}
