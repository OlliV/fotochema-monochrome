// The export dialog with its presets, and what is asked when a file is there already.
#import <AppKit/AppKit.h>
#import "platform.h"
#import "view.h"

// Copied from the app.
static NSMutableArray<NSString *> *presetNames;
static NSMutableData *presetOptions;
static NSMutableIndexSet *presetsFixed;

// The options of the export dialog. Remembers the last choice.
@interface ExportOptions : NSObject <NSTextFieldDelegate>
@property(nonatomic) NSView *box;
@property(nonatomic) NSButton *ok;  // enabled while the options can be used
@property(nonatomic) NSPopUpButton *preset, *format, *resize, *sharpen, *strength, *color, *gamut, *jxlHdr, *place, *insert, *existing;
@property(nonatomic) NSButton *lossless, *hdr, *enlarge, *chooseFolder, *inSubfolder;
@property(nonatomic) NSSlider *quality;
@property(nonatomic) NSTextField *qualityLabel, *size, *unit, *folderLabel, *subfolder, *pattern, *example, *presetNote;
@property(nonatomic) NSGridRow *folderRow;
@property(nonatomic) NSString *folder;             // for FC_PLACE_FOLDER
@property(nonatomic) NSArray<NSButton *> *include; // in the order of the FC_INCLUDE_ bits
@property(nonatomic) NSString *chosen;             // preset, nil once something was changed
@property(nonatomic) NSString *base;               // preset the options started from, changed or not
@property(nonatomic) NSInteger unitShown;
@property(nonatomic) BOOL keeps; // in the Settings window: every change is remembered at once
@end

static __weak ExportOptions *openOptions;
static ExportOptions *exportDefaults; // shown in the Settings window

static void copyText(char *to, size_t size, NSString *s) {
    const char *utf8 = s.UTF8String ?: "";
    size_t n = strlen(utf8);
    if (n >= size) {
        n = size - 1;
        while (n > 0 && ((unsigned char)utf8[n] & 0xc0) == 0x80) n--; // not in the middle of a character
    }
    memcpy(to, utf8, n);
    to[n] = 0;
}

@implementation ExportOptions
- (NSPopUpButton *)popup:(NSArray<NSString *> *)titles {
    NSPopUpButton *p = [NSPopUpButton new];
    [p addItemsWithTitles:titles];
    p.target = self;
    p.action = @selector(changed:);
    return p;
}
- (NSTextField *)field:(CGFloat)width {
    NSTextField *f = [NSTextField textFieldWithString:@""];
    [f.widthAnchor constraintEqualToConstant:width].active = YES;
    f.delegate = self;
    return f;
}
- (instancetype)init {
    self = [super init];
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    [saved registerDefaults:@{@"exportFormat" : @(FC_FORMAT_TIFF), @"exportQuality" : @90, @"exportLossless" : @NO, @"exportInclude" : @7,
                              @"exportSize" : @2048, @"exportHdr" : @YES, @"exportStrength" : @1, @"exportSubfolder" : @"Exports", @"exportPattern" : @"{name}"}];
    _preset = [NSPopUpButton new];
    _preset.target = self;
    _preset.action = @selector(choosePreset:);

    _place = [self popup:@[ @"Choose folder later", @"Same folder as the RAW", @"Specific folder" ]]; // in FC_PLACE order
    _folderLabel = [NSTextField labelWithString:@""];
    _folderLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [_folderLabel setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_folderLabel.widthAnchor constraintLessThanOrEqualToConstant:280].active = YES;
    _chooseFolder = [NSButton buttonWithTitle:@"Choose…" target:self action:@selector(pickFolder:)];
    _inSubfolder = [NSButton checkboxWithTitle:@"Put in subfolder:" target:self action:@selector(changed:)];
    _subfolder = [self field:180];
    _pattern = [self field:230];
    _insert = [NSPopUpButton new];
    _insert.pullsDown = YES;
    [_insert addItemWithTitle:@"Insert"];
    const char *token, *what;
    for (size_t i = 0; fc_app_export_token(i, &token, &what); i++) {
        NSMenuItem *item = [_insert.menu addItemWithTitle:[NSString stringWithFormat:@"%s   {%s}", what, token] action:nil keyEquivalent:@""];
        item.representedObject = [NSString stringWithFormat:@"{%s}", token];
    }
    _insert.target = self;
    _insert.action = @selector(insertToken:);
    _example = [NSTextField wrappingLabelWithString:@""];
    _example.textColor = NSColor.secondaryLabelColor;
    _example.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_example.widthAnchor constraintEqualToConstant:350].active = YES;
    _existing = [self popup:@[ @"Add a number to the new one", @"Replace it", @"Skip the picture", @"Ask each time" ]]; // in FC_EXISTING order

    _format = [self popup:@[ @"TIFF, 16-bit", @"JPEG XL, 16-bit", @"JPEG" ]]; // in FC_FORMAT order
    _lossless = [NSButton checkboxWithTitle:@"Lossless" target:self action:@selector(changed:)];
    _quality = [NSSlider sliderWithValue:90 minValue:30 maxValue:99 target:self action:@selector(changed:)];
    [_quality.widthAnchor constraintEqualToConstant:170].active = YES;
    _qualityLabel = [NSTextField labelWithString:@"99"];
    [_qualityLabel.widthAnchor constraintEqualToConstant:24].active = YES;
    _resize = [self popup:@[ @"Full size", @"Long edge", @"Short edge", @"Megapixels", @"Percent" ]]; // in FC_RESIZE order
    _size = [NSTextField textFieldWithString:@""];
    [_size.widthAnchor constraintEqualToConstant:60].active = YES;
    _size.target = self;
    _size.action = @selector(changed:);
    NSNumberFormatter *number = [NSNumberFormatter new];
    number.numberStyle = NSNumberFormatterDecimalStyle;
    number.usesGroupingSeparator = NO;
    number.maximumFractionDigits = 1;
    number.minimum = @0.1;
    number.maximum = @65500;
    _size.formatter = number;
    _unit = [NSTextField labelWithString:@"px"];
    _enlarge = [NSButton checkboxWithTitle:@"Enlarge if smaller" target:self action:@selector(changed:)];
    _sharpen = [self popup:@[ @"None", @"Screen", @"Matte paper", @"Glossy paper" ]]; // in FC_SHARPEN order
    _strength = [self popup:@[ @"Low", @"Standard", @"High" ]];

    _color = [self popup:@[ @"Only if toned", @"Always greyscale" ]]; // in FC_COLOR order
    _gamut = [self popup:@[ @"sRGB", @"Display P3" ]]; // in FC_GAMUT order
    _gamut.toolTip = @"Of pictures in color. Those in monochrome are always in sRGB.";

    _hdr = [NSButton checkboxWithTitle:@"For pictures that have it on" target:self action:@selector(changed:)];
    _jxlHdr = [self popup:@[ @"None", @"Gain map, which macOS doesn’t show", @"In HDR only" ]]; // in FC_JXL_HDR order

    NSMutableArray *include = [NSMutableArray new];
    for (NSString *title in @[ @"Camera and caption", @"Location", @"Copyright" ]) [include addObject:[NSButton checkboxWithTitle:title target:self action:@selector(changed:)]];
    _include = include;

    NSTextField *(^name)(NSString *) = ^(NSString *s) { return [NSTextField labelWithString:s]; };
    NSStackView *(^row)(NSArray *) = ^(NSArray *views) {
        NSStackView *s = [NSStackView stackViewWithViews:views];
        s.alignment = NSLayoutAttributeFirstBaseline;
        s.detachesHiddenViews = YES;
        return s;
    };
    _presetNote = [NSTextField wrappingLabelWithString:@""];
    _presetNote.textColor = NSColor.secondaryLabelColor;
    _presetNote.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_presetNote.widthAnchor constraintEqualToConstant:350].active = YES;
    NSTextField *(^heading)(NSString *) = ^(NSString *s) {
        NSTextField *t = [NSTextField labelWithString:s];
        t.font = [NSFont boldSystemFontOfSize:NSFont.smallSystemFontSize];
        t.textColor = NSColor.secondaryLabelColor;
        return t;
    };
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[ name(@"Preset:"), _preset ],
        @[ NSGridCell.emptyContentView, _presetNote ],
        @[ NSGridCell.emptyContentView, heading(@"WHERE FILES GO") ],
        @[ name(@"Export to:"), _place ],
        @[ NSGridCell.emptyContentView, row(@[ _folderLabel, _chooseFolder ]) ],
        @[ NSGridCell.emptyContentView, row(@[ _inSubfolder, _subfolder ]) ],
        @[ name(@"File name:"), row(@[ _pattern, _insert ]) ],
        @[ NSGridCell.emptyContentView, _example ],
        @[ name(@"If it exists:"), _existing ],
        @[ NSGridCell.emptyContentView, heading(@"FILES") ],
        @[ name(@"Format:"), row(@[ _format, _lossless ]) ],
        @[ name(@"Quality:"), row(@[ _quality, _qualityLabel ]) ],
        @[ name(@"Color:"), _color ],
        @[ name(@"Color space:"), _gamut ],
        @[ name(@"HDR:"), row(@[ _hdr, _jxlHdr ]) ],
        @[ name(@"Size:"), row(@[ _resize, _size, _unit, _enlarge ]) ],
        @[ name(@"Sharpen for:"), row(@[ _sharpen, _strength ]) ],
        @[ name(@"Metadata:"), row(include) ],
    ]];
    _folderRow = [grid rowAtIndex:4];
    [grid rowAtIndex:2].topPadding = [grid rowAtIndex:9].topPadding = 12;
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    _box = [NSView new];
    _box.translatesAutoresizingMaskIntoConstraints = NO;
    [_box addSubview:grid];
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:_box.topAnchor constant:14],
        [grid.bottomAnchor constraintEqualToAnchor:_box.bottomAnchor constant:-14],
        [grid.centerXAnchor constraintEqualToAnchor:_box.centerXAnchor],
        [grid.leadingAnchor constraintGreaterThanOrEqualToAnchor:_box.leadingAnchor constant:20],
        [grid.widthAnchor constraintEqualToConstant:470],
        [_box.widthAnchor constraintEqualToConstant:520],
    ]];
    [self reload];
    return self;
}
- (void)reload {
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    const float size = [saved floatForKey:@"exportSize"];
    FcExportOptions o = {
        .format = (int)[saved integerForKey:@"exportFormat"],
        .quality = [saved floatForKey:@"exportQuality"],
        .lossless = [saved boolForKey:@"exportLossless"],
        .include = (int)[saved integerForKey:@"exportInclude"],
        .resize = (int)[saved integerForKey:@"exportResize"],
        .size = size > 0 ? size : 2048,
        .enlarge = [saved boolForKey:@"exportEnlarge"],
        .sharpen = (int)[saved integerForKey:@"exportSharpen"],
        .strength = (int)[saved integerForKey:@"exportStrength"],
        .color = (int)[saved integerForKey:@"exportColor"],
        .gamut = (int)[saved integerForKey:@"exportGamut"],
        .hdr = [saved boolForKey:@"exportHdr"],
        .jxl_hdr = (int)[saved integerForKey:@"exportJxlHdr"],
        .place = (int)[saved integerForKey:@"exportPlace"],
        .in_subfolder = [saved boolForKey:@"exportInSubfolder"],
        .existing = (int)[saved integerForKey:@"exportExisting"],
    };
    copyText(o.folder, sizeof o.folder, [saved stringForKey:@"exportFolder"]);
    copyText(o.subfolder, sizeof o.subfolder, [saved stringForKey:@"exportSubfolder"]);
    copyText(o.pattern, sizeof o.pattern, [saved stringForKey:@"exportPattern"]);
    [self show:o];
    _chosen = [saved stringForKey:@"exportPreset"];
    _base = [saved stringForKey:@"exportBase"] ?: _chosen;
    [self listPresets];
}
static void choose(NSPopUpButton *p, NSInteger i) { [p selectItemAtIndex:MIN(MAX(i, 0), p.numberOfItems - 1)]; }
- (void)show:(FcExportOptions)o {
    choose(_format, o.format);
    _lossless.state = o.lossless;
    _quality.doubleValue = o.quality;
    choose(_resize, o.resize);
    _unitShown = _resize.indexOfSelectedItem;
    _size.floatValue = o.size;
    _enlarge.state = o.enlarge;
    choose(_sharpen, o.sharpen);
    choose(_strength, o.strength);
    choose(_color, o.color);
    choose(_gamut, o.gamut);
    _hdr.state = o.hdr;
    choose(_jxlHdr, o.jxl_hdr);
    for (NSUInteger i = 0; i < _include.count; i++) _include[i].state = o.include >> i & 1;
    choose(_place, o.place);
    _folder = @(o.folder) ?: @"";
    _inSubfolder.state = o.in_subfolder;
    _subfolder.stringValue = @(o.subfolder) ?: @"";
    _pattern.stringValue = @(o.pattern) ?: @"";
    choose(_existing, o.existing);
    [self update:nil];
}
- (FcExportOptions)options {
    [_size validateEditing];
    int bits = 0;
    for (NSUInteger i = 0; i < _include.count; i++) bits |= (_include[i].state == NSControlStateValueOn) << i;
    FcExportOptions o = {
        .format = (int)_format.indexOfSelectedItem,
        .quality = _quality.floatValue,
        .lossless = _lossless.state == NSControlStateValueOn,
        .include = bits,
        .resize = (int)_resize.indexOfSelectedItem,
        .size = _size.floatValue > 0 ? _size.floatValue : 2048,
        .enlarge = _enlarge.state == NSControlStateValueOn,
        .sharpen = (int)_sharpen.indexOfSelectedItem,
        .strength = (int)_strength.indexOfSelectedItem,
        .color = (int)_color.indexOfSelectedItem,
        .gamut = (int)_gamut.indexOfSelectedItem,
        .hdr = _hdr.state == NSControlStateValueOn,
        .jxl_hdr = (int)_jxlHdr.indexOfSelectedItem,
        .place = (int)_place.indexOfSelectedItem,
        .in_subfolder = _inSubfolder.state == NSControlStateValueOn,
        .existing = (int)_existing.indexOfSelectedItem,
    };
    copyText(o.folder, sizeof o.folder, _folder);
    copyText(o.subfolder, sizeof o.subfolder, _subfolder.stringValue);
    copyText(o.pattern, sizeof o.pattern, _pattern.stringValue);
    return o;
}
// Where files go and their names aren't part of the presets that come with the app.
- (bool)aboutPlace:(id)sender {
    return sender == _place || sender == _inSubfolder || sender == _subfolder || sender == _pattern || sender == _existing || sender == _insert || sender == _chooseFolder;
}
- (bool)chosenIsFixed {
    const NSUInteger at = _chosen ? [presetNames indexOfObject:_chosen] : NSNotFound;
    return at != NSNotFound && [presetsFixed containsIndex:at];
}
- (void)changed:(id)sender {
    if (!([self aboutPlace:sender] && [self chosenIsFixed])) _chosen = nil;
    if (sender == _resize) {
        // Pixels mean nothing as megapixels, so begin with something sensible.
        const NSInteger now = _resize.indexOfSelectedItem;
        const bool pixels = now == FC_RESIZE_LONG || now == FC_RESIZE_SHORT, were = _unitShown == FC_RESIZE_LONG || _unitShown == FC_RESIZE_SHORT;
        if (now != FC_RESIZE_OFF && now != _unitShown && !(pixels && were)) _size.floatValue = pixels ? 2048 : now == FC_RESIZE_PERCENT ? 50 : 12;
        if (now != FC_RESIZE_OFF) _unitShown = now;
    }
    if (sender == _place && _place.indexOfSelectedItem == FC_PLACE_FOLDER && !_folder.length) [self pickFolder:sender];
    [self update:sender];
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self changed:note.object];
}
- (void)insertToken:(id)sender {
    NSString *token = _insert.selectedItem.representedObject;
    if (!token) return;
    NSText *editor = _pattern.currentEditor;
    if (editor) [editor insertText:token];
    else _pattern.stringValue = [_pattern.stringValue stringByAppendingString:token];
    [self changed:_insert];
}
- (void)pickFolder:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.prompt = @"Choose";
    if (_folder.length) panel.directoryURL = [NSURL fileURLWithPath:_folder isDirectory:YES];
    if ([panel runModal] == NSModalResponseOK) {
        _folder = @(panel.URL.fileSystemRepresentation);
        if (![self chosenIsFixed]) _chosen = nil;
    } else if (!_folder.length) {
        choose(_place, FC_PLACE_LATER);
    }
    [self update:sender];
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)update:(id)sender {
    const NSInteger f = _format.indexOfSelectedItem, r = _resize.indexOfSelectedItem;
    _lossless.hidden = f != FC_FORMAT_JXL;
    _quality.enabled = f == FC_FORMAT_JPEG || (f == FC_FORMAT_JXL && !_lossless.state);
    _qualityLabel.stringValue = _quality.enabled ? [NSString stringWithFormat:@"%.0f", _quality.doubleValue] : @"–";
    _size.hidden = _unit.hidden = r == FC_RESIZE_OFF;
    _enlarge.hidden = r == FC_RESIZE_OFF || r == FC_RESIZE_PERCENT;
    if (r == FC_RESIZE_PERCENT) _enlarge.state = NSControlStateValueOff;
    _unit.stringValue = r == FC_RESIZE_PERCENT ? @"%" : r == FC_RESIZE_MEGAPIXELS ? @"MP" : @"px";
    _jxlHdr.hidden = f != FC_FORMAT_JXL;
    _hdr.hidden = f == FC_FORMAT_JXL;
    _hdr.enabled = f == FC_FORMAT_JPEG;
    _gamut.enabled = _color.indexOfSelectedItem != FC_COLOR_NEVER;
    _strength.hidden = _sharpen.indexOfSelectedItem == FC_SHARPEN_OFF;
    _folderRow.hidden = _place.indexOfSelectedItem != FC_PLACE_FOLDER;
    _folderLabel.stringValue = _folder.length ? [_folder stringByAbbreviatingWithTildeInPath] : @"No folder chosen";
    _subfolder.enabled = _inSubfolder.state == NSControlStateValueOn;
    const FcExportOptions o = self.options;
    char example[1024];
    const bool usable = fc_app_export_example(&o, example, sizeof example);
    _example.stringValue = @(example) ?: @"";
    _example.textColor = usable ? NSColor.secondaryLabelColor : NSColor.systemRedColor;
    _ok.enabled = usable;
}
// ---- presets
- (void)listPresets {
    if (_chosen && ![presetNames containsObject:_chosen]) _chosen = nil;
    if (_base && ![presetNames containsObject:_base]) _base = nil;
    NSMenu *menu = [NSMenu new];
    if (!_chosen) [menu addItemWithTitle:_base ? [NSString stringWithFormat:@"%@ (changed)", _base] : @"Custom" action:nil keyEquivalent:@""];
    for (NSUInteger i = 0; i < presetNames.count; i++) {
        if (i > 0 && [presetsFixed containsIndex:i - 1] && ![presetsFixed containsIndex:i]) [menu addItem:NSMenuItem.separatorItem];
        NSMenuItem *item = [menu addItemWithTitle:presetNames[i] action:nil keyEquivalent:@""];
        item.tag = i + 1;
    }
    [menu addItem:NSMenuItem.separatorItem];
    const NSUInteger base = _base ? [presetNames indexOfObject:_base] : NSNotFound;
    const bool own = base != NSNotFound && ![presetsFixed containsIndex:base];
    if (own && !_chosen) [menu addItemWithTitle:[NSString stringWithFormat:@"Update “%@”", _base] action:nil keyEquivalent:@""].tag = -3;
    [menu addItemWithTitle:@"Save as Preset…" action:nil keyEquivalent:@""].tag = -1;
    if (own) [menu addItemWithTitle:[NSString stringWithFormat:@"Delete “%@”…", _base] action:nil keyEquivalent:@""].tag = -2;
    const NSUInteger at = _chosen ? [presetNames indexOfObject:_chosen] : NSNotFound;
    _preset.menu = menu;
    if (_chosen) [_preset selectItemWithTag:at + 1]; else [_preset selectItemAtIndex:0];
    // Those that come with the app have only the files; one's own has both.
    if (at != NSNotFound && [presetsFixed containsIndex:at]) _presetNote.stringValue = @"Sets only what is under Files. Where files go stays as it is.";
    else if (_chosen) _presetNote.stringValue = @"Keeps everything below, where files go and the files.";
    else if (own) _presetNote.stringValue = [NSString stringWithFormat:@"Changed since “%@” was chosen. Update saves everything below into it.", _base];
    else _presetNote.stringValue = @"Save as Preset keeps everything below, where files go and the files.";
}
// Shows a preset. Those that come with the app leave the place and names alone.
- (void)showPreset:(NSUInteger)at {
    FcExportOptions o = ((const FcExportOptions *)presetOptions.bytes)[at];
    if ([presetsFixed containsIndex:at]) {
        const FcExportOptions now = self.options;
        o.place = now.place;
        memcpy(o.folder, now.folder, sizeof o.folder);
        o.in_subfolder = now.in_subfolder;
        memcpy(o.subfolder, now.subfolder, sizeof o.subfolder);
        memcpy(o.pattern, now.pattern, sizeof o.pattern);
        o.existing = now.existing;
    }
    [self show:o];
}
- (void)choosePreset:(id)sender {
    const NSInteger tag = _preset.selectedItem.tag;
    if (tag > 0) {
        _chosen = _base = presetNames[tag - 1];
        [self showPreset:tag - 1];
    }
    [self listPresets]; // the menu shows the preset again, rather than the action
    if (tag == -1) [self savePreset];
    if (tag == -2) [self deletePreset];
    if (tag == -3) [self updatePreset];
    if (_keeps) [self remember];
}
- (void)savePreset {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Save these export settings as a preset";
    alert.informativeText = @"To change a preset you have, use Update in the menu instead.";
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 230, 24)];
    field.placeholderString = @"Name";
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSString *name = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!name.length) return;
    FcExportOptions o = self.options;
    const char *why = fc_app_export_preset(name.UTF8String, &o, false);
    if (why) return [self complain:@(why)];
    for (NSString *n in presetNames) if ([n caseInsensitiveCompare:name] == NSOrderedSame) _chosen = _base = n;
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)updatePreset {
    FcExportOptions o = self.options;
    NSString *name = _base;
    const char *why = fc_app_export_preset(name.UTF8String, &o, true);
    if (why) return [self complain:@(why)];
    _chosen = _base = name;
    [self listPresets];
    if (_keeps) [self remember];
}
- (void)deletePreset {
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Delete the preset “%@”?", _base];
    alert.informativeText = @"It is moved to the Trash.";
    [alert addButtonWithTitle:@"Delete"].hasDestructiveAction = YES;
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    const char *why = fc_app_export_preset(_base.UTF8String, NULL, false);
    if (why) [self complain:@(why)];
}
- (void)complain:(NSString *)why {
    NSAlert *alert = [NSAlert new];
    alert.messageText = why;
    [alert runModal];
}
- (void)remember {
    const FcExportOptions o = self.options;
    NSUserDefaults *saved = NSUserDefaults.standardUserDefaults;
    [saved setInteger:o.format forKey:@"exportFormat"];
    [saved setDouble:o.quality forKey:@"exportQuality"];
    [saved setBool:o.lossless forKey:@"exportLossless"];
    [saved setInteger:o.include forKey:@"exportInclude"];
    [saved setInteger:o.resize forKey:@"exportResize"];
    [saved setFloat:o.size forKey:@"exportSize"];
    [saved setBool:o.enlarge forKey:@"exportEnlarge"];
    [saved setInteger:o.sharpen forKey:@"exportSharpen"];
    [saved setInteger:o.strength forKey:@"exportStrength"];
    [saved setInteger:o.color forKey:@"exportColor"];
    [saved setInteger:o.gamut forKey:@"exportGamut"];
    [saved setBool:o.hdr forKey:@"exportHdr"];
    [saved setInteger:o.jxl_hdr forKey:@"exportJxlHdr"];
    [saved setInteger:o.place forKey:@"exportPlace"];
    [saved setObject:@(o.folder) forKey:@"exportFolder"];
    [saved setBool:o.in_subfolder forKey:@"exportInSubfolder"];
    [saved setObject:@(o.subfolder) forKey:@"exportSubfolder"];
    [saved setObject:@(o.pattern) forKey:@"exportPattern"];
    [saved setInteger:o.existing forKey:@"exportExisting"];
    [saved setObject:_chosen forKey:@"exportPreset"];
    [saved setObject:_base forKey:@"exportBase"];
    fc_app_colors_chosen();
}
@end

void fc_export_presets(const FcExportPreset *presets, size_t count) {
    presetNames = [NSMutableArray new];
    presetOptions = [NSMutableData new];
    presetsFixed = [NSMutableIndexSet new];
    for (size_t i = 0; i < count; i++) {
        [presetNames addObject:@(presets[i].name) ?: @"?"];
        [presetOptions appendBytes:&presets[i].options length:sizeof presets[i].options];
        if (presets[i].fixed) [presetsFixed addIndex:i];
    }
    [openOptions listPresets];
    [exportDefaults listPresets];
}

NSView *fc_export_defaults_view(void) {
    if (!exportDefaults) exportDefaults = [ExportOptions new];
    return exportDefaults.box;
}
void fc_export_defaults_reload(void) { [exportDefaults reload]; }
void fc_export_defaults_keep(void) { exportDefaults.keeps = YES; }

bool fc_headless_export(const char *path, const char *preset) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 520, 300) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
        window.releasedWhenClosed = NO;
        window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        ExportOptions *options = [ExportOptions new];
        const NSUInteger at = [presetNames indexOfObject:@(preset)];
        if (at != NSNotFound) {
            options.chosen = presetNames[at];
            [options showPreset:at];
            [options listPresets];
        }
        NSView *content = options.box;
        window.contentView = content;
        [content layoutSubtreeIfNeeded];
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [window.appearance performAsCurrentDrawingAppearance:^{
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}

// The window of the export options, as a sheet.
@interface ExportSheet : NSWindow
@end
@implementation ExportSheet
- (void)cancelExport:(id)sender {
    [self.sheetParent endSheet:self returnCode:NSModalResponseCancel];
}
- (void)confirmExport:(id)sender {
    [self makeFirstResponder:nil]; // takes what is being typed
    [self.sheetParent endSheet:self returnCode:NSModalResponseOK];
}
@end

// Asks for the folder when the options leave it for later.
static void exportToChosenFolder(NSString *directory, FcExportOptions o) {
    static NSURL *last; // this session's choice wins over the RAW's folder
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.directoryURL = last ?: [NSURL fileURLWithPath:directory isDirectory:YES];
    panel.message = @"Choose a folder for the exported files.";
    panel.prompt = @"Export";
    [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        last = panel.URL;
        fc_app_export(panel.URL.fileSystemRepresentation, &o);
        view.dirty = YES;
    }];
}

void fc_show_export_dialog(const char *directory, const char *message) {
    if (!view) return;
    NSString *dir = @(directory), *text = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        ExportOptions *options = [ExportOptions new];
        openOptions = options;
        ExportSheet *sheet = [[ExportSheet alloc] initWithContentRect:NSMakeRect(0, 0, 520, 400) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
        sheet.releasedWhenClosed = NO;
        NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:nil action:nil];
        cancel.keyEquivalent = @"\e";
        NSButton *ok = [NSButton buttonWithTitle:@"Export" target:nil action:nil];
        ok.keyEquivalent = @"\r";
        options.ok = ok;
        cancel.target = ok.target = sheet;
        cancel.action = @selector(cancelExport:);
        ok.action = @selector(confirmExport:);
        NSStackView *buttons = [NSStackView stackViewWithViews:@[ cancel, ok ]];
        NSMutableArray *views = [NSMutableArray new];
        if (text.length) {
            NSTextField *title = [NSTextField labelWithString:text];
            title.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
            [views addObject:title];
        }
        [views addObjectsFromArray:@[ options.box, buttons ]];
        NSStackView *content = [NSStackView stackViewWithViews:views];
        content.orientation = NSUserInterfaceLayoutOrientationVertical;
        content.alignment = NSLayoutAttributeCenterX;
        content.edgeInsets = NSEdgeInsetsMake(16, 0, 16, 0);
        content.spacing = 4;
        [buttons.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20].active = YES;
        sheet.contentView = content;
        [options update:nil];
        [content layoutSubtreeIfNeeded];
        [sheet setContentSize:content.fittingSize];
        [front() beginSheet:sheet completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return; // `options` stays alive through this block
            [options remember];
            const FcExportOptions o = options.options;
            if (o.place == FC_PLACE_LATER) return exportToChosenFolder(dir, o);
            fc_app_export("", &o);
            view.dirty = YES;
        }];
    });
}

static NSAlert *existingAlert(NSString *path, bool batch, bool more) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"“%@” is already in “%@”", path.lastPathComponent, path.stringByDeletingLastPathComponent.lastPathComponent];
    alert.informativeText = @"Add a number to the new file to keep both, or replace the one that is there.";
    [alert addButtonWithTitle:@"Add a Number"];
    [alert addButtonWithTitle:@"Replace"].hasDestructiveAction = YES;
    if (batch) [alert addButtonWithTitle:@"Skip"];
    [alert addButtonWithTitle:batch ? @"Stop Exporting" : @"Cancel"].keyEquivalent = @"\e";
    if (more) {
        alert.showsSuppressionButton = YES;
        alert.suppressionButton.title = @"Do the same for the rest of this export";
    }
    return alert;
}

void fc_ask_existing(const char *path, bool batch, bool more) {
    if (!view) {
        fprintf(stderr, "%s is there already, so the export was stopped. Say what to do with exportanswer first\n", path);
        return fc_app_existing(-1, false);
    }
    NSString *file = @(path) ?: @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = existingAlert(file, batch, more);
        [NSApp requestUserAttention:NSInformationalRequest]; // the export waits
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            const int answer = r == NSAlertFirstButtonReturn ? FC_EXISTING_NUMBER : r == NSAlertSecondButtonReturn ? FC_EXISTING_REPLACE
                : r == NSAlertThirdButtonReturn && batch ? FC_EXISTING_SKIP : -1;
            fc_app_existing(answer, more && alert.suppressionButton.state == NSControlStateValueOn);
            view.dirty = YES;
        }];
    });
}

bool fc_headless_ask_existing(const char *path, bool batch) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSAlert *alert = existingAlert(@"/Scans/Roll 12/Exports/B0002669.jpg", batch, batch);
        alert.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [alert layout];
        NSView *content = alert.window.contentView;
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [alert.window.appearance performAsCurrentDrawingAppearance:^{
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}
