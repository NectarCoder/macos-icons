#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>

struct renditionkeytoken {
    uint16_t identifier;
    uint16_t value;
};

struct renditionkeyfmt {
    uint32_t tag;
    uint32_t version;
    uint32_t maximumRenditionKeyTokenCount;
    uint32_t identifierList[];
};

@interface CUIRenditionKey : NSObject <NSCopying>
+ (instancetype)renditionKeyWithKeyList:(const struct renditionkeytoken *)keyList;
@end

@interface CSIBitmapWrapper : NSObject
- (instancetype)initWithPixelWidth:(unsigned int)w pixelHeight:(unsigned int)h;
- (CGContextRef)bitmapContext;
@property (nonatomic) unsigned int pixelFormat;
@property (nonatomic) short colorSpaceID;
@property (nonatomic) int sourceAlphaInfo;
@property (nonatomic) unsigned long long targetPlatform;
@property (nonatomic, copy) NSString *name;
@end

@interface CUIRenditionLayerReference : NSObject
@property (nonatomic) CGRect frame;
@property (nonatomic) double opacity;
@property (nonatomic) int blendMode;
@property (nonatomic, copy) NSString *layerName;
@property (nonatomic, strong) CUIRenditionKey *referenceKey;
@property (nonatomic) BOOL hasLightingEffects;
@property (nonatomic) BOOL hasSpecular;
@property (nonatomic) BOOL gathersSpecularByElement;
@end

@interface CSIGenerator : NSObject
- (instancetype)initWithCanvasSize:(CGSize)size sliceCount:(unsigned int)count layout:(short)layout;
- (instancetype)initWithColorNamed:(NSString *)name colorSpaceID:(unsigned long long)csID components:(NSArray<NSNumber *> *)components;
- (instancetype)initWithGradientNamed:(NSString *)name type:(long long)type startPoint:(CGPoint)start endPoint:(CGPoint)end colorNames:(NSArray<NSString *> *)colorNames colorStops:(NSArray<NSNumber *> *)stops;
- (instancetype)initWithLayerStackData:(NSData *)data type:(long long)type withCanvasSize:(CGSize)size;
- (instancetype)initWithMultisizeImageSetNamed:(NSString *)name sizesByIndex:(NSDictionary *)sizes;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) unsigned int scaleFactor;
@property (nonatomic) unsigned int pixelFormat;
@property (nonatomic) short colorSpaceID;
@property (nonatomic) long long templateRenderingMode;
- (void)addSliceRect:(CGRect)rect;
- (void)addBitmap:(CSIBitmapWrapper *)bitmap;
- (void)addLayerReference:(CUIRenditionLayerReference *)ref;
- (NSData *)CSIRepresentationWithCompression:(BOOL)compress;
@end

@interface CUIMutableCommonAssetStorage : NSObject
- (instancetype)initWithPath:(NSString *)path;
- (void)setKeyFormatData:(NSData *)data;
- (void)setKeySemantics:(int)semantics;
- (void)setStorageVersion:(unsigned int)version;
- (void)setSchemaVersion:(unsigned int)version;
- (void)setColorSpaceID:(unsigned int)csid;
- (void)setUuid:(NSUUID *)uuid;
- (void)setVersionString:(const char *)str;
- (void)setAuthoringTool:(NSString *)tool;
- (void)setDeploymentPlatform:(NSString *)platform;
- (void)setDeploymentPlatformVersion:(NSString *)version;
- (void)setDistilledInCoreUIVersion:(unsigned int)ver;
- (void)setAppearanceIdentifier:(uint16_t)ident forName:(NSString *)name;
- (void)setRenditionKey:(const struct renditionkeytoken *)key hotSpot:(CGPoint)hp forName:(const char *)name;
- (BOOL)setAsset:(NSData *)data forKey:(const void *)key withLength:(unsigned long)len;
- (BOOL)writeToDiskAndCompact:(BOOL)compact;
@end

static CGImageRef loadImage(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!src) return NULL;
    CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    CFRelease(src);
    return img;
}

static CGImageRef renderFallbackIcon(CGImageRef foreground, size_t size) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, size, size, 8, size * 4, cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    // Draw clean blue gradient background + foreground (for fallback MultiSized Image)
    CGFloat comps[] = {
        0.369, 0.557, 0.910, 1.0,
        0.114, 0.239, 0.533, 1.0
    };
    CGFloat locs[] = { 0.0, 1.0 };
    CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locs, 2);
    CGContextDrawLinearGradient(ctx, grad, CGPointMake(size / 2.0, size), CGPointMake(size / 2.0, 0), 0);
    CGGradientRelease(grad);

    CGContextDrawImage(ctx, CGRectMake(0, 0, size, size), foreground);
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    return out;
}

// Key format: 7(appearance), 13(localization), 1(element), 2(part), 3(size), 17(identifier), 9(dim2), 11(layer), 12(scale)
static const uint32_t kKeyFmtIDs[9] = { 7, 13, 1, 2, 3, 17, 9, 11, 12 };

static void makePackedKey(uint16_t outKey[9], uint16_t appearance, uint16_t element, uint16_t part, uint16_t ident, uint16_t dim2, uint16_t scale) {
    outKey[0] = appearance;
    outKey[1] = 0;
    outKey[2] = element;
    outKey[3] = part;
    outKey[4] = 0;
    outKey[5] = ident;
    outKey[6] = dim2;
    outKey[7] = 0;
    outKey[8] = scale;
}

static NSData *encodeImageCSI(CGImageRef img, NSString *name, unsigned int scale) {
    Class genCls = NSClassFromString(@"CSIGenerator");
    Class bmpCls = NSClassFromString(@"CSIBitmapWrapper");
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    CSIGenerator *gen = [[genCls alloc] initWithCanvasSize:CGSizeMake(w, h) sliceCount:1 layout:12];
    gen.name = name;
    gen.scaleFactor = scale;
    gen.pixelFormat = 1095911234; // 'ARGB'
    gen.colorSpaceID = 1;         // sRGB

    CSIBitmapWrapper *bmp = [[bmpCls alloc] initWithPixelWidth:(unsigned int)w pixelHeight:(unsigned int)h];
    bmp.pixelFormat = 1095911234;
    bmp.colorSpaceID = 1;
    bmp.targetPlatform = 0; // macOS
    bmp.sourceAlphaInfo = kCGImageAlphaPremultipliedFirst;
    bmp.name = name;

    CGContextRef bctx = [bmp bitmapContext];
    CGContextDrawImage(bctx, CGRectMake(0, 0, w, h), img);
    [gen addSliceRect:CGRectMake(0, 0, w, h)];
    [gen addBitmap:bmp];
    return [gen CSIRepresentationWithCompression:YES];
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 3) {
            fprintf(stderr, "Usage: %s <foreground.png> <Assets.car>\n", argv[0]);
            return 1;
        }
        if (!dlopen("/System/Library/PrivateFrameworks/CoreUI.framework/CoreUI", RTLD_NOW)) {
            fprintf(stderr, "Error: Could not load CoreUI.framework\n");
            return 1;
        }

        Class storageCls = NSClassFromString(@"CUIMutableCommonAssetStorage");
        Class genCls     = NSClassFromString(@"CSIGenerator");
        Class keyCls     = NSClassFromString(@"CUIRenditionKey");
        Class layerCls   = NSClassFromString(@"CUIRenditionLayerReference");
        if (!storageCls || !genCls || !keyCls || !layerCls) {
            fprintf(stderr, "Error: Required CoreUI asset writer classes unavailable\n");
            return 1;
        }

        NSString *fgPath  = [NSString stringWithUTF8String:argv[1]];
        NSString *outPath = [NSString stringWithUTF8String:argv[2]];
        [[NSFileManager defaultManager] removeItemAtPath:outPath error:nil];

        CGImageRef fgImg = loadImage(fgPath);
        if (!fgImg) {
            fprintf(stderr, "Error: Failed to load foreground image: %s\n", fgPath.UTF8String);
            return 1;
        }

        CUIMutableCommonAssetStorage *storage = [[storageCls alloc] initWithPath:outPath];
        [storage setStorageVersion:17];
        [storage setSchemaVersion:2];
        [storage setColorSpaceID:1];
        [storage setKeySemantics:2];
        [storage setUuid:[NSUUID UUID]];
        [storage setVersionString:"@(#)PROGRAM:CoreUI  PROJECT:CoreUI-1011.3 [LAR]"];
        [storage setAuthoringTool:@"Icon Studio Asset Compiler"];
        [storage setDeploymentPlatform:@"macosx"];
        [storage setDeploymentPlatformVersion:@"26.0"];
        [storage setDistilledInCoreUIVersion:1011];

        size_t fmtSize = sizeof(struct renditionkeyfmt) + 9 * sizeof(uint32_t);
        struct renditionkeyfmt *fmt = calloc(1, fmtSize);
        fmt->tag = 'kfmt';
        fmt->version = 0;
        fmt->maximumRenditionKeyTokenCount = 9;
        for (int i = 0; i < 9; i++) fmt->identifierList[i] = kKeyFmtIDs[i];
        [storage setKeyFormatData:[NSData dataWithBytes:fmt length:fmtSize]];
        free(fmt);

        [storage setAppearanceIdentifier:0  forName:@"NSAppearanceNameSystem"];
        [storage setAppearanceIdentifier:1  forName:@"NSAppearanceNameDarkAqua"];
        [storage setAppearanceIdentifier:8  forName:@"NSAppearanceNameAqua"];
        [storage setAppearanceIdentifier:10 forName:@"ISAppearanceTintable"];

        const uint16_t kIDIcon          = 1000;
        const uint16_t kIDGroup         = 1001;
        const uint16_t kIDForeground    = 1002;
        const uint16_t kIDColorLightTop = 1010;
        const uint16_t kIDColorLightBot = 1011;
        const uint16_t kIDColorDarkTop  = 1012;
        const uint16_t kIDColorDarkBot  = 1013;
        const uint16_t kIDColorTintable = 1014;
        const uint16_t kIDGradLight     = 1020;
        const uint16_t kIDGradDark      = 1021;

        struct renditionkeytoken iconNameKey[]     = { {1, 85}, {2, 245}, {17, kIDIcon}, {0, 0} };
        struct renditionkeytoken groupNameKey[]    = { {1, 85}, {2, 246}, {17, kIDGroup}, {0, 0} };
        struct renditionkeytoken fgNameKey[]       = { {1, 85}, {2, 181}, {17, kIDForeground}, {0, 0} };
        struct renditionkeytoken cLightTopKey[]    = { {1, 85}, {2, 217}, {17, kIDColorLightTop}, {0, 0} };
        struct renditionkeytoken cLightBotKey[]    = { {1, 85}, {2, 217}, {17, kIDColorLightBot}, {0, 0} };
        struct renditionkeytoken cDarkTopKey[]     = { {1, 85}, {2, 217}, {17, kIDColorDarkTop}, {0, 0} };
        struct renditionkeytoken cDarkBotKey[]     = { {1, 85}, {2, 217}, {17, kIDColorDarkBot}, {0, 0} };
        struct renditionkeytoken cTintableKey[]    = { {1, 85}, {2, 217}, {17, kIDColorTintable}, {0, 0} };
        struct renditionkeytoken gLightKey[]       = { {1, 85}, {2, 247}, {17, kIDGradLight}, {0, 0} };
        struct renditionkeytoken gDarkKey[]        = { {1, 85}, {2, 247}, {17, kIDGradDark}, {0, 0} };

        [storage setRenditionKey:iconNameKey  hotSpot:CGPointZero forName:"AppIcon"];
        [storage setRenditionKey:groupNameKey hotSpot:CGPointZero forName:"AppIcon/Group"];
        [storage setRenditionKey:fgNameKey    hotSpot:CGPointZero forName:"AppIcon_Assets/foreground"];
        [storage setRenditionKey:cLightTopKey hotSpot:CGPointZero forName:"AppIcon_Assets/Color-LightTop"];
        [storage setRenditionKey:cLightBotKey hotSpot:CGPointZero forName:"AppIcon_Assets/Color-LightBottom"];
        [storage setRenditionKey:cDarkTopKey  hotSpot:CGPointZero forName:"AppIcon_Assets/Color-DarkTop"];
        [storage setRenditionKey:cDarkBotKey  hotSpot:CGPointZero forName:"AppIcon_Assets/Color-DarkBottom"];
        [storage setRenditionKey:cTintableKey hotSpot:CGPointZero forName:"AppIcon_Assets/Color-Tintable"];
        [storage setRenditionKey:gLightKey    hotSpot:CGPointZero forName:"AppIcon_Assets/Gradient-Light"];
        [storage setRenditionKey:gDarkKey     hotSpot:CGPointZero forName:"AppIcon_Assets/Gradient-Dark"];

        uint16_t key[9];

        // 1. Native Color assets (part=217)
        void (^addColor)(NSString *, uint16_t, unsigned long long, NSArray<NSNumber *> *) =
        ^(NSString *name, uint16_t ident, unsigned long long csID, NSArray<NSNumber *> *comps) {
            CSIGenerator *cg = [[genCls alloc] initWithColorNamed:name colorSpaceID:csID components:comps];
            cg.scaleFactor = 1;
            NSData *csi = [cg CSIRepresentationWithCompression:YES];
            uint16_t k[9];
            makePackedKey(k, 0, 85, 217, ident, 0, 1);
            [storage setAsset:csi forKey:k withLength:sizeof(k)];
        };

        // Light mode blue gradient stops (sRGB = 1)
        addColor(@"AppIcon_Assets/Color-LightTop",    kIDColorLightTop, 1, @[@0.369, @0.557, @0.910, @1.0]);
        addColor(@"AppIcon_Assets/Color-LightBottom", kIDColorLightBot, 1, @[@0.114, @0.239, @0.533, @1.0]);
        // Dark mode Apple charcoal gradient stops (sRGB = 1)
        addColor(@"AppIcon_Assets/Color-DarkTop",     kIDColorDarkTop,  1, @[@0.192, @0.196, @0.212, @1.0]);
        addColor(@"AppIcon_Assets/Color-DarkBottom",  kIDColorDarkBot,  1, @[@0.078, @0.082, @0.094, @1.0]);
        // Tintable mode neutral white
        addColor(@"AppIcon_Assets/Color-Tintable",    kIDColorTintable, 1, @[@1.0, @1.0, @1.0, @1.0]);

        // 2. Native Named Gradient assets (part=247) — macOS renders OS-native squircle, rim & shadow
        void (^addGradient)(NSString *, uint16_t, NSString *, NSString *) =
        ^(NSString *name, uint16_t ident, NSString *topColor, NSString *botColor) {
            CSIGenerator *gg = [[genCls alloc] initWithGradientNamed:name
                                                                type:1
                                                          startPoint:CGPointMake(0.5, 0.0)
                                                            endPoint:CGPointMake(0.5, 1.0)
                                                          colorNames:@[topColor, botColor]
                                                          colorStops:@[@0.0, @1.0]];
            gg.scaleFactor = 1;
            NSData *csi = [gg CSIRepresentationWithCompression:YES];
            uint16_t k[9];
            makePackedKey(k, 0, 85, 247, ident, 0, 1);
            [storage setAsset:csi forKey:k withLength:sizeof(k)];
        };

        addGradient(@"AppIcon_Assets/Gradient-Light", kIDGradLight,
                    @"AppIcon_Assets/Color-LightTop", @"AppIcon_Assets/Color-LightBottom");
        addGradient(@"AppIcon_Assets/Gradient-Dark",  kIDGradDark,
                    @"AppIcon_Assets/Color-DarkTop",  @"AppIcon_Assets/Color-DarkBottom");

        // 3. Raw transparent foreground artwork (part=181)
        NSData *fgCSI = encodeImageCSI(fgImg, @"foreground.png", 1);
        makePackedKey(key, 0, 85, 181, kIDForeground, 0, 1);
        [storage setAsset:fgCSI forKey:key withLength:sizeof(key)];

        // 4. Layered IconGroup (part=246) + IconImageStack (part=245) per appearance:
        //    Layer 0 = Background Gradient/Color (OS applies native squircle, corner highlights & shadow)
        //    Layer 1 = Foreground IconGroup (OS applies native Liquid Glass specular lighting)
        struct {
            uint16_t appID;
            uint16_t bgPart;
            uint16_t bgIdent;
        } variants[3] = {
            { 8,  247, kIDGradLight     }, // NSAppearanceNameAqua (Light)
            { 1,  247, kIDGradDark      }, // NSAppearanceNameDarkAqua (Dark)
            { 10, 217, kIDColorTintable }, // ISAppearanceTintable (Tinted / Clear)
        };

        for (int i = 0; i < 3; i++) {
            uint16_t appID = variants[i].appID;

            // IconGroup containing the raw foreground PNG
            CSIGenerator *groupGen = [[genCls alloc] initWithLayerStackData:nil type:1020 withCanvasSize:CGSizeMake(1024, 1024)];
            groupGen.name = @"IconGroup";
            groupGen.scaleFactor = 1;
            CUIRenditionLayerReference *fgRef = [[layerCls alloc] init];
            fgRef.frame = CGRectMake(0, 0, 1024, 1024);
            fgRef.opacity = 1.0;
            fgRef.blendMode = 0;
            fgRef.hasLightingEffects = NO;
            struct renditionkeytoken fgTokens[] = { {1, 85}, {2, 181}, {17, kIDForeground}, {0, 0} };
            fgRef.referenceKey = [keyCls renditionKeyWithKeyList:fgTokens];
            [groupGen addLayerReference:fgRef];
            NSData *groupCSI = [groupGen CSIRepresentationWithCompression:YES];
            makePackedKey(key, appID, 85, 246, kIDGroup, 0, 1);
            [storage setAsset:groupCSI forKey:key withLength:sizeof(key)];

            // IconImageStack: Layer 0 = Background Gradient/Color, Layer 1 = Foreground IconGroup
            CSIGenerator *stackGen = [[genCls alloc] initWithLayerStackData:nil type:1019 withCanvasSize:CGSizeMake(1024, 1024)];
            stackGen.name = @"AppIcon.iconstack";
            stackGen.scaleFactor = 1;

            CUIRenditionLayerReference *bgRef = [[layerCls alloc] init];
            bgRef.frame = CGRectZero;
            bgRef.opacity = 1.0;
            bgRef.blendMode = 0;
            struct renditionkeytoken bgTokens[] = { {1, 85}, {2, variants[i].bgPart}, {17, variants[i].bgIdent}, {0, 0} };
            bgRef.referenceKey = [keyCls renditionKeyWithKeyList:bgTokens];
            [stackGen addLayerReference:bgRef];

            CUIRenditionLayerReference *grpRef = [[layerCls alloc] init];
            grpRef.frame = CGRectZero;
            grpRef.opacity = 1.0;
            grpRef.blendMode = 0;
            grpRef.hasSpecular = YES;
            grpRef.gathersSpecularByElement = YES;
            struct renditionkeytoken grpTokens[] = { {1, 85}, {2, 246}, {17, kIDGroup}, {0, 0} };
            grpRef.referenceKey = [keyCls renditionKeyWithKeyList:grpTokens];
            [stackGen addLayerReference:grpRef];

            NSData *stackCSI = [stackGen CSIRepresentationWithCompression:YES];
            makePackedKey(key, appID, 85, 245, kIDIcon, 0, 1);
            [storage setAsset:stackCSI forKey:key withLength:sizeof(key)];
        }

        // 5. Fallback MultiSized Image (part=218) + Icon Images (part=220) for NSAppearanceNameSystem
        int ptSizes[7] = { 16, 32, 64, 128, 256, 512, 1024 };
        int scales[7]  = { 2,  2,  2,  2,   2,   2,   1    };
        NSMutableDictionary *sizesByIndex = [NSMutableDictionary dictionary];
        for (int i = 0; i < 7; i++) {
            int idx = i + 1;
            int px = ptSizes[i] * scales[i];
            sizesByIndex[@(idx)] = [NSValue valueWithSize:NSMakeSize(ptSizes[i], ptSizes[i])];
            CGImageRef fb = renderFallbackIcon(fgImg, (size_t)px);
            NSString *rname = [NSString stringWithFormat:@"AppIcon%dx%d.png", ptSizes[i], ptSizes[i]];
            NSData *csi = encodeImageCSI(fb, rname, (unsigned int)scales[i]);
            CGImageRelease(fb);
            makePackedKey(key, 0, 85, 220, kIDIcon, (uint16_t)idx, (uint16_t)scales[i]);
            [storage setAsset:csi forKey:key withLength:sizeof(key)];
        }
        CSIGenerator *msGen = [[genCls alloc] initWithMultisizeImageSetNamed:@"AppIcon" sizesByIndex:sizesByIndex];
        msGen.scaleFactor = 1;
        NSData *msCSI = [msGen CSIRepresentationWithCompression:YES];
        makePackedKey(key, 0, 85, 218, kIDIcon, 0, 1);
        [storage setAsset:msCSI forKey:key withLength:sizeof(key)];

        BOOL ok = [storage writeToDiskAndCompact:YES];
        CGImageRelease(fgImg);
        return ok ? 0 : 1;
    }
}
