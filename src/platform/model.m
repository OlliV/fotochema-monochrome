// Downloads the models for AI noise reduction. It goes straight to where their
// authors keep them, and only uses a file that is, byte for byte, the one the app knows.
#import <AppKit/AppKit.h>
#import "network.h"
#import "platform.h"

NSNotificationName const FCModelChanged = @"FCModelChanged";

@interface ModelLoader : NSObject <NSURLSessionDownloadDelegate>
@property int model;
@property NSURLSessionDownloadTask *task; // while it goes on
@property float share;
@property(copy) NSString *problem;
@end

static ModelLoader *loaders[FC_MODELS];

static NSURL *place(int model) {
    const char *path = fc_app_model_path(model);
    return path[0] ? [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil] : nil;
}

static void tell(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        fc_app_model_changed();
        fc_request_redraw();
        [NSNotificationCenter.defaultCenter postNotificationName:FCModelChanged object:nil];
    });
}

@implementation ModelLoader

- (void)begin:(NSURL *)url {
    self.problem = nil;
    self.share = 0;
    NSURLSessionConfiguration *how = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    how.timeoutIntervalForRequest = 60;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:how delegate:self delegateQueue:nil];
    self.task = [session downloadTaskWithURL:url];
    [self.task resume];
    [session finishTasksAndInvalidate];
    tell();
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)some totalBytesWritten:(int64_t)all totalBytesExpectedToWrite:(int64_t)expected {
    if (all > fc_model(self.model)->size) { // something else, and who knows how long
        self.problem = @"The file on the server isn’t the one this version of the app knows.";
        return [task cancel];
    }
    const float share = (float)((double)all / (double)fc_model(self.model)->size);
    if (share - self.share < 0.005f) return;
    self.share = share;
    dispatch_async(dispatch_get_main_queue(), ^{
        fc_request_redraw();
        [NSNotificationCenter.defaultCenter postNotificationName:FCModelChanged object:nil];
    });
}

// The file is gone once this returns.
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)file {
    NSHTTPURLResponse *answer = (NSHTTPURLResponse *)task.response;
    if ([answer isKindOfClass:NSHTTPURLResponse.class] && answer.statusCode != 200) {
        self.problem = [NSString stringWithFormat:@"The server answered with error %ld.", (long)answer.statusCode];
        return;
    }
    if (!fc_model_is_whole(self.model, file.fileSystemRepresentation)) {
        self.problem = @"The file on the server isn’t the one this version of the app knows.";
        return;
    }
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *to = place(self.model);
    NSError *error;
    if (!to || ![files createDirectoryAtURL:to.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error]) {
        self.problem = error.localizedDescription ?: @"There is no folder to keep it in.";
        return;
    }
    [files removeItemAtURL:to error:nil]; // one that is broken, or there would be no download
    if (![files moveItemAtURL:file toURL:to error:&error]) self.problem = error.localizedDescription;
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (error && error.code != NSURLErrorCancelled) self.problem = error.localizedDescription;
    self.task = nil;
    tell();
}

@end

FcModelState fc_model_state(int model) {
    FcModelState out = {0};
    ModelLoader *loader = loaders[model];
    NSURL *at = place(model);
    NSNumber *size;
    out.there = at && [at getResourceValue:&size forKey:NSURLFileSizeKey error:nil] && size.longLongValue == fc_model(model)->size;
    out.loading = loader.task != nil;
    out.share = loader.share;
    if (loader.problem) strlcpy(out.problem, loader.problem.UTF8String, sizeof out.problem);
    return out;
}

void fc_model_download(int model) {
    if (loaders[model].task) return;
    if (!loaders[model]) {
        loaders[model] = [ModelLoader new];
        loaders[model].model = model;
    }
    // For trying what happens when something goes wrong.
    const char *other = getenv("FOTOCHEMA_MODEL_URL");
    [loaders[model] begin:[NSURL URLWithString:@(other ? other : fc_model(model)->url)]];
}

void fc_model_stop(int model) { [loaders[model].task cancel]; }

void fc_model_remove(int model) {
    NSURL *at = place(model);
    if (at) [NSFileManager.defaultManager removeItemAtURL:at error:nil];
    loaders[model].problem = nil;
    tell();
}
