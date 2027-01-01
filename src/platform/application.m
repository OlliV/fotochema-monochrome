// The application: its start, its windows, full screen, and what macOS asks of it.
#import <AppKit/AppKit.h>
#import "gpu.h"
#import "menus.h"
#import "monitoring.h"
#import "platform.h"
#import "view.h"

void fc_get_setting(const char *key, char *out, size_t size) {
    NSString *value = [NSUserDefaults.standardUserDefaults stringForKey:@(key)] ?: @"";
    if (![value getCString:out maxLength:size encoding:NSUTF8StringEncoding]) out[0] = 0;
}

static bool keeps_settings;
void fc_keep_settings(void) { keeps_settings = true; }

void fc_set_setting(const char *key, const char *value) {
    if (!keeps_settings) return;
    [NSUserDefaults.standardUserDefaults setObject:@(value) forKey:@(key)];
}

void fc_set_setting_for_run(const char *key, const char *value) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *run = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy] ?: [NSMutableDictionary new];
    run[@(key)] = @(value);
    [defaults setVolatileDomain:run forName:NSArgumentDomain];
}

void fc_copy_text(const char *text) {
    if (!view) { fprintf(stderr, "Copied: %s\n", text); return; }
    @autoreleasepool {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:@(text) ?: @"" forType:NSPasteboardTypeString];
    }
}

void fc_save_soon(void) {
    if (!view) return; // headless runs save only when told to
    static NSTimer *timer;
    [timer invalidate];
    timer = [NSTimer scheduledTimerWithTimeInterval:1 repeats:NO block:^(NSTimer *t) { fc_app_save(); }];
}

// ---- full screen: a window of its own for the picture, so that the program's
// stays as it is. It may be on another screen, beside the program.

/// The screen chosen for it by name, or nil for the one the program is on.
static NSScreen *chosenScreen(void) {
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:@"pictureScreen"];
    if (name.length) for (NSScreen *s in NSScreen.screens) if ([s.localizedName isEqualToString:name]) return s;
    return nil;
}

@interface PictureWindow : NSWindow
@end

@implementation PictureWindow
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return YES; }
- (void)performClose:(id)sender { fc_app_command(FC_CMD_FULLSCREEN); }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action == @selector(performClose:) || [super validateMenuItem:item]; }
- (void)becomeKeyWindow { [super becomeKeyWindow]; fc_app_second_has_keys(true); }
- (void)resignKeyWindow { [super resignKeyWindow]; fc_app_second_has_keys(false); }
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen *)s { return frame; }
@end

/// Nothing of the system is to be seen on that screen while the program is in
/// front, but other programs are never kept from it.
static void yieldPicture(void) {
    const bool shown = pictureView && NSApp.active;
    // The menu bar still comes when the pointer goes to the top.
    if (!(NSApp.currentSystemPresentationOptions & NSApplicationPresentationFullScreen))
        NSApp.presentationOptions = shown && pictureCovers ? NSApplicationPresentationAutoHideDock | NSApplicationPresentationAutoHideMenuBar : NSApplicationPresentationDefault;
    // Beside the program its menu bar has to stay, so be above that of the other screen.
    pictureView.window.level = shown && !pictureCovers ? NSMainMenuWindowLevel + 1 : NSNormalWindowLevel;
}

static void placePicture(NSScreen *on) {
    NSRect frame = on.frame;
    frame.size.height -= on.safeAreaInsets.top; // beside the camera nothing can be seen
    [pictureView.window setFrame:frame display:YES];
}

static void closePicture(void) {
    if (!pictureView) return;
    NSWindow *window = pictureView.window;
    EditorView *closed = pictureView;
    dispatch_async(dispatch_get_main_queue(), ^{ (void)closed.dirty; }); // it may be what is handling the key
    const bool hadKeys = window.keyWindow || pictureCovers;
    pictureView = nil;
    pictureCovers = false;
    yieldPicture();
    [window orderOut:nil];
    window.contentView = nil; // which ends its display link
    if (hadKeys && NSApp.active) [view.window makeKeyAndOrderFront:nil];
    view.dirty = YES;
}

bool fc_set_fullscreen(bool on) {
    if (!view) { // script runs
        char name[8];
        fc_get_setting("pictureScreen", name, sizeof name);
        return on && name[0];
    }
    closePicture();
    if (!on) return false;
    NSScreen *home = view.window.screen ?: NSScreen.mainScreen;
    NSScreen *screen = chosenScreen() ?: home;
    PictureWindow *window = [[PictureWindow alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.releasedWhenClosed = NO;
    window.excludedFromWindowsMenu = YES;
    window.animationBehavior = NSWindowAnimationBehaviorNone;
    window.backgroundColor = NSColor.blackColor;
    // Also where the user made the program itself full screen.
    window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorFullScreenDisallowsTiling;
    window.title = view.window.title;
    EditorView *v = [[EditorView alloc] initWithFrame:NSMakeRect(0, 0, screen.frame.size.width, screen.frame.size.height)];
    pictureCovers = [screen isEqual:home];
    pictureView = v;
    window.contentView = v;
    [window makeFirstResponder:v];
    placePicture(screen);
    yieldPicture();
    if (pictureCovers) {
        [NSCursor setHiddenUntilMouseMoves:YES];
        [window makeKeyAndOrderFront:nil];
    } else [window orderFront:nil]; // the tools are in the other
    view.dirty = YES;
    return !pictureCovers;
}

@interface AppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation>
@end

@implementation AppDelegate
/// The screens the picture can have, by the names the system gives them.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    NSScreen *chosen = chosenScreen();
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:@"pictureScreen"];
    NSMenuItem *same = [menu addItemWithTitle:@"Same Screen as the Program" action:@selector(pictureScreen:) keyEquivalent:@""];
    same.representedObject = @"";
    same.state = !name.length;
    [menu addItem:NSMenuItem.separatorItem];
    for (NSScreen *s in NSScreen.screens) {
        NSMenuItem *item = [menu addItemWithTitle:s.localizedName action:@selector(pictureScreen:) keyEquivalent:@""];
        item.representedObject = s.localizedName;
        item.state = [s isEqual:chosen];
    }
    if (name.length && !chosen) [menu addItemWithTitle:[name stringByAppendingString:@" (not connected)"] action:nil keyEquivalent:@""].state = NSControlStateValueOn;
}
- (void)pictureScreen:(NSMenuItem *)item {
    if (pictureView) fc_app_command(FC_CMD_FULLSCREEN);
    [NSUserDefaults.standardUserDefaults setObject:item.representedObject forKey:@"pictureScreen"];
    fc_app_command(FC_CMD_FULLSCREEN);
}
/// One was connected, disconnected or changed.
- (void)applicationDidChangeScreenParameters:(NSNotification *)n {
    if (!pictureView) return;
    NSScreen *home = view.window.screen ?: NSScreen.mainScreen;
    NSScreen *on = pictureCovers ? home : chosenScreen();
    if (on && [on isEqual:home] == pictureCovers) return placePicture(on);
    closePicture();
    fc_app_left_fullscreen();
}
/// The program's window lies behind the picture, and can't have the keyboard there.
- (void)windowDidBecomeKey:(NSNotification *)n {
    if (n.object == view.window && pictureCovers) dispatch_async(dispatch_get_main_queue(), ^{
        if (pictureCovers && view.window.keyWindow) [pictureView.window makeKeyAndOrderFront:nil];
    });
}
- (void)windowWillClose:(NSNotification *)n {
    if (n.object != view.window) return;
    closePicture();
    fc_app_left_fullscreen();
}
- (void)applicationDidResignActive:(NSNotification *)n { yieldPicture(); }
- (void)command:(NSMenuItem *)item {
    if (![self isAvailable:(int)item.tag]) return;
    fc_app_command((int)item.tag);
    view.dirty = YES;
}
/// While the Settings window is in front, only what changes no picture and no file,
/// as a shortcut pressed there is hardly meant for the picture behind it.
- (BOOL)isAvailable:(int)command {
    if (!fc_settings_have_keys()) return YES;
    switch (command) {
    case FC_CMD_GRID: case FC_CMD_LOUPE: case FC_CMD_EDIT: case FC_CMD_PRINT_PAGE:
    case FC_CMD_FIT: case FC_CMD_ACTUAL: case FC_CMD_ZOOM_IN: case FC_CMD_ZOOM_OUT:
    case FC_CMD_SPLIT: case FC_CMD_PROOF: case FC_CMD_CLIPPING: case FC_CMD_ZONES:
    case FC_CMD_FULLSCREEN: case FC_CMD_BROWSER: case FC_CMD_RESET_PANELS:
    case FC_CMD_NEXT: case FC_CMD_PREVIOUS: case FC_CMD_INSPECT: case FC_CMD_KEYS:
        return YES;
    default:
        return NO;
    }
}
- (void)menuChoice:(NSMenuItem *)item {
    NSData *value = item.representedObject;
    fc_app_menu((int)item.tag, value.bytes);
    view.dirty = YES;
}
- (void)open:(id)sender { fc_show_open_dialog(); }
- (void)settings:(id)sender { fc_show_settings(); }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action != @selector(command:) || ([self isAvailable:(int)item.tag] && fc_app_command_enabled((int)item.tag)); }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (void)applicationDidBecomeActive:(NSNotification *)n {
    yieldPicture();
    fc_app_folder_changed();
    fc_monitor_use(); // another program may have let go of it
    fc_app_color_panel_use(); // likewise
}
// Not while there may be something typed in the other window.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (!fc_fields_open()) return NSTerminateNow;
    fc_attend_fields();
    return NSTerminateCancel;
}
- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!fc_fields_open()) return YES;
    fc_attend_fields();
    return NO;
}
- (void)applicationWillTerminate:(NSNotification *)n {
    fc_end_text(); // keeps what was typed
    fc_monitor_end();
    fc_app_quit();
}
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    if (!urls.firstObject.isFileURL) return;
    fc_app_open(urls.firstObject.fileSystemRepresentation);
    view.dirty = YES;
}
@end

void fc_run(const char *shaders) {
    @autoreleasepool {
        // main has already dealt with the command line; without this, AppKit
        // would open the same file a second time.
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"NSTreatUnknownArgumentsAsOpen" : @"NO"}];
        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        static AppDelegate *delegate;
        delegate = [AppDelegate new];
        NSApp.delegate = delegate;
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        if (!gpuInit(shaders)) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = @"Fotochema Monochrome needs a Metal-capable GPU";
            [alert runModal];
            return;
        }
        buildMenus();
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1440, 900)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        window.releasedWhenClosed = NO;
        window.title = @"Fotochema Monochrome";
        window.titlebarAppearsTransparent = YES;
        window.backgroundColor = [NSColor colorWithSRGBRed:0.11 green:0.11 blue:0.11 alpha:1];
        window.contentMinSize = NSMakeSize(900, 560);
        window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
        view = [[EditorView alloc] initWithFrame:window.contentLayoutRect];
        window.contentView = view;
        window.delegate = delegate;
        [window center];
        window.frameAutosaveName = @"editor";
        [window makeKeyAndOrderFront:nil];
        [window makeFirstResponder:view];
        // Which end of a pen it is gets told only when it comes near, to any window.
        [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskTabletProximity | NSEventMaskMouseMoved | NSEventMaskLeftMouseDown handler:^NSEvent *(NSEvent *e) {
            if (e.type == NSEventTypeTabletProximity || e.subtype == NSEventSubtypeTabletProximity) penErases = e.enteringProximity && e.pointingDeviceType == NSPointingDeviceTypeEraser;
            return e;
        }];
        [NSApp activate];
        // A file given on the command line may have finished loading before the
        // view existed to be told about it.
        fc_app_wake();
        fc_monitor_begin();
        view.dirty = YES;
        [NSApp run];
    }
}
