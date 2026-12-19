#import "CFilaAssetCatalog.h"
#import <dlfcn.h>
#import <math.h>

@protocol FilaRenditionKey <NSObject>
- (const void *)keyList;
@end

@protocol FilaRendition <NSObject>
- (NSString *)name;
- (CGSize)unslicedSize;
- (CGImageRef)unslicedImage;
- (void *)svgDocument;
@end

@protocol FilaAssetStorage <NSObject>
- (NSArray<id<FilaRenditionKey>> *)allAssetKeys;
@end

@protocol FilaThemeStore <NSObject>
- (id<FilaAssetStorage>)themeStore;
- (id<FilaRendition>)renditionWithKey:(const void *)key;
@end

@protocol FilaCatalog <NSObject>
- (instancetype)initWithURL:(NSURL *)url error:(NSError **)error;
- (id<FilaThemeStore>)_themeStore;
@end

@interface FilaCatalogImage ()
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, readwrite) CGSize size;
@property (nonatomic, strong) id<FilaRenditionKey> key;
@property (nonatomic) BOOL vector;
@end

@implementation FilaCatalogImage
@end

static CGSize (*svgCanvasSize)(void *);
static void (*drawSVG)(CGContextRef, void *);

static BOOL hasSize(CGSize size) {
    return isfinite(size.width) && isfinite(size.height)
        && size.width >= 1 && size.height >= 1
        && size.width <= UINT32_MAX && size.height <= UINT32_MAX;
}

@implementation FilaCoreAssetCatalog {
    id<FilaCatalog> _catalog;
    id<FilaThemeStore> _store;
}

- (instancetype)initWithURL:(NSURL *)url maximumEntries:(NSInteger)maximumEntries {
    self = [super init];
    if (!self) return nil;

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        svgCanvasSize = dlsym(RTLD_DEFAULT, "CGSVGDocumentGetCanvasSize");
        drawSVG = dlsym(RTLD_DEFAULT, "CGContextDrawSVGDocument");
    });

    // CoreUI 的私有方法及异常只在桥接层处理。
    @try {
        id<FilaCatalog> instance = [NSClassFromString(@"CUICatalog") alloc];
        if (![instance respondsToSelector:@selector(initWithURL:error:)]) return nil;
        _catalog = [instance initWithURL:url error:NULL];
        if (![_catalog respondsToSelector:@selector(_themeStore)]) return nil;
        _store = [_catalog _themeStore];
        if (![_store respondsToSelector:@selector(themeStore)]
            || ![_store respondsToSelector:@selector(renditionWithKey:)]) return nil;

        id<FilaAssetStorage> storage = [_store themeStore];
        if (![storage respondsToSelector:@selector(allAssetKeys)]) return nil;
        NSArray<id<FilaRenditionKey>> *keys = [storage allAssetKeys];
        if (!keys || keys.count > (NSUInteger)maximumEntries) return nil;

        NSMutableArray<FilaCatalogImage *> *images = [NSMutableArray array];
        for (id<FilaRenditionKey> key in keys) {
            @autoreleasepool {
                if (![key respondsToSelector:@selector(keyList)] || ![key keyList]) continue;
                id<FilaRendition> rendition = [_store renditionWithKey:[key keyList]];
                if (![rendition respondsToSelector:@selector(name)]
                    || ![rendition respondsToSelector:@selector(unslicedSize)]
                    || ![rendition respondsToSelector:@selector(unslicedImage)]) continue;
                NSString *name = [rendition name];
                if (!name.length || [name hasPrefix:@"ZZZZPackedAsset-"]) continue;
                CGSize size = [rendition unslicedSize];
                BOOL vector = NO;
                if (!hasSize(size) && svgCanvasSize && drawSVG
                    && [rendition respondsToSelector:@selector(svgDocument)]) {
                    void *svg = [rendition svgDocument];
                    if (svg) {
                        size = svgCanvasSize(svg);
                        vector = YES;
                    }
                }
                if (!hasSize(size)) continue;
                FilaCatalogImage *image = [FilaCatalogImage new];
                image.name = name;
                image.size = size;
                image.key = key;
                image.vector = vector;
                [images addObject:image];
            }
        }
        _images = [images copy];
        return self;
    } @catch (NSException *exception) {
        return nil;
    }
}

- (CGImageRef)copyImageAtIndex:(NSInteger)index
                   maximumSize:(NSInteger)maximumSize
              maximumSourceSize:(NSInteger)maximumSourceSize {
    if (index < 0 || (NSUInteger)index >= _images.count || maximumSize <= 0 || maximumSourceSize <= 0) return NULL;
    FilaCatalogImage *entry = _images[index];
    CGSize size = entry.size;
    if (!entry.vector && fmax(size.width, size.height) > maximumSourceSize) return NULL;

    @try {
        id<FilaRendition> rendition = [_store renditionWithKey:[entry.key keyList]];
        if (!rendition) return NULL;
        CGImageRef bitmap = NULL;
        void *svg = NULL;
        if (entry.vector) {
            svg = [rendition svgDocument];
            if (!svg) return NULL;
        } else {
            bitmap = [rendition unslicedImage];
            if (!bitmap) return NULL;
            size = CGSizeMake(CGImageGetWidth(bitmap), CGImageGetHeight(bitmap));
            if (fmax(size.width, size.height) > maximumSourceSize) return NULL;
            if (fmax(size.width, size.height) <= maximumSize) return CGImageRetain(bitmap);
        }

        CGFloat longestSide = fmax(size.width, size.height);
        CGFloat outputSize = entry.vector ? fmin(maximumSize, fmax(512, longestSide)) : maximumSize;
        CGFloat scale = outputSize / longestSide;
        size_t width = (size_t)fmax(1, round(size.width * scale));
        size_t height = (size_t)fmax(1, round(size.height * scale));
        CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, colorSpace, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(colorSpace);
        if (!context) return NULL;
        CGImageRef result = NULL;
        @try {
            if (svg) {
                CGContextScaleCTM(context, scale, scale);
                drawSVG(context, svg);
            } else {
                CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
                CGContextDrawImage(context, CGRectMake(0, 0, width, height), bitmap);
            }
            result = CGBitmapContextCreateImage(context);
        } @finally {
            CGContextRelease(context);
        }
        return result;
    } @catch (NSException *exception) {
        return NULL;
    }
}
@end
