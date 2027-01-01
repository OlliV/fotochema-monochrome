// The view that the program is drawn in, its keyboard, mouse and pen, and the field to type text in.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import "gpu.h"
#import "monitoring.h"
#import "platform.h"
#import "text_keys.h"
#import "view.h"

EditorView *view;
EditorView *pictureView;
bool pictureCovers;

NSWindow *front(void) { return pictureCovers ? pictureView.window : view.window; }
bool haveKeys(void) { return view.window.keyWindow || pictureView.window.keyWindow; }

@implementation EditorView {
    CAMetalLayer *_metal;
    CADisplayLink *_link;
    NSTimer *_roomTimer; // while showing HDR
    BOOL _wideColor; // while showing colors that sRGB lacks
    CGFloat _drawnRoom;
}

- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    _cursor = NSCursor.arrowCursor;
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    [self registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect
        options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect | NSTrackingCursorUpdate
        owner:self userInfo:nil]];
    return self;
}

- (CALayer *)makeBackingLayer {
    _metal = [CAMetalLayer layer];
    _metal.device = device;
    _metal.pixelFormat = kFormat;
    _metal.delegate = self;
    // Tell the compositor what our values mean; it converts to the display profile.
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    _metal.colorspace = space;
    CGColorSpaceRelease(space);
    return _metal;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_link invalidate];
    _link = [self displayLinkWithTarget:self selector:@selector(tick)];
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidChangeOcclusionStateNotification object:nil];
    if (self.window)
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(visibilityChanged) name:NSWindowDidChangeOcclusionStateNotification object:self.window];
    [self resized];
}

- (void)visibilityChanged { self.dirty = YES; }

/// macOS makes room for HDR little by little, and changes it with the
/// brightness of the screen, without telling.
- (void)setHdr:(BOOL)on {
    if (on == (_roomTimer != nil)) return;
    [_roomTimer invalidate];
    _roomTimer = nil;
    if (on) {
        __weak EditorView *weak = self;
        _roomTimer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) {
            EditorView *v = weak;
            if (v && fabs(v.window.screen.maximumExtendedDynamicRangeColorComponentValue - v->_drawnRoom) > 0.01) v.dirty = YES;
        }];
        [NSRunLoop.mainRunLoop addTimer:_roomTimer forMode:NSRunLoopCommonModes];
    }
    _metal.wantsExtendedDynamicRangeContent = on;
    [self chooseSpace];
}

- (void)setWideColor:(BOOL)on {
    if (on == _wideColor) return;
    _wideColor = on;
    [self chooseSpace];
}

/// Values below 0 and above 1 only mean something in the extended one.
- (void)chooseSpace {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(_wideColor || _roomTimer ? kCGColorSpaceExtendedSRGB : kCGColorSpaceSRGB);
    _metal.colorspace = space;
    CGColorSpaceRelease(space);
    self.dirty = YES;
}

- (void)setDirty:(BOOL)dirty {
    _dirty = dirty;
    if (dirty) _link.paused = NO;
    if (dirty && self == view) pictureView.dirty = YES; // they show the same
}

- (void)tick {
    if (_dirty && !(self == view && pictureCovers)) [self drawNow:NO];
    else _link.paused = YES; // nothing to do: let the CPU and GPU sleep
}

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self resized]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self resized]; }

- (void)resized {
    if (!self.window) return;
    CGFloat scale = self.window.backingScaleFactor;
    _metal.contentsScale = scale;
    _metal.drawableSize = CGSizeMake(self.bounds.size.width * scale, self.bounds.size.height * scale);
    // While the user resizes, draw in step with the window edge so nothing
    // stretches. Otherwise wait for the display link: a frame presented in the
    // transaction that creates the window is silently lost.
    if (self.inLiveResize) [self drawNow:YES];
    else self.dirty = YES;
}

- (void)displayLayer:(CALayer *)layer { self.dirty = YES; }

- (void)drawNow:(BOOL)synchronous {
    if (_metal.drawableSize.width < 1 || _metal.drawableSize.height < 1) return;
    @autoreleasepool {
        _metal.presentsWithTransaction = synchronous;
        id<CAMetalDrawable> drawable = [_metal nextDrawable];
        if (!drawable) return;
        _dirty = NO;
        id<MTLCommandBuffer> commands = [queue commandBuffer];
        NSScreen *on = self.window.screen;
        _drawnRoom = on.maximumExtendedDynamicRangeColorComponentValue;
        room = MAX(1, _drawnRoom);
        bestRoom = MAX(1, on.maximumPotentialExtendedDynamicRangeColorComponentValue);
        drawInto(drawable.texture, commands, self == pictureView && !pictureCovers, self.bounds.size.width, self.bounds.size.height, _metal.contentsScale);
        room = bestRoom = 1;
        if (synchronous) {
            [commands commit];
            [commands waitUntilScheduled];
            [drawable present];
        } else {
            [commands presentDrawable:drawable];
            [commands commit];
        }
        if (self == view || pictureCovers) sendVideo();
    }
}

// ---- input

__weak EditorView *eventView;
bool penErases;

static uint32_t modifiers(NSEvent *e) {
    NSEventModifierFlags m = e.modifierFlags;
    return (m & NSEventModifierFlagShift ? FC_MOD_SHIFT : 0) | (m & NSEventModifierFlagCommand ? FC_MOD_CMD : 0) |
           (m & NSEventModifierFlagOption ? FC_MOD_ALT : 0);
}

/// What the pen is doing, for events that come from one.
static void addPen(NSEvent *e, FcEvent *out) {
    const NSEventType t = e.type;
    if (t != NSEventTypeLeftMouseDown && t != NSEventTypeLeftMouseUp && t != NSEventTypeLeftMouseDragged && t != NSEventTypeMouseMoved) return;
    if (e.subtype != NSEventSubtypeTabletPoint) return;
    // Without the right driver a pen may never tell its pressure, and has to
    // work as a mouse then.
    static bool tells;
    if (e.pressure > 0) tells = true;
    out->pen = tells;
    out->eraser = penErases;
    out->pressure = e.pressure;
}

- (void)send:(int)type event:(NSEvent *)e fill:(void (^)(FcEvent *))fill {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    FcEvent out = {.type = type, .x = p.x, .y = p.y, .mods = modifiers(e), .second = self == pictureView && !pictureCovers, .at = e.timestamp};
    addPen(e, &out);
    if (fill) fill(&out);
    eventView = self;
    fc_app_event(&out);
    view.dirty = YES;
}

- (void)mouseMoved:(NSEvent *)e { if (haveKeys()) [self send:FC_EVENT_MOVE event:e fill:nil]; }
- (void)mouseDragged:(NSEvent *)e { [self send:FC_EVENT_MOVE event:e fill:nil]; }
- (void)mouseExited:(NSEvent *)e { [self send:FC_EVENT_LEAVE event:e fill:nil]; }
- (void)rightMouseDown:(NSEvent *)e {
    fc_end_text();
    [self send:FC_EVENT_MENU event:e fill:nil];
}
- (void)mouseDown:(NSEvent *)e {
    if (e.modifierFlags & NSEventModifierFlagControl) return [self rightMouseDown:e];
    fc_end_text(); // a click elsewhere keeps what was typed
    [self send:FC_EVENT_DOWN event:e fill:^(FcEvent *o) { o->clicks = (int)e.clickCount; }];
}
- (void)mouseUp:(NSEvent *)e { [self send:FC_EVENT_UP event:e fill:nil]; }
- (void)magnifyWithEvent:(NSEvent *)e { [self send:FC_EVENT_MAGNIFY event:e fill:^(FcEvent *o) { o->magnify = e.magnification; }]; }
- (void)scrollWheel:(NSEvent *)e {
    CGFloat k = e.hasPreciseScrollingDeltas ? 1 : 12;
    [self send:FC_EVENT_SCROLL event:e fill:^(FcEvent *o) { o->dx = e.scrollingDeltaX * k; o->dy = e.scrollingDeltaY * k; }];
}
- (void)sendKey:(NSEvent *)e type:(int)type {
    NSString *s = e.charactersIgnoringModifiers.lowercaseString;
    if (!s.length) return;
    uint32_t key = [s characterAtIndex:0];
    if (key == 3) key = FC_KEY_ENTER; // keypad
    // Keyboard events carry no useful pointer position of their own.
    NSPoint p = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    [self send:type event:e fill:^(FcEvent *o) { o->key = key; o->x = p.x; o->y = p.y; }];
}
- (void)keyDown:(NSEvent *)e { if (!e.isARepeat) [self sendKey:e type:FC_EVENT_KEY]; }
- (void)keyUp:(NSEvent *)e { [self sendKey:e type:FC_EVENT_KEY_UP]; }
// The pointer may show what a held key would do, before it moves.
- (void)flagsChanged:(NSEvent *)e {
    NSPoint p = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    [self send:FC_EVENT_MOVE event:e fill:^(FcEvent *o) { o->x = p.x; o->y = p.y; }];
}
- (void)cursorUpdate:(NSEvent *)e { if (haveKeys()) [view.cursor set]; }

// ---- drag and drop

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return NSDragOperationCopy; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSURL *url = [NSURL URLFromPasteboard:info.draggingPasteboard];
    if (!url.isFileURL) return NO;
    fc_app_open(url.fileSystemRepresentation);
    self.dirty = YES;
    return YES;
}
@end

// ---- text field

@interface TextField : NSTextField <NSTextFieldDelegate>
@property BOOL cancelled, entered;
@end

static TextField *textField;

@implementation TextField
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    return (self.currentEditor && textKey(self.currentEditor, e)) || [super performKeyEquivalent:e];
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)command {
    if (command != @selector(cancelOperation:)) return NO;
    self.cancelled = YES;
    [self.window makeFirstResponder:self.superview];
    return YES;
}
- (void)controlTextDidEndEditing:(NSNotification *)n {
    if (textField != self) return;
    textField = nil;
    fc_app_text(self.cancelled ? NULL : self.stringValue.UTF8String, self.entered || [n.userInfo[@"NSTextMovement"] integerValue] == NSTextMovementReturn);
    view.dirty = YES;
    // Not while the window is still busy changing what has the keyboard.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self.window;
        NSResponder *now = window.firstResponder;
        BOOL mine = now == window || now == self || now == self.currentEditor;
        [self removeFromSuperview];
        if (mine && !textField) [window makeFirstResponder:view];
    });
}
@end

void fc_edit_text(const char *text, float x, float y, float w, float h) {
    if (!view) return;
    NSRect frame = NSMakeRect(x, y, w, h);
    if (textField) {
        if (!NSEqualRects(textField.frame, frame)) textField.frame = frame;
        return;
    }
    TextField *field = [[TextField alloc] initWithFrame:frame];
    field.delegate = field;
    field.stringValue = @(text) ?: @"";
    field.font = [NSFont systemFontOfSize:12];
    field.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    field.textColor = NSColor.whiteColor;
    field.backgroundColor = [NSColor colorWithSRGBRed:0.07 green:0.07 blue:0.07 alpha:1];
    field.bezeled = NO;
    field.focusRingType = NSFocusRingTypeNone;
    field.usesSingleLineMode = YES;
    field.cell.scrollable = YES;
    textField = field;
    [view addSubview:field];
    [view.window makeFirstResponder:field]; // which selects everything
}

void fc_end_text(void) {
    if (textField) [view.window makeFirstResponder:view];
}

void fc_type_text(const char *text) {
    if (!textField) return fc_app_text(text, true);
    textField.stringValue = @(text) ?: @"";
    textField.entered = YES;
    fc_end_text();
}

int fc_user_busy(void) {
    if (!view) return FC_USER_FREE;
    if (view.window.attachedSheet || pictureView.window.attachedSheet || NSApp.modalWindow) return FC_USER_ASKED;
    if (NSApp.active && NSEvent.pressedMouseButtons) return FC_USER_DRAGS;
    if (textField) return FC_USER_TYPES;
    return fc_fields_open() ? FC_USER_FILLS_IN : FC_USER_FREE;
}

bool fc_window_listens(void) {
    if (!view) return true;
    // A menu that is open has the run loop to itself.
    return NSApp.active && haveKeys() && fc_user_busy() == FC_USER_FREE && ![NSRunLoop.mainRunLoop.currentMode isEqualToString:NSEventTrackingRunLoopMode];
}

void fc_request_redraw(void) { view.dirty = YES; }

void fc_show_wide_color(bool on) {
    [view setWideColor:on];
    [pictureView setWideColor:on];
}

void fc_show_hdr(bool on) {
    [view setHdr:on];
    [pictureView setHdr:on];
}

float fc_hdr_room(float *best) {
    *best = bestRoom;
    return room;
}

void fc_request_redraw_in(double seconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ view.dirty = YES; });
}

void fc_wake(void) {
    if (!view) return; // headless runs poll instead
    dispatch_async(dispatch_get_main_queue(), ^{
        fc_app_wake();
        view.dirty = YES;
    });
}

void fc_set_title(const char *title, const char *path) {
    view.window.title = @(title);
    view.window.representedURL = path ? [NSURL fileURLWithPath:@(path)] : nil;
}

void fc_set_cursor(int cursor) {
    if (!view) return;
    NSCursor *c;
    NSCursorFrameResizeDirections all = NSCursorFrameResizeDirectionsAll;
    switch (cursor) {
    case FC_CURSOR_CROSSHAIR: c = NSCursor.crosshairCursor; break;
    case FC_CURSOR_HAND: c = NSCursor.openHandCursor; break;
    case FC_CURSOR_GRAB: c = NSCursor.closedHandCursor; break;
    case FC_CURSOR_EW: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionRight inDirections:all]; break;
    case FC_CURSOR_NS: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionTop inDirections:all]; break;
    case FC_CURSOR_NWSE: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionTopLeft inDirections:all]; break;
    case FC_CURSOR_NESW: c = [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionTopRight inDirections:all]; break;
    case FC_CURSOR_ROTATE: {
        static NSCursor *rotate;
        if (!rotate) {
            NSImage *symbol = [NSImage imageWithSystemSymbolName:@"arrow.triangle.2.circlepath" accessibilityDescription:nil];
            symbol = [symbol imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[ NSColor.whiteColor ]]];
            rotate = [[NSCursor alloc] initWithImage:symbol hotSpot:NSMakePoint(symbol.size.width / 2, symbol.size.height / 2)];
        }
        c = rotate;
        break;
    }
    default: c = NSCursor.arrowCursor;
    }
    if (view.cursor == c) return;
    view.cursor = c;
    [c set];
}
