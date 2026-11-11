#import "VLCStreamBridge.h"

#if __has_include(<MobileVLCKit/MobileVLCKit.h>)
#import <objc/runtime.h>

// The MobileVLCKit distribution exposes the libVLC symbols without its C headers.
typedef struct libvlc_instance_t libvlc_instance_t;
typedef struct libvlc_media_t libvlc_media_t;
extern libvlc_media_t *libvlc_media_new_callbacks(libvlc_instance_t *,
    int (*)(void *, void **, uint64_t *), ssize_t (*)(void *, uint8_t *, size_t),
    int (*)(void *, uint64_t), void (*)(void *), void *);
extern void libvlc_media_release(libvlc_media_t *);

// MobileVLCKit 3.7.3's NSInputStream initializer always reports unknown size.
// Use its internal descriptor wrapper with the public libVLC callbacks instead.
@interface VLCMedia (LePanLibVLCBridge)
+ (instancetype)mediaWithLibVLCMediaDescriptor:(void *)descriptor;
@end

static int Open(void *opaque, void **data, uint64_t *size) {
    id<LePanVLCInput> input = (__bridge id<LePanVLCInput>)opaque;
    if (![input seekToOffset:0]) return -1;
    *size = input.size;
    *data = opaque;
    return 0;
}

static ssize_t Read(void *opaque, uint8_t *buffer, size_t count) {
    id<LePanVLCInput> input = (__bridge id<LePanVLCInput>)opaque;
    return [input readBytes:buffer count:(NSInteger)MIN(count, (size_t)NSIntegerMax)];
}

static int Seek(void *opaque, uint64_t offset) {
    id<LePanVLCInput> input = (__bridge id<LePanVLCInput>)opaque;
    return [input seekToOffset:offset] ? 0 : -1;
}

VLCMedia *LePanVLCMedia(id<LePanVLCInput> input) {
    static char inputKey;
    if (![VLCMedia respondsToSelector:@selector(mediaWithLibVLCMediaDescriptor:)]) return nil;
    libvlc_instance_t *instance = [VLCLibrary sharedLibrary].instance;
    if (!instance) return nil;
    libvlc_media_t *descriptor = libvlc_media_new_callbacks(instance,
        Open, Read, Seek, NULL, (__bridge void *)input);
    if (!descriptor) return nil;
    VLCMedia *media = [VLCMedia mediaWithLibVLCMediaDescriptor:descriptor];
    objc_setAssociatedObject(media, &inputKey, input, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    libvlc_media_release(descriptor);
    return media;
}
#endif
