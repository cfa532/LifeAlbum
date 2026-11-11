#ifndef LEPAN_VLC_STREAM_BRIDGE_H
#define LEPAN_VLC_STREAM_BRIDGE_H

#if __has_include(<MobileVLCKit/MobileVLCKit.h>)
#import <MobileVLCKit/MobileVLCKit.h>

NS_ASSUME_NONNULL_BEGIN
@protocol LePanVLCInput <NSObject>
@property (nonatomic, readonly) uint64_t size;
- (NSInteger)readBytes:(uint8_t *)buffer count:(NSInteger)count NS_SWIFT_NAME(read(_:count:));
- (BOOL)seekToOffset:(uint64_t)offset NS_SWIFT_NAME(seek(to:));
@end

VLCMedia * _Nullable LePanVLCMedia(id<LePanVLCInput> input);
NS_ASSUME_NONNULL_END
#endif

#endif
