// Video devices through the DeckLink SDK. Nothing of Blackmagic's is linked:
// DeckLinkAPIDispatch.cpp, from the SDK, loads the framework that comes with
// their drivers (Desktop Video) when it is first asked for something, and
// returns null if there is none.
#import <Foundation/Foundation.h>
#include <atomic>
#include <vector>
#include "DeckLinkAPI.h"
#import "decklink.h"

namespace {

// A reference to one of their objects.
template <class T> class Ref {
    T *p = nullptr;
public:
    Ref() {}
    explicit Ref(T *taken) : p(taken) {} // without another reference
    Ref(const Ref &o) : p(o.p) { if (p) p->AddRef(); }
    Ref &operator=(Ref o) { std::swap(p, o.p); return *this; }
    ~Ref() { if (p) p->Release(); }
    T *operator->() const { return p; }
    T *get() const { return p; }
    explicit operator bool() const { return p != nullptr; }
    T **out() { *this = Ref(); return &p; }
};

template <class T> Ref<T> ask(IUnknown *of, REFIID iid) {
    Ref<T> r;
    if (!of || of->QueryInterface(iid, (void **)r.out()) != S_OK) return Ref<T>();
    return r;
}

struct Device {
    Ref<IDeckLink> link;
    DlDevice about;
};

// This and `output` are never destroyed, as their software may be gone before
// that when the app quits.
auto &devices = *new std::vector<Device>; // main thread
void (*tell)(void);

// What is being shown on. Used on `line` only, as showing a frame waits for the
// device.
struct Output {
    Ref<IDeckLink> link;
    Ref<IDeckLinkOutput> to;
    Ref<IDeckLinkConfiguration> how; // its settings last as long as this does
    Ref<IDeckLinkMutableVideoFrame> frames[3]; // the one on show can't be written to
    int next = 0;
};
auto &output = *new Output;

dispatch_queue_t line() {
    static dispatch_queue_t q = dispatch_queue_create("video output", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    return q;
}

void end() {
    if (output.to) output.to->DisableVideoOutput();
    output = Output();
}

bool flag(IDeckLinkProfileAttributes *a, BMDDeckLinkAttributeID id) {
    bool on = false;
    return a && a->GetFlag(id, &on) == S_OK && on;
}

void arrived(IDeckLink *taken) {
    Device d;
    d.link = Ref<IDeckLink>(taken);
    d.about = {};
    if (!ask<IDeckLinkOutput>(taken, IID_IDeckLinkOutput)) return; // only captures
    CFStringRef name = nullptr;
    if (taken->GetDisplayName(&name) == S_OK && name) {
        CFStringGetCString(name, d.about.name, sizeof d.about.name, kCFStringEncodingUTF8);
        CFRelease(name);
    }
    Ref<IDeckLinkProfileAttributes> a = ask<IDeckLinkProfileAttributes>(taken, IID_IDeckLinkProfileAttributes);
    d.about.hdr = flag(a.get(), BMDDeckLinkSupportsHDRMetadata) && flag(a.get(), BMDDeckLinkSupportsColorspaceMetadata);
    devices.push_back(d);
    tell();
}

void left(IDeckLink *link) {
    dispatch_sync(line(), ^{ if (output.link.get() == link) end(); });
    for (size_t i = 0; i < devices.size(); i++) {
        if (devices[i].link.get() == link) { devices.erase(devices.begin() + (long)i); break; }
    }
    tell();
}

// Called on a thread of theirs.
class Watcher : public IDeckLinkDeviceNotificationCallback {
    std::atomic<ULONG> count{1};
public:
    HRESULT DeckLinkDeviceArrived(IDeckLink *link) override {
        link->AddRef();
        dispatch_async(dispatch_get_main_queue(), ^{ arrived(link); });
        return S_OK;
    }
    HRESULT DeckLinkDeviceRemoved(IDeckLink *link) override {
        link->AddRef();
        dispatch_async(dispatch_get_main_queue(), ^{ left(link); link->Release(); });
        return S_OK;
    }
    HRESULT QueryInterface(REFIID iid, LPVOID *out) override {
        const CFUUIDBytes unknown = CFUUIDGetUUIDBytes(IUnknownUUID);
        if (memcmp(&iid, &unknown, sizeof iid) && memcmp(&iid, &IID_IDeckLinkDeviceNotificationCallback, sizeof iid)) {
            *out = nullptr;
            return E_NOINTERFACE;
        }
        *out = static_cast<IDeckLinkDeviceNotificationCallback *>(this);
        AddRef();
        return S_OK;
    }
    ULONG AddRef() override { return ++count; }
    ULONG Release() override {
        const ULONG n = --count;
        if (!n) delete this;
        return n;
    }
};

const Device *named(const char *name) {
    for (const Device &d : devices) if (!strcmp(d.about.name, name)) return &d;
    return nullptr;
}

BMDPixelFormat formatOf(bool rgb) { return rgb ? bmdFormat10BitRGB : bmdFormat10BitYUV; }

// What the frame says about its colours, for the monitor to follow.
void describe(IDeckLinkMutableVideoFrame *frame, const DlSetup &s) {
    Ref<IDeckLinkVideoFrameMutableMetadataExtensions> m = ask<IDeckLinkVideoFrameMutableMetadataExtensions>(frame, IID_IDeckLinkVideoFrameMutableMetadataExtensions);
    if (!m) return;
    m->SetInt(bmdDeckLinkFrameMetadataColorspace, s.pq ? bmdColorspaceRec2020 : bmdColorspaceRec709);
    if (!s.pq) return;
    frame->SetFlags(frame->GetFlags() | bmdFrameContainsHDRMetadata);
    m->SetInt(bmdDeckLinkFrameMetadataHDRElectroOpticalTransferFunc, 2); // PQ, in CTA-861.3
    const struct { BMDDeckLinkFrameMetadataID id; double value; } values[] = {
        {bmdDeckLinkFrameMetadataHDRDisplayPrimariesRedX, 0.708},   {bmdDeckLinkFrameMetadataHDRDisplayPrimariesRedY, 0.292},
        {bmdDeckLinkFrameMetadataHDRDisplayPrimariesGreenX, 0.170}, {bmdDeckLinkFrameMetadataHDRDisplayPrimariesGreenY, 0.797},
        {bmdDeckLinkFrameMetadataHDRDisplayPrimariesBlueX, 0.131},  {bmdDeckLinkFrameMetadataHDRDisplayPrimariesBlueY, 0.046},
        {bmdDeckLinkFrameMetadataHDRWhitePointX, 0.3127},           {bmdDeckLinkFrameMetadataHDRWhitePointY, 0.3290},
        {bmdDeckLinkFrameMetadataHDRMaxDisplayMasteringLuminance, s.peak},
        {bmdDeckLinkFrameMetadataHDRMinDisplayMasteringLuminance, 0.005},
        {bmdDeckLinkFrameMetadataHDRMaximumContentLightLevel, s.peak},
        {bmdDeckLinkFrameMetadataHDRMaximumFrameAverageLightLevel, MIN(s.peak, 400)},
    };
    for (const auto &v : values) m->SetFloat(v.id, v.value);
}

DlResult begin(const Device &d, const DlSetup &s, uint32_t *row) {
    end();
    Output o;
    o.link = d.link;
    o.to = ask<IDeckLinkOutput>(d.link.get(), IID_IDeckLinkOutput);
    o.how = ask<IDeckLinkConfiguration>(d.link.get(), IID_IDeckLinkConfiguration);
    if (!o.to) return DL_REFUSED;
    // Not all have SDI, and those without say so; RGB goes out as it is there.
    if (o.how) o.how->SetFlag(bmdDeckLinkConfig444SDIVideoOutput, s.rgb);
    Ref<IDeckLinkDisplayMode> mode;
    if (o.to->GetDisplayMode(s.mode, mode.out()) != S_OK) return DL_REFUSED;
    const int32_t w = (int32_t)mode->GetWidth(), h = (int32_t)mode->GetHeight();
    int32_t bytes = 0;
    if (o.to->RowBytesForPixelFormat(formatOf(s.rgb), w, &bytes) != S_OK) return DL_REFUSED;
    const HRESULT enabled = o.to->EnableVideoOutput(s.mode, bmdVideoOutputFlagDefault);
    if (enabled != S_OK) return enabled == E_ACCESSDENIED ? DL_IN_USE : DL_REFUSED;
    output = o; // from here on `end` turns it off
    for (auto &frame : output.frames) {
        if (output.to->CreateVideoFrame(w, h, bytes, formatOf(s.rgb), bmdFrameFlagDefault, frame.out()) != S_OK) {
            end();
            return DL_REFUSED;
        }
        describe(frame.get(), s);
    }
    *row = (uint32_t)bytes;
    return DL_OK;
}

bool show(const void *pixels, size_t size) {
    if (!output.to) return false;
    Ref<IDeckLinkMutableVideoFrame> frame = output.frames[output.next];
    Ref<IDeckLinkVideoBuffer> buffer = ask<IDeckLinkVideoBuffer>(frame.get(), IID_IDeckLinkVideoBuffer);
    if (!buffer || size != (size_t)frame->GetRowBytes() * (size_t)frame->GetHeight()) return false;
    if (buffer->StartAccess(bmdBufferAccessWrite) != S_OK) return false;
    void *to = nullptr;
    const bool there = buffer->GetBytes(&to) == S_OK && to;
    if (there) memcpy(to, pixels, size);
    buffer->EndAccess(bmdBufferAccessWrite);
    if (!there || output.to->DisplayVideoFrameSync(frame.get()) != S_OK) return false;
    output.next = (output.next + 1) % 3;
    return true;
}

} // namespace

bool dl_built(void) { return true; }

bool dl_watch(void (*changed)(void)) {
    static IDeckLinkDiscovery *discovery; // for as long as the app runs
    if (discovery) return true;
    tell = changed;
    discovery = CreateDeckLinkDiscoveryInstance();
    if (!discovery) return false;
    Ref<Watcher> watcher(new Watcher);
    if (discovery->InstallDeviceNotifications(watcher.get()) == S_OK) return true;
    discovery->Release();
    discovery = nullptr;
    return false;
}

size_t dl_devices(DlDevice *out, size_t max) {
    const size_t n = MIN(max, devices.size());
    for (size_t i = 0; i < n; i++) out[i] = devices[i].about;
    return n;
}

size_t dl_modes(const char *name, bool rgb, DlMode *out, size_t max) {
    const Device *d = named(name);
    if (!d) return 0;
    Ref<IDeckLinkOutput> to = ask<IDeckLinkOutput>(d->link.get(), IID_IDeckLinkOutput);
    Ref<IDeckLinkDisplayModeIterator> all;
    if (!to || to->GetDisplayModeIterator(all.out()) != S_OK) return 0;
    size_t n = 0;
    Ref<IDeckLinkDisplayMode> m;
    while (n < max && all->Next(m.out()) == S_OK) {
        const long w = m->GetWidth(), h = m->GetHeight();
        if (m->GetFieldDominance() != bmdProgressiveFrame) continue;
        if (!((w == 1920 || w == 2048) && h == 1080) && !((w == 3840 || w == 4096) && h == 2160)) continue;
        BMDTimeValue duration = 0;
        BMDTimeScale scale = 0;
        if (m->GetFrameRate(&duration, &scale) != S_OK || duration <= 0) continue;
        const double rate = (double)scale / (double)duration;
        bool supported = false;
        if (rate > 60.01 || to->DoesSupportVideoMode(bmdVideoConnectionUnspecified, m->GetDisplayMode(), formatOf(rgb), bmdNoVideoOutputConversion,
                                                     bmdSupportedVideoModeDefault, nullptr, &supported) != S_OK || !supported) continue;
        out[n++] = {m->GetDisplayMode(), (uint32_t)w, (uint32_t)h, rate};
    }
    return n;
}

DlResult dl_start(const DlSetup *setup, uint32_t *row) {
    const Device *d = named(setup->device);
    if (!d) return DL_NO_DEVICE;
    __block DlResult result;
    dispatch_sync(line(), ^{ result = begin(*d, *setup, row); });
    return result;
}

void dl_stop(void) {
    dispatch_sync(line(), ^{ end(); });
}

void dl_show(const void *pixels, size_t size, void (^done)(bool ok)) {
    dispatch_async(line(), ^{
        const bool ok = show(pixels, size);
        dispatch_async(dispatch_get_main_queue(), ^{ done(ok); });
    });
}
