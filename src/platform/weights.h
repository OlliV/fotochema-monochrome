// The numbers of a neural network, from an ONNX file.
#import <Foundation/Foundation.h>

@interface Weights : NSObject
@property(nonatomic) NSMutableDictionary<NSString *, NSData *> *data;
@property(nonatomic) NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *shapes;
- (instancetype)initWithFile:(NSData *)file;
@end

// The file of a model, or nil if it isn't that one byte for byte.
NSData *fc_model_read(int model, const char *path);
