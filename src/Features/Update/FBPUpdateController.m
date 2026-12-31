// Update screen: the app's mark, what version this is, the release notes as
// they were written, and where to get the build.

#import "FBPUpdateController.h"
#import "FBPUpdateChecker.h"
#import "FBPMarkdown.h"
#import "FBPPrefs.h"
#import "FBPResources.h"
#import "FBPSheet.h"

// The .deb lives on GitHub Releases; the patched .ipa lives on Telegram. The
// GitHub URL is resolved at tap time to whichever owner is live.
static NSString *const kTelegramURL = @"https://t.me/ReFacebookPlus";

static const CGFloat kSideMargin = 22.0;
static const CGFloat kActionHeight = 54.0;
static const CGFloat kCardRadius = 26.0;

static UIColor *FBPUpdateCanvas(void) {
    return [UIColor colorWithRed:0.035 green:0.039 blue:0.051 alpha:1];
}

static UIColor *FBPUpdateAccent(void) {
    return [UIColor colorWithRed:0.33 green:0.56 blue:1.0 alpha:1];
}

static UIColor *FBPUpdateInk(void) {
    return [UIColor colorWithWhite:1 alpha:0.96];
}

/// Glass on iOS 26, a plain translucent fill where that material is absent, so
/// the layout is the same on an older phone. The outer view goes in `host`;
/// content goes into the view returned, never into the host, which iOS 26
/// refuses outright.
static UIView *FBPUpdateGlass(CGFloat radius, UIView **host) {
    UIVisualEffect *effect = FBPGlassEffect(nil, NO);
    if (effect) {
        UIVisualEffectView *view = [[UIVisualEffectView alloc] initWithEffect:effect];
        view.clipsToBounds = YES;
        view.layer.cornerRadius = radius;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        view.translatesAutoresizingMaskIntoConstraints = NO;
        if (host) *host = view;
        return view.contentView;
    }

    UIView *view = [[UIView alloc] init];
    view.backgroundColor = [UIColor colorWithWhite:1 alpha:0.055];
    view.layer.cornerRadius = radius;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    view.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.09].CGColor;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    if (host) *host = view;
    return view;
}

@interface FBPUpdateController ()
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *changelog;
@property (nonatomic, strong) CAGradientLayer *wash;
@property (nonatomic, strong) CAGradientLayer *fade;
@end

@implementation FBPUpdateController

- (instancetype)initWithVersion:(NSString *)version changelog:(NSString *)changelog {
    if ((self = [super init])) {
        _version = [version stringByTrimmingCharactersInSet:
                    [NSCharacterSet characterSetWithCharactersInString:@"vV "]];
        _changelog = changelog.length ? changelog : FBPL(@"update.nochangelog");
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];

    // Pinned dark, like the welcome screen: the host app's light, dark or OLED
    // setting must not repaint a screen that is only ever shown over it.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self paintBackdrop];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.showsVerticalScrollIndicator = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *content = [[UIStackView alloc] init];
    content.axis = UILayoutConstraintAxisVertical;
    content.alignment = UIStackViewAlignmentFill;
    content.spacing = 24;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];

    [content addArrangedSubview:[self heroView]];
    for (UIView *card in [self noteCards]) [content addArrangedSubview:card];

    UIView *footer = [self footerView];
    [self.view addSubview:footer];

    UIView *fade = [self fadeView];
    [self.view addSubview:fade];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:footer.topAnchor],

        [content.topAnchor constraintEqualToAnchor:scroll.topAnchor constant:26],
        [content.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:-28],
        [content.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor
                                              constant:kSideMargin],
        [content.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor
                                               constant:-kSideMargin],

        [footer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [footer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [footer.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [fade.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [fade.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [fade.bottomAnchor constraintEqualToAnchor:footer.topAnchor],
        [fade.heightAnchor constraintEqualToConstant:40],
    ]];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    self.wash.frame = self.view.bounds;
    self.fade.frame = self.fade.superlayer.bounds;
}

#pragma mark - Surfaces

/// One soft light at the top rather than a gradient over the whole page, so the
/// screen reads as a surface with something behind it.
- (void)paintBackdrop {
    self.view.backgroundColor = FBPUpdateCanvas();

    CAGradientLayer *wash = [CAGradientLayer layer];
    wash.colors = @[
        (id)[UIColor colorWithRed:0.16 green:0.33 blue:0.74 alpha:0.55].CGColor,
        (id)[UIColor colorWithRed:0.10 green:0.16 blue:0.38 alpha:0.18].CGColor,
        (id)[FBPUpdateCanvas() colorWithAlphaComponent:0].CGColor,
    ];
    wash.locations = @[@0.0, @0.32, @1.0];
    [self.view.layer insertSublayer:wash atIndex:0];
    self.wash = wash;
}

- (UIView *)fadeView {
    UIView *holder = [[UIView alloc] init];
    holder.userInteractionEnabled = NO;
    holder.translatesAutoresizingMaskIntoConstraints = NO;

    CAGradientLayer *fade = [CAGradientLayer layer];
    fade.colors = @[ (id)[FBPUpdateCanvas() colorWithAlphaComponent:0].CGColor,
                     (id)FBPUpdateCanvas().CGColor ];
    [holder.layer addSublayer:fade];
    self.fade = fade;
    return holder;
}

#pragma mark - Hero

- (UIView *)heroView {
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;

    UIImage *logo = [UIImage imageNamed:@"logo"
                               inBundle:NSBundle.fbp_resourceBundle
          compatibleWithTraitCollection:nil];
    if (logo) {
        UIImageView *mark = [[UIImageView alloc] initWithImage:logo];
        mark.contentMode = UIViewContentModeScaleAspectFill;
        mark.clipsToBounds = YES;
        mark.layer.cornerRadius = 15;
        mark.layer.cornerCurve = kCACornerCurveContinuous;
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [stack addArrangedSubview:mark];
        [stack setCustomSpacing:18 afterView:mark];
        [NSLayoutConstraint activateConstraints:@[
            [mark.widthAnchor constraintEqualToConstant:58],
            [mark.heightAnchor constraintEqualToConstant:58],
        ]];
    }

    UILabel *title = [[UILabel alloc] init];
    title.text = [NSString stringWithFormat:@"%@ v%@", FBPL(@"update.title"), self.version];
    title.font = [UIFont systemFontOfSize:27 weight:UIFontWeightBold];
    title.textColor = FBPUpdateInk();
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;
    [stack addArrangedSubview:title];
    [stack setCustomSpacing:6 afterView:title];

    UILabel *subtitle = [[UILabel alloc] init];
    subtitle.text = [NSString stringWithFormat:FBPL(@"update.oncurrent"), FBP_VERSION];
    subtitle.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    subtitle.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.numberOfLines = 0;
    [stack addArrangedSubview:subtitle];

    return stack;
}

#pragma mark - Release notes

/// One card per section of the notes, each wearing its own name on its top
/// edge. A single card buries those names; on the edge they read as tabs on a
/// folder, and each section gets a beginning the eye can find.
- (NSArray<UIView *> *)noteCards {
    UIFont *body = [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular];
    NSArray<FBPMarkdownBlock *> *blocks =
        [FBPMarkdown blocksFromString:self.changelog
                                 font:body
                                color:[UIColor colorWithWhite:1 alpha:0.78]
                               accent:FBPUpdateAccent()];

    NSMutableArray<UIView *> *cards = [NSMutableArray array];
    NSMutableArray<FBPMarkdownBlock *> *group = [NSMutableArray array];
    // __block: a plain capture would freeze it at nil, which is its value when
    // the block below is made rather than when it runs.
    __block FBPMarkdownBlock *heading = nil;

    void (^close)(void) = ^{
        if (!heading && group.count == 0) return;
        [cards addObject:[self cardForSection:heading blocks:group]];
        [group removeAllObjects];
    };

    for (FBPMarkdownBlock *block in blocks) {
        if (block.kind == FBPMarkdownKindRule) continue;
        if (block.kind == FBPMarkdownKindSection) {
            close();
            heading = block;
            continue;
        }
        [group addObject:block];
    }
    close();
    return cards;
}

- (UIView *)cardForSection:(FBPMarkdownBlock *)section
                    blocks:(NSArray<FBPMarkdownBlock *> *)blocks {
    UIView *holder = [[UIView alloc] init];
    holder.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *card = nil;
    UIView *inner = FBPUpdateGlass(kCardRadius, &card);
    [holder addSubview:card];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [inner addSubview:stack];

    for (FBPMarkdownBlock *block in blocks) {
        UIView *view = [self viewForBlock:block];
        if (view) [stack addArrangedSubview:view];
    }

    UIView *badge = [self badgeForSection:section];
    [holder addSubview:badge];

    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:holder.topAnchor constant:17],
        [card.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor],
        [card.trailingAnchor constraintEqualToAnchor:holder.trailingAnchor],
        [card.bottomAnchor constraintEqualToAnchor:holder.bottomAnchor],

        [stack.topAnchor constraintEqualToAnchor:inner.topAnchor constant:22],
        [stack.leadingAnchor constraintEqualToAnchor:inner.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:inner.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:inner.bottomAnchor constant:-18],

        [badge.centerXAnchor constraintEqualToAnchor:holder.centerXAnchor],
        [badge.centerYAnchor constraintEqualToAnchor:card.topAnchor],
    ]];
    return holder;
}

- (UIView *)badgeForSection:(FBPMarkdownBlock *)section {
    UIView *host = nil;
    UIView *content = FBPUpdateGlass(17, &host);

    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 6;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:row];

    if (section.symbol.length) {
        UILabel *mark = [[UILabel alloc] init];
        mark.text = section.symbol;
        mark.font = [UIFont systemFontOfSize:12];
        [row addArrangedSubview:mark];
    }

    UILabel *label = [[UILabel alloc] init];
    label.attributedText = [[NSAttributedString alloc]
        initWithString:(section.text.string ?: @"").uppercaseString
            attributes:@{ NSFontAttributeName :
                              [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold],
                          NSForegroundColorAttributeName : FBPUpdateInk(),
                          NSKernAttributeName : @0.9 }];
    [row addArrangedSubview:label];

    [NSLayoutConstraint activateConstraints:@[
        [host.heightAnchor constraintEqualToConstant:34],
        [row.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [row.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:15],
        [row.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-15],
    ]];
    return host;
}

- (UIView *)viewForBlock:(FBPMarkdownBlock *)block {
    switch (block.kind) {
        case FBPMarkdownKindRule:
        case FBPMarkdownKindSection:
            return nil;

        case FBPMarkdownKindHeading: {
            UILabel *label = [[UILabel alloc] init];
            label.attributedText = [[NSAttributedString alloc]
                initWithString:block.text.string
                    attributes:@{ NSFontAttributeName :
                                      [UIFont systemFontOfSize:15.5
                                                        weight:UIFontWeightSemibold],
                                  NSForegroundColorAttributeName : FBPUpdateInk() }];
            label.numberOfLines = 0;
            return [self inset:label top:10 bottom:6];
        }

        case FBPMarkdownKindBullet: {
            UIView *holder = [[UIView alloc] init];

            UIView *dot = [[UIView alloc] init];
            dot.backgroundColor = [FBPUpdateAccent() colorWithAlphaComponent:0.75];
            dot.layer.cornerRadius = 2.5;
            dot.translatesAutoresizingMaskIntoConstraints = NO;
            [holder addSubview:dot];

            UILabel *label = [[UILabel alloc] init];
            label.attributedText = block.text;
            label.numberOfLines = 0;
            label.translatesAutoresizingMaskIntoConstraints = NO;
            [holder addSubview:label];

            [NSLayoutConstraint activateConstraints:@[
                [dot.leadingAnchor constraintEqualToAnchor:holder.leadingAnchor constant:20],
                [dot.topAnchor constraintEqualToAnchor:holder.topAnchor constant:12],
                [dot.widthAnchor constraintEqualToConstant:5],
                [dot.heightAnchor constraintEqualToConstant:5],

                [label.leadingAnchor constraintEqualToAnchor:dot.trailingAnchor constant:11],
                [label.trailingAnchor constraintEqualToAnchor:holder.trailingAnchor
                                                     constant:-18],
                [label.topAnchor constraintEqualToAnchor:holder.topAnchor constant:4],
                [label.bottomAnchor constraintEqualToAnchor:holder.bottomAnchor constant:-4],
            ]];
            return holder;
        }

        case FBPMarkdownKindParagraph: {
            UILabel *label = [[UILabel alloc] init];
            label.attributedText = block.text;
            label.numberOfLines = 0;
            return [self inset:label top:4 bottom:4];
        }
    }
}

- (UIView *)inset:(UIView *)view top:(CGFloat)top bottom:(CGFloat)bottom {
    UIStackView *holder = [[UIStackView alloc] initWithArrangedSubviews:@[ view ]];
    holder.layoutMarginsRelativeArrangement = YES;
    holder.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(top, 18, bottom, 18);
    return holder;
}

#pragma mark - Footer

- (UIView *)footerView {
    UIView *footer = [[UIView alloc] init];
    footer.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *github = [self actionRow:FBPL(@"update.github")
                               image:@"github"
                            monochrome:YES
                              action:@selector(openGitHub)];
    UIView *telegram = [self actionRow:FBPL(@"update.telegram")
                                 image:@"telegram"
                            monochrome:NO
                                action:@selector(openTelegram)];
    UIView *later = [self actionRow:FBPL(@"update.later")
                              image:nil
                         monochrome:NO
                             action:@selector(dismissTapped)];

    UIStackView *column =
        [[UIStackView alloc] initWithArrangedSubviews:@[ github, telegram, later ]];
    column.axis = UILayoutConstraintAxisVertical;
    column.alignment = UIStackViewAlignmentFill;
    column.spacing = 10;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:column];

    [NSLayoutConstraint activateConstraints:@[
        [column.topAnchor constraintEqualToAnchor:footer.topAnchor constant:6],
        [column.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor
                                             constant:kSideMargin],
        [column.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor
                                              constant:-kSideMargin],
        [column.bottomAnchor constraintEqualToAnchor:footer.safeAreaLayoutGuide.bottomAnchor
                                            constant:-8],
    ]];
    return footer;
}

/// A full width row of glass: the icon beside the words, centred, with the tap
/// target filling it. The icons are drawn at a fixed size because the bundled
/// artwork is much larger than it is shown at.
- (UIView *)actionRow:(NSString *)title
                image:(NSString *)image
           monochrome:(BOOL)monochrome
               action:(SEL)action {
    UIView *host = nil;
    UIView *content = FBPUpdateGlass(20, &host);

    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10;
    row.userInteractionEnabled = NO;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:row];

    UIImage *icon = image.length ? [UIImage imageNamed:image
                                             inBundle:NSBundle.fbp_resourceBundle
                        compatibleWithTraitCollection:nil]
                                 : nil;
    if (icon) {
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        CGSize target = CGSizeMake(22, 22);
        icon = [[[UIGraphicsImageRenderer alloc] initWithSize:target format:format]
                   imageWithActions:^(UIGraphicsImageRendererContext *context) {
                       [icon drawInRect:CGRectMake(0, 0, target.width, target.height)];
                   }];
        UIImageView *glyph = [[UIImageView alloc]
            initWithImage:[icon imageWithRenderingMode:
                               monochrome ? UIImageRenderingModeAlwaysTemplate
                                          : UIImageRenderingModeAlwaysOriginal]];
        glyph.tintColor = FBPUpdateInk();
        glyph.contentMode = UIViewContentModeScaleAspectFit;
        [row addArrangedSubview:glyph];
    }

    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    label.textColor = image.length ? FBPUpdateInk() : [UIColor colorWithWhite:1 alpha:0.55];
    [row addArrangedSubview:label];

    UIControl *tap = [[UIControl alloc] init];
    tap.translatesAutoresizingMaskIntoConstraints = NO;
    [tap addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:tap];

    [NSLayoutConstraint activateConstraints:@[
        [host.heightAnchor constraintEqualToConstant:kActionHeight],
        [row.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],
        [row.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [tap.topAnchor constraintEqualToAnchor:content.topAnchor],
        [tap.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [tap.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
        [tap.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
    ]];
    return host;
}

#pragma mark - Actions

- (void)openTelegram { [self openURLString:kTelegramURL]; }
- (void)openGitHub   { [self openURLString:[FBPUpdateChecker githubReleasesURL]]; }
- (void)dismissTapped { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)openURLString:(NSString *)string {
    NSURL *url = [NSURL URLWithString:string];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

@end
