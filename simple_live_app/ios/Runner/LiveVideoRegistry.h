#import <Flutter/Flutter.h>
#import <CoreVideo/CoreVideo.h>

NS_ASSUME_NONNULL_BEGIN

/// Observes only media_kit_video's texture registry on the foreground engine.
@interface LiveVideoRegistry : NSObject <FlutterPluginRegistry>
- (instancetype)initWithRegistry:(NSObject<FlutterPluginRegistry> *)registry;
- (BOOL)selectTexture:(int64_t)textureId;
- (void)publishSelectedFrame;
- (void)clearSelection;
@property(nonatomic, copy, nullable) void (^onFrame)(CVPixelBufferRef pixelBuffer);
@property(nonatomic, copy, nullable) void (^onRemoved)(void);
@end

NS_ASSUME_NONNULL_END
