// Dialogs of the system: choosing files and folders, and asking and telling the user something.
#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "assistant.h"
#import "dialogs.h"
#import "platform.h"
#import "view.h"

static NSOpenPanel *raw_panel(void) {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    NSMutableArray<UTType *> *types = [NSMutableArray arrayWithObject:UTTypeRAWImage];
    for (NSString *ext in @[ @"3fr", @"fff", @"dng", @"tif" ]) {
        UTType *t = [UTType typeWithFilenameExtension:ext];
        if (t) [types addObject:t];
    }
    panel.allowedContentTypes = types;
    return panel;
}

void fc_show_open_dialog(void) {
    if (!view) return;
    // Leave the current event handler before running the panel.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = raw_panel();
        panel.canChooseDirectories = YES; // to browse it
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_open(panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

static void choose_file(int command, const char *message, NSArray<NSString *> *extensions) {
    if (!view) return;
    NSString *text = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        NSMutableArray<UTType *> *types = [NSMutableArray new];
        for (NSString *ext in extensions) {
            UTType *t = [UTType typeWithFilenameExtension:ext];
            if (t) [types addObject:t];
        }
        panel.allowedContentTypes = types;
        panel.message = text;
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_choose_paper(int command, const char *message) { choose_file(command, message, @[ @"icc", @"icm" ]); }
void fc_choose_process(int command, const char *message) { choose_file(command, message, @[ @"dcp", @"cube", @"xmp", @"fcchart", @"fcprocess" ]); }

void fc_choose_catalog(int command, const char *message, const char *types, const char *usual) {
    if (!view) return;
    NSString *text = @(message), *place = [[NSHomeDirectory() stringByAppendingPathComponent:@"Pictures"] stringByAppendingPathComponent:@(usual)];
    NSArray<NSString *> *endings = [@(types) componentsSeparatedByString:@" "];
    NSString *key = [@"catalogFolder." stringByAppendingString:endings[0]];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        NSMutableArray<UTType *> *allowed = [NSMutableArray new];
        for (NSString *ending in endings) {
            UTType *file = [UTType typeWithFilenameExtension:ending];
            // A folder that is shown as a file, if the program is there to say so.
            UTType *package = [UTType typeWithFilenameExtension:ending conformingToType:UTTypePackage];
            if (file) [allowed addObject:file];
            if (package) [allowed addObject:package];
        }
        panel.allowedContentTypes = allowed;
        panel.message = text;
        // Where the last one was, or where the program puts them.
        NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:key];
        for (NSString *folder in @[ last ?: @"", place ]) {
            if (!folder.length || ![NSFileManager.defaultManager fileExistsAtPath:folder]) continue;
            panel.directoryURL = [NSURL fileURLWithPath:folder isDirectory:YES];
            break;
        }
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            [NSUserDefaults.standardUserDefaults setObject:panel.URL.path.stringByDeletingLastPathComponent forKey:key];
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_choose_raw(int command, const char *message, const char *start) {
    if (!view) return;
    NSString *text = @(message), *from = @(start);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = raw_panel();
        panel.message = text;
        if (from.length) panel.directoryURL = [NSURL fileURLWithPath:from isDirectory:YES];
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_choose_folder(int command, const char *message, const char *start) {
    if (!view) return;
    NSString *text = @(message), *from = @(start);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.message = text;
        panel.prompt = @"Use Folder";
        if (from.length) panel.directoryURL = [NSURL fileURLWithPath:from isDirectory:YES];
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

void fc_choose_save(int command, const char *message, const char *name, const char *start) {
    if (!view) return;
    NSString *text = @(message), *file = @(name), *from = @(start);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSSavePanel *panel = [NSSavePanel savePanel];
        panel.message = text;
        panel.nameFieldStringValue = file;
        panel.allowedContentTypes = @[ UTTypePDF ];
        if (from.length) panel.directoryURL = [NSURL fileURLWithPath:from isDirectory:YES];
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            fc_app_menu(command, panel.URL.fileSystemRepresentation);
            view.dirty = YES;
        }];
    });
}

bool asks; // headless, but with somebody to answer

static NSString *sizeText(uint64_t bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

// A disk as a bar: what is used, what would be downloaded, and the rest.
@interface FCDiskBar : NSView
@property double used, download;
@property NSColor *color;
@end

@implementation FCDiskBar
- (void)drawRect:(NSRect)dirty {
    const NSRect b = self.bounds;
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:4 yRadius:4] addClip];
    [NSColor.quaternaryLabelColor setFill];
    NSRectFillUsingOperation(b, NSCompositingOperationSourceOver);
    // Little against the disk, but never nothing to see.
    const double wide = self.download > 0 ? MAX(4, self.download * b.size.width) : 0;
    const double from = MIN(self.used * b.size.width, b.size.width - wide);
    [NSColor.secondaryLabelColor setFill];
    NSRectFillUsingOperation(NSMakeRect(0, 0, from, b.size.height), NSCompositingOperationSourceOver);
    [self.color setFill];
    NSRectFill(NSMakeRect(from, 0, wide, b.size.height));
}
@end

// Whether all of it can be downloaded, and how much will be.
static bool downloadFits(const FcImportQuestion *q, uint64_t bytes, uint64_t *will) {
    const uint64_t room = q->free > q->reserve ? q->free - q->reserve : 0;
    *will = MIN(bytes, room);
    return bytes <= room;
}

static NSString *downloadText(const FcImportQuestion *q, uint64_t bytes) {
    uint64_t will;
    if (bytes == 0) return @"Nothing to download";
    if (downloadFits(q, bytes, &will)) return [NSString stringWithFormat:@"%@ to download, %@ left afterwards", sizeText(bytes), sizeText(q->free - will)];
    if (will == 0) return [NSString stringWithFormat:@"%@ to download, but only %@ left, and %@ are kept free: no room", sizeText(bytes), sizeText(q->free), sizeText(q->reserve)];
    return [NSString stringWithFormat:@"%@ to download, but only %@ left: stops after about %@", sizeText(bytes), sizeText(q->free), sizeText(will)];
}

static NSTextField *smallText(NSString *text, NSColor *color, double width) {
    NSTextField *t = [NSTextField wrappingLabelWithString:text];
    t.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    t.textColor = color;
    t.selectable = NO;
    t.preferredMaxLayoutWidth = width;
    return t;
}

// The question in a window. The numbers follow the boxes for the parts.
@interface FCImportQuestion : NSObject
@end

@implementation FCImportQuestion {
    FcImportQuestion q; // its texts don't last, so these are used instead:
    NSString *messages[4], *names[2], *parts_added[2], *download_added;
    NSAlert *alert;
    NSStackView *below;
    NSButton *parts[2], *download;
    FCDiskBar *bars[2];
    NSTextField *message, *headings[2], *texts[2];
    double width;
}

- (instancetype)initWithTitle:(const char *)title question:(const FcImportQuestion *)question {
    self = [super init];
    q = *question;
    // The text of an alert becomes as wide as this.
    width = 430;
    download_added = @(q.download_added);
    for (int k = 0; k < 4; k++) {
        messages[k] = @(q.numbers[k].message);
    }
    for (int i = 0; i < 2; i++) names[i] = q.names[i] ? @(q.names[i]) : nil;
    below = [self column];
    // As high as the longest.
    message = smallText(@"", NSColor.labelColor, width);
    message.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
    double high = 0;
    for (int k = 0; k < 4; k++) {
        message.stringValue = messages[k];
        if (messages[k].length) high = MAX(high, message.intrinsicContentSize.height);
    }
    if (high > 0) {
        [below addArrangedSubview:message];
        [message.widthAnchor constraintEqualToConstant:width].active = YES;
        [message.heightAnchor constraintEqualToConstant:high].active = YES;
        [below setCustomSpacing:14 afterView:message];
    }
    for (int i = 0; i < 2 && q.parts[i]; i++) {
        parts[i] = [NSButton checkboxWithTitle:@(q.parts[i]) target:self action:@selector(changed)];
        parts[i].state = NSControlStateValueOn;
        parts_added[i] = @(q.parts_added[i]);
        NSView *row = i == 1 ? [self groupOf:parts[i] called:@(q.group)] : parts[i];
        [below addArrangedSubview:row];
        [below setCustomSpacing:12 afterView:row];
    }
    [self addDownloads:@(q.download)];
    alert = [NSAlert new];
    alert.messageText = @(title);
    alert.informativeText = @(q.message);
    [alert addButtonWithTitle:@(q.answers[0])];
    if (q.answers[1]) [alert addButtonWithTitle:@(q.answers[1])];
    [alert addButtonWithTitle:@"Cancel"];
    [self changed];
    [below layoutSubtreeIfNeeded]; // a box has no margins before
    // An alert begins it a little before its own text.
    const double before = 6;
    below.edgeInsets = NSEdgeInsetsMake(0, before, 0, 0);
    below.frame = NSMakeRect(0, 0, before + width, below.fittingSize.height);
    alert.accessoryView = below;
    return self;
}

- (NSBox *)groupOf:(NSView *)inside called:(NSString *)title {
    NSBox *box = [NSBox new];
    box.title = title;
    NSView *content = [NSView new];
    inside.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:inside];
    box.contentView = content;
    [NSLayoutConstraint activateConstraints:@[
        [inside.topAnchor constraintEqualToAnchor:content.topAnchor constant:8],
        [inside.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-8],
        [inside.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:8],
        [inside.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-8],
        [box.widthAnchor constraintEqualToConstant:width],
    ]];
    return box;
}

- (NSStackView *)column {
    NSStackView *all = [NSStackView new];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 4;
    return all;
}

- (void)addDownloads:(NSString *)title {
    download = [NSButton checkboxWithTitle:title target:nil action:nil];
    NSStackView *inside = [self column];
    [inside addArrangedSubview:download];
    [inside setCustomSpacing:10 afterView:download];
    const double room = width - 2 * 16; // in the box
    for (int i = 0; i < 2 && names[i]; i++) {
        bars[i] = [FCDiskBar new];
        bars[i].accessibilityElement = YES;
        bars[i].accessibilityRole = NSAccessibilityImageRole;
        texts[i] = smallText(@"", NSColor.secondaryLabelColor, room);
        headings[i] = smallText(names[i], NSColor.labelColor, room);
        for (NSView *v in @[ headings[i], bars[i], texts[i] ]) {
            [inside addArrangedSubview:v];
            [v.widthAnchor constraintEqualToConstant:room].active = YES;
        }
        double high = 0;
        for (int k = 0; k < 4; k++) {
            texts[i].stringValue = downloadText(&q, q.numbers[k].bytes[i]);
            high = MAX(high, texts[i].intrinsicContentSize.height);
        }
        [texts[i].heightAnchor constraintEqualToConstant:high].active = YES;
        [bars[i].heightAnchor constraintEqualToConstant:12].active = YES;
        [inside setCustomSpacing:10 afterView:texts[i]];
    }
    [inside addArrangedSubview:smallText([NSString stringWithFormat:@"Disk: %@, of which %@ used", sizeText(q.total), sizeText(q.total - q.free)], NSColor.tertiaryLabelColor, room)];
    [below addArrangedSubview:[self groupOf:inside called:@"Cloud"]];
}

// Only changes what is in `below`, and not its size, so that the alert stays as it is.
- (void)changed {
    const int k = (parts[0].state == NSControlStateValueOn) | (!parts[1] || parts[1].state == NSControlStateValueOn) << 1;
    const FcImportNumbers *n = &q.numbers[k];
    message.stringValue = messages[k];
    const bool any = n->bytes[0] > 0 || n->bytes[1] > 0;
    download.enabled = any;
    if (!any) download.state = NSControlStateValueOff;
    for (int i = 0; i < 2 && bars[i]; i++) {
        uint64_t will;
        const bool fits = downloadFits(&q, n->bytes[i], &will);
        FCDiskBar *bar = bars[i];
        bar.used = q.total ? 1 - (double)q.free / q.total : 1;
        bar.download = q.total ? MIN(1, (double)n->bytes[i] / q.total) : 0;
        // What is too much reaches the end of the disk.
        if (!fits) bar.download = MIN(bar.download, MAX(0, 1 - bar.used));
        bar.color = fits ? NSColor.controlAccentColor : NSColor.systemRedColor;
        bar.alphaValue = any ? 1 : 0.4;
        bar.needsDisplay = YES;
        headings[i].textColor = any ? NSColor.labelColor : NSColor.tertiaryLabelColor;
        texts[i].stringValue = downloadText(&q, n->bytes[i]);
        texts[i].textColor = !any ? NSColor.tertiaryLabelColor : fits ? NSColor.secondaryLabelColor : NSColor.systemRedColor;
        bar.accessibilityLabel = [NSString stringWithFormat:@"%@: %@", names[i], texts[i].stringValue];
    }
}

- (void)askFor:(int)command values:(NSArray<NSString *> *)values {
    // Keeps this until there is an answer.
    [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
        const NSInteger i = r - NSAlertFirstButtonReturn;
        if (i >= 0 && i < (NSInteger)values.count) {
            NSString *value = values[i];
            for (int k = 0; k < 2; k++) if (self->parts[k].state == NSControlStateValueOn) value = [value stringByAppendingString:self->parts_added[k]];
            if (self->download.state == NSControlStateValueOn) value = [value stringByAppendingString:self->download_added];
            fc_app_menu(command, value.UTF8String);
        }
        view.dirty = YES;
    }];
}
@end

void fc_choose_import(const char *title, int command, const char *first_value, const char *second_value, const FcImportQuestion *q) {
    if ((!view && asks) || fc_assistant_is_acting()) {
        fprintf(stderr, "Asks: %s\n%s\n", title, q->message);
        for (int k = 3; k >= (q->parts[1] ? 0 : 2); k--) {
            const FcImportNumbers *n = &q->numbers[k];
            char added[64] = "";
            for (int i = 0; i < 2 && q->parts[i]; i++) {
                fprintf(stderr, "%s \"%s\"%s", k >> i & 1 ? "With" : "Without", q->parts[i], i == 0 && q->parts[1] ? ", " : ":\n");
                if (k >> i & 1) strlcat(added, q->parts_added[i], sizeof added);
            }
            fprintf(stderr, "%s\n", n->message);
            fprintf(stderr, "  menu:%d,%s%s  %s\n", command, first_value, added, q->answers[0]);
            if (q->answers[1]) fprintf(stderr, "  menu:%d,%s%s  %s\n", command, second_value, added, q->answers[1]);
            for (int i = 0; i < 2 && q->names[i]; i++) fprintf(stderr, "    %s: %s\n", q->names[i], downloadText(q, n->bytes[i]).UTF8String);
        }
        if (q->numbers[3].bytes[0] > 0 || q->numbers[3].bytes[1] > 0) fprintf(stderr, "  with %s after it: %s\n", q->download_added, q->download);
        return;
    }
    if (!view) return fc_app_menu(command, [NSString stringWithFormat:@"%s%s%s", first_value, q->parts_added[0], q->parts[1] ? q->parts_added[1] : ""].UTF8String);
    FCImportQuestion *question = [[FCImportQuestion alloc] initWithTitle:title question:q];
    NSArray *values = second_value ? @[ @(first_value), @(second_value) ] : @[ @(first_value) ];
    dispatch_async(dispatch_get_main_queue(), ^{
        [question askFor:command values:values];
    });
}

void fc_choose(const char *title, const char *message, int command, const char *first, const char *first_value, const char *second, const char *second_value) {
    if ((!view && asks) || fc_assistant_is_acting()) {
        fprintf(stderr, "Asks: %s\n%s\n  menu:%d,%s  %s\n", title, message, command, first_value, first);
        if (second) fprintf(stderr, "  menu:%d,%s  %s\n", command, second_value, second);
        return;
    }
    if (!view) return fc_app_menu(command, first_value);
    NSString *what = @(title), *why = @(message), *one = @(first), *other = second ? @(second) : nil;
    NSString *one_value = @(first_value), *other_value = second ? @(second_value) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:one];
        if (other) [alert addButtonWithTitle:other];
        [alert addButtonWithTitle:@"Cancel"];
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r == NSAlertFirstButtonReturn) fc_app_menu(command, one_value.UTF8String);
            else if (other && r == NSAlertSecondButtonReturn) fc_app_menu(command, other_value.UTF8String);
            view.dirty = YES;
        }];
    });
}

bool fc_can_ask(void) { return view || asks; }

void fc_confirm(const char *title, const char *message, const char *action) {
    if (!view && asks) {
        fprintf(stderr, "Asks: %s\n%s\n  cmd:confirmed  %s\n", title, message, action);
        return;
    }
    if (!view) return fc_app_command(FC_CMD_CONFIRMED);
    NSString *what = @(title), *why = @(message), *yes = @(action);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:yes].hasDestructiveAction = YES;
        [alert addButtonWithTitle:@"Cancel"];
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSAlertFirstButtonReturn) return;
            fc_app_command(FC_CMD_CONFIRMED);
            view.dirty = YES;
        }];
    });
}

void fc_inform(const char *title, const char *message) {
    if (!view || fc_assistant_is_working()) {
        printf("%s\n%s\n", title, message);
        fflush(stdout);
        return;
    }
    NSString *what = @(title), *why = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:@"OK"];
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            (void)r;
            view.dirty = YES;
        }];
    });
}
