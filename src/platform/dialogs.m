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

void fc_choose_catalog(int command, const char *message) {
    if (!view) return;
    NSString *text = @(message);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.allowedContentTypes = @[ [UTType typeWithFilenameExtension:@"lrcat"] ];
        panel.message = text;
        // Where the last one was, or where Lightroom puts them.
        NSString *last = [NSUserDefaults.standardUserDefaults stringForKey:@"catalogFolder"];
        NSString *usual = [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures/Lightroom"];
        for (NSString *folder in @[ last ?: @"", usual ]) {
            if (!folder.length || ![NSFileManager.defaultManager fileExistsAtPath:folder]) continue;
            panel.directoryURL = [NSURL fileURLWithPath:folder isDirectory:YES];
            break;
        }
        [panel beginSheetModalForWindow:front() completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            [NSUserDefaults.standardUserDefaults setObject:panel.URL.path.stringByDeletingLastPathComponent forKey:@"catalogFolder"];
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
