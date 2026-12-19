#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FilaCatalogImage : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, readonly) CGSize size;
@end

@interface FilaCoreAssetCatalog : NSObject
@property (nonatomic, copy, readonly) NSArray<FilaCatalogImage *> *images;
- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithURL:(NSURL *)url maximumEntries:(NSInteger)maximumEntries;
- (CGImageRef _Nullable)copyImageAtIndex:(NSInteger)index
                           maximumSize:(NSInteger)maximumSize
                        maximumSourceSize:(NSInteger)maximumSourceSize CF_RETURNS_RETAINED;
@end

NS_ASSUME_NONNULL_END
