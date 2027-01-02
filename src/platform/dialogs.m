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
static bool downloadFits(const FcDownloads *d, int i, uint64_t *will) {
    const uint64_t room = d->free > d->reserve ? d->free - d->reserve : 0;
    *will = MIN(d->bytes[i], room);
    return d->bytes[i] <= room;
}

static NSString *downloadText(const FcDownloads *d, int i) {
    uint64_t will;
    if (d->bytes[i] == 0) return @"Nothing to download";
    if (downloadFits(d, i, &will)) return [NSString stringWithFormat:@"%@ to download, %@ left afterwards", sizeText(d->bytes[i]), sizeText(d->free - will)];
    if (will == 0) return [NSString stringWithFormat:@"%@ to download, but only %@ left, and %@ are kept free: no room", sizeText(d->bytes[i]), sizeText(d->free), sizeText(d->reserve)];
    return [NSString stringWithFormat:@"%@ to download, but only %@ left: stops after about %@", sizeText(d->bytes[i]), sizeText(d->free), sizeText(will)];
}

// As wide as the text of an alert.
static const double alert_width = 280;

static NSTextField *smallText(NSString *text, NSColor *color) {
    NSTextField *t = [NSTextField wrappingLabelWithString:text];
    t.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    t.textColor = color;
    t.selectable = NO;
    t.preferredMaxLayoutWidth = alert_width;
    return t;
}

static NSView *downloadView(const FcDownloads *d, NSButton *box) {
    NSStackView *all = [NSStackView new];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.spacing = 4;
    [all addArrangedSubview:box];
    [all setCustomSpacing:10 afterView:box];
    for (int i = 0; i < 2 && d->names[i]; i++) {
        uint64_t will;
        const bool fits = downloadFits(d, i, &will);
        NSTextField *name = smallText(@(d->names[i]), NSColor.labelColor);
        NSTextField *text = smallText(downloadText(d, i), fits ? NSColor.secondaryLabelColor : NSColor.systemRedColor);
        FCDiskBar *bar = [FCDiskBar new];
        bar.used = d->total ? 1 - (double)d->free / d->total : 1;
        bar.download = d->total ? MIN(1, (double)d->bytes[i] / d->total) : 0;
        // What is too much reaches the end of the disk.
        if (!fits) bar.download = MIN(bar.download, MAX(0, 1 - bar.used));
        bar.color = fits ? NSColor.controlAccentColor : NSColor.systemRedColor;
        bar.accessibilityElement = YES;
        bar.accessibilityRole = NSAccessibilityImageRole;
        bar.accessibilityLabel = [NSString stringWithFormat:@"%@: %@", name.stringValue, text.stringValue];
        for (NSView *v in @[ name, bar, text ]) {
            [all addArrangedSubview:v];
            [v.widthAnchor constraintEqualToConstant:alert_width].active = YES;
        }
        [bar.heightAnchor constraintEqualToConstant:12].active = YES;
        [all setCustomSpacing:10 afterView:text];
    }
    [all addArrangedSubview:smallText([NSString stringWithFormat:@"Disk: %@, of which %@ used", sizeText(d->total), sizeText(d->total - d->free)], NSColor.tertiaryLabelColor)];
    all.frame = NSMakeRect(0, 0, alert_width, all.fittingSize.height);
    return all;
}

void fc_choose(const char *title, const char *message, int command, const char *first, const char *first_value, const char *second, const char *second_value) {
    fc_choose_download(title, message, command, first, first_value, second, second_value, NULL);
}

void fc_choose_download(const char *title, const char *message, int command, const char *first, const char *first_value, const char *second, const char *second_value, const FcDownloads *d) {
    if ((!view && asks) || fc_assistant_is_acting()) {
        fprintf(stderr, "Asks: %s\n%s\n  menu:%d,%s  %s\n", title, message, command, first_value, first);
        if (second) fprintf(stderr, "  menu:%d,%s  %s\n", command, second_value, second);
        if (d) fprintf(stderr, "  with %s after it: %s\n", d->added, d->box);
        for (int i = 0; d && i < 2 && d->names[i]; i++) fprintf(stderr, "    %s: %s\n", d->names[i], downloadText(d, i).UTF8String);
        return;
    }
    if (!view) return fc_app_menu(command, first_value);
    NSString *what = @(title), *why = @(message), *one = @(first), *other = second ? @(second) : nil;
    NSString *one_value = @(first_value), *other_value = second ? @(second_value) : nil;
    NSString *more = d ? @(d->added) : @"";
    // Drawn here, as what it is made from doesn't last.
    NSButton *box = d ? [NSButton checkboxWithTitle:@(d->box) target:nil action:nil] : nil;
    NSView *below = d ? downloadView(d, box) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = what;
        alert.informativeText = why;
        [alert addButtonWithTitle:one];
        if (other) [alert addButtonWithTitle:other];
        [alert addButtonWithTitle:@"Cancel"];
        if (below) alert.accessoryView = below;
        [alert beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            NSString *with = box.state == NSControlStateValueOn ? more : @"";
            if (r == NSAlertFirstButtonReturn) fc_app_menu(command, [one_value stringByAppendingString:with].UTF8String);
            else if (other && r == NSAlertSecondButtonReturn) fc_app_menu(command, [other_value stringByAppendingString:with].UTF8String);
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
