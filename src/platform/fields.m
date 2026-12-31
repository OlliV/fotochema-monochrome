// A small window with fields to fill in. What they mean is up to the app.
#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "map.h"
#import "platform.h"
#import "text_keys.h"

static const CGFloat kControlWidth = 270;

@interface FlippedView : NSView
@end
@implementation FlippedView
- (BOOL)isFlipped { return YES; }
@end

/// Marks what was changed, as the red dots elsewhere do.
@interface DotButton : NSButton
@end
@implementation DotButton
- (void)drawRect:(NSRect)dirty {
    const NSRect b = self.bounds;
    const CGFloat size = self.highlighted ? 8 : 6;
    [[NSColor colorWithSRGBRed:0.93 green:0.36 blue:0.25 alpha:1] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMidX(b) - size / 2, NSMidY(b) - size / 2, size, size)] fill];
}
@end

@interface FieldsWindow : NSPanel <NSComboBoxDataSource, NSComboBoxDelegate, NSWindowDelegate>
@property(nonatomic) NSMutableArray<NSControl *> *controls; // tagged with their index
@property(nonatomic) NSMutableArray<DotButton *> *dots;
@property(nonatomic) NSMutableIndexSet *changed; // what the app will save
@property(nonatomic) NSMutableArray<NSString *> *values;    // what the app has
@property(nonatomic) NSMutableArray<NSArray<NSString *> *> *all, *matching;
@property(nonatomic) NSMutableIndexSet *picks; // FC_FIELD_PICK: typing leaves the list alone
@property(nonatomic) NSArray<NSButton *> *buttons; // for commands
@property(nonatomic) NSButton *ok, *cancel;
@property(nonatomic) NSMutableIndexSet *mixed;   // where several pictures differ
@property(nonatomic) NSMutableIndexSet *refused; // what is in these makes no sense
@property(nonatomic) BOOL open;
@property(nonatomic) NSInteger typed; // the field that has been typed in, or -1
@end

static FieldsWindow *window;
static NSString *const kMixed = @"Several values";

@implementation FieldsWindow

- (instancetype)initWithFields:(const FcField *)fields count:(size_t)count buttons:(size_t)buttonCount {
    self = [super initWithContentRect:NSMakeRect(0, 0, 440, 400)
                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskUtilityWindow
                              backing:NSBackingStoreBuffered defer:YES];
    self.releasedWhenClosed = NO;
    self.floatingPanel = YES;
    self.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.delegate = self;
    _controls = [NSMutableArray new];
    _dots = [NSMutableArray new];
    _changed = [NSMutableIndexSet new];
    _values = [NSMutableArray new];
    _all = [NSMutableArray new];
    _matching = [NSMutableArray new];
    _typed = -1;
    _picks = [NSMutableIndexSet new];
    _refused = [NSMutableIndexSet new];
    _mixed = [NSMutableIndexSet new];

    NSGridView *grid = [NSGridView gridViewWithNumberOfColumns:3 rows:0];
    grid.rowSpacing = 6;
    grid.columnSpacing = 3;
    for (size_t i = 0; i < count; i++) {
        if (fields[i].group) {
            NSTextField *heading = [NSTextField labelWithString:@(fields[i].group)];
            heading.font = [NSFont boldSystemFontOfSize:NSFont.systemFontSize];
            NSGridRow *row = [grid addRowWithViews:@[ heading ]];
            [row mergeCellsInRange:NSMakeRange(0, 3)];
            [row cellAtIndex:0].xPlacement = NSGridCellPlacementLeading;
            if (i > 0) row.topPadding = 10;
        }
        NSControl *control = [self controlFor:&fields[i]];
        control.tag = i;
        control.accessibilityLabel = @(fields[i].label);
        NSView *shown = control;
        if (fields[i].kind == FC_FIELD_PLACE) {
            NSButton *map = [NSButton buttonWithTitle:@"Map…" target:self action:@selector(openMap:)];
            map.toolTip = @"Pick the place on a map from Apple, which needs an internet connection";
            map.tag = i;
            [map setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
            NSStackView *both = [NSStackView stackViewWithViews:@[ control, map ]];
            both.spacing = 6;
            shown = both;
        }
        [shown.widthAnchor constraintEqualToConstant:kControlWidth].active = YES;
        [_controls addObject:control];
        [_values addObject:@""];
        [_all addObject:@[]];
        [_matching addObject:@[]];
        if (fields[i].kind == FC_FIELD_PICK) [_picks addIndex:i];
        if ([control isKindOfClass:NSComboBox.class]) ((NSComboBox *)control).dataSource = self; // asks for its rows at once
        NSTextField *label = [NSTextField labelWithString:@(fields[i].label)];
        label.textColor = NSColor.secondaryLabelColor;
        NSGridRow *row = [grid addRowWithViews:@[ label, [self dotFor:&fields[i] at:i], shown ]];
        if (fields[i].kind == FC_FIELD_PARAGRAPH) {
            row.rowAlignment = NSGridRowAlignmentFirstBaseline;
            [row cellAtIndex:1].rowAlignment = NSGridRowAlignmentNone;
            [row cellAtIndex:1].yPlacement = NSGridCellPlacementTop;
        }
        else row.yPlacement = NSGridCellPlacementCenter;
    }
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    grid.translatesAutoresizingMaskIntoConstraints = NO;
    for (size_t i = 0; i + 1 < count; i++) _controls[i].nextKeyView = _controls[i + 1];
    _controls[count - 1].nextKeyView = _controls[0];

    FlippedView *page = [FlippedView new];
    page.translatesAutoresizingMaskIntoConstraints = NO;
    [page addSubview:grid];
    NSScrollView *scroll = [NSScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    scroll.documentView = page;
    NSMutableArray<NSButton *> *buttons = [NSMutableArray new];
    for (size_t i = 0; i < buttonCount; i++) [buttons addObject:[NSButton buttonWithTitle:@"" target:self action:@selector(press:)]];
    _buttons = buttons;
    NSStackView *row = [NSStackView stackViewWithViews:buttons];
    row.spacing = 10;
    _ok = [NSButton buttonWithTitle:@"OK" target:self action:@selector(ok:)];
    _ok.keyEquivalent = @"\r";
    _cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancel:)];
    _cancel.keyEquivalent = @"\e";
    [_ok.widthAnchor constraintGreaterThanOrEqualToConstant:76].active = YES;
    [_cancel.widthAnchor constraintGreaterThanOrEqualToConstant:76].active = YES;
    NSView *content = self.contentView;
    [content addSubview:scroll];
    for (NSView *b in @[ row, _cancel, _ok ]) {
        b.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:b];
    }
    [NSLayoutConstraint activateConstraints:@[
        [grid.topAnchor constraintEqualToAnchor:page.topAnchor constant:14],
        [grid.bottomAnchor constraintEqualToAnchor:page.bottomAnchor constant:-14],
        [grid.leadingAnchor constraintEqualToAnchor:page.leadingAnchor constant:18],
        [grid.trailingAnchor constraintEqualToAnchor:page.trailingAnchor constant:-18],
        [page.topAnchor constraintEqualToAnchor:scroll.contentView.topAnchor],
        [page.leadingAnchor constraintEqualToAnchor:scroll.contentView.leadingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:content.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:row.topAnchor constant:-10],
        [row.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [_ok.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],
        [_cancel.trailingAnchor constraintEqualToAnchor:_ok.leadingAnchor constant:-10],
        [row.bottomAnchor constraintEqualToAnchor:_ok.topAnchor constant:-12],
        [_ok.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-14],
        [_cancel.centerYAnchor constraintEqualToAnchor:_ok.centerYAnchor],
    ]];
    const NSSize need = page.fittingSize;
    const CGFloat room = NSScreen.mainScreen ? NSScreen.mainScreen.visibleFrame.size.height - 60 : 900;
    const CGFloat height = need.height + row.fittingSize.height + _ok.fittingSize.height + 36;
    [self setContentSize:NSMakeSize(need.width, MIN(height, room))];
    self.contentMinSize = NSMakeSize(need.width, 240);
    self.contentMaxSize = NSMakeSize(need.width, height);
    return self;
}

- (NSButton *)dotFor:(const FcField *)f at:(NSInteger)i {
    DotButton *dot = [DotButton buttonWithTitle:@"" target:self action:@selector(takeBack:)];
    dot.bordered = NO;
    dot.refusesFirstResponder = YES;
    dot.tag = i;
    dot.hidden = YES;
    dot.toolTip = @"Changed. Click to keep it as it was";
    dot.accessibilityLabel = [NSString stringWithFormat:@"Keep %s as it was", f->label];
    [dot.widthAnchor constraintEqualToConstant:14].active = YES;
    [dot.heightAnchor constraintEqualToConstant:f->kind == FC_FIELD_PARAGRAPH ? 25 : 18].active = YES;
    [_dots addObject:dot];
    return dot;
}

- (NSControl *)controlFor:(const FcField *)f {
    if (f->kind == FC_FIELD_CHOICE) {
        NSPopUpButton *choice = [NSPopUpButton new];
        choice.autoenablesItems = NO;
        choice.target = self;
        choice.action = @selector(choose:);
        return choice;
    }
    NSTextField *field;
    if (f->kind == FC_FIELD_SUGGEST || f->kind == FC_FIELD_PICK) {
        NSComboBox *combo = [NSComboBox new];
        combo.usesDataSource = YES;
        combo.numberOfVisibleItems = f->kind == FC_FIELD_PICK ? 20 : 14; // the short list in full
        field = combo;
    } else {
        field = [NSTextField new];
    }
    field.delegate = self;
    field.placeholderString = @(f->hint);
    if (f->kind == FC_FIELD_PARAGRAPH) {
        field.cell.wraps = YES;
        field.cell.scrollable = NO;
        [field.heightAnchor constraintEqualToConstant:52].active = YES;
    } else {
        field.usesSingleLineMode = YES;
        field.cell.scrollable = YES;
    }
    return field;
}

- (void)show:(NSInteger)i {
    NSControl *control = _controls[i];
    if ([control isKindOfClass:NSPopUpButton.class]) [self showChoice:(NSPopUpButton *)control];
    else if (![control.stringValue isEqual:_values[i]]) control.stringValue = _values[i];
}

/// That they differ is not one of the choices, but stands above them while it is so.
- (void)showChoice:(NSPopUpButton *)choice {
    const BOOL mixed = [_mixed containsIndex:choice.tag];
    const NSInteger at = [choice indexOfItemWithTitle:kMixed];
    if (mixed && at < 0) {
        [choice insertItemWithTitle:kMixed atIndex:0];
        [choice itemAtIndex:0].enabled = NO;
    } else if (!mixed && at >= 0) [choice removeItemAtIndex:at];
    [choice selectItemWithTitle:mixed ? kMixed : _values[choice.tag]];
}

/// The app answers by showing the fields again.
- (void)commit:(NSInteger)i text:(NSString *)text {
    if (!_open) return;
    if (_typed == i) _typed = -1;
    [_refused addIndex:i]; // so that it stays if it is
    if ([text isEqual:_values[i]] || fc_app_field(i, text.UTF8String)) {
        [_refused removeIndex:i];
        [self show:i];
    }
    [self mark:i];
    fc_request_redraw();
}
/// Red text for what makes no sense, and a dot for what is changed or being so.
- (void)mark:(NSInteger)i {
    NSText *editor = _typed == i ? _controls[i].currentEditor : nil;
    _dots[i].hidden = !([_changed containsIndex:i] || [_refused containsIndex:i] || (editor && ![editor.string isEqual:_values[i]]));
    if ([_controls[i] isKindOfClass:NSTextField.class]) ((NSTextField *)_controls[i]).textColor = [_refused containsIndex:i] ? NSColor.systemRedColor : NSColor.controlTextColor;
}
- (void)endTyping {
    if ([self.firstResponder isKindOfClass:NSText.class]) [self makeFirstResponder:nil];
}

- (void)takeBack:(NSButton *)sender {
    if (!_open) return;
    const NSInteger i = sender.tag;
    NSControl *control = _controls[i];
    const BOOL typing = control.currentEditor != nil;
    if (typing) [control abortEditing]; // which doesn't commit it
    if (_typed == i) _typed = -1;
    [_refused removeIndex:i];
    fc_app_field_back(i);
    [self show:i];
    [self mark:i];
    if (typing) [self makeFirstResponder:control];
    fc_request_redraw();
}
- (void)choose:(NSPopUpButton *)sender { [self commit:sender.tag text:sender.titleOfSelectedItem]; }
- (void)press:(NSButton *)sender {
    [self endTyping];
    [_refused removeAllIndexes];
    fc_app_command((int)sender.tag);
    fc_request_redraw();
}
- (void)openMap:(NSButton *)sender {
    const NSInteger i = sender.tag;
    [self endTyping];
    pickPlace(self, _values[i], ^(NSString *place) { [self commit:i text:place]; });
}
- (void)ok:(id)sender {
    [self endTyping];
    if (_refused.count > 0) {
        NSBeep();
        [self makeFirstResponder:_controls[_refused.firstIndex]];
        return;
    }
    [self finish:true];
}
- (void)cancel:(id)sender { [self finish:false]; }
- (void)finish:(bool)ok {
    if (!_open) return;
    [self dismiss];
    fc_app_fields_done(ok);
    fc_request_redraw();
}
- (void)dismiss {
    _open = NO; // from here on nothing is told to the app
    if (self.attachedSheet) [self endSheet:self.attachedSheet returnCode:NSModalResponseCancel];
    [self makeFirstResponder:nil];
    [self orderOut:nil];
}
- (BOOL)windowShouldClose:(NSWindow *)w { return [self finish:false], NO; }

// ---- typing

- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSText *editor = [self.firstResponder isKindOfClass:NSText.class] ? (NSText *)self.firstResponder : nil;
    if (editor && textKey(editor, e)) return YES;
    if ((e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand && [e.charactersIgnoringModifiers isEqual:@"w"]) return [self performClose:nil], YES;
    return [super performKeyEquivalent:e];
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    NSControl *control = n.object;
    [self commit:control.tag text:control.stringValue];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
    // Return is for a new line in a paragraph, and for OK elsewhere.
    if (command != @selector(insertNewline:)) return NO;
    if (control.cell.wraps) return [text insertNewlineIgnoringFieldEditor:nil], YES;
    // An open list takes it first.
    if ([control isKindOfClass:NSComboBox.class] && [control.cell isAccessibilityExpanded]) return NO;
    return [self ok:nil], YES;
}
- (void)cancelOperation:(id)sender { [self finish:false]; }
- (void)controlTextDidChange:(NSNotification *)n {
    NSControl *control = n.object;
    _typed = control.tag;
    [self mark:control.tag];
    if (![control isKindOfClass:NSComboBox.class] || [_picks containsIndex:control.tag]) return;
    NSComboBox *combo = (NSComboBox *)control;
    [self match:control.tag words:control.currentEditor.string];
    const BOOL any = control.currentEditor.string.length > 0 && _matching[control.tag].count > 0;
    // Closed first, as it doesn't change its size while open.
    [combo.cell setAccessibilityExpanded:NO];
    [combo reloadData];
    if (any && self.visible && _open) [combo.cell setAccessibilityExpanded:YES];
}

/// Suggestions with all the words in them.
- (void)match:(NSInteger)i words:(NSString *)text {
    NSArray *words = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    if (words.count == 0) {
        _matching[i] = _all[i];
        return;
    }
    _matching[i] = [_all[i] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *s, NSDictionary *b) {
        for (NSString *word in words) if (![s localizedStandardContainsString:word]) return NO;
        return YES;
    }]];
}
- (void)comboBoxWillPopUp:(NSNotification *)n {
    NSComboBox *combo = n.object;
    if (_typed == combo.tag) return;
    _matching[combo.tag] = _all[combo.tag];
    [combo reloadData];
}
- (void)comboBoxSelectionDidChange:(NSNotification *)n {
    NSComboBox *combo = n.object;
    const NSInteger at = combo.indexOfSelectedItem, i = combo.tag;
    if (at < 0 || at >= (NSInteger)_matching[i].count) return;
    _typed = i; // until the list is closed or the field is left
}
- (void)comboBoxWillDismiss:(NSNotification *)n {
    NSComboBox *combo = n.object;
    const NSInteger at = combo.indexOfSelectedItem, i = combo.tag;
    if (at < 0 || at >= (NSInteger)_matching[i].count) return;
    NSString *picked = _matching[i][at];
    // It is only put into the field after this.
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([combo.stringValue isEqual:picked]) [self commit:i text:picked];
    });
}
- (NSInteger)numberOfItemsInComboBox:(NSComboBox *)combo { return _matching[combo.tag].count; }
- (id)comboBox:(NSComboBox *)combo objectValueForItemAtIndex:(NSInteger)at { return at >= 0 && at < (NSInteger)_matching[combo.tag].count ? _matching[combo.tag][at] : nil; }
- (NSUInteger)comboBox:(NSComboBox *)combo indexOfItemWithStringValue:(NSString *)text { return [_matching[combo.tag] indexOfObject:text]; }

@end

// ---- called by the app ------------------------------------------------------

void fc_show_fields(const char *title, const FcField *fields, size_t count, const FcFieldsButton *buttons, size_t button_count) {
    if (!window) {
        if (count == 0) return;
        [NSApplication sharedApplication];
        window = [[FieldsWindow alloc] initWithFields:fields count:count buttons:button_count];
    }
    window.title = @(title) ?: @"";
    for (size_t i = 0; i < MIN(button_count, window.buttons.count); i++) {
        NSButton *b = window.buttons[i];
        b.title = @(buttons[i].title);
        b.toolTip = @(buttons[i].help);
        b.tag = buttons[i].command;
        b.enabled = buttons[i].enabled;
    }
    const BOOL opening = !window.open;
    if (opening) {
        window.open = YES;
        window.typed = -1;
        [window.refused removeAllIndexes];
    }
    for (size_t i = 0; i < MIN(count, window.controls.count); i++) {
        window.values[i] = @(fields[i].value) ?: @"";
        if (fields[i].mixed) [window.mixed addIndex:i];
        else [window.mixed removeIndex:i];
        if (fields[i].changed) [window.changed addIndex:i];
        else [window.changed removeIndex:i];
        if ([window.controls[i] isKindOfClass:NSTextField.class]) ((NSTextField *)window.controls[i]).placeholderString = @(fields[i].hint);
        if (window.typed == (NSInteger)i || [window.refused containsIndex:i]) continue;
        [window show:i];
        [window mark:i];
    }
    if (!opening || NSApp.activationPolicy != NSApplicationActivationPolicyRegular) return;
    static BOOL placed;
    if (!placed) {
        placed = YES;
        NSWindow *main = NSApp.mainWindow;
        if (main) [window setFrameTopLeftPoint:NSMakePoint(NSMinX(main.frame) + 60, NSMaxY(main.frame) - 80)];
        else [window center];
        [window setFrameAutosaveName:@"Fields"];
    }
    [window makeFirstResponder:window.controls[0]];
    [window makeKeyAndOrderFront:nil];
}

void fc_suggest(size_t i, const char *const *values, size_t count) {
    if (!window || i >= window.controls.count) return;
    NSMutableArray<NSString *> *list = [NSMutableArray arrayWithCapacity:count];
    for (size_t k = 0; k < count; k++) {
        NSString *s = @(values[k]);
        if (s) [list addObject:s];
    }
    NSControl *control = window.controls[i];
    if ([control isKindOfClass:NSPopUpButton.class]) {
        NSPopUpButton *choice = (NSPopUpButton *)control;
        [choice removeAllItems];
        [choice addItemsWithTitles:list];
        [window showChoice:choice];
    } else if ([control isKindOfClass:NSComboBox.class]) {
        window.all[i] = list;
        if (window.typed != (NSInteger)i) window.matching[i] = list;
        [(NSComboBox *)control reloadData];
    }
}

bool fc_fields_open(void) { return window.open; }
void fc_close_fields(void) { [window dismiss]; }
void fc_attend_fields(void) {
    NSBeep();
    [window makeKeyAndOrderFront:nil];
}

bool fc_headless_fields(const char *path) {
    if (!window) return false;
    @autoreleasepool {
        NSView *content = window.contentView;
        [content layoutSubtreeIfNeeded];
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [window.appearance performAsCurrentDrawingAppearance:^{
            // The window draws what is behind.
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}
