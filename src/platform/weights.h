// The numbers of a neural network, from an ONNX file.
#import <Foundation/Foundation.h>

@interface Weights : NSObject
@property(nonatomic) NSMutableDictionary<NSString *, NSData *> *data;
@property(nonatomic) NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *shapes;
@property(nonatomic) NSMutableArray<NSArray<NSString *> *> *convs; // the names of what goes into each, in the order they are used
- (instancetype)initWithFile:(NSData *)file;
@end

// The file of a model, or nil if it isn't that one byte for byte.
NSData *fc_model_read(int model, const char *path);
