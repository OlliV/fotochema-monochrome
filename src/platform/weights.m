// The neural networks the app knows, and reading their files.
#import <CommonCrypto/CommonDigest.h>
#import "network.h"
#import "weights.h"

// To add one: its numbers here, last, and FC_MODELS. If it isn't built like the others for
// the same use, `network:` in network.m, inpaint.m, skyseg.m or parts.m has to tell them apart as well.
static const FcModel models[FC_MODELS] = {
    {
        .use = FC_MODEL_NOISE,
        .id = "okeinla-1.2",
        .name = "Okeinla 1.2",
        .kind = "Okeinla",
        .version = "1.2",
        .maker = "Ayéda Okambawa",
        .license = "GNU General Public License, version 3 only",
        .about = "For RAW files from cameras with a Bayer sensor. Built on RawNIND by Benoit Brummer and Christophe De Vleeschouwer, and on the network NAFNet.",
        .file = "okeinla-1.2-bayer.onnx",
        .host = "Hugging Face",
        .url = "https://huggingface.co/AyedaOk/okeinla/resolve/58c5c5c732d259ac55250bfb05df68e972e4bf1c/onnx/model_bayer.onnx",
        .page = "https://huggingface.co/AyedaOk/okeinla",
        .sha256 = "7ea8dc9e562eb554e11ad808f551bdc8989258e222bb3846c23d21ce8acf9543",
        .size = 117179233,
        .first = 4082,
    },
    {
        .use = FC_MODEL_HEAL,
        .id = "lama-big",
        .name = "Big LaMa",
        .kind = "LaMa",
        .version = "Big",
        .maker = "Samsung Research",
        .license = "Apache License, version 2.0",
        .about = "Fills what you paint over by what is around it. Converted to this format by Carve.",
        .file = "lama-big.onnx",
        .host = "Hugging Face",
        .url = "https://huggingface.co/Carve/LaMa-ONNX/resolve/c3c0c9e468934d62e79c329e35d82dd09ff8c444/lama_fp32.onnx",
        .page = "https://huggingface.co/Carve/LaMa-ONNX",
        .sha256 = "1faef5301d78db7dda502fe59966957ec4b79dd64e16f03ed96913c7a4eb68d6",
        .size = 208044816,
        .first = 20204,
    },
    {
        .use = FC_MODEL_SKY,
        .id = "skyseg-1",
        .name = "Skyseg 1",
        .kind = "Skyseg",
        .version = "1",
        .maker = "xiongzhu666",
        .license = "MIT License",
        .about = "Finds the sky in any picture. Built on the network U²-Net by Xuebin Qin and others. Its maker doesn’t say which pictures it learned from.",
        .file = "skyseg-1.onnx",
        .host = "Hugging Face",
        .url = "https://huggingface.co/JianyuanWang/skyseg/resolve/3ba8c6df1d9ba9ff26f637c7ba9568ac11a9aa7f/skyseg.onnx",
        .page = "https://huggingface.co/JianyuanWang/skyseg",
        .sha256 = "ab9c34c64c3d821220a2886a4a06da4642ffa14d5b30e8d5339056a089aa1d39",
        .size = 175997079,
    },
    {
        .use = FC_MODEL_PARTS,
        .id = "mediapipe-multiclass-1",
        .name = "MediaPipe Multiclass 1",
        .kind = "MediaPipe",
        .version = "Multiclass 1",
        .maker = "Google",
        .license = "Apache License, version 2.0",
        .about = "Tells hair, face, body, clothes, and things like glasses apart. By Google’s own tests it is somewhat less accurate for the darkest skin.",
        .file = "mediapipe-multiclass-1.tflite",
        .host = "Google",
        .url = "https://storage.googleapis.com/mediapipe-models/image_segmenter/selfie_multiclass_256x256/float32/1/selfie_multiclass_256x256.tflite",
        .page = "https://ai.google.dev/edge/mediapipe/solutions/vision/image_segmenter",
        .sha256 = "c6748b1253a99067ef71f7e26ca71096cd449baefa8f101900ea23016507e0e0",
        .size = 16371837,
    },
};

const FcModel *fc_model(int i) { return &models[i]; }

// ---- the file

typedef struct {
    const uint8_t *at, *end;
} Bytes;

static bool varint(Bytes *b, uint64_t *out) {
    *out = 0;
    for (int shift = 0; shift < 64 && b->at < b->end; shift += 7) {
        const uint8_t v = *b->at++;
        *out |= (uint64_t)(v & 127) << shift;
        if (v < 128) return true;
    }
    return false;
}

// The next field of a message: its number, and its bytes or value. False at the end, or
// if something is wrong.
static bool field(Bytes *b, uint64_t *number, Bytes *inside, uint64_t *value) {
    uint64_t key;
    if (b->at >= b->end || !varint(b, &key)) return false;
    *number = key >> 3;
    *inside = (Bytes){NULL, NULL};
    *value = 0;
    uint64_t size;
    switch (key & 7) {
        case 0: return varint(b, value);
        case 1: size = 8; break;
        case 2: if (!varint(b, &size)) return false; break;
        case 5: size = 4; break;
        default: return false;
    }
    if (size > (uint64_t)(b->end - b->at)) return false;
    *inside = (Bytes){b->at, b->at + size};
    b->at += size;
    return true;
}

@implementation Weights {
    NSData *_file;
}

- (instancetype)initWithFile:(NSData *)file {
    self = [super init];
    _file = file; // the data points into it
    _data = [NSMutableDictionary new];
    _shapes = [NSMutableDictionary new];
    _convs = [NSMutableArray new];
    Bytes model = {file.bytes, (const uint8_t *)file.bytes + file.length}, graph, tensor;
    uint64_t number, value;
    while (field(&model, &number, &graph, &value)) {
        if (number != 7 || !graph.at) continue;
        while (field(&graph, &number, &tensor, &value)) {
            if (number == 5 && tensor.at) [self take:tensor];
            if (number == 1 && tensor.at) [self step:tensor];
        }
    }
    return self;
}

- (void)step:(Bytes)node {
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    bool conv = false;
    uint64_t number, value;
    Bytes inside;
    while (field(&node, &number, &inside, &value)) {
        if ((number != 1 && number != 4) || !inside.at) continue;
        NSString *text = [[NSString alloc] initWithBytes:inside.at length:(NSUInteger)(inside.end - inside.at) encoding:NSUTF8StringEncoding];
        if (number == 1) [names addObject:text ? text : @""];
        else conv = [text isEqualToString:@"Conv"];
    }
    if (conv) [_convs addObject:names];
}

- (void)take:(Bytes)tensor {
    NSMutableArray<NSNumber *> *shape = [NSMutableArray new];
    NSString *name;
    NSData *data;
    uint64_t number, value, type = 0;
    Bytes inside;
    while (field(&tensor, &number, &inside, &value)) {
        if (number == 1 && !inside.at) [shape addObject:@(value)];
        if (number == 1 && inside.at) while (varint(&inside, &value)) [shape addObject:@(value)];
        if (number == 2) type = value;
        if (number == 8 && inside.at) name = [[NSString alloc] initWithBytes:inside.at length:(NSUInteger)(inside.end - inside.at) encoding:NSUTF8StringEncoding];
        if (number == 9 && inside.at) data = [NSData dataWithBytesNoCopy:(void *)inside.at length:(NSUInteger)(inside.end - inside.at) freeWhenDone:NO];
    }
    NSUInteger count = 1;
    for (NSNumber *n in shape) count *= n.unsignedIntegerValue;
    if (!name || type != 1 || data.length != count * sizeof(float)) return;
    _data[name] = data;
    _shapes[name] = shape;
}

@end

static bool is_whole(int model, NSData *file) {
    if (file.length != (NSUInteger)models[model].size) return false;
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(file.bytes, (CC_LONG)file.length, sum);
    char text[2 * CC_SHA256_DIGEST_LENGTH + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(text + 2 * i, 3, "%02x", sum[i]);
    return strcmp(text, models[model].sha256) == 0;
}

static NSData *read_file(const char *path) {
    return [NSData dataWithContentsOfURL:[NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil] options:NSDataReadingMappedIfSafe error:nil];
}

NSData *fc_model_read(int model, const char *path) {
    NSData *file = read_file(path);
    return is_whole(model, file) ? file : nil;
}

bool fc_model_is_whole(int model, const char *path) {
    @autoreleasepool { return fc_model_read(model, path) != nil; }
}
