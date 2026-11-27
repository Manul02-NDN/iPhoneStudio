#pragma once

#import <Foundation/Foundation.h>

#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#endif

NS_ASSUME_NONNULL_BEGIN

@interface StudioVST3PluginDescriptor : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *vendor;
@property (nonatomic, copy, readonly) NSString *category;
@property (nonatomic, copy, readonly) NSString *bundlePath;
@property (nonatomic, copy, readonly) NSString *classIDHex;
@end

@interface StudioVST3PluginInstance : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *bundlePath;
@property (nonatomic, copy, readonly) NSString *classIDHex;
@property (nonatomic, assign) BOOL bypassed;

- (nullable instancetype)initWithBundlePath:(NSString *)bundlePath
                                 classIDHex:(NSString *)classIDHex
                                 sampleRate:(double)sampleRate
                               maxBlockSize:(int32_t)maxBlockSize
                                      error:(NSError * _Nullable * _Nullable)error;

- (void)processLeft:(float *)left right:(float *)right frameCount:(int32_t)frameCount;
- (nullable NSData *)saveStateData;
- (BOOL)restoreStateData:(NSData *)stateData;
- (void)shutdown;

#if TARGET_OS_OSX
- (nullable NSView *)createEditorViewWithPreferredSize:(NSSize *)outSize;
- (void)detachEditorView;
#endif
@end

@interface StudioVST3Host : NSObject
+ (NSArray<StudioVST3PluginDescriptor *> *)discoverInstalledVST3Plugins;
@end

NS_ASSUME_NONNULL_END
