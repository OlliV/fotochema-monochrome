// The Settings window: what applies to the whole app rather than to a picture.
// One tab per subject; a new subject is a new page in `pages`, and a new choice
// within one is a row in its grid.
#import <AppKit/AppKit.h>
#import "assistant.h"
#import "platform.h"

// In macos.m: the export options as the export dialogs start with them.
NSView *fc_export_defaults_view(void);
void fc_export_defaults_reload(void);
void fc_export_defaults_keep(void);

static const CGFloat kPageWidth = 520;

@interface SettingsController : NSTabViewController <NSWindowDelegate>
@property(nonatomic) NSWindow *window;
@property(nonatomic) NSTextField *lensFolder;
@property(nonatomic) NSButton *lensStop;
@property(nonatomic) NSPopUpButton *roll, *film, *stripSteps, *stripStop;
@property(nonatomic) NSButton *assistant, *addClaude, *setupCopier;
@property(nonatomic) NSTextField *assistantState;
@end

static SettingsController *settings;

static NSTextField *heading(NSString *text) {
    NSTextField *label = [NSTextField labelWithString:text];
    label.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
    return label;
}

static NSTextField *note(NSString *text) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    label.textColor = NSColor.secondaryLabelColor;
    label.preferredMaxLayoutWidth = 320;
    return label;
}

// Rows of a label and a control, under headings that span both columns.
static NSGridView *grid(NSArray<NSArray<NSView *> *> *rows) {
    NSGridView *g = [NSGridView gridViewWithNumberOfColumns:2 rows:0];
    g.rowSpacing = 8;
    g.columnSpacing = 8;
    for (NSArray<NSView *> *views in rows) {
        NSGridRow *row = [g addRowWithViews:views];
        row.rowAlignment = NSGridRowAlignmentFirstBaseline;
        if (views.count == 1) { // a heading
            [row mergeCellsInRange:NSMakeRange(0, 2)];
            [row cellAtIndex:0].xPlacement = NSGridCellPlacementLeading;
            if (g.numberOfRows > 1) row.topPadding = 12;
        }
    }
    [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    return g;
}

static NSViewController *page(NSString *title, NSView *inside) {
    NSView *box = [NSView new];
    inside.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:inside];
    [NSLayoutConstraint activateConstraints:@[
        [inside.topAnchor constraintEqualToAnchor:box.topAnchor constant:18],
        [inside.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-18],
        [inside.centerXAnchor constraintEqualToAnchor:box.centerXAnchor],
        [box.widthAnchor constraintEqualToConstant:kPageWidth],
    ]];
    NSViewController *controller = [NSViewController new];
    controller.view = box;
    controller.title = title;
    controller.preferredContentSize = box.fittingSize;
    return controller;
}

@implementation SettingsController

- (instancetype)init {
    self = [super init];
    self.tabStyle = NSTabViewControllerTabStyleToolbar;
    self.canPropagateSelectedChildViewControllerTitle = YES;

    _lensFolder = [NSTextField labelWithString:@""];
    _lensFolder.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_lensFolder.widthAnchor constraintEqualToConstant:320].active = YES;
    NSButton *choose = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(chooseLensFolder:)];
    _lensStop = [NSButton buttonWithTitle:@"Stop Using" target:self action:@selector(stopLensFolder:)];
    NSStackView *lensButtons = [NSStackView stackViewWithViews:@[ choose, _lensStop ]];

    _roll = [NSPopUpButton new];
    [_roll addItemsWithTitles:@[ @"Ask each time", @"Film base and range", @"Film base only" ]];
    _roll.target = self;
    _roll.action = @selector(chooseRoll:);

    // As in src/preferences.zig.
    _film = [NSPopUpButton new];
    [_film addItemsWithTitles:@[ @"Either way", @"Along the long side of the scan", @"Along the short side of the scan" ]];
    _film.target = self;
    _film.action = @selector(chooseFilm:);

    _stripSteps = [NSPopUpButton new];
    [_stripSteps addItemsWithTitles:@[ @"5 steps", @"7 steps", @"9 steps" ]];
    _stripStop = [NSPopUpButton new];
    [_stripStop addItemsWithTitles:@[ @"⅓ stop apart", @"½ stop apart", @"1 stop apart" ]];
    for (NSPopUpButton *p in @[ _stripSteps, _stripStop ]) {
        p.target = self;
        p.action = @selector(chooseStrip:);
    }
    NSStackView *strip = [NSStackView stackViewWithViews:@[ _stripSteps, _stripStop ]];

    NSTextField *(^name)(NSString *) = ^(NSString *s) { return [NSTextField labelWithString:s]; };
    NSView *empty = NSGridCell.emptyContentView;
    NSViewController *general = page(@"General", grid(@[
        @[ heading(@"Lens Profiles") ],
        @[ name(@"Extra folder:"), _lensFolder ],
        @[ empty, lensButtons ],
        @[ empty, note(@"Profiles in this folder, and in the folders inside it, are offered besides those Adobe’s software installs.") ],
        @[ heading(@"Roll") ],
        @[ name(@"When measuring a roll:"), _roll ],
        @[ empty, note(@"Frames measured as one roll always share the film base. They can share the range as well, that of a typical frame, so that they print alike.") ],
        @[ heading(@"Film Holder") ],
        @[ name(@"Film runs:"), _film ],
        @[ empty, note(@"Scratches from the camera and the tank run along the film. Once this is set, Find looks for long ones only that way, so that rails and other lines across it aren’t taken for scratches.") ],
        @[ heading(@"Test Strip") ],
        @[ name(@"Starts with:"), strip ],
        @[ empty, note(@"Its own buttons, in Grade, change it until the app quits.") ],
    ]));
    NSStackView *export = [NSStackView stackViewWithViews:@[
        note(@"What the export window starts with. Each export also keeps what it used, for the next one."),
        fc_export_defaults_view(),
    ]];
    export.orientation = NSUserInterfaceLayoutOrientationVertical;
    export.alignment = NSLayoutAttributeCenterX;
    fc_export_defaults_keep();
    NSViewController *exporting = page(@"Export", export);

    _assistant = [NSButton checkboxWithTitle:@"Let assistants use the app" target:self action:@selector(letAssistants:)];
    _assistantState = note(@"");
    _addClaude = [NSButton buttonWithTitle:@"Add to Claude…" target:self action:@selector(addToClaude:)];
    _setupCopier = [NSButton buttonWithTitle:@"Copy Setup" target:self action:@selector(copyAssistantSetup:)];
    NSViewController *assistant = page(@"Assistant", grid(@[
        @[ heading(@"Assistants") ],
        @[ empty, _assistant ],
        @[ empty, _assistantState ],
        @[ empty, note(@"An assistant such as Claude can then edit with you in the window you have open. You see all it does, can take over at any time, and undo it with ⌘Z. It leaves edits you made as they are and starts a new version for its own. Only you can confirm deleting something.") ],
        @[ empty, note(@"Pictures it looks at are sent to the company that runs the assistant. Only apps you use on this Mac can connect.") ],
        @[ heading(@"Set Up") ],
        @[ name(@"Claude:"), _addClaude ],
        @[ empty, note(fc_assistant_has_claude() ? @"Opens the Claude app, which asks whether to install the extension. That is all there is to do." : @"Needs the Claude app, from claude.ai/download.") ],
        @[ name(@"Other apps:"), _setupCopier ],
        @[ empty, note(@"For assistants that take MCP servers: paste it where their settings ask for one.") ],
    ]));
    _addClaude.enabled = fc_assistant_has_claude();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:FCAssistantChanged object:nil];

    for (NSArray *p in @[ @[ general, @"gearshape" ], @[ exporting, @"square.and.arrow.up" ], @[ assistant, @"sparkles" ] ]) {
        NSTabViewItem *item = [NSTabViewItem tabViewItemWithViewController:p[0]];
        item.image = [NSImage imageWithSystemSymbolName:p[1] accessibilityDescription:item.label];
        [self addTabViewItem:item];
    }

    _window = [NSWindow windowWithContentViewController:self];
    _window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
    _window.toolbarStyle = NSWindowToolbarStylePreference;
    _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _window.releasedWhenClosed = NO;
    _window.delegate = self;
    _window.frameAutosaveName = @"settings";
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:NSUserDefaultsDidChangeNotification object:nil];
    [self refresh];
    return self;
}

// The folder can also be changed from the lens tool.
- (void)refresh {
    char path[4096];
    fc_get_lens_folder(path, sizeof path);
    NSString *folder = [NSFileManager.defaultManager stringWithFileSystemRepresentation:path length:strlen(path)];
    _lensFolder.stringValue = folder.length ? folder.stringByAbbreviatingWithTildeInPath : @"None";
    _lensFolder.textColor = folder.length ? NSColor.labelColor : NSColor.secondaryLabelColor;
    _lensFolder.toolTip = folder.length ? folder : nil;
    _lensStop.enabled = folder.length > 0;
    char roll[16];
    fc_get_setting("roll", roll, sizeof roll);
    const NSInteger at = [@[ @"ask", @"both", @"base" ] indexOfObject:@(roll)];
    [_roll selectItemAtIndex:at == NSNotFound ? 0 : at];
    char film[16];
    fc_get_setting("film", film, sizeof film);
    const NSInteger runs = [@[ @"either", @"long", @"short" ] indexOfObject:@(film)];
    [_film selectItemAtIndex:runs == NSNotFound ? 0 : runs];
    char lets[8];
    fc_get_setting("assistant", lets, sizeof lets);
    _assistant.state = lets[0] == '1';
    NSDate *used = fc_assistant_last_used();
    _assistantState.stringValue = lets[0] != '1' ? @"Off. Nothing can connect." : !used ? @"On. None has used it since the app was opened." :
        [@"On. Last used at " stringByAppendingFormat:@"%@.", [NSDateFormatter localizedStringFromDate:used dateStyle:NSDateFormatterNoStyle timeStyle:NSDateFormatterShortStyle]];
    char strip[16];
    fc_get_setting("strip", strip, sizeof strip);
    NSArray<NSString *> *parts = [@(strip) componentsSeparatedByString:@","];
    const NSInteger steps = [@[ @"5", @"7", @"9" ] indexOfObject:parts[0]];
    const NSInteger stop = parts.count > 1 ? [@[ @"1/3", @"1/2", @"1" ] indexOfObject:parts[1]] : NSNotFound;
    [_stripSteps selectItemAtIndex:steps == NSNotFound ? 1 : steps];
    [_stripStop selectItemAtIndex:stop == NSNotFound ? 1 : stop];
}

- (void)chooseLensFolder:(id)sender {
    char path[4096];
    fc_get_lens_folder(path, sizeof path);
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.message = @"Choose a folder with lens profiles (.lcp). Folders inside it are included.";
    panel.prompt = @"Use Folder";
    if (path[0]) panel.directoryURL = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        fc_app_menu(FC_CMD_LENS_FOLDER, panel.URL.fileSystemRepresentation);
        fc_request_redraw();
        [self refresh];
    }];
}

- (void)stopLensFolder:(id)sender {
    fc_app_menu(FC_CMD_LENS_NO_FOLDER, NULL);
    fc_request_redraw();
    [self refresh];
}

- (void)chooseRoll:(NSPopUpButton *)sender {
    fc_set_setting("roll", (const char *[]){"ask", "both", "base"}[MIN(MAX(sender.indexOfSelectedItem, 0), 2)]);
}

- (void)chooseFilm:(NSPopUpButton *)sender {
    fc_set_setting("film", (const char *[]){"either", "long", "short"}[MIN(MAX(sender.indexOfSelectedItem, 0), 2)]);
}

- (void)turnAssistants:(bool)on {
    fc_set_setting("assistant", on ? "1" : "0");
    fc_app_preferences_changed();
    [self refresh];
}

- (void)letAssistants:(NSButton *)sender { [self turnAssistants:sender.state == NSControlStateValueOn]; }

// Setting one up is of no use while they are kept out.
- (void)addToClaude:(id)sender {
    [self turnAssistants:true];
    fc_assistant_add_to_claude(_window);
}

- (void)copyAssistantSetup:(id)sender {
    [self turnAssistants:true];
    fc_copy_text(fc_assistant_setup().UTF8String);
    _setupCopier.title = @"Copied";
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ self.setupCopier.title = @"Copy Setup"; });
}

- (void)chooseStrip:(id)sender {
    NSString *value = [NSString stringWithFormat:@"%@,%@", @[ @"5", @"7", @"9" ][MAX(_stripSteps.indexOfSelectedItem, 0)],
                                                 @[ @"1/3", @"1/2", @"1" ][MAX(_stripStop.indexOfSelectedItem, 0)]];
    fc_set_setting("strip", value.UTF8String);
    fc_app_preferences_changed();
    fc_request_redraw();
}

// An export may have changed what the export dialogs start with.
- (void)windowDidBecomeKey:(NSNotification *)n {
    fc_export_defaults_reload();
    [self refresh];
}

- (void)windowWillClose:(NSNotification *)n { [_window makeFirstResponder:nil]; } // keeps what was typed

@end

static SettingsController *make(void) {
    if (!settings) settings = [SettingsController new];
    return settings;
}

void fc_show_settings(void) { [make().window makeKeyAndOrderFront:nil]; }

bool fc_headless_settings(const char *path, const char *tab) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        SettingsController *s = make();
        NSInteger at = 0;
        for (NSInteger i = 0; i < (NSInteger)s.tabViewItems.count; i++) {
            if ([s.tabViewItems[i].label caseInsensitiveCompare:@(tab)] == NSOrderedSame) at = i;
        }
        s.selectedTabViewItemIndex = at;
        NSView *content = s.tabViewItems[at].viewController.view;
        [content setFrameSize:content.fittingSize];
        [content layoutSubtreeIfNeeded];
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [s.window.appearance performAsCurrentDrawingAppearance:^{
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}
