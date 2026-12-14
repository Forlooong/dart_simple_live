#import "LiveVideoRegistry.h"

// media_kit_video registers a FlutterTexture per player. Forward its public
// registrar calls and mirror frames only for the selected PiP texture. Other
// plugins (including the QR scanner) get their original registrar unchanged.
@interface LiveVideoRegistry () <FlutterPluginRegistrar, FlutterTextureRegistry>
@property(nonatomic, weak) NSObject<FlutterPluginRegistry> *registry;
@property(nonatomic, weak) NSObject<FlutterPluginRegistrar> *video;
@property(nonatomic, weak) NSObject<FlutterTextureRegistry> *texturesDelegate;
@property(nonatomic, strong) NSMapTable<NSNumber *, NSObject<FlutterTexture> *> *videos;
@property(nonatomic, assign) int64_t selected;
@end

@implementation LiveVideoRegistry

- (instancetype)initWithRegistry:(NSObject<FlutterPluginRegistry> *)registry {
  self = [super init];
  if (self) {
    _registry = registry;
    _videos = [NSMapTable strongToWeakObjectsMapTable];
    _selected = -1;
  }
  return self;
}

- (NSObject<FlutterPluginRegistrar> *)registrarForPlugin:(NSString *)key {
  NSObject<FlutterPluginRegistrar> *registrar = [self.registry registrarForPlugin:key];
  if (registrar && [key isEqualToString:@"MediaKitVideoPlugin"]) {
    self.video = registrar;
    self.texturesDelegate = registrar.textures;
    return self;
  }
  return registrar;
}

- (BOOL)hasPlugin:(NSString *)key { return [self.registry hasPlugin:key]; }
- (NSObject *)valuePublishedByPlugin:(NSString *)key {
  return [self.registry valuePublishedByPlugin:key];
}

- (NSObject<FlutterTextureRegistry> *)textures { return self; }

- (int64_t)registerTexture:(NSObject<FlutterTexture> *)texture {
  int64_t textureId = [self.texturesDelegate registerTexture:texture];
  [self.videos setObject:texture forKey:@(textureId)];
  return textureId;
}

- (void)textureFrameAvailable:(int64_t)textureId {
  [self.texturesDelegate textureFrameAvailable:textureId];
  if (textureId == self.selected) [self publishSelectedFrame];
}

- (void)publishSelectedFrame {
  if (self.selected < 0 || !self.onFrame) return;
  // VideoOutput posts this notification on the platform thread after render.
  // The texture returns a retained reference to the current BGRA buffer.
  NSObject<FlutterTexture> *texture = [self.videos objectForKey:@(self.selected)];
  CVPixelBufferRef frame = [texture copyPixelBuffer];
  if (frame) {
    self.onFrame(frame);
    CVPixelBufferRelease(frame);
  }
}

- (void)unregisterTexture:(int64_t)textureId {
  [self.videos removeObjectForKey:@(textureId)];
  if (self.selected == textureId) {
    [self clearSelection];
    if (self.onRemoved) self.onRemoved();
  }
  [self.texturesDelegate unregisterTexture:textureId];
}

- (BOOL)selectTexture:(int64_t)textureId {
  if (![self.videos objectForKey:@(textureId)]) return NO;
  self.selected = textureId;
  return YES;
}

- (void)clearSelection { self.selected = -1; }

#pragma mark - Forward the remaining FlutterPluginRegistrar methods

- (NSObject<FlutterBinaryMessenger> *)messenger { return self.video.messenger; }
- (UIViewController *)viewController { return self.video.viewController; }
- (void)publish:(NSObject *)value { [self.video publish:value]; }
- (void)addMethodCallDelegate:(NSObject<FlutterPlugin> *)delegate
                      channel:(FlutterMethodChannel *)channel {
  [self.video addMethodCallDelegate:delegate channel:channel];
}
- (void)addApplicationDelegate:(NSObject<FlutterPlugin> *)delegate {
  [self.video addApplicationDelegate:delegate];
}
- (void)addSceneDelegate:(NSObject<FlutterSceneLifeCycleDelegate> *)delegate {
  [self.video addSceneDelegate:delegate];
}
- (void)registerViewFactory:(NSObject<FlutterPlatformViewFactory> *)factory
                     withId:(NSString *)viewId {
  [self.video registerViewFactory:factory withId:viewId];
}
- (void)registerViewFactory:(NSObject<FlutterPlatformViewFactory> *)factory
                     withId:(NSString *)viewId
    gestureRecognizersBlockingPolicy:(FlutterPlatformViewGestureRecognizersBlockingPolicy)policy {
  [self.video registerViewFactory:factory withId:viewId gestureRecognizersBlockingPolicy:policy];
}
- (NSString *)lookupKeyForAsset:(NSString *)asset {
  return [self.video lookupKeyForAsset:asset];
}
- (NSString *)lookupKeyForAsset:(NSString *)asset fromPackage:(NSString *)package {
  return [self.video lookupKeyForAsset:asset fromPackage:package];
}

@end
