// Files and folders: watching them, those in the cloud, and the Trash.
#import <AppKit/AppKit.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import "platform.h"
#import "view.h"

bool fc_file_info(const char *path, int64_t *modified, uint64_t *size, bool *offline) {
    struct stat s;
    if (stat(path, &s) != 0) return false;
    *modified = (int64_t)s.st_mtimespec.tv_sec * 1000000000 + s.st_mtimespec.tv_nsec;
    *size = (uint64_t)s.st_size;
    if (offline) *offline = (s.st_flags & SF_DATALESS) != 0;
    return true;
}

void fc_disk_space(const char *path, uint64_t *total, uint64_t *left) {
    struct statfs s;
    const bool known = statfs(path, &s) == 0;
    *total = known ? (uint64_t)s.f_blocks * s.f_bsize : 0;
    *left = known ? (uint64_t)s.f_bavail * s.f_bsize : 0;
}

bool fc_same_file(const char *a, const char *b) {
    struct stat x, y;
    return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino;
}

static NSProgress *download;

void fc_follow_download(const char *path) {
    static id subscriber;
    if (subscriber) [NSProgress removeSubscriber:subscriber];
    subscriber = nil;
    download = nil;
    if (!path) return;
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
    subscriber = [NSProgress addSubscriberForFileURL:url withPublishingHandler:^NSProgressUnpublishingHandler(NSProgress *p) {
        download = p;
        return ^{
            if (download == p) download = nil;
        };
    }];
}

float fc_download_share(void) {
    return download && !download.indeterminate ? (float)download.fractionCompleted : -1;
}

void fc_display_name(const char *name, char *out, size_t size) {
    @autoreleasepool {
        NSString *s = [NSFileManager.defaultManager stringWithFileSystemRepresentation:name length:strlen(name)];
        if (![s.precomposedStringWithCanonicalMapping getCString:out maxLength:size encoding:NSUTF8StringEncoding]) out[0] = 0;
    }
}

void fc_watch_folder(const char *path) {
    static dispatch_source_t watch;
    if (watch) dispatch_source_cancel(watch);
    watch = nil;
    const int fd = open(path, O_EVTONLY);
    if (fd < 0) return;
    watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
    dispatch_source_set_cancel_handler(watch, ^{ close(fd); });
    dispatch_source_set_event_handler(watch, ^{
        // Changes tend to come in bursts; wait for the last.
        static NSTimer *timer;
        [timer invalidate];
        timer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) { fc_app_folder_changed(); }];
    });
    dispatch_resume(watch);
}

void fc_cache_folder(char *out, size_t size) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSString *app = NSBundle.mainBundle.bundleIdentifier ?: @"fotochema-monochrome";
    if (![[caches URLByAppendingPathComponent:[app stringByAppendingPathComponent:@"thumbnails"]] getFileSystemRepresentation:out maxLength:size]) out[0] = 0;
}

void fc_support_folder(const char *name, char *out, size_t size) {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    if (![[[support URLByAppendingPathComponent:@"Fotochema Monochrome"] URLByAppendingPathComponent:@(name)] getFileSystemRepresentation:out maxLength:size]) out[0] = 0;
}

void fc_resource_folder(const char *name, char *out, size_t size) {
    if (![[NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:@(name)] getFileSystemRepresentation:out maxLength:size]) out[0] = 0;
}

// Some folders in the cloud have a Trash of their own that doesn't work. From
// there a file is first moved to this disk, and then to the Trash of the Mac.
static BOOL trashFromHere(NSURL *url, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *folder = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    if (![files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSURL *here = [folder URLByAppendingPathComponent:url.lastPathComponent isDirectory:NO];
    BOOL moved = [files moveItemAtURL:url toURL:here error:error];
    BOOL done = moved && [files trashItemAtURL:here resultingItemURL:nil error:error];
    // Never leave the only copy where nobody would look for it.
    if (moved && !done && ![files moveItemAtURL:here toURL:url error:nil]) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"It could not be moved to the Trash or put back, and is now at %@.", here.path] }];
        return NO;
    }
    rmdir(folder.fileSystemRepresentation); // only if it is empty
    return done;
}

bool fc_trash(const char *path, char *why, size_t size) {
    @autoreleasepool {
        NSFileManager *files = NSFileManager.defaultManager;
        NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
        NSError *error = nil;
        if ([files trashItemAtURL:url resultingItemURL:nil error:&error] && ![files fileExistsAtPath:url.path]) return true;
        if (error) NSLog(@"Not moved to the Trash directly: %@", error);
        error = nil;
        if (trashFromHere(url, &error)) return true;
        if (error) NSLog(@"Not moved to the Trash: %@", error);
        if (why && size > 0) strlcpy(why, error.localizedDescription.UTF8String ?: "", size);
        return false;
    }
}

void fc_show_in_finder(const char *const *paths, size_t count) {
    @autoreleasepool {
        NSMutableArray<NSURL *> *urls = [NSMutableArray new];
        for (size_t i = 0; i < count; i++) {
            if (!view) fprintf(stderr, "Show in Finder: %s\n", paths[i]);
            [urls addObject:[NSURL fileURLWithFileSystemRepresentation:paths[i] isDirectory:NO relativeToURL:nil]];
        }
        if (view && urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
    }
}
