// Resource-bundle location and the image, tint, and font helper implementations.

#import "FBPResources.h"
#import "FBPPrefs.h"

#import <dlfcn.h>
#import <objc/message.h>

#if __has_include(<rootless.h>)
#import <rootless.h>
#endif

static NSString *const kBundleName = @"FacebookPlus.bundle";

/// The bundle ships beside the dylib in every packaging layout, so asking the
/// loader where this code came from finds it whatever the jailbreak root is
/// called. A roothide root is named afresh on each jailbreak, so no path baked
/// in at build time can name it.
static NSString *FBPBundleBesideCode(void) {
    Dl_info info;
    if (!dladdr((const void *)&FBPBundleBesideCode, &info) || !info.dli_fname) return nil;
    NSString *image = @(info.dli_fname);
    if (image.length == 0) return nil;
    // <root>/Library/MobileSubstrate/DynamicLibraries/FacebookPlus.dylib
    NSString *library = image.stringByDeletingLastPathComponent
                             .stringByDeletingLastPathComponent
                             .stringByDeletingLastPathComponent;
    if (![library.lastPathComponent isEqualToString:@"Library"]) return nil;
    return [library stringByAppendingPathComponent:
        [@"Application Support" stringByAppendingPathComponent:kBundleName]];
}

@implementation NSBundle (FBPlus)

+ (NSBundle *)fbp_resourceBundle {
    static NSBundle *bundle;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];

        NSString *beside = FBPBundleBesideCode();
        if (beside) [candidates addObject:beside];

#if __has_include(<rootless.h>)
        // Rootless / roothide: the real path is prefixed at build time.
        [candidates addObject:ROOT_PATH_NS(@"/Library/Application Support/FacebookPlus.bundle")];
#endif
        [candidates addObject:@"/var/jb/Library/Application Support/FacebookPlus.bundle"];
        [candidates addObject:@"/Library/Application Support/FacebookPlus.bundle"];

        for (NSString *path in candidates) {
            if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
                bundle = [NSBundle bundleWithPath:path];
                if (bundle) break;
            }
        }

        if (!bundle) {
            // Embedded-in-IPA layout: the bundle sits next to the executable.
            NSString *embedded = [NSBundle.mainBundle.bundlePath
                stringByAppendingPathComponent:kBundleName];
            bundle = [NSBundle bundleWithPath:embedded];
        }

        if (!bundle) {
            FBPLog(@"resource bundle not found — falling back to main bundle");
            bundle = NSBundle.mainBundle;
        }
    });
    return bundle;
}

@end

@implementation UIImage (FBPlus)

+ (UIImage *)fbp_imageNamed:(NSString *)name {
    UIImage *image = [UIImage imageNamed:name
                                inBundle:NSBundle.fbp_resourceBundle
           compatibleWithTraitCollection:nil];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

+ (UIImage *)fbp_symbolNamed:(NSString *)name size:(CGFloat)size {
    return [self fbp_symbolNamed:name size:size weight:UIImageSymbolWeightRegular];
}

+ (UIImage *)fbp_symbolNamed:(NSString *)name
                        size:(CGFloat)size
                      weight:(UIImageSymbolWeight)weight {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:weight];
    UIImage *image = [UIImage systemImageNamed:name withConfiguration:config];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

@end

UIColor *FBPTintColor(void) {
    static UIColor *tint;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tint = [UIColor colorWithRed:0.710 green:0.855 blue:0.988 alpha:1.0]; // #B5DAFC
    });
    return tint;
}

UIColor *FBPPanelColor(void) { return UIColor.blackColor; }

UIColor *FBPCardColor(void) {
    static UIColor *card;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        card = [UIColor colorWithRed:28.0/255.0 green:28.0/255.0 blue:30.0/255.0 alpha:1.0]; // #1C1C1E
    });
    return card;
}

UIColor *FBPIconColor(void) { return UIColor.whiteColor; }

#pragma mark - Navigation bar

/// YES drops the glass capsule iOS 26 puts behind a bar item.
@interface FBPBarButtonItem : UIBarButtonItem
@property (nonatomic) BOOL fbpPlain;
@end

@implementation FBPBarButtonItem
- (BOOL)hidesSharedBackground { return self.fbpPlain; }
@end

/// The repository mark that sits opposite the back button on every page of the
/// tweak's own UI: the bundle artwork redrawn at bar size, tinted to match, and
/// without the glass capsule iOS 26 puts behind a bar item.
UIBarButtonItem *FBPRepositoryBarButtonItem(id target, SEL action) {
    // The artwork is 40pt square, which a bar item would otherwise show at its
    // full size, so it is redrawn at bar size first.
    UIImage *art = [UIImage fbp_imageNamed:@"github"];
    UIImage *mark = art;
    if (art) {
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(22, 22)];
        mark = [[renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [art drawInRect:CGRectMake(0, 0, 22, 22)];
        }] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }

    FBPBarButtonItem *item = [[FBPBarButtonItem alloc] initWithImage:mark
                                                               style:UIBarButtonItemStylePlain
                                                              target:target
                                                              action:action];
    // The glyph is a disc with the mark cut out of it, so the icon colour paints
    // the disc, the way the about card carries it.
    item.tintColor = FBPIconColor();
    item.fbpPlain = YES;
    return item;
}

#pragma mark - Localization

// Loads <lang>.lproj/Localizable.strings from the resource bundle for the
// language picked inside the tweak (not the system language) and caches the two
// dictionaries currently in play: the chosen language and Base (the fallback).

static NSDictionary<NSString *, NSString *> *FBPStringsForLanguage(NSString *language) {
    static NSMutableDictionary<NSString *, NSDictionary *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });

    if (language.length == 0) language = @"Base";

    @synchronized(cache) {
        NSDictionary *strings = cache[language];
        if (strings) return strings;

        NSString *path = [NSBundle.fbp_resourceBundle pathForResource:@"Localizable"
                                                               ofType:@"strings"
                                                          inDirectory:nil
                                                      forLocalization:language];
        strings = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
        if (!strings) strings = @{};   // negative-cache so a missing file is not re-probed
        cache[language] = strings;
        return strings;
    }
}

NSString *FBPLocalizedString(NSString *key) {
    if (key.length == 0) return key;
    NSString *language = [FBPPrefs.shared stringForKey:FBPKeyLanguage];

    NSString *value = FBPStringsForLanguage(language)[key];
    if (value) return value;

    value = FBPStringsForLanguage(@"Base")[key];
    return value ?: key;
}

/// Liquid glass, or nil below iOS 26 — where the caller falls back to whatever
/// it drew before, because an imitation reads worse than the older material.
/// UIGlassEffect arrived in iOS 26 and the tweak builds against an older SDK, so
/// it is looked up at runtime rather than linked.
///
/// A nil tint is clear glass. A surface carrying white text wants one: plain
/// glass over a white photo leaves the text nothing to read against. Interactive
/// is the lensing that makes the material look liquid rather than frosted, and a
/// plain UIGlassEffect is born without it.
UIVisualEffect *FBPGlassEffect(UIColor *tint, BOOL interactive) {
    Class glass = NSClassFromString(@"UIGlassEffect");
    if (!glass) return nil;

    id effect = [[glass alloc] init];
    if (![effect isKindOfClass:UIVisualEffect.class]) return nil;

    if (tint && [effect respondsToSelector:@selector(setTintColor:)]) {
        [effect setTintColor:tint];
    }
    SEL setInteractive = NSSelectorFromString(@"setInteractive:");
    if (interactive && [effect respondsToSelector:setInteractive]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, setInteractive, YES);
    }
    return effect;
}

/// Its one knob is the merge distance, and it is the whole of the effect: a
/// glass view inside this one bends what is behind its neighbour as it nears,
/// which a glass view on its own never does however interactive it is.
UIVisualEffect *FBPGlassContainerEffect(CGFloat spacing) {
    Class container = NSClassFromString(@"UIGlassContainerEffect");
    if (!container) return nil;

    id effect = [[container alloc] init];
    if (![effect isKindOfClass:UIVisualEffect.class]) return nil;

    // Read off the running class: -setSpacing: takes a double, so the cast has
    // to say so or the value arrives in the wrong register.
    SEL setSpacing = NSSelectorFromString(@"setSpacing:");
    if (spacing > 0 && [effect respondsToSelector:setSpacing]) {
        ((void (*)(id, SEL, double))objc_msgSend)(effect, setSpacing, (double)spacing);
    }
    return effect;
}

/// A lens rather than a pane. A plain UIGlassEffect frosts and nothing more,
/// however interactive it is; the bending of what is behind, and the squish as
/// the shape moves, live on the glass object the effect is made from. Read off
/// the running class and tried on the device, where a lens made this way grew
/// a rim and a bulge the plain one never had.
///
/// Every step of it is private, so each one falls back to the plain glass
/// rather than to nothing.
UIVisualEffect *FBPGlassLensEffect(void) {
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    Class glassClass = NSClassFromString(@"_UIViewGlass");
    SEL fromGlass = NSSelectorFromString(@"effectWithGlass:");
    SEL lensing = NSSelectorFromString(@"setContentLensing:");
    SEL squish = NSSelectorFromString(@"setFlexible:");

    id glass = [[glassClass alloc] init];
    if (!effectClass || ![effectClass respondsToSelector:fromGlass] ||
        ![glass respondsToSelector:lensing] || ![glass respondsToSelector:squish]) {
        return FBPGlassEffect(nil, YES);
    }
    ((void (*)(id, SEL, BOOL))objc_msgSend)(glass, lensing, YES);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(glass, squish, YES);

    id effect = ((id (*)(id, SEL, id))objc_msgSend)(effectClass, fromGlass, glass);
    if (![effect isKindOfClass:UIVisualEffect.class]) return FBPGlassEffect(nil, YES);

    SEL interactive = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactive]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactive, YES);
    }
    return effect;
}

/// Facebook's own brand face, which is what "facebook plus" is drawn in.
///
/// Asked for inside the font scope: the size is chosen by the caller to fit
/// what it sits beside, so neither the user's font nor their text size may
/// change it.
UIFont *FBPWordmarkFont(CGFloat size) {
    FBPSetFontScopeActive(YES);
    UIFont *font = [UIFont fontWithName:@"OptimisticVFApp-Regular-Lite_Bold-95" size:size]
                   ?: [UIFont systemFontOfSize:size weight:UIFontWeightBold];
    FBPSetFontScopeActive(NO);
    return font;
}

UIFont *FBPFont(CGFloat size, UIFontWeight weight) {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    if (@available(iOS 13.0, *)) {
        UIFontDescriptor *rounded = [base.fontDescriptor
            fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
        if (rounded) return [UIFont fontWithDescriptor:rounded size:size];
    }
    return base;
}
