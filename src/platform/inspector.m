// A window with what is written in the original file. Only to be looked at.
#import <AppKit/AppKit.h>
#import "platform.h"
#import "text_keys.h"

/// A tag, or the heading of a group if it has no name.
@interface InspectorRow : NSObject
@property(nonatomic) NSString *group, *name, *value;
@end
@implementation InspectorRow
@end

@interface InspectorTable : NSTableView
@end

@interface InspectorWindow : NSPanel <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic) NSArray<InspectorRow *> *all, *shown; // `shown` has the headings
@property(nonatomic) InspectorTable *table;
@property(nonatomic) NSSearchField *search;
@property(nonatomic) NSTextField *note;
@property(nonatomic) NSString *told; // instead of rows
@property(nonatomic) BOOL open;
- (void)copyRows;
@end

static InspectorWindow *inspector;

@implementation InspectorTable
- (void)copy:(id)sender { [inspector copyRows]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item { return item.action != @selector(copy:) || self.selectedRowIndexes.count > 0 || self.clickedRow >= 0; }
@end

@implementation InspectorWindow

- (instancetype)init {
    self = [super initWithContentRect:NSMakeRect(0, 0, 520, 640)
                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskUtilityWindow
                              backing:NSBackingStoreBuffered defer:YES];
    self.releasedWhenClosed = NO;
    self.floatingPanel = YES;
    self.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.contentMinSize = NSMakeSize(340, 200);

    _search = [NSSearchField new];
    _search.placeholderString = @"Find a tag or value";
    _search.delegate = self;

    _table = [InspectorTable new];
    _table.dataSource = self;
    _table.delegate = self;
    _table.allowsMultipleSelection = YES;
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.floatsGroupRows = YES;
    _table.rowHeight = 18;
    _table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    _table.accessibilityLabel = @"RAW metadata";
    for (NSString *title in @[ @"Tag", @"Value" ]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:title];
        column.title = title;
        column.minWidth = 80;
        column.width = [title isEqual:@"Tag"] ? 190 : 300;
        column.editable = NO;
        [_table addTableColumn:column];
    }
    NSMenu *menu = [NSMenu new];
    [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""].target = _table;
    _table.menu = menu;

    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.documentView = _table;

    _note = [NSTextField wrappingLabelWithString:@""];
    _note.alignment = NSTextAlignmentCenter;
    _note.textColor = NSColor.secondaryLabelColor;
    _note.selectable = NO;

    NSView *content = self.contentView;
    for (NSView *v in @[ _search, scroll, _note ]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:v];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_search.topAnchor constraintEqualToAnchor:content.topAnchor constant:10],
        [_search.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:10],
        [_search.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-10],
        [scroll.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:10],
        [scroll.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [_note.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor],
        [_note.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:30],
        [_note.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-30],
    ]];
    self.initialFirstResponder = _table;
    return self;
}

/// Show the rows with all the words in them, under the headings of their groups.
- (void)filter {
    NSArray *words = [[_search.stringValue componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    NSMutableArray<InspectorRow *> *shown = [NSMutableArray new];
    NSString *group = nil;
    for (InspectorRow *row in _all) {
        BOOL fits = YES;
        for (NSString *word in words) fits = fits && ([row.name localizedStandardContainsString:word] || [row.value localizedStandardContainsString:word] || [row.group localizedStandardContainsString:word]);
        if (!fits) continue;
        if (![row.group isEqual:group]) {
            InspectorRow *heading = [InspectorRow new];
            heading.group = group = row.group;
            [shown addObject:heading];
        }
        [shown addObject:row];
    }
    _shown = shown;
    _note.stringValue = _told.length > 0 ? _told : shown.count > 0 ? @"" : _all.count > 0 ? @"Nothing found" : @"This file has no metadata";
    _note.hidden = _note.stringValue.length == 0;
    [_table deselectAll:nil];
    [_table reloadData];
}

- (void)copyRows {
    NSIndexSet *rows = _table.selectedRowIndexes;
    const NSInteger clicked = _table.clickedRow;
    if (clicked >= 0 && ![rows containsIndex:clicked]) rows = [NSIndexSet indexSetWithIndex:clicked];
    NSMutableArray<InspectorRow *> *chosen = [NSMutableArray new];
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        if (i < self.shown.count && self.shown[i].name) [chosen addObject:self.shown[i]];
    }];
    if (chosen.count == 0) return;
    NSMutableArray<NSString *> *lines = [NSMutableArray new];
    // One is most likely wanted for its value.
    for (InspectorRow *row in chosen) [lines addObject:chosen.count == 1 ? row.value : [NSString stringWithFormat:@"%@\t%@", row.name, row.value]];
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:[lines componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
}

- (void)close {
    _open = NO;
    [super close];
}
- (void)cancelOperation:(id)sender { [self close]; }

// The menus are about the picture, so the window takes what is for itself.
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSText *editor = [self.firstResponder isKindOfClass:NSText.class] ? (NSText *)self.firstResponder : nil;
    if (editor && textKey(editor, e)) return YES;
    if ((e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl)) == NSEventModifierFlagCommand) {
        NSString *key = e.charactersIgnoringModifiers.lowercaseString;
        if ([key isEqual:@"w"]) return [self close], YES;
        if ([key isEqual:@"f"]) return [self makeFirstResponder:_search], YES;
        if ([key isEqual:@"c"]) return [self copyRows], YES;
        if ([key isEqual:@"a"]) return [_table selectAll:nil], YES;
    }
    return [super performKeyEquivalent:e];
}
- (void)controlTextDidChange:(NSNotification *)n { [self filter]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
    if (command != @selector(cancelOperation:) || _search.stringValue.length > 0) return NO; // which empties it
    return [self close], YES;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return _shown.count; }
- (BOOL)tableView:(NSTableView *)table isGroupRow:(NSInteger)i { return !_shown[i].name; }
- (BOOL)tableView:(NSTableView *)table shouldSelectRow:(NSInteger)i { return _shown[i].name != nil; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)i {
    InspectorRow *row = _shown[i];
    NSString *kind = column ? column.identifier : @"Group";
    NSTableCellView *cell = [table makeViewWithIdentifier:kind owner:self];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = kind;
        NSTextField *label = [NSTextField labelWithString:@""];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        label.font = column ? [NSFont systemFontOfSize:NSFont.smallSystemFontSize] : [NSFont boldSystemFontOfSize:NSFont.smallSystemFontSize];
        if ([kind isEqual:@"Tag"]) label.textColor = NSColor.secondaryLabelColor;
        [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:label];
        cell.textField = label;
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
            [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-2],
            [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    NSString *text = !column ? row.group : [kind isEqual:@"Tag"] ? row.name : row.value;
    cell.textField.stringValue = text;
    cell.toolTip = column ? text : nil;
    return cell;
}

@end

// ---- called by the app ------------------------------------------------------

void fc_show_inspector(const char *title, const FcInspectorRow *rows, size_t count, const char *note, bool front) {
    if (!inspector) {
        [NSApplication sharedApplication];
        inspector = [InspectorWindow new];
    }
    NSMutableArray<InspectorRow *> *all = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0; i < count; i++) {
        InspectorRow *row = [InspectorRow new];
        row.group = @(rows[i].group) ?: @"";
        row.name = @(rows[i].name) ?: @"";
        row.value = @(rows[i].value) ?: @"";
        [all addObject:row];
    }
    inspector.title = @(title) ?: @"";
    inspector.all = all;
    inspector.told = @(note) ?: @"";
    [inspector filter]; // the words stay, to compare pictures
    inspector.open = YES;
    if (!front || NSApp.activationPolicy != NSApplicationActivationPolicyRegular) return;
    static BOOL placed;
    if (!placed) {
        placed = YES;
        NSWindow *main = NSApp.mainWindow;
        if (main) [inspector setFrameTopLeftPoint:NSMakePoint(NSMinX(main.frame) + 90, NSMaxY(main.frame) - 110)];
        else [inspector center];
        [inspector setFrameAutosaveName:@"Inspector"];
    }
    [inspector makeKeyAndOrderFront:nil];
}

bool fc_inspector_open(void) { return inspector.open; }

bool fc_headless_inspector(const char *path) {
    if (!inspector) return false;
    @autoreleasepool {
        NSView *content = inspector.contentView;
        [content layoutSubtreeIfNeeded];
        NSBitmapImageRep *image = [content bitmapImageRepForCachingDisplayInRect:content.bounds];
        [inspector.appearance performAsCurrentDrawingAppearance:^{
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:image];
            [NSColor.windowBackgroundColor setFill];
            NSRectFill(content.bounds);
            [content cacheDisplayInRect:content.bounds toBitmapImageRep:image];
        }];
        return [[image representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
    }
}

// ---- XMP --------------------------------------------------------------------
// Not by ImageIO, which refuses packets with single quotes, as Leaf and Hasselblad write.

static BOOL isRdf(NSXMLNode *node, NSString *name) {
    return [node.localName isEqual:name] && [node.URI isEqual:@"http://www.w3.org/1999/02/22-rdf-syntax-ns#"];
}
static NSArray<NSXMLElement *> *elementsIn(NSXMLElement *e) {
    return [e.children filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSXMLNode *n, NSDictionary *b) { return n.kind == NSXMLElementKind; }]] ?: @[];
}

static void tellProperty(NSXMLElement *e, NSString *path, FcXmpFn found, void *context);

/// The properties of a structure, or of the packet itself if `path` is empty.
static void tellFields(NSXMLElement *e, NSString *path, FcXmpFn found, void *context) {
    for (NSXMLNode *a in e.attributes) {
        if ([a.prefix isEqual:@"rdf"] || [a.prefix isEqual:@"xml"]) continue;
        found(context, [path stringByAppendingString:a.name].UTF8String, (a.stringValue ?: @"").UTF8String);
    }
    for (NSXMLElement *inner in elementsIn(e)) tellProperty(inner, [path stringByAppendingString:inner.name], found, context);
}

static void tellProperty(NSXMLElement *e, NSString *path, FcXmpFn found, void *context) {
    NSArray<NSXMLElement *> *inner = elementsIn(e);
    NSXMLElement *first = inner.firstObject;
    if (first && (isRdf(first, @"Bag") || isRdf(first, @"Seq") || isRdf(first, @"Alt"))) {
        NSUInteger i = 0;
        for (NSXMLElement *item in elementsIn(first)) {
            NSString *language = [item attributeForName:@"xml:lang"].stringValue;
            tellProperty(item, [NSString stringWithFormat:@"%@[%@]", path, language ?: @(i + 1).stringValue], found, context);
            i++;
        }
        return;
    }
    NSString *within = [path stringByAppendingString:@"/"];
    if (first) return tellFields(isRdf(first, @"Description") ? first : e, within, found, context);
    NSString *value = [e attributeForName:@"rdf:resource"].stringValue ?: [e.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    // A structure can also be all attributes.
    BOOL fields = NO;
    for (NSXMLNode *a in e.attributes) fields = fields || !([a.prefix isEqual:@"rdf"] || [a.prefix isEqual:@"xml"]);
    if (fields) tellFields(e, within, found, context);
    if (!fields || value.length > 0) found(context, path.UTF8String, (value ?: @"").UTF8String);
}

void fc_xmp_tags(const char *packet, size_t size, FcXmpFn found, void *context) {
    @autoreleasepool {
        // Some leave zeros after it, which no XML may have.
        while (size > 0 && packet[size - 1] == 0) size--;
        if (size == 0) return;
        NSData *data = [NSData dataWithBytesNoCopy:(void *)packet length:size freeWhenDone:NO];
        NSXMLDocument *document = [[NSXMLDocument alloc] initWithData:data options:NSXMLNodeLoadExternalEntitiesNever error:NULL];
        NSXMLElement *root = document.rootElement;
        if (!root) return;
        NSArray<NSXMLElement *> *candidates = isRdf(root, @"RDF") ? @[ root ] : elementsIn(root);
        for (NSXMLElement *rdf in candidates) {
            if (!isRdf(rdf, @"RDF")) continue;
            for (NSXMLElement *description in elementsIn(rdf)) tellFields(description, @"", found, context);
        }
    }
}
