#import "FBPSearchBar.h"

#import "FBPResources.h"

#import <objc/message.h>
#import <objc/runtime.h>

static const CGFloat kBarHeight = 48.0;
static const CGFloat kBarInset = 16.0;
static const CGFloat kBarGap = 10.0;

/// Real glass where the OS has it. Below iOS 26 the capsule is painted instead,
/// because a blur that only approximates the material reads as a mistake.
static UIVisualEffect *FBPSearchGlass(void) {
    Class glass = NSClassFromString(@"UIGlassEffect");
    if (!glass) return nil;
    SEL withStyle = @selector(effectWithStyle:);
    UIVisualEffect *effect =
        [glass respondsToSelector:withStyle]
            ? ((id (*)(Class, SEL, NSInteger))objc_msgSend)(glass, withStyle, 0)
            : [[glass alloc] init];
    return [effect isKindOfClass:UIVisualEffect.class] ? effect : nil;
}

@implementation FBPSearchBar {
    UITextField *_field;
}

+ (CGFloat)reservedHeight { return kBarHeight + kBarGap * 2; }

+ (instancetype)barInView:(UIView *)host placeholder:(NSString *)placeholder {
    FBPSearchBar *bar = [[self alloc] initWithFrame:CGRectZero];
    [bar buildWithPlaceholder:placeholder];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:bar];

    // The keyboard guide carries the bar up with the keyboard and parks it on
    // the safe area when there is none, so no notification bookkeeping is needed.
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:host.leadingAnchor constant:kBarInset],
        [bar.trailingAnchor constraintEqualToAnchor:host.trailingAnchor constant:-kBarInset],
        [bar.heightAnchor constraintEqualToConstant:kBarHeight],
        [bar.bottomAnchor constraintEqualToAnchor:host.keyboardLayoutGuide.topAnchor
                                         constant:-kBarGap],
    ]];
    return bar;
}

- (void)buildWithPlaceholder:(NSString *)placeholder {
    self.layer.cornerRadius = kBarHeight / 2.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.clipsToBounds = YES;

    UIVisualEffect *glass = FBPSearchGlass();
    UIView *content = self;
    if (glass) {
        UIVisualEffectView *effectView = [[UIVisualEffectView alloc] initWithEffect:glass];
        effectView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:effectView];
        [NSLayoutConstraint activateConstraints:@[
            [effectView.topAnchor constraintEqualToAnchor:self.topAnchor],
            [effectView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [effectView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [effectView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        ]];
        content = effectView.contentView;
    } else {
        self.backgroundColor = FBPCardColor();
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    }

    UIImageView *icon = [[UIImageView alloc]
        initWithImage:[UIImage fbp_symbolNamed:@"magnifyingglass" size:16]];
    icon.tintColor = FBPIconColor();
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:icon];

    _field = [[UITextField alloc] init];
    _field.font = FBPFont(16, UIFontWeightRegular);
    _field.textColor = UIColor.whiteColor;
    _field.tintColor = FBPTintColor();
    _field.clearButtonMode = UITextFieldViewModeWhileEditing;
    _field.returnKeyType = UIReturnKeySearch;
    _field.autocorrectionType = UITextAutocorrectionTypeNo;
    _field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _field.attributedPlaceholder = [[NSAttributedString alloc]
        initWithString:placeholder ?: @""
            attributes:@{ NSForegroundColorAttributeName : FBPIconColor(),
                          NSFontAttributeName : FBPFont(16, UIFontWeightRegular) }];
    _field.translatesAutoresizingMaskIntoConstraints = NO;
    [_field addTarget:self action:@selector(editingChanged)
     forControlEvents:UIControlEventEditingChanged | UIControlEventEditingDidEnd];
    [content addSubview:_field];

    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [icon.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:18],
        [icon.heightAnchor constraintEqualToConstant:18],
        [_field.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:10],
        [_field.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [_field.topAnchor constraintEqualToAnchor:content.topAnchor],
        [_field.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
    ]];
}

- (void)editingChanged {
    if (!self.onChange) return;
    NSString *query = [_field.text
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    self.onChange(query ?: @"");
}

@end
