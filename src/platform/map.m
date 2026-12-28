// Picking a place on a map from Apple, as a sheet. Nothing is asked from the
// network before it is opened.
#import <AppKit/AppKit.h>
#import <MapKit/MapKit.h>
#import "map.h"
#import "platform.h"
#import "text_keys.h"

static const CGFloat kRowHeight = 38;
static const NSUInteger kMostRows = 6;
// What the map showed when a place was last used: "latitude, longitude, height, width".
static const char *const kShown = "map";

@interface MapSheet : NSPanel <MKMapViewDelegate, MKLocalSearchCompleterDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSGestureRecognizerDelegate>
@property(nonatomic) MKMapView *map;
@property(nonatomic) MKPointAnnotation *pin; // nil until there is a place
@property(nonatomic) NSSearchField *field;
@property(nonatomic) NSScrollView *list;
@property(nonatomic) NSTableView *table;
@property(nonatomic) NSLayoutConstraint *listHeight;
@property(nonatomic) NSTextField *status;
@property(nonatomic) NSButton *use;
@property(nonatomic) MKLocalSearchCompleter *completer;
@property(nonatomic) NSArray<MKLocalSearchCompletion *> *found;
@property(nonatomic) MKLocalSearch *search; // the one being waited for
@end

static NSString *textOf(CLLocationCoordinate2D at) { return [NSString stringWithFormat:@"%.6f, %.6f", at.latitude, at.longitude]; }

static BOOL placeIn(NSString *text, CLLocationCoordinate2D *at) {
    double latitude, longitude;
    if (sscanf(text.UTF8String, "%lf, %lf", &latitude, &longitude) != 2) return NO;
    *at = CLLocationCoordinate2DMake(latitude, longitude);
    return CLLocationCoordinate2DIsValid(*at);
}

@implementation MapSheet

- (instancetype)initAt:(NSString *)text {
    self = [super initWithContentRect:NSMakeRect(0, 0, 680, 520)
                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                              backing:NSBackingStoreBuffered defer:YES];
    self.releasedWhenClosed = NO;
    self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.contentMinSize = NSMakeSize(460, 340);

    _map = [MKMapView new];
    _map.delegate = self;
    _map.showsZoomControls = YES;
    _map.showsCompass = YES;
    _map.showsScale = YES;
    _map.pitchEnabled = NO;
    _map.accessibilityLabel = @"Map";
    NSClickGestureRecognizer *click = [[NSClickGestureRecognizer alloc] initWithTarget:self action:@selector(click:)];
    click.delegate = self;
    click.delaysPrimaryMouseButtonEvents = NO;
    [_map addGestureRecognizer:click];

    _field = [NSSearchField new];
    _field.placeholderString = @"Search for a place or an address";
    _field.accessibilityLabel = @"Search for a place";
    _field.delegate = self;

    _completer = [MKLocalSearchCompleter new];
    _completer.delegate = self;
    _found = @[];

    _table = [NSTableView new];
    [_table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"place"]];
    _table.headerView = nil;
    _table.rowHeight = kRowHeight;
    _table.intercellSpacing = NSZeroSize;
    _table.style = NSTableViewStyleFullWidth;
    _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _table.refusesFirstResponder = YES; // typing goes on
    _table.accessibilityLabel = @"Places found";
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.action = @selector(pick:);
    _list = [NSScrollView new];
    _list.documentView = _table;
    _list.hasVerticalScroller = YES;
    _list.autohidesScrollers = YES;
    _list.borderType = NSLineBorder;
    _list.hidden = YES;

    _status = [NSTextField labelWithString:@""];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _status.selectable = YES;
    [_status setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    _use = [NSButton buttonWithTitle:@"Use Place" target:self action:@selector(use:)];
    _use.keyEquivalent = @"\r";
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelOperation:)];
    cancel.keyEquivalent = @"\e";

    NSView *content = self.contentView;
    for (NSView *v in @[ _field, _map, _list, _status, cancel, _use ]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:v];
    }
    _listHeight = [_list.heightAnchor constraintEqualToConstant:0];
    [NSLayoutConstraint activateConstraints:@[
        [_field.topAnchor constraintEqualToAnchor:content.topAnchor constant:14],
        [_field.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [_field.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],
        [_map.topAnchor constraintEqualToAnchor:_field.bottomAnchor constant:10],
        [_map.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [_map.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [_map.bottomAnchor constraintEqualToAnchor:_use.topAnchor constant:-12],
        [_list.topAnchor constraintEqualToAnchor:_field.bottomAnchor constant:2],
        [_list.leadingAnchor constraintEqualToAnchor:_field.leadingAnchor],
        [_list.trailingAnchor constraintEqualToAnchor:_field.trailingAnchor],
        _listHeight,
        [_status.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [_status.trailingAnchor constraintLessThanOrEqualToAnchor:cancel.leadingAnchor constant:-10],
        [_status.centerYAnchor constraintEqualToAnchor:_use.centerYAnchor],
        [cancel.trailingAnchor constraintEqualToAnchor:_use.leadingAnchor constant:-10],
        [cancel.centerYAnchor constraintEqualToAnchor:_use.centerYAnchor],
        [cancel.widthAnchor constraintGreaterThanOrEqualToConstant:76],
        [_use.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-18],
        [_use.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-14],
    ]];
    [content layoutSubtreeIfNeeded]; // regions are fitted to the size of the map
    self.initialFirstResponder = _field;

    CLLocationCoordinate2D at;
    char shown[128];
    double v[4];
    fc_get_setting(kShown, shown, sizeof shown);
    if (placeIn(text, &at)) {
        _map.region = MKCoordinateRegionMakeWithDistance(at, 2000, 2000);
        [self place:at];
    } else if (sscanf(shown, "%lf, %lf, %lf, %lf", &v[0], &v[1], &v[2], &v[3]) == 4 && CLLocationCoordinate2DIsValid(CLLocationCoordinate2DMake(v[0], v[1])) && v[2] > 0 && v[2] <= 180 && v[3] > 0 && v[3] <= 360) {
        _map.region = MKCoordinateRegionMake(CLLocationCoordinate2DMake(v[0], v[1]), MKCoordinateSpanMake(v[2], v[3]));
    }
    [self tell:nil];
    return self;
}

// ---- the pin

- (void)place:(CLLocationCoordinate2D)at {
    if (!CLLocationCoordinate2DIsValid(at)) return;
    if (!_pin) {
        _pin = [MKPointAnnotation new];
        _pin.coordinate = at;
        [_map addAnnotation:_pin];
    }
    _pin.coordinate = at;
    [self tell:nil];
}
/// Says where the pin is unless there is something else to say.
- (void)tell:(NSString *)message {
    _status.stringValue = message ?: _pin ? textOf(_pin.coordinate) : @"Click the map where the picture was taken";
    if (message) NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey : message });
    _use.enabled = _pin != nil;
}
- (void)click:(NSClickGestureRecognizer *)click {
    [self closeList];
    [_search cancel]; // what it finds would move the pin again
    _search = nil;
    [self place:[_map convertPoint:[click locationInView:_map] toCoordinateFromView:_map]];
}
/// Not on the pin, which is dragged, nor on the buttons of the map.
- (BOOL)gestureRecognizer:(NSGestureRecognizer *)g shouldAttemptToRecognizeWithEvent:(NSEvent *)e {
    for (NSView *v = [_map hitTest:[_map.superview convertPoint:e.locationInWindow fromView:nil]]; v && v != _map; v = v.superview) {
        if ([v isKindOfClass:MKAnnotationView.class] || [v isKindOfClass:NSControl.class] || [v isKindOfClass:MKZoomControl.class] || [v isKindOfClass:MKCompassButton.class]) return NO;
    }
    return YES;
}
- (MKAnnotationView *)mapView:(MKMapView *)map viewForAnnotation:(id<MKAnnotation>)annotation {
    if (annotation != _pin) return nil;
    MKMarkerAnnotationView *view = [[MKMarkerAnnotationView alloc] initWithAnnotation:annotation reuseIdentifier:nil];
    view.draggable = YES;
    return view;
}
- (void)mapView:(MKMapView *)map annotationView:(MKAnnotationView *)view didChangeDragState:(MKAnnotationViewDragState)state fromOldState:(MKAnnotationViewDragState)old {
    if (state == MKAnnotationViewDragStateEnding) [self tell:nil];
}
- (void)mapViewDidFailLoadingMap:(MKMapView *)map withError:(NSError *)error { [self tell:@"The map can’t be loaded. Is there an internet connection?"]; }

// ---- searching

- (void)controlTextDidChange:(NSNotification *)n {
    NSString *text = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    [_search cancel];
    _search = nil;
    if (text.length == 0) {
        [_completer cancel];
        [self closeList];
        return;
    }
    _completer.region = _map.region; // what is near comes first
    _completer.queryFragment = text;
}
- (void)completerDidUpdateResults:(MKLocalSearchCompleter *)completer {
    // It may answer after the text was cleared or a place picked.
    if (!_field.currentEditor || _search || ![completer.queryFragment isEqual:[_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]]) return;
    _found = completer.results;
    [_table reloadData];
    [_table deselectAll:nil];
    _listHeight.constant = MIN(_found.count, kMostRows) * kRowHeight + 2;
    _list.hidden = _found.count == 0;
}
// Return still searches, and says what is wrong.
- (void)completer:(MKLocalSearchCompleter *)completer didFailWithError:(NSError *)error { [self closeList]; }
- (void)closeList {
    _found = @[];
    _list.hidden = YES;
    [_table reloadData];
}

- (void)pick:(id)sender {
    const NSInteger row = _table.clickedRow >= 0 && sender == _table ? _table.clickedRow : _table.selectedRow;
    if (row < 0 || row >= (NSInteger)_found.count) return;
    MKLocalSearchCompletion *place = _found[row];
    _field.stringValue = place.title;
    [self find:[[MKLocalSearchRequest alloc] initWithCompletion:place]];
}
- (void)find:(MKLocalSearchRequest *)request {
    [_completer cancel];
    [self closeList];
    [_search cancel];
    MKLocalSearch *search = _search = [[MKLocalSearch alloc] initWithRequest:request];
    [self tell:@"Searching…"];
    __weak MapSheet *weak = self;
    [search startWithCompletionHandler:^(MKLocalSearchResponse *response, NSError *error) {
        MapSheet *sheet = weak;
        if (!sheet || sheet.search != search) return; // another one, or a click, came after it
        sheet.search = nil;
        MKMapItem *item = response.mapItems.firstObject;
        if (item) {
            const CLLocationCoordinate2D at = item.placemark.coordinate;
            // Of a town all of it, of an address the streets around it.
            MKCoordinateRegion region = MKCoordinateRegionMakeWithDistance(at, 800, 800);
            if (response.mapItems.count == 1) {
                const MKCoordinateSpan span = response.boundingRegion.span;
                region.span = MKCoordinateSpanMake(MAX(region.span.latitudeDelta, span.latitudeDelta), MAX(region.span.longitudeDelta, span.longitudeDelta));
            }
            [sheet.map setRegion:region animated:YES];
            [sheet place:at];
        } else if (!error || ([error.domain isEqual:MKErrorDomain] && error.code == MKErrorPlacemarkNotFound)) {
            [sheet tell:@"No such place was found"];
        } else {
            [sheet tell:@"The search failed. Is there an internet connection?"];
        }
    }];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
    if (command == @selector(moveDown:) || command == @selector(moveUp:)) {
        if (_list.hidden) return NO;
        const NSInteger row = _table.selectedRow + (command == @selector(moveDown:) ? 1 : -1);
        if (row < 0) [_table deselectAll:nil];
        else if (row < (NSInteger)_found.count) {
            [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
            [_table scrollRowToVisible:row];
        }
        return YES;
    }
    if (command == @selector(insertNewline:)) {
        NSString *words = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        CLLocationCoordinate2D at;
        if (!_list.hidden && _table.selectedRow >= 0) {
            [self pick:nil];
        } else if (placeIn(words, &at)) {
            [_completer cancel];
            [self closeList];
            [_map setCenterCoordinate:at animated:YES];
            [self place:at];
        } else if (words.length > 0) {
            MKLocalSearchRequest *request = [MKLocalSearchRequest new];
            request.naturalLanguageQuery = words;
            request.region = _map.region;
            [self find:request];
        }
        return YES;
    }
    if (command == @selector(cancelOperation:)) {
        if (_list.hidden) [self cancelOperation:nil];
        else [self closeList];
        return YES;
    }
    return NO;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return _found.count; }
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSTextField *title = [NSTextField labelWithString:_found[row].title], *subtitle = [NSTextField labelWithString:_found[row].subtitle];
    subtitle.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    subtitle.textColor = NSColor.secondaryLabelColor;
    NSStackView *cell = [NSStackView stackViewWithViews:subtitle.stringValue.length > 0 ? @[ title, subtitle ] : @[ title ]];
    cell.orientation = NSUserInterfaceLayoutOrientationVertical;
    cell.alignment = NSLayoutAttributeLeading;
    cell.spacing = 0;
    cell.edgeInsets = NSEdgeInsetsMake(2, 8, 2, 8);
    for (NSTextField *label in @[ title, subtitle ]) {
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    return cell;
}

// ---- closing

- (void)use:(id)sender {
    if (!_pin) return;
    const MKCoordinateRegion r = _map.region;
    fc_set_setting(kShown, [NSString stringWithFormat:@"%.6f, %.6f, %.6f, %.6f", _pin.coordinate.latitude, _pin.coordinate.longitude, r.span.latitudeDelta, r.span.longitudeDelta].UTF8String);
    [self.sheetParent endSheet:self returnCode:NSModalResponseOK];
}
- (void)cancelOperation:(id)sender { [self.sheetParent endSheet:self returnCode:NSModalResponseCancel]; }
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    NSText *editor = [self.firstResponder isKindOfClass:NSText.class] ? (NSText *)self.firstResponder : nil;
    if (editor && textKey(editor, e)) return YES;
    if ((e.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand && [e.charactersIgnoringModifiers isEqual:@"w"]) return [self cancelOperation:nil], YES;
    return [super performKeyEquivalent:e];
}

@end

void pickPlace(NSWindow *parent, NSString *now, void (^done)(NSString *place)) {
    if (parent.attachedSheet) return;
    MapSheet *sheet = [[MapSheet alloc] initAt:now];
    [parent beginSheet:sheet completionHandler:^(NSModalResponse answer) {
        [sheet.search cancel];
        sheet.search = nil;
        [sheet.completer cancel];
        [sheet orderOut:nil];
        if (answer == NSModalResponseOK) done(textOf(sheet.pin.coordinate));
    }];
}
