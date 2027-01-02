// The Settings window: what applies to the whole app rather than to a picture.
// One tab per subject; a new subject is a new page in `pages`, and a new choice
// within one is a row in its grid.
#import <AppKit/AppKit.h>
#import "assistant.h"
#import "monitoring.h"
#import "network.h"
#import "platform.h"
#import "text_keys.h"

// In export_dialog.m: the export options as the export dialogs start with them.
NSView *fc_export_defaults_view(void);
void fc_export_defaults_reload(void);
void fc_export_defaults_keep(void);

static const CGFloat kPageWidth = 520;

@interface SettingsController : NSTabViewController <NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic) NSWindow *window;
// Of each kind of path, FC_PATHS_.
@property(nonatomic) NSMutableArray<NSTableView *> *pathTables;
@property(nonatomic) NSMutableArray<NSButton *> *pathRemove;
@property(nonatomic) NSMutableArray<NSArray<NSDictionary *> *> *paths;
@property(nonatomic) NSPopUpButton *roll, *film, *screenColors, *measureColors, *stripSteps, *stripStop;
@property(nonatomic) NSButton *assistant, *addClaude, *setupCopier;
@property(nonatomic) NSTextField *assistantState;
@property(nonatomic) NSButton *monitor;
@property(nonatomic) NSPopUpButton *monitorDevice, *monitorSize, *monitorRate, *monitorSignal, *monitorRange, *monitorGamma, *monitorPeak;
@property(nonatomic) NSTextField *monitorState, *monitorRangeNote;
// Of each model, by its place in weights.m.
@property(nonatomic) NSMutableArray<NSTextField *> *modelState;
@property(nonatomic) NSMutableArray<NSProgressIndicator *> *modelProgress;
@property(nonatomic) NSMutableArray<NSButton *> *modelButton;
@property(nonatomic) NSMutableArray<NSDictionary<NSString *, NSView *> *> *modelCells; // by column
// Which model is in each row.
@property(nonatomic) NSMutableArray<NSNumber *> *modelRows;
@property(nonatomic) NSTableView *modelTable;
@property(nonatomic) NSTextField *modelProblem;
@property(nonatomic) NSViewController *modelPage;
@property(nonatomic) NSButton *colorPanel, *colorPanelReverse;
@property(nonatomic) NSSlider *colorPanelLight;
@property(nonatomic) NSTextField *colorPanelState, *colorPanelPercent, *colorPanelBattery;
@property(nonatomic) NSImageView *colorPanelBatteryIcon;
@end

extern NSNotificationName const FCModelChanged; // in model.m
static NSNotificationName const ColorPanelChanged = @"FCColorPanelChanged";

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

static NSButton *icon(NSString *symbol, id target, SEL action) {
    NSButton *b = [NSButton buttonWithImage:[NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil] target:target action:action];
    b.bordered = NO;
    [b.widthAnchor constraintEqualToConstant:22].active = YES;
    [b.heightAnchor constraintEqualToConstant:20].active = YES;
    return b;
}

// What each use of a model is called, and how the app goes about it, for its details.
static const struct {
    const char *title, *how;
} modelUses[FC_MODEL_USES] = {
    [FC_MODEL_NOISE] = {"Noise Reduction", "For AI under Noise reduction, in digital color from RAW files. It looks at the RAW data, before colors are worked out, and tells the noise from the picture. Luminance and Color then say how much of that noise is taken away.\n\nEach edit keeps the model it was made with, and asks for it if it isn’t here. New ones get the newest."},
    [FC_MODEL_HEAL] = {"Heal", "For AI under Heal, in digital color. It sees what is around the place you paint over and makes up what could be there. The app then matches the light, the color, and the grain to the surroundings.\n\nEach repair keeps the model it was made with, and asks for it if it isn’t here. New ones get the newest."},
    [FC_MODEL_SKY] = {"Smart Looks", "For Smart looks, in any picture. It only finds where the sky is; the looks themselves are made without AI.\n\nAn edit keeps what was found, and doesn’t need the model after that."},
    [FC_MODEL_PARTS] = {"Smart Looks", "For Smart looks, in any picture. Defined hair and Darker beard need it. Smooth skin, Brighter eyes, and Darker eyebrows work without it, but with it they follow the face more closely and keep clear of glasses. It only finds things; the looks themselves are made without AI.\n\nAn edit keeps what was found, and doesn’t need the model after that."},
};

// The models of Apple are one more row after ours. They are part of macOS, so there is nothing to
// download or to remove, and their version is that of macOS.
enum { kVision = FC_MODELS };
static const char *const kVisionId = "apple-vision";
static NSString *const kVisionPage = @"https://developer.apple.com/documentation/vision";

static NSString *macos(void) {
    const NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *s = [NSString stringWithFormat:@"macOS %ld.%ld", (long)v.majorVersion, (long)v.minorVersion];
    return v.patchVersion ? [s stringByAppendingFormat:@".%ld", (long)v.patchVersion] : s;
}

// The details of a model, as a sheet. Return and Esc close it.
@interface ModelDetails : NSViewController
@end

@implementation ModelDetails
- (BOOL)acceptsFirstResponder { return YES; }

// Nothing in it takes keys, so they would go nowhere.
- (void)viewDidAppear {
    [super viewDidAppear];
    [self.view.window makeFirstResponder:self];
}

- (void)keyDown:(NSEvent *)event {
    NSString *key = event.charactersIgnoringModifiers;
    if ([key isEqualToString:@"\r"] || [key isEqualToString:@"\x1b"]) [self dismissController:nil];
    else [super keyDown:event];
}
@end

static NSArray<NSNumber *> *monitorPeaks(void) { return @[ @400, @600, @1000, @2000, @4000 ]; }

@implementation SettingsController

- (instancetype)init {
    self = [super init];
    self.tabStyle = NSTabViewControllerTabStyleToolbar;
    self.canPropagateSelectedChildViewControllerTitle = YES;

    _roll = [NSPopUpButton new];
    [_roll addItemsWithTitles:@[ @"Ask each time", @"Film base and range", @"Film base only" ]];
    _roll.target = self;
    _roll.action = @selector(chooseRoll:);

    // As in src/app/preferences.zig.
    _film = [NSPopUpButton new];
    [_film addItemsWithTitles:@[ @"Either way", @"Along the long side of the scan", @"Along the short side of the scan" ]];
    _film.target = self;
    _film.action = @selector(chooseFilm:);

    _screenColors = [NSPopUpButton new];
    [_screenColors addItemsWithTitles:@[ @"sRGB", @"Display P3" ]];
    _screenColors.target = self;
    _screenColors.action = @selector(chooseScreenColors:);

    // As in src/app/preferences.zig.
    _measureColors = [NSPopUpButton new];
    [_measureColors addItemsWithTitles:@[ @"Export", @"Generic", @"Monitoring (UltraStudio)" ]];
    _measureColors.target = self;
    _measureColors.action = @selector(chooseMeasureColors:);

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
        @[ heading(@"Roll") ],
        @[ name(@"When measuring a roll:"), _roll ],
        @[ empty, note(@"Frames measured as one roll always share the film base, and in color the balance. They can share the range as well, that of a typical frame, so that they print alike.") ],
        @[ heading(@"Film Holder") ],
        @[ name(@"Film runs:"), _film ],
        @[ empty, note(@"Scratches from the camera and the tank run along the film. Once this is set, Find looks for long ones only that way, so that rails and other lines across it aren’t taken for scratches.") ],
        @[ heading(@"Screen") ],
        @[ name(@"Color pictures in:"), _screenColors ],
        @[ empty, note(@"Display P3 has stronger reds, oranges and greens, on screens that can show them. Exports have a choice of their own, under Color space.") ],
        @[ name(@"Scopes and clipping for:"), _measureColors ],
        @[ empty, note(@"The colors they go by for pictures in color. Export is what the export window last had under Color space, Generic what is chosen above for the screen, and Monitoring what the video monitor gets.") ],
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

    _monitor = [NSButton checkboxWithTitle:@"Show the picture on an UltraStudio" target:self action:@selector(turnMonitor:)];
    _monitorState = note(@"");
    NSPopUpButton *(^popup)(void) = ^{
        NSPopUpButton *p = [NSPopUpButton new];
        p.target = self;
        p.action = @selector(chooseMonitor:);
        return p;
    };
    // The titles of the first three come from the device.
    _monitorDevice = popup();
    _monitorSize = popup();
    _monitorRate = popup();
    _monitorSignal = popup();
    [_monitorSignal addItemsWithTitles:@[ @"10-bit YCbCr 4:2:2", @"10-bit RGB 4:4:4" ]];
    _monitorRange = popup();
    [_monitorRange addItemsWithTitles:@[ @"Standard, Rec. 709", @"HDR, PQ in Rec. 2020" ]];
    _monitorRange.autoenablesItems = NO;
    _monitorRangeNote = note(@"");
    _monitorGamma = popup();
    [_monitorGamma addItemsWithTitles:@[ @"2.4 (BT.1886)", @"2.2", @"sRGB" ]];
    _monitorPeak = popup();
    for (NSNumber *nits in monitorPeaks()) [_monitorPeak addItemWithTitle:[NSString stringWithFormat:@"%@ nits", nits]];
    NSViewController *monitoring = page(@"Monitoring", grid(@[
        @[ heading(@"Blackmagic UltraStudio") ],
        @[ empty, _monitor ],
        @[ empty, _monitorState ],
        @[ empty, note(@"The whole picture, without the window around it, on a monitor connected to an UltraStudio or DeckLink device. No other program can use the device meanwhile.") ],
        @[ name(@"Device:"), _monitorDevice ],
        @[ heading(@"Video Format") ],
        @[ name(@"Resolution:"), _monitorSize ],
        @[ name(@"Frame rate:"), _monitorRate ],
        @[ name(@"Signal:"), _monitorSignal ],
        @[ heading(@"Tones") ],
        @[ name(@"Range:"), _monitorRange ],
        @[ empty, _monitorRangeNote ],
        @[ name(@"Monitor gamma:"), _monitorGamma ],
        @[ name(@"Peak brightness:"), _monitorPeak ],
        @[ empty, note(@"Set these to what the monitor is set to, or the tones come out too light or too dark.") ],
    ]));
    fc_monitor_look();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:FCMonitorChanged object:nil];

    _colorPanel = [NSButton checkboxWithTitle:@"Use the panel" target:self action:@selector(turnColorPanel:)];
    _colorPanelState = note(@"");
    const FcColorPanel light = fc_app_color_panel();
    _colorPanelLight = [NSSlider sliderWithValue:light.light minValue:light.least maxValue:light.most target:self action:@selector(dimColorPanel:)];
    _colorPanelLight.accessibilityLabel = @"Key lights";
    [_colorPanelLight.widthAnchor constraintEqualToConstant:220].active = YES;
    _colorPanelPercent = [NSTextField labelWithString:@""];
    _colorPanelPercent.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
    [_colorPanelPercent.widthAnchor constraintEqualToConstant:44].active = YES;
    _colorPanelBatteryIcon = [NSImageView new];
    _colorPanelBattery = [NSTextField labelWithString:@""];
    _colorPanelReverse = [NSButton checkboxWithTitle:@"Reverse them when adjusting masks" target:self action:@selector(reverseColorPanel:)];
    NSViewController *panels = page(@"Panels", grid(@[
        @[ heading(@"DaVinci Resolve Micro Color Panel") ],
        @[ empty, _colorPanel ],
        @[ empty, _colorPanelState ],
        @[ empty, note(@"Connect it with a USB cable, or press the Bluetooth button on its back and pick Micro Color Panel in the Bluetooth settings of macOS. It is found by itself either way.") ],
        @[ name(@"Battery:"), [NSStackView stackViewWithViews:@[ _colorPanelBatteryIcon, _colorPanelBattery ]] ],
        @[ name(@"Key lights:"), [NSStackView stackViewWithViews:@[ _colorPanelLight, _colorPanelPercent ]] ],
        @[ name(@"Trackballs:"), _colorPanelReverse ],
        @[ empty, note(@"Usually a mask follows your hand: roll to the right and it goes to the right.") ],
    ]));
    fc_app_color_panel_look();
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshColorPanel) name:ColorPanelChanged object:nil];

    _modelState = [NSMutableArray new];
    _modelProgress = [NSMutableArray new];
    _modelButton = [NSMutableArray new];
    int newest[FC_MODEL_USES] = {0}, versions[FC_MODEL_USES] = {0};
    for (int i = 0; i < FC_MODELS; i++) {
        newest[fc_model(i)->use] = i;
        versions[fc_model(i)->use]++;
    }
    _modelCells = [NSMutableArray new];
    for (int i = 0; i < FC_MODELS; i++) {
        const FcModel *m = fc_model(i);
        NSString *called = @(m->name);
        NSTextField *title = [NSTextField labelWithString:@(m->kind)];
        NSTextField *use = [NSTextField labelWithString:@(modelUses[m->use].title)];
        NSTextField *version = [NSTextField labelWithString:[@(m->version) stringByAppendingString:versions[m->use] > 1 && i == newest[m->use] ? @" (newest)" : @""]];
        NSTextField *size = [NSTextField labelWithString:[NSByteCountFormatter stringFromByteCount:m->size countStyle:NSByteCountFormatterCountStyleFile]];
        NSProgressIndicator *progress = [NSProgressIndicator new];
        progress.indeterminate = NO;
        progress.minValue = 0;
        progress.maxValue = 1;
        progress.controlSize = NSControlSizeSmall;
        progress.accessibilityLabel = [@"Download of " stringByAppendingString:called];
        [progress.widthAnchor constraintEqualToConstant:34].active = YES;
        NSTextField *state = [NSTextField labelWithString:@""];
        for (NSTextField *t in @[ title, version, use, size, state ]) t.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        size.textColor = state.textColor = NSColor.secondaryLabelColor;
        NSStackView *how = [NSStackView stackViewWithViews:@[ state, progress ]];
        how.spacing = 4;
        NSButton *button = icon(@"arrow.down.to.line", self, @selector(pressModel:));
        NSButton *details = icon(@"info.circle", self, @selector(showModel:));
        details.toolTip = details.accessibilityLabel = [@"Details of " stringByAppendingString:called];
        button.tag = details.tag = i;
        [_modelState addObject:state];
        [_modelProgress addObject:progress];
        [_modelButton addObject:button];
        [_modelCells addObject:@{ @"model": title, @"version": version, @"use": use, @"size": size, @"status": how, @"do": button, @"details": details }];
    }
    // By what they are for, the newest first. All else there is to say is in the details.
    _modelRows = [NSMutableArray new];
    for (int use = 0; use < FC_MODEL_USES; use++)
        for (int i = FC_MODELS - 1; i >= 0; i--)
            if (fc_model(i)->use == use) [_modelRows addObject:@(i)];
    NSMutableDictionary<NSString *, NSView *> *vision = [NSMutableDictionary new];
    for (NSArray<NSString *> *t in @[ @[ @"model", @"Apple Vision" ], @[ @"version", macos() ], @[ @"use", @(modelUses[FC_MODEL_SKY].title) ], @[ @"size", @"–" ], @[ @"status", @"In macOS" ] ]) {
        NSTextField *label = [NSTextField labelWithString:t[1]];
        label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        if ([t[0] isEqualToString:@"size"] || [t[0] isEqualToString:@"status"]) label.textColor = NSColor.secondaryLabelColor;
        vision[t[0]] = label;
    }
    NSButton *visionDetails = icon(@"info.circle", self, @selector(showModel:));
    visionDetails.toolTip = visionDetails.accessibilityLabel = @"Details of Apple Vision";
    visionDetails.tag = kVision;
    vision[@"details"] = visionDetails;
    [_modelCells addObject:vision];
    [_modelRows addObject:@(kVision)];
    _modelTable = [NSTableView new];
    for (NSArray *column in @[ @[ @"model", @"Model", @72 ], @[ @"version", @"Version", @80 ], @[ @"use", @"Used For", @98 ], @[ @"size", @"Size", @56 ], @[ @"status", @"Status", @68 ], @[ @"do", @"", @22 ], @[ @"details", @"", @22 ] ]) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:column[0]];
        c.title = column[1];
        c.width = [column[2] doubleValue];
        c.resizingMask = NSTableColumnNoResizing;
        [_modelTable addTableColumn:c];
    }
    _modelTable.style = NSTableViewStyleFullWidth;
    _modelTable.usesAlternatingRowBackgroundColors = YES;
    _modelTable.gridStyleMask = NSTableViewSolidVerticalGridLineMask | NSTableViewSolidHorizontalGridLineMask;
    _modelTable.intercellSpacing = NSMakeSize(10, 2);
    _modelTable.rowHeight = 24;
    _modelTable.allowsColumnReordering = NO;
    _modelTable.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    _modelTable.accessibilityLabel = @"AI Models";
    _modelTable.dataSource = self;
    _modelTable.delegate = self;
    NSScrollView *modelFrame = [NSScrollView new];
    modelFrame.documentView = _modelTable;
    modelFrame.hasVerticalScroller = YES;
    modelFrame.autohidesScrollers = YES;
    modelFrame.borderType = NSLineBorder;
    [modelFrame.widthAnchor constraintEqualToConstant:492].active = YES;
    // All of them, until there are too many.
    const CGFloat rowsShown = MIN(_modelRows.count, 14u);
    [modelFrame.heightAnchor constraintEqualToConstant:NSHeight(_modelTable.headerView.frame) + rowsShown * 26 + 2].active = YES;
    _modelProblem = note(@"");
    _modelProblem.hidden = YES; // before the page is measured
    _modelProblem.preferredMaxLayoutWidth = 470;
    NSStackView *modelBox = [NSStackView stackViewWithViews:@[ modelFrame, _modelProblem ]];
    modelBox.orientation = NSUserInterfaceLayoutOrientationVertical;
    modelBox.alignment = NSLayoutAttributeLeading;
    modelBox.spacing = 8;
    NSViewController *models = _modelPage = page(@"AI Models", modelBox);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshModel) name:FCModelChanged object:nil];

    NSViewController *paths = page(@"Paths", [self pathsView]);

    for (NSArray *p in @[ @[ general, @"gearshape" ], @[ paths, @"folder" ], @[ exporting, @"square.and.arrow.up" ], @[ monitoring, @"display" ], @[ panels, @"dial.medium" ], @[ models, @"brain" ], @[ assistant, @"sparkles" ] ]) {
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
    // A monitor rather than a window of its own class, as sheets have text as well.
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *e) {
        NSResponder *first = NSApp.keyWindow.firstResponder;
        return fc_settings_have_keys() && [first isKindOfClass:NSText.class] && textKey((NSText *)first, e) ? nil : e;
    }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:NSUserDefaultsDidChangeNotification object:nil];
    [self refresh];
    return self;
}

- (NSView *)pathsView {
    _pathTables = [NSMutableArray new];
    _pathRemove = [NSMutableArray new];
    _paths = [NSMutableArray new];
    NSArray<NSString *> *titles = @[ @"Lens Profiles", @"Camera Profiles" ];
    NSArray<NSString *> *notes = @[
        @"Profiles for lenses (.lcp).",
        @"Camera profiles (.dcp), 3D LUTs (.cube) and Lightroom profiles (.xmp), for Process.",
    ];
    NSTextField *order = note(@"Folders are searched from the top. If two have a profile for the same lens, or a file of the same name, the upper one is used. Folders inside them are included.");
    NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObject:order];
    for (NSInteger kind = 0; kind < FC_PATHS_KINDS; kind++) {
        NSTableView *table = [NSTableView new];
        for (NSArray *column in @[ @[ @"path", @"Folder", @370 ], @[ @"whose", @"Added By", @64 ] ]) {
            NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:column[0]];
            c.title = column[1];
            c.width = [column[2] doubleValue];
            [table addTableColumn:c];
        }
        table.style = NSTableViewStyleFullWidth;
        table.usesAlternatingRowBackgroundColors = YES;
        table.allowsColumnReordering = NO;
        table.accessibilityLabel = titles[(NSUInteger)kind];
        table.tag = kind;
        NSScrollView *scroll = [NSScrollView new];
        scroll.documentView = table;
        scroll.hasVerticalScroller = YES;
        scroll.borderType = NSLineBorder;
        [scroll.widthAnchor constraintEqualToConstant:470].active = YES;
        [scroll.heightAnchor constraintEqualToConstant:150].active = YES;
        NSButton *add = [NSButton buttonWithTitle:@"Add…" target:self action:@selector(addPath:)];
        NSButton *remove = [NSButton buttonWithTitle:@"Remove" target:self action:@selector(removePath:)];
        add.tag = remove.tag = kind;
        [_pathTables addObject:table];
        [_pathRemove addObject:remove];
        [_paths addObject:@[]];
        table.dataSource = self;
        table.delegate = self;
        [parts addObjectsFromArray:@[ heading(titles[(NSUInteger)kind]), scroll, [NSStackView stackViewWithViews:@[ add, remove ]], note(notes[(NSUInteger)kind]) ]];
    }
    [parts addObject:[NSButton buttonWithTitle:@"Show App’s Folder in Finder" target:self action:@selector(showSupportFolder:)]];
    [parts addObject:note(@"Put profiles in Lens Profiles or Processes there to have them without adding a folder here.")];
    for (NSView *v in parts) if ([v isKindOfClass:NSTextField.class]) ((NSTextField *)v).preferredMaxLayoutWidth = 470;
    NSStackView *box = [NSStackView stackViewWithViews:parts];
    box.orientation = NSUserInterfaceLayoutOrientationVertical;
    box.alignment = NSLayoutAttributeLeading;
    box.spacing = 8;
    [box setCustomSpacing:16 afterView:order];
    for (NSUInteger kind = 0; kind < FC_PATHS_KINDS; kind++) [box setCustomSpacing:18 afterView:parts[4 * kind + 4]];
    return box;
}

- (void)refreshPaths {
    for (NSUInteger kind = 0; kind < FC_PATHS_KINDS; kind++) {
        FcPath found[64];
        const size_t n = fc_app_paths((int)kind, found, 64);
        NSMutableArray<NSDictionary *> *rows = [NSMutableArray new];
        for (size_t i = 0; i < n; i++) {
            [rows addObject:@{ @"path": [NSFileManager.defaultManager stringWithFileSystemRepresentation:found[i].path length:strlen(found[i].path)],
                               @"whose": @(found[i].whose), @"there": @(found[i].there) }];
        }
        if (![rows isEqualToArray:_paths[kind]]) { // or it would lose what is selected
            _paths[kind] = rows;
            [_pathTables[kind] reloadData];
        }
        [self refreshPathButton:kind];
    }
}

- (void)refreshPathButton:(NSUInteger)kind {
    const NSInteger row = _pathTables[kind].selectedRow;
    _pathRemove[kind].enabled = row >= 0 && [_paths[kind][(NSUInteger)row][@"whose"] intValue] == FC_PATH_EXTRA;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return (NSInteger)(table == _modelTable ? _modelRows.count : _paths[(NSUInteger)table.tag].count);
}

- (BOOL)tableView:(NSTableView *)table shouldSelectRow:(NSInteger)row { return table != _modelTable; }

// The views are made once, as a download changes them.
- (NSView *)modelCell:(NSString *)column row:(NSInteger)row {
    NSView *inside = _modelCells[_modelRows[(NSUInteger)row].unsignedIntegerValue][column];
    NSTableCellView *cell = [NSTableCellView new];
    if (!inside) return cell; // nothing to download or remove
    inside.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:inside];
    const bool middle = [inside isKindOfClass:NSButton.class];
    [NSLayoutConstraint activateConstraints:@[
        middle ? [inside.centerXAnchor constraintEqualToAnchor:cell.centerXAnchor] : [inside.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [inside.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
    return cell;
}

- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if (table == _modelTable) return [self modelCell:column.identifier row:row];
    NSDictionary *p = _paths[(NSUInteger)table.tag][(NSUInteger)row];
    const int whose = [p[@"whose"] intValue];
    const bool extra = whose == FC_PATH_EXTRA, lost = extra && ![p[@"there"] boolValue];
    NSString *path = [p[@"path"] stringByAbbreviatingWithTildeInPath];
    NSTextField *label = [NSTextField labelWithString:[column.identifier isEqualToString:@"path"] ? path
        : lost ? @"Not found" : extra ? @"You" : whose == FC_PATH_OWN ? @"This app" : @"Adobe"];
    label.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    label.textColor = lost ? NSColor.systemOrangeColor : extra ? NSColor.labelColor : NSColor.secondaryLabelColor;
    label.toolTip = p[@"path"];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    NSTableCellView *cell = [NSTableCellView new];
    [cell addSubview:label];
    cell.textField = label;
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor],
        [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n { [self refreshPathButton:(NSUInteger)[n.object tag]]; }

- (void)addPath:(NSButton *)sender {
    const int kind = (int)sender.tag;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.message = kind == FC_PATHS_LENS ? @"Choose a folder with lens profiles (.lcp). Folders inside it are included."
                                          : @"Choose a folder with camera profiles (.dcp), 3D LUTs (.cube) or Lightroom profiles (.xmp). Folders inside it are included.";
    panel.prompt = @"Add Folder";
    [panel beginSheetModalForWindow:_window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        if (!fc_app_add_path(kind, panel.URL.fileSystemRepresentation)) return NSBeep();
        fc_request_redraw();
        [self refresh];
    }];
}

- (void)removePath:(NSButton *)sender {
    const NSUInteger kind = (NSUInteger)sender.tag;
    const NSInteger row = _pathTables[kind].selectedRow;
    if (row < 0) return;
    fc_app_remove_path((int)kind, [_paths[kind][(NSUInteger)row][@"path"] fileSystemRepresentation]);
    fc_request_redraw();
    [self refresh];
}

- (void)showSupportFolder:(id)sender {
    NSURL *folder;
    for (NSString *name in @[ @"Lens Profiles", @"Processes" ]) {
        char path[4096];
        fc_support_folder(name.UTF8String, path, sizeof path);
        if (!path[0]) return NSBeep();
        NSURL *inside = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
        [NSFileManager.defaultManager createDirectoryAtURL:inside withIntermediateDirectories:YES attributes:nil error:nil];
        folder = inside.URLByDeletingLastPathComponent;
    }
    [NSWorkspace.sharedWorkspace openURL:folder];
}

// Only what the device can do is offered. Without one, everything is greyed out
// and shows what was chosen.
- (void)refreshMonitor {
    FcMonitorChoice c;
    const bool there = fc_monitor_choice(&c), on = fc_monitor_on() && fc_monitor_look();
    _monitor.state = on;
    _monitor.enabled = there || on; // it can still be turned off once unplugged
    _monitorState.stringValue = fc_monitor_state();

    NSMutableArray<NSString *> *names = [NSMutableArray new], *sizes = [NSMutableArray new], *rates = [NSMutableArray new];
    DlDevice devices[16];
    const size_t n = dl_devices(devices, 16);
    for (size_t i = 0; i < n; i++) [names addObject:@(devices[i].name) ?: @"?"];
    [_monitorSize removeAllItems];
    [_monitorRate removeAllItems];
    for (NSValue *v in there ? fc_monitor_modes(&c) : @[ [NSValue valueWithBytes:&c.mode objCType:@encode(DlMode)] ]) {
        DlMode m;
        [v getValue:&m size:sizeof m];
        NSString *size = [NSString stringWithFormat:@"%ux%u", m.width, m.height];
        if (![sizes containsObject:size]) {
            [sizes addObject:size];
            [_monitorSize addItemWithTitle:[NSString stringWithFormat:@"%u × %u (%@)", m.width, m.height, m.width == 1920 ? @"1080p HD" : m.width == 2048 ? @"2K DCI" : m.width == 3840 ? @"4K UHD" : @"4K DCI"]];
            _monitorSize.lastItem.representedObject = size;
        }
        NSString *rate = [NSString stringWithFormat:@"%.4g", m.rate];
        if (m.width == c.mode.width && ![rates containsObject:rate]) {
            [rates addObject:rate];
            [_monitorRate addItemWithTitle:rate];
        }
    }
    [_monitorDevice removeAllItems];
    [_monitorDevice addItemsWithTitles:names.count ? names : @[ @"None" ]];
    if (there) [_monitorDevice selectItemWithTitle:@(c.device.name) ?: @"?"];
    [_monitorSize selectItemAtIndex:[_monitorSize indexOfItemWithRepresentedObject:[NSString stringWithFormat:@"%ux%u", c.mode.width, c.mode.height]]];
    [_monitorRate selectItemWithTitle:[NSString stringWithFormat:@"%.4g", c.mode.rate]];
    [_monitorSignal selectItemAtIndex:c.rgb];
    [_monitorRange selectItemAtIndex:c.pq];
    [_monitorRange itemAtIndex:1].enabled = !there || c.device.hdr;
    _monitorRangeNote.stringValue = there && !c.device.hdr ? @"This device can’t send HDR."
        : @"HDR brightens the highlights of pictures that have Enable HDR on, whatever your own screen can show. White is at 203 nits.";
    [_monitorGamma selectItemAtIndex:c.gamma > 2.3 ? 0 : c.gamma > 0 ? 1 : 2];
    const NSUInteger peak = [monitorPeaks() indexOfObject:@((int)c.peak)];
    [_monitorPeak selectItemAtIndex:peak == NSNotFound ? 2 : (NSInteger)peak];
    for (NSPopUpButton *p in @[ _monitorDevice, _monitorSize, _monitorRate, _monitorSignal, _monitorRange, _monitorGamma, _monitorPeak ]) p.enabled = there;
    _monitorGamma.enabled = there && !c.pq;
    _monitorPeak.enabled = there && c.pq;
}

- (void)turnMonitor:(NSButton *)sender {
    fc_set_setting("monitor", sender.state == NSControlStateValueOn ? "1" : "0");
    fc_monitor_use();
    [self refresh];
}

- (void)chooseMonitor:(NSPopUpButton *)sender {
    if (sender == _monitorDevice) fc_set_setting("monitorDevice", sender.titleOfSelectedItem.UTF8String);
    if (sender == _monitorSize) fc_set_setting("monitorSize", [sender.selectedItem.representedObject UTF8String]);
    if (sender == _monitorRate) fc_set_setting("monitorRate", sender.titleOfSelectedItem.UTF8String);
    if (sender == _monitorSignal) fc_set_setting("monitorSignal", sender.indexOfSelectedItem == 1 ? "rgb" : "yuv");
    if (sender == _monitorRange) fc_set_setting("monitorRange", sender.indexOfSelectedItem == 1 ? "pq" : "sdr");
    if (sender == _monitorGamma) fc_set_setting("monitorGamma", (const char *[]){"2.4", "2.2", "srgb"}[MIN(MAX(sender.indexOfSelectedItem, 0), 2)]);
    if (sender == _monitorPeak) fc_set_setting("monitorPeak", [monitorPeaks()[(NSUInteger)MAX(sender.indexOfSelectedItem, 0)] stringValue].UTF8String);
    fc_monitor_use();
    [self refresh];
}

// It can be switched on before it is connected.
- (void)refreshColorPanel {
    const FcColorPanel p = fc_app_color_panel();
    _colorPanel.state = p.on;
    _colorPanelState.stringValue = @(p.state) ?: @"";
    // The panel only tells while it is used.
    const bool known = p.battery >= 0;
    _colorPanelBatteryIcon.hidden = !known;
    if (known) {
        NSString *symbol = p.charging ? @"battery.100percent.bolt" : [NSString stringWithFormat:@"battery.%dpercent", (p.battery + 12) / 25 * 25];
        _colorPanelBatteryIcon.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
        _colorPanelBatteryIcon.contentTintColor = p.battery <= 10 && !p.charging ? NSColor.systemRedColor : NSColor.labelColor;
    }
    _colorPanelBattery.stringValue = !known ? @"–" : [NSString stringWithFormat:p.charging ? @"%d%%, charging" : @"%d%%", p.battery];
    _colorPanelBattery.textColor = known ? NSColor.labelColor : NSColor.disabledControlTextColor;
    _colorPanelReverse.enabled = p.on;
    _colorPanelReverse.state = p.reverse;
    _colorPanelLight.enabled = p.on;
    _colorPanelLight.integerValue = p.light;
    _colorPanelPercent.stringValue = [NSString stringWithFormat:@"%d%%", p.light];
    _colorPanelPercent.textColor = p.on ? NSColor.labelColor : NSColor.disabledControlTextColor;
}

- (void)turnColorPanel:(NSButton *)sender {
    fc_set_setting("colorPanel", sender.state == NSControlStateValueOn ? "1" : "0");
    fc_app_color_panel_use();
    [self refreshColorPanel];
}

- (void)reverseColorPanel:(NSButton *)sender {
    fc_set_setting("colorPanelReverse", sender.state == NSControlStateValueOn ? "1" : "0");
}

// In steps of 5, and followed by the panel during the drag.
- (void)dimColorPanel:(NSSlider *)sender {
    const int percent = (int)lround(sender.doubleValue / 5) * 5;
    if (percent != fc_app_color_panel().light) {
        fc_set_setting("colorPanelLight", [NSString stringWithFormat:@"%d", percent].UTF8String);
        fc_app_color_panel_use();
    }
    [self refreshColorPanel];
}

// The folder can also be changed from the lens tool.
- (void)refreshModel {
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    for (NSUInteger i = 0; i < FC_MODELS; i++) {
        const FcModelState m = fc_model_state((int)i);
        NSString *called = @(fc_model((int)i)->name);
        const bool failed = m.problem[0] && !m.loading;
        _modelState[i].stringValue = m.loading ? [NSString stringWithFormat:@"%.0f%%", 100 * (double)m.share] :
            failed ? @"Failed" : m.there ? @"Downloaded" : @"";
        _modelProgress[i].doubleValue = (double)m.share;
        _modelProgress[i].hidden = !m.loading;
        NSString *does = m.loading ? @"Stop" : failed ? @"Try Again" : m.there ? @"Remove" : @"Download";
        NSString *symbol = m.loading ? @"xmark" : failed ? @"arrow.clockwise" : m.there ? @"trash" : @"arrow.down.to.line";
        NSButton *button = _modelButton[i];
        if (![button.identifier isEqualToString:does]) {
            button.identifier = does;
            button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:nil];
            button.toolTip = button.accessibilityLabel = [NSString stringWithFormat:@"%@ %@", does, called];
        }
        if (failed) [problems addObject:[NSString stringWithFormat:@"%@: %@", called, @(m.problem)]];
    }
    _modelProblem.stringValue = [problems componentsJoinedByString:@"\n"];
    _modelProblem.hidden = problems.count == 0;

    // What went wrong takes room only while there is something to say.
    NSView *box = _modelPage.view;
    const NSSize fits = box.fittingSize;
    if (NSEqualSizes(fits, _modelPage.preferredContentSize)) return;
    _modelPage.preferredContentSize = fits;
    NSWindow *window = box.window;
    if (!window) return;
    NSRect frame = window.frame;
    const CGFloat more = fits.height - NSHeight(box.frame);
    frame.origin.y -= more;
    frame.size.height += more;
    [window setFrame:frame display:YES];
}

// Does what the button shows, even if the download ended just before.
- (void)pressModel:(NSButton *)sender {
    const int i = (int)sender.tag;
    if ([sender.identifier isEqualToString:@"Remove"]) fc_model_remove(i);
    else if ([sender.identifier isEqualToString:@"Stop"]) fc_model_stop(i);
    else fc_model_download(i);
    [self refreshModel];
}

// How the app uses a model, and below a line what the model itself is.
- (NSViewController *)modelDetails:(int)i {
    const CGFloat width = 400;
    const FcModel *m = i == kVision ? NULL : fc_model(i);
    ModelDetails *c = [ModelDetails new];
    NSTextField *title = [NSTextField labelWithString:m ? @(m->name) : @"Apple Vision"];
    title.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize + 4];
    NSTextField *use = [NSTextField wrappingLabelWithString:m ? @(modelUses[m->use].how) : @"For Smart looks, in any picture. It only finds people, faces, and their features, and tells people apart; the looks themselves are made without AI.\n\nAn edit keeps what was found, so finished pictures stay as they are after an update of macOS."];
    NSTextField *private = [NSTextField wrappingLabelWithString:!m ? @"It runs on this Mac, and pictures never leave it. It is part of macOS, so there is nothing to download, and it can’t be removed. An update of macOS may bring other models." :
        [NSString stringWithFormat:@"It runs on this Mac, and pictures never leave it. Only the model is downloaded, from %s, which sees your network address, as any website does.", m->host]];
    use.preferredMaxLayoutWidth = private.preferredMaxLayoutWidth = width;
    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;
    NSMutableArray<NSString *> *finds = [NSMutableArray new];
    for (int k = 0; k < FC_VISION_MODELS; k++) {
        const FcVisionModel *v = fc_vision_model(k);
        [finds addObject:[NSString stringWithFormat:@"%s: %s, revision %d", v->finds, v->name, v->revision]];
    }
    NSTextField *about = note(m ? @(m->about) : [finds componentsJoinedByString:@"\n"]);
    NSTextField *place = note(m ? [@(fc_app_model_path(i)) stringByAbbreviatingWithTildeInPath] : @"");
    for (NSTextField *n in @[ about, place ]) n.preferredMaxLayoutWidth = width - 70;
    NSMutableArray<NSArray<NSView *> *> *rows = [NSMutableArray new];
    void (^add)(NSString *, NSTextField *) = ^(NSString *name, NSTextField *what) {
        NSTextField *label = note(name);
        label.textColor = NSColor.labelColor;
        [rows addObject:@[ label, what ]];
    };
    add(m ? @"About:" : @"Finds:", about);
    if (!m) add(@"Version:", note(macos()));
    add(@"Made by:", note(m ? @(m->maker) : @"Apple"));
    add(@"License:", note(m ? @(m->license) : @"That of macOS"));
    if (m && fc_model_state(i).there) add(@"File:", place);
    NSButton *open = [NSButton buttonWithTitle:@"Open Its Page…" target:self action:@selector(openModelPage:)];
    open.tag = i;
    open.toolTip = m ? @(m->page) : kVisionPage;
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:c action:@selector(dismissController:)];
    done.keyEquivalent = @"\r";
    NSStackView *buttons = [NSStackView new];
    [buttons addView:open inGravity:NSStackViewGravityLeading];
    [buttons addView:done inGravity:NSStackViewGravityTrailing];
    NSGridView *facts = grid(rows);
    [facts columnAtIndex:0].width = 55; // or it takes what the other leaves
    NSTextField *model = heading(m ? @"The Model" : @"The Models");
    NSStackView *inside = [NSStackView stackViewWithViews:@[ title, heading(@"How It Is Used"), use, private, line, model, facts, buttons ]];
    inside.orientation = NSUserInterfaceLayoutOrientationVertical;
    inside.alignment = NSLayoutAttributeLeading;
    inside.spacing = 8;
    [inside setCustomSpacing:14 afterView:title];
    [inside setCustomSpacing:14 afterView:use];
    [inside setCustomSpacing:18 afterView:private];
    [inside setCustomSpacing:18 afterView:line];
    [inside setCustomSpacing:20 afterView:facts];
    for (NSView *v in @[ line, buttons ]) [v.widthAnchor constraintEqualToConstant:width].active = YES;
    NSView *box = [NSView new];
    inside.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:inside];
    [NSLayoutConstraint activateConstraints:@[
        [inside.topAnchor constraintEqualToAnchor:box.topAnchor constant:20],
        [inside.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-20],
        [inside.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:20],
        [inside.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-20],
        [inside.widthAnchor constraintEqualToConstant:width],
    ]];
    c.view = box;
    c.preferredContentSize = box.fittingSize;
    return c;
}

- (void)showModel:(NSButton *)sender { [self presentViewControllerAsSheet:[self modelDetails:(int)sender.tag]]; }

- (void)openModelPage:(NSButton *)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:sender.tag == kVision ? kVisionPage : @(fc_model((int)sender.tag)->page)]]; }

- (void)refresh {
    [self refreshModel];
    [self refreshMonitor];
    [self refreshColorPanel];
    [self refreshPaths];
    char roll[16];
    fc_get_setting("roll", roll, sizeof roll);
    const NSInteger at = [@[ @"ask", @"both", @"base" ] indexOfObject:@(roll)];
    [_roll selectItemAtIndex:at == NSNotFound ? 0 : at];
    char film[16];
    fc_get_setting("film", film, sizeof film);
    const NSInteger runs = [@[ @"either", @"long", @"short" ] indexOfObject:@(film)];
    [_film selectItemAtIndex:runs == NSNotFound ? 0 : runs];
    char colors[16];
    fc_get_setting("screenColors", colors, sizeof colors);
    [_screenColors selectItemAtIndex:strcmp(colors, "display_p3") == 0];
    char measure[16];
    fc_get_setting("measureColors", measure, sizeof measure);
    const NSInteger goes = [@[ @"export", @"generic", @"monitoring" ] indexOfObject:@(measure)];
    [_measureColors selectItemAtIndex:goes == NSNotFound ? 0 : goes];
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

- (void)chooseRoll:(NSPopUpButton *)sender {
    fc_set_setting("roll", (const char *[]){"ask", "both", "base"}[MIN(MAX(sender.indexOfSelectedItem, 0), 2)]);
}

- (void)chooseFilm:(NSPopUpButton *)sender {
    fc_set_setting("film", (const char *[]){"either", "long", "short"}[MIN(MAX(sender.indexOfSelectedItem, 0), 2)]);
}

- (void)chooseScreenColors:(NSPopUpButton *)sender {
    fc_set_setting("screenColors", sender.indexOfSelectedItem == 1 ? "display_p3" : "srgb");
    fc_app_preferences_changed();
    fc_request_redraw();
}

- (void)chooseMeasureColors:(NSPopUpButton *)sender {
    fc_set_setting("measureColors", (const char *[]){"export", "generic", "monitoring"}[MIN(MAX(sender.indexOfSelectedItem, 0), 2)]);
    fc_app_colors_chosen();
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

void fc_color_panel_changed(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:ColorPanelChanged object:nil]; });
}

bool fc_settings_have_keys(void) {
    if (!settings) return false;
    for (NSWindow *w = NSApp.keyWindow; w; w = w.sheetParent) if (w == settings.window) return true;
    return false;
}

void fc_show_settings(void) { [make().window makeKeyAndOrderFront:nil]; }

void fc_show_settings_page(const char *title) {
    if (!NSApp.isRunning) return; // a run without windows
    SettingsController *s = make();
    for (NSUInteger i = 0; i < s.tabViewItems.count; i++) {
        if ([s.tabViewItems[i].label isEqualToString:@(title)]) s.selectedTabViewItemIndex = (NSInteger)i;
    }
    fc_show_settings();
}

bool fc_headless_settings(const char *path, const char *tab) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        SettingsController *s = make();
        NSInteger at = 0;
        for (NSInteger i = 0; i < (NSInteger)s.tabViewItems.count; i++) {
            if ([s.tabViewItems[i].label caseInsensitiveCompare:@(tab)] == NSOrderedSame) at = i;
        }
        s.selectedTabViewItemIndex = at;
        // Devices are told of a moment after they are looked for.
        if ([s.tabViewItems[at].label isEqualToString:@"Monitoring"] && fc_monitor_look()) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
            [s refresh];
        }
        if ([s.tabViewItems[at].label isEqualToString:@"Panels"]) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
        NSView *content = s.tabViewItems[at].viewController.view;
        NSViewController *details; // of a model, by its id
        for (int i = 0; i < FC_MODELS; i++) {
            if (strcmp(tab, fc_model(i)->id) == 0) details = [s modelDetails:i];
        }
        if (strcmp(tab, kVisionId) == 0) details = [s modelDetails:kVision];
        if (details) content = details.view;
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
