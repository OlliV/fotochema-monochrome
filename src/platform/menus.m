// The menu bar, and menus that the app shows at a place.
#import <AppKit/AppKit.h>
#import "assistant.h"
#import "menus.h"
#import "platform.h"
#import "view.h"

static NSMenu *submenu(NSMenu *menu, NSMutableDictionary<NSString *, NSMenu *> *known, NSString *key, const char *title) {
    NSMenu *found = known[key];
    if (found) return found;
    NSString *name = @(title) ?: @"?";
    NSMenuItem *holder = [menu addItemWithTitle:name action:nil keyEquivalent:@""];
    found = [[NSMenu alloc] initWithTitle:name];
    holder.submenu = found;
    known[key] = found;
    return found;
}

void fc_popup_menu(const FcMenuItem *items, size_t count, float x, float y) {
    if (!view || fc_assistant_is_acting()) {
        for (size_t i = 0; i < count; i++) {
            const FcMenuItem it = items[i];
            if (!it.title) { fprintf(stderr, "  --\n"); continue; }
            fprintf(stderr, "  %d %s%s%s%s%s\n", it.command, it.group ?: "", it.group ? " > " : "", it.title, it.checked ? " [checked]" : "", it.disabled ? " [disabled]" : "");
        }
        return;
    }
    NSMenu *menu = [NSMenu new];
    NSMutableDictionary<NSString *, NSMenu *> *known = [NSMutableDictionary new];
    for (size_t i = 0; i < count; i++) {
        const FcMenuItem it = items[i];
        if (!it.title) { [menu addItem:NSMenuItem.separatorItem]; continue; }
        NSMenu *target = menu;
        if (it.group) {
            NSString *key = [NSString stringWithFormat:@"%s", it.group];
            target = submenu(menu, known, key, it.group);
            if (it.subgroup) target = submenu(target, known, [key stringByAppendingFormat:@"\n%s", it.subgroup], it.subgroup);
        }
        NSMenuItem *item = [target addItemWithTitle:@(it.title) ?: @"?" action:@selector(menuChoice:) keyEquivalent:@""];
        item.target = NSApp.delegate;
        item.tag = it.command;
        item.state = it.checked;
        if (it.disabled) item.action = nil; // which AppKit shows as disabled
        if (it.value) item.representedObject = [NSData dataWithBytes:it.value length:strlen(it.value) + 1];
    }
    // Leave the current event handler before the menu takes over.
    dispatch_async(dispatch_get_main_queue(), ^{
        EditorView *in = eventView.window.visible ? eventView : view;
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(x, y) inView:in];
    });
}

static NSMenu *addMenu(NSMenu *bar, NSString *title) {
    NSMenuItem *holder = [bar addItemWithTitle:title action:nil keyEquivalent:@""];
    holder.submenu = [[NSMenu alloc] initWithTitle:title];
    return holder.submenu;
}

static void addCommand(NSMenu *menu, NSString *title, int command, NSString *key, NSEventModifierFlags mods) {
    NSMenuItem *item = [menu addItemWithTitle:title action:@selector(command:) keyEquivalent:key];
    item.keyEquivalentModifierMask = mods;
    item.tag = command;
}

void buildMenus(void) {
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift;
    NSMenu *bar = [NSMenu new];
    NSMenu *app = addMenu(bar, @"Fotochema Monochrome");
    [app addItemWithTitle:@"About Fotochema Monochrome" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Settings…" action:@selector(settings:) keyEquivalent:@","];
    [app addItem:NSMenuItem.separatorItem];
    NSApp.servicesMenu = addMenu(app, @"Services");
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Hide Fotochema Monochrome" action:@selector(hide:) keyEquivalent:@"h"];
    [app addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = cmd | NSEventModifierFlagOption;
    [app addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [app addItem:NSMenuItem.separatorItem];
    [app addItemWithTitle:@"Quit Fotochema Monochrome" action:@selector(terminate:) keyEquivalent:@"q"];

    NSMenu *file = addMenu(bar, @"File");
    [file addItemWithTitle:@"Open…" action:@selector(open:) keyEquivalent:@"o"];
    addCommand(file, @"Import from Lightroom Classic…", FC_CMD_LIGHTROOM, @"", 0);
    addCommand(file, @"Import from Capture One…", FC_CMD_CAPTURE_ONE, @"", 0);
    addCommand(file, @"Export…", FC_CMD_EXPORT, @"e", cmd);
    addCommand(file, @"Save Print as PDF…", FC_CMD_SAVE_PDF, @"", 0);
    addCommand(file, @"Print…", FC_CMD_PRINT, @"p", cmd);
    [file addItem:NSMenuItem.separatorItem];
    addCommand(file, @"Next Picture", FC_CMD_NEXT, @"", 0);
    addCommand(file, @"Previous Picture", FC_CMD_PREVIOUS, @"", 0);
    NSMenu *rate = addMenu(file, @"Rating");
    for (int i = 0; i <= 5; i++) {
        NSString *stars = i ? [@"" stringByPaddingToLength:i withString:@"★" startingAtIndex:0] : @"None";
        addCommand(rate, [stars stringByAppendingFormat:@"  (key %d)", i], FC_CMD_RATE_0 + i, @"", 0);
    }
    [file addItem:NSMenuItem.separatorItem];
    addCommand(file, @"Reject or Keep  (key X)", FC_CMD_REJECT, @"", 0);
    addCommand(file, @"Delete Rejected Pictures…", FC_CMD_TRASH_REJECTED, @"", 0);
    [file addItem:NSMenuItem.separatorItem];
    addCommand(file, @"Delete Saved Edits…", FC_CMD_TRASH_EDITS, @"", 0);
    addCommand(file, @"Move to Trash…", FC_CMD_TRASH, [NSString stringWithFormat:@"%C", (unichar)NSBackspaceCharacter], cmd);
    [file addItem:NSMenuItem.separatorItem];
    [file addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *edit = addMenu(bar, @"Edit");
    addCommand(edit, @"Undo", FC_CMD_UNDO, @"z", cmd);
    addCommand(edit, @"Redo", FC_CMD_REDO, @"z", cmd | shift);
    [edit addItem:NSMenuItem.separatorItem];
    addCommand(edit, @"Copy Settings…", FC_CMD_COPY, @"c", cmd);
    addCommand(edit, @"Paste Settings", FC_CMD_PASTE, @"v", cmd);
    addCommand(edit, @"Copy Preview", FC_CMD_COPY_PICTURE, @"", 0);
    [edit addItem:NSMenuItem.separatorItem];
    addCommand(edit, @"Select All", FC_CMD_SELECT_ALL, @"a", cmd);
    addCommand(edit, @"Search Library…", FC_CMD_SEARCH, @"f", cmd | NSEventModifierFlagOption);

    NSMenu *image = addMenu(bar, @"Image");
    addCommand(image, @"New Version", FC_CMD_VERSION_NEW, @"'", cmd);
    addCommand(image, @"Delete Version…", FC_CMD_VERSION_DELETE, @"", 0);
    addCommand(image, @"Edit Metadata…", FC_CMD_INFO, @"i", cmd | shift);
    addCommand(image, @"Show RAW Metadata", FC_CMD_INSPECT, @"i", cmd | NSEventModifierFlagOption);
    addCommand(image, @"Measure as One Roll…", FC_CMD_ROLL, @"", 0);
    addCommand(image, @"Stitch Pictures…", FC_CMD_STITCH, @"", 0);
    addCommand(image, @"Focus Stack Pictures", FC_CMD_STACK, @"", 0);
    addCommand(image, @"Judge Exposure and Development…", FC_CMD_DEVELOPMENT, @"", 0);
    addCommand(image, @"Find Distortion of Taking Lens", FC_CMD_BEND, @"", 0);
    addCommand(image, @"Save Preset…", FC_CMD_PRESET_SAVE, @"n", cmd | shift);
    addCommand(image, @"Save as Default…", FC_CMD_DEFAULT_SAVE, @"", 0);
    addCommand(image, @"Reset Default to Factory Settings…", FC_CMD_DEFAULT_RESET, @"", 0);
    [image addItem:NSMenuItem.separatorItem];
    addCommand(image, @"Invert Negative", FC_CMD_INVERT, @"i", cmd);
    addCommand(image, @"Auto Levels", FC_CMD_AUTO, @"u", cmd);
    addCommand(image, @"Reset Grade", FC_CMD_RESET_GRADE, @"r", cmd | shift);
    [image addItem:NSMenuItem.separatorItem];
    addCommand(image, @"Heal Dust and Scratches  (key H)", FC_CMD_HEAL, @"", 0);
    addCommand(image, @"New Gradient Mask  (key M)", FC_CMD_MASK_LINEAR, @"", 0);
    addCommand(image, @"New Radial Mask  (Shift M)", FC_CMD_MASK_RADIAL, @"", 0);
    addCommand(image, @"New Brush Mask  (key K)", FC_CMD_MASK_BRUSH, @"", 0);
    addCommand(image, @"Show or Hide Mask in Red  (key O)", FC_CMD_MASK_OVERLAY, @"", 0);
    [image addItem:NSMenuItem.separatorItem];
    addCommand(image, @"Crop", FC_CMD_CROP, @"k", cmd);
    addCommand(image, @"Flip Horizontal", FC_CMD_FLIP_H, @"h", cmd | shift);
    addCommand(image, @"Flip Vertical", FC_CMD_FLIP_V, @"v", cmd | shift);
    addCommand(image, @"Rotate Clockwise", FC_CMD_ROTATE_CW, @"]", cmd);
    addCommand(image, @"Rotate Counterclockwise", FC_CMD_ROTATE_CCW, @"[", cmd);

    NSMenu *viewMenu = addMenu(bar, @"View");
    addCommand(viewMenu, @"Grid  (key G)", FC_CMD_GRID, @"", 0);
    addCommand(viewMenu, @"Loupe  (key E)", FC_CMD_LOUPE, @"", 0);
    addCommand(viewMenu, @"Edit  (key D)", FC_CMD_EDIT, @"", 0);
    addCommand(viewMenu, @"Print", FC_CMD_PRINT_PAGE, @"", 0);
    [viewMenu addItem:NSMenuItem.separatorItem];
    addCommand(viewMenu, @"Zoom to Fit", FC_CMD_FIT, @"0", cmd);
    addCommand(viewMenu, @"Actual Pixels", FC_CMD_ACTUAL, @"1", cmd);
    addCommand(viewMenu, @"Zoom In", FC_CMD_ZOOM_IN, @"=", cmd);
    addCommand(viewMenu, @"Zoom Out", FC_CMD_ZOOM_OUT, @"-", cmd);
    [viewMenu addItem:NSMenuItem.separatorItem];
    addCommand(viewMenu, @"Before and After  (key Y)", FC_CMD_SPLIT, @"", 0);
    addCommand(viewMenu, @"Proof for Paper  (key P)", FC_CMD_PROOF, @"", 0);
    addCommand(viewMenu, @"Show Clipping  (key J)", FC_CMD_CLIPPING, @"", 0);
    addCommand(viewMenu, @"Show Zones  (key Shift J)", FC_CMD_ZONES, @"", 0);
    addCommand(viewMenu, @"Enable HDR  (key Shift P)", FC_CMD_HDR, @"", 0);
    addCommand(viewMenu, @"Picture in Full Screen", FC_CMD_FULLSCREEN, @"f", cmd);
    addMenu(viewMenu, @"Full Screen Picture On").delegate = (id<NSMenuDelegate>)NSApp.delegate;
    addCommand(viewMenu, @"File Browser", FC_CMD_BROWSER, @"b", cmd);
    addCommand(viewMenu, @"Reset Panel Layout", FC_CMD_RESET_PANELS, @"", 0);

    NSMenu *window = addMenu(bar, @"Window");
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    NSApp.windowsMenu = window;
    NSMenu *help = addMenu(bar, @"Help");
    // Opens the help book named in Info.plist, made from docs/guide.md.
    [help addItemWithTitle:@"Fotochema Monochrome Help" action:@selector(showHelp:) keyEquivalent:@"?"];
    addCommand(help, @"Keyboard Shortcuts  (key ?)", FC_CMD_KEYS, @"", 0);
    NSApp.helpMenu = help;
    NSApp.mainMenu = bar;
}
