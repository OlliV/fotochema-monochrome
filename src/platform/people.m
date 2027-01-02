// Finds people and faces with Vision, which is part of macOS, so there is nothing to
// download. See src/pipeline/smart_looks/people.zig.
#import <Foundation/Foundation.h>
#import <Vision/Vision.h>
#import "network.h"

// Every model of Apple that the app uses has to be here, as Settings lists them under AI Models.
const FcVisionModel *fc_vision_model(int i) {
    static FcVisionModel all[FC_VISION_MODELS];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        all[0] = (FcVisionModel){"Where people are", "Person Segmentation", (int)VNGeneratePersonSegmentationRequestRevision1};
        all[1] = (FcVisionModel){"Who is who, up to four people", "Person Instance Mask", (int)VNGeneratePersonInstanceMaskRequestRevision1};
        all[2] = (FcVisionModel){"Faces", "Face Rectangles", (int)VNDetectFaceRectanglesRequestRevision3};
        all[3] = (FcVisionModel){"People from the head to the waist", "Human Rectangles", (int)VNDetectHumanRectanglesRequestRevision2};
        all[4] = (FcVisionModel){"Eyes, eyebrows, mouth, and jaw", "Face Landmarks", (int)VNDetectFaceLandmarksRequestRevision3};
    });
    return &all[i];
}

// An update of macOS may bring other models under the same revision, so it is named as well.
void fc_people_name(int what, char *out, size_t size) {
    static const char *const names[] = { "people-1", "faces-3", "landmarks-3" };
    const NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    snprintf(out, size, "vision-%s-macos-%ld.%ld.%ld", names[what], (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion);
}

static VNImageRequestHandler *look_at(const uint8_t *rgba, size_t stride, size_t w, size_t h) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef data = CGDataProviderCreateWithData(NULL, rgba, ((h - 1) * stride + w) * 4, NULL);
    CGImageRef image = CGImageCreate(w, h, 8, 32, stride * 4, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, data, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(data);
    CGColorSpaceRelease(space);
    if (!image) return nil;
    VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
    CGImageRelease(image);
    return handler;
}

static VNGeneratePersonInstanceMaskRequest *telling_apart(void) {
    VNGeneratePersonInstanceMaskRequest *each = [VNGeneratePersonInstanceMaskRequest new];
    each.revision = VNGeneratePersonInstanceMaskRequestRevision1;
    return each;
}

static void take_numbers(VNGeneratePersonInstanceMaskRequest *each, size_t w, size_t h, uint8_t *whose) {
    memset(whose, 0, w * h);
    CVPixelBufferRef numbers = each.results.firstObject.instanceMask;
    if (!numbers || CVPixelBufferGetPixelFormatType(numbers) != kCVPixelFormatType_OneComponent8) return;
    if (CVPixelBufferLockBaseAddress(numbers, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return;
    const size_t nw = CVPixelBufferGetWidth(numbers), nh = CVPixelBufferGetHeight(numbers), row = CVPixelBufferGetBytesPerRow(numbers);
    const uint8_t *from = CVPixelBufferGetBaseAddress(numbers);
    for (size_t y = 0; y < h; y++) for (size_t x = 0; x < w; x++) whose[y * w + x] = from[y * nh / h * row + x * nw / w];
    CVPixelBufferUnlockBaseAddress(numbers, kCVPixelBufferLock_ReadOnly);
}

void fc_people_apart(const uint8_t *rgba, size_t stride, size_t w, size_t h, uint8_t *whose) {
    @autoreleasepool {
        VNGeneratePersonInstanceMaskRequest *each = telling_apart();
        NSError *error = nil;
        if (![look_at(rgba, stride, w, h) performRequests:@[ each ] error:&error]) NSLog(@"Telling people apart failed: %@", error.localizedDescription);
        take_numbers(each, w, h, whose);
    }
}

static int take(NSArray<VNDetectedObjectObservation *> *from, size_t w, size_t h, FcFace *out, int most) {
    int n = 0;
    for (VNDetectedObjectObservation *o in from) {
        if (n == most) break;
        const CGRect r = o.boundingBox; // from the bottom left, 0 to 1
        out[n++] = (FcFace){
            .x = CGRectGetMidX(r) * w, .y = (1 - CGRectGetMidY(r)) * h,
            .w = r.size.width * w, .h = r.size.height * h,
            .roll = [o isKindOfClass:VNFaceObservation.class] ? ((VNFaceObservation *)o).roll.floatValue : 0,
            .yaw = [o isKindOfClass:VNFaceObservation.class] ? ((VNFaceObservation *)o).yaw.floatValue : 0,
        };
    }
    return n;
}

bool fc_people_find(const uint8_t *rgba, size_t w, size_t h, float *out, FcPeople *people) {
    @autoreleasepool {
        VNImageRequestHandler *handler = look_at(rgba, w, w, h);
        if (!handler) return false;
        VNGeneratePersonSegmentationRequest *cover = [VNGeneratePersonSegmentationRequest new];
        cover.revision = VNGeneratePersonSegmentationRequestRevision1;
        cover.qualityLevel = VNGeneratePersonSegmentationRequestQualityLevelAccurate;
        cover.outputPixelFormat = kCVPixelFormatType_OneComponent8;
        VNDetectFaceRectanglesRequest *heads = [VNDetectFaceRectanglesRequest new];
        heads.revision = VNDetectFaceRectanglesRequestRevision3;
        VNDetectHumanRectanglesRequest *bodies = [VNDetectHumanRectanglesRequest new];
        bodies.revision = VNDetectHumanRectanglesRequestRevision2;
        bodies.upperBodyOnly = YES;
        VNGeneratePersonInstanceMaskRequest *each = telling_apart();
        NSError *error = nil;
        if (![handler performRequests:people->bodies ? @[ cover, heads, bodies, each ] : @[ cover, heads ] error:&error]) {
            NSLog(@"Finding people failed: %@", error.localizedDescription);
            return false;
        }
        CVPixelBufferRef mask = cover.results.firstObject.pixelBuffer;
        if (!mask || CVPixelBufferLockBaseAddress(mask, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return false;
        const size_t mw = CVPixelBufferGetWidth(mask), mh = CVPixelBufferGetHeight(mask), row = CVPixelBufferGetBytesPerRow(mask);
        const uint8_t *in = CVPixelBufferGetBaseAddress(mask);
        // It has a size of its own, whatever that of the picture.
        for (size_t y = 0; y < h; y++) {
            const float v = fminf(fmaxf((y + 0.5f) * mh / h - 0.5f, 0), mh - 1);
            const size_t j = (size_t)v, j1 = j + 1 < mh ? j + 1 : j;
            for (size_t x = 0; x < w; x++) {
                const float u = fminf(fmaxf((x + 0.5f) * mw / w - 0.5f, 0), mw - 1);
                const size_t i = (size_t)u, i1 = i + 1 < mw ? i + 1 : i;
                const float s = u - i, t = v - j;
                const float upper = in[j * row + i] * (1 - s) + in[j * row + i1] * s;
                const float lower = in[j1 * row + i] * (1 - s) + in[j1 * row + i1] * s;
                out[y * w + x] = (upper * (1 - t) + lower * t) / 255;
            }
        }
        CVPixelBufferUnlockBaseAddress(mask, kCVPixelBufferLock_ReadOnly);

        people->face_count = take(heads.results, w, h, people->faces, people->face_count);
        if (!people->bodies) return true;
        people->body_count = take(bodies.results, w, h, people->bodies, people->body_count);
        take_numbers(each, w, h, people->whose);
        return true;
    }
}

bool fc_face_points(const uint8_t *rgba, size_t w, size_t h, const FcFace *face, FcFacePoints *out) {
    @autoreleasepool {
        VNImageRequestHandler *handler = look_at(rgba, w, w, h);
        if (!handler) return false;
        const CGRect box = CGRectMake((face->x - face->w / 2) / w, 1 - (face->y + face->h / 2) / h, face->w / w, face->h / h);
        VNDetectFaceLandmarksRequest *points = [VNDetectFaceLandmarksRequest new];
        points.revision = VNDetectFaceLandmarksRequestRevision3;
        points.inputFaceObservations = @[ [VNFaceObservation observationWithBoundingBox:box] ];
        NSError *error = nil;
        if (![handler performRequests:@[ points ] error:&error]) {
            NSLog(@"Finding the features of a face failed: %@", error.localizedDescription);
            return false;
        }
        VNFaceLandmarks2D *marks = points.results.firstObject.landmarks;
        if (!marks) return false;
        VNFaceLandmarkRegion2D *const parts[FC_FACE_PARTS] = {
            [FC_FACE_LEFT_EYE] = marks.leftEye, [FC_FACE_RIGHT_EYE] = marks.rightEye,
            [FC_FACE_LEFT_BROW] = marks.leftEyebrow, [FC_FACE_RIGHT_BROW] = marks.rightEyebrow,
            [FC_FACE_LIPS] = marks.outerLips, [FC_FACE_MOUTH] = marks.innerLips, [FC_FACE_JAW] = marks.faceContour,
        };
        int n = 0;
        for (int i = 0; i < FC_FACE_PARTS; i++) {
            out->from[i] = n;
            const NSUInteger count = parts[i].pointCount;
            if (count < 3 || count > 32 || n + count > 128) return false;
            const CGPoint *p = [parts[i] pointsInImageOfSize:CGSizeMake(w, h)];
            for (NSUInteger k = 0; k < count; k++, n++) {
                out->xy[n][0] = p[k].x;
                out->xy[n][1] = h - p[k].y;
            }
        }
        out->from[FC_FACE_PARTS] = n;
        return true;
    }
}
