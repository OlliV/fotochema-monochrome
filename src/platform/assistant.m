// Assistants such as Claude working in the app: how they reach it, and setting
// one up from the Settings window. What they do is up to src/mcp/.
#import <AppKit/AppKit.h>
#import <sys/file.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import "assistant.h"
#import "platform.h"

NSString *const FCAssistantChanged = @"FCAssistantChanged";

// ---- the socket

static bool address(struct sockaddr_un *a) {
    @autoreleasepool {
        // By identifier, so that a build with another one is left alone. Tests
        // have none, and nothing to look for in the user's Library.
        NSString *app = NSBundle.mainBundle.bundleIdentifier;
        NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        NSURL *folder = app ? [support URLByAppendingPathComponent:[@"Fotochema Monochrome/Assistant/" stringByAppendingString:app.pathExtension.length ? app.pathExtension : app]]
                            : [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:@"fotochema-tests"];
        if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions : @0700} error:nil]) return false;
        *a = (struct sockaddr_un){.sun_family = AF_UNIX, .sun_len = sizeof *a};
        return [[folder URLByAppendingPathComponent:@"s"] getFileSystemRepresentation:a->sun_path maxLength:sizeof a->sun_path];
    }
}

static int make(void) {
    int s = socket(AF_UNIX, SOCK_STREAM, 0);
    if (s < 0) return -1;
    fcntl(s, F_SETFD, FD_CLOEXEC);
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
    return s;
}

int fc_assistant_connect(void) {
    struct sockaddr_un a;
    if (!address(&a)) return -1;
    int s = make();
    if (s >= 0 && connect(s, (struct sockaddr *)&a, sizeof a) != 0) {
        close(s);
        return -1;
    }
    return s;
}

int fc_assistant_listen(void) {
    struct sockaddr_un a;
    if (!address(&a)) return -1;
    int other = fc_assistant_connect();
    if (other >= 0) {
        close(other);
        return -1;
    }
    unlink(a.sun_path); // left behind by a crash
    int s = make();
    if (s < 0) return -1;
    if (bind(s, (struct sockaddr *)&a, sizeof a) != 0 || chmod(a.sun_path, 0600) != 0 || listen(s, 8) != 0) {
        close(s);
        return -1;
    }
    return s;
}

void fc_assistant_unlisten(int s) {
    struct sockaddr_un a;
    if (address(&a)) unlink(a.sun_path);
    close(s);
}

int fc_assistant_accept(int s) {
    int client = accept(s, NULL, NULL);
    if (client < 0) return -1;
    uid_t user;
    gid_t group;
    if (getpeereid(client, &user, &group) != 0 || user != getuid()) {
        close(client);
        return -1;
    }
    fcntl(client, F_SETFD, FD_CLOEXEC);
    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
    return client;
}

void fc_open_app(void) {
    @autoreleasepool {
        NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
        how.activates = NO; // the user is looking at the assistant
        [NSWorkspace.sharedWorkspace openApplicationAtURL:NSBundle.mainBundle.bundleURL configuration:how completionHandler:nil];
    }
}

// ---- while one works

static bool working, acting;
static NSDate *lastUsed;

bool fc_assistant_is_working(void) { return working; }
bool fc_assistant_is_acting(void) { return acting; }
void fc_assistant_acts(bool on) { acting = on; }
NSDate *fc_assistant_last_used(void) { return lastUsed; }

void fc_assistant_working(bool on) {
    static int turn; // calls follow each other quickly, so it stays for a moment
    working = on;
    const int now = ++turn;
    NSWindow *window = NSApp.mainWindow ?: NSApp.windows.firstObject;
    for (NSWindow *w in NSApp.windows) if ([w.frameAutosaveName isEqual:@"editor"]) window = w;
    if (on) {
        window.subtitle = @"An assistant is working here";
        lastUsed = [NSDate date];
        [NSNotificationCenter.defaultCenter postNotificationName:FCAssistantChanged object:nil];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (turn == now) window.subtitle = @"";
    });
}

// ---- setting one up

static NSURL *claude(void) {
    return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.anthropic.claudefordesktop"];
}

bool fc_assistant_has_claude(void) { return claude() != nil; }

void fc_assistant_add_to_claude(NSWindow *window) {
    NSURL *extension = [NSBundle.mainBundle URLForResource:@"Fotochema Monochrome" withExtension:@"mcpb"];
    void (^failed)(NSString *) = ^(NSString *why) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Claude could not be set up";
        alert.informativeText = why;
        [alert beginSheetModalForWindow:window completionHandler:nil];
    };
    if (!extension) return failed(@"This copy of the app lacks the extension for Claude. Download the app again.");
    NSURL *app = claude();
    if (!app) return failed(@"The Claude app is not on this Mac. Install it from claude.ai/download first.");
    [NSWorkspace.sharedWorkspace openURLs:@[ extension ] withApplicationAtURL:app configuration:[NSWorkspaceOpenConfiguration configuration]
        completionHandler:^(NSRunningApplication *running, NSError *error) {
            if (error) dispatch_async(dispatch_get_main_queue(), ^{ failed(error.localizedDescription); });
        }];
}

NSString *fc_assistant_setup(void) {
    NSDictionary *setup = @{@"mcpServers" : @{@"fotochema-monochrome" : @{@"command" : NSBundle.mainBundle.executablePath ?: @"", @"args" : @[ @"--mcp" ]}}};
    NSData *json = [NSJSONSerialization dataWithJSONObject:setup options:NSJSONWritingPrettyPrinted | NSJSONWritingWithoutEscapingSlashes | NSJSONWritingSortedKeys error:nil];
    return [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
}
