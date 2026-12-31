// First-run welcome screen: the app's mark, what the tweak is for, a card of
// what it does, and the ways out. Shown once on launch and again on demand from
// Settings.

#import "FBPWelcomeController.h"
#import "FBPUpdateChecker.h"
#import "FBPPrefs.h"
#import "FBPResources.h"
#import "FBPSheet.h"

static NSString *const kTelegramURL = @"https://t.me/ReFacebookPlus";

static const CGFloat kSideMargin = 22.0;
static const CGFloat kActionHeight = 54.0;

@interface FBPWelcomeController ()
@property (nonatomic, strong) UISwitch *dontShowSwitch;
@property (nonatomic, strong) CAGradientLayer *wash;
@property (nonatomic, strong) CAGradientLayer *fade;
@end

@implementation FBPWelcomeController

+ (void)presentIfNeeded {
    if (FBPEnabled(FBPKeyIntroduced)) return;

    // Give Facebook's own launch UI time to settle; presenting during
    // -didFinishLaunching lands on a controller that is about to be replaced.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self present];
    });
}

+ (void)present {
    UIViewController *host = [FBPSheetPresenter topViewController];
    while (host.presentedViewController) host = host.presentedViewController;
    if (!host) return;

    FBPWelcomeController *welcome = [[FBPWelcomeController alloc] init];
    welcome.modalPresentationStyle = UIModalPresentationOverFullScreen;
    [host presentViewController:welcome animated:YES completion:nil];
}

#pragma mark - Colours and surfaces

static UIColor *FBPWelcomeCanvas(void) {
    return [UIColor colorWithRed:0.035 green:0.039 blue:0.051 alpha:1];
}

static UIColor *FBPWelcomeAccent(void) {
    return [UIColor colorWithRed:0.33 green:0.56 blue:1.0 alpha:1];
}

static UIColor *FBPWelcomeInk(void) {
    return [UIColor colorWithWhite:1 alpha:0.96];
}

static UIColor *FBPWelcomeMuted(void) {
    return [UIColor colorWithWhite:1 alpha:0.55];
}

/// Glass on iOS 26, a plain translucent fill where that material is absent, so
/// the layout is the same on an older phone. The outer view goes in `host`;
/// content goes into the view returned, never into the host, which iOS 26
/// refuses outright.
static UIView *FBPWelcomeGlass(CGFloat radius, UIView **host) {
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

#pragma mark - Layout

- (void)viewDidLoad {
    [super viewDidLoad];

    // Pinned dark: the host app's light, dark or OLED setting must not repaint
    // a screen that is only ever shown over it.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self paintBackdrop];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.showsVerticalScrollIndicator = NO;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];

    UIStackView *content = [[UIStackView alloc] init];
    content.axis = UILayoutConstraintAxisVertical;
    content.alignment = UIStackViewAlignmentFill;
    content.spacing = 22;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];

    [content addArrangedSubview:[self heroView]];
    [content addArrangedSubview:[self featureCard]];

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

/// One soft light at the top rather than a gradient over the whole page, so the
/// screen reads as a surface with something behind it.
- (void)paintBackdrop {
    self.view.backgroundColor = FBPWelcomeCanvas();

    CAGradientLayer *wash = [CAGradientLayer layer];
    wash.colors = @[
        (id)[UIColor colorWithRed:0.16 green:0.33 blue:0.74 alpha:0.55].CGColor,
        (id)[UIColor colorWithRed:0.10 green:0.16 blue:0.38 alpha:0.18].CGColor,
        (id)[FBPWelcomeCanvas() colorWithAlphaComponent:0].CGColor,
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
    fade.colors = @[ (id)[FBPWelcomeCanvas() colorWithAlphaComponent:0].CGColor,
                     (id)FBPWelcomeCanvas().CGColor ];
    [holder.layer addSublayer:fade];
    self.fade = fade;
    return holder;
}

#pragma mark - Hero

- (UIView *)heroView {
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 16;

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
    title.text = @"Facebook Plus";
    title.font = [UIFont systemFontOfSize:31 weight:UIFontWeightBold];
    title.textColor = FBPWelcomeInk();
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;
    [stack addArrangedSubview:title];
    [stack setCustomSpacing:8 afterView:title];

    UILabel *blurb = [[UILabel alloc] init];
    blurb.text = FBPL(@"welcome.blurb");
    blurb.font = [UIFont systemFontOfSize:16 weight:UIFontWeightRegular];
    blurb.textColor = FBPWelcomeMuted();
    blurb.textAlignment = NSTextAlignmentCenter;
    blurb.numberOfLines = 0;
    [stack addArrangedSubview:blurb];

    return stack;
}

#pragma mark - What it does

- (UIView *)featureCard {
    UIView *card = nil;
    UIView *inner = FBPWelcomeGlass(22, &card);

    UIStackView *rows = [[UIStackView alloc] init];
    rows.axis = UILayoutConstraintAxisVertical;
    rows.alignment = UIStackViewAlignmentFill;
    rows.translatesAutoresizingMaskIntoConstraints = NO;
    [inner addSubview:rows];

    NSArray<NSDictionary *> *features = [self features];
    for (NSUInteger i = 0; i < features.count; i++) {
        if (i > 0) [rows addArrangedSubview:[self rowSeparator]];
        [rows addArrangedSubview:[self featureRow:features[i]]];
    }

    [NSLayoutConstraint activateConstraints:@[
        [rows.topAnchor constraintEqualToAnchor:inner.topAnchor],
        [rows.leadingAnchor constraintEqualToAnchor:inner.leadingAnchor],
        [rows.trailingAnchor constraintEqualToAnchor:inner.trailingAnchor],
        [rows.bottomAnchor constraintEqualToAnchor:inner.bottomAnchor],
    ]];
    return card;
}

/// Held clear of the leading edge so it starts where the words do, not under
/// the glyph.
- (UIView *)rowSeparator {
    UIView *line = [[UIView alloc] init];
    line.backgroundColor = [UIColor colorWithWhite:1 alpha:0.09];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [line.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;

    UIStackView *holder = [[UIStackView alloc] initWithArrangedSubviews:@[ line ]];
    holder.layoutMarginsRelativeArrangement = YES;
    holder.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(0, 66, 0, 0);
    return holder;
}

- (UIView *)featureRow:(NSDictionary *)feature {
    UIView *row = [[UIView alloc] init];

    UIView *well = [[UIView alloc] init];
    well.backgroundColor = [FBPWelcomeAccent() colorWithAlphaComponent:0.16];
    well.layer.cornerRadius = 11;
    well.layer.cornerCurve = kCACornerCurveContinuous;
    well.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:well];

    UIImage *glyphImage = [UIImage imageNamed:feature[@"image"]
                                     inBundle:NSBundle.fbp_resourceBundle
                compatibleWithTraitCollection:nil];
    UIImageView *glyph = [[UIImageView alloc]
        initWithImage:[glyphImage imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
    glyph.tintColor = FBPWelcomeAccent();
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [well addSubview:glyph];

    UILabel *title = [[UILabel alloc] init];
    title.text = feature[@"title"];
    title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    title.textColor = FBPWelcomeInk();
    title.numberOfLines = 0;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:title];

    UILabel *desc = [[UILabel alloc] init];
    desc.text = feature[@"desc"];
    desc.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    desc.textColor = FBPWelcomeMuted();
    desc.numberOfLines = 0;
    desc.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:desc];

    [NSLayoutConstraint activateConstraints:@[
        [well.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:18],
        [well.topAnchor constraintEqualToAnchor:row.topAnchor constant:14],
        [well.widthAnchor constraintEqualToConstant:36],
        [well.heightAnchor constraintEqualToConstant:36],

        [glyph.centerXAnchor constraintEqualToAnchor:well.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:well.centerYAnchor],
        [glyph.widthAnchor constraintEqualToConstant:19],
        [glyph.heightAnchor constraintEqualToConstant:19],

        [title.leadingAnchor constraintEqualToAnchor:well.trailingAnchor constant:12],
        [title.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-18],
        [title.topAnchor constraintEqualToAnchor:row.topAnchor constant:14],

        [desc.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [desc.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [desc.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:3],
        [desc.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-14],
    ]];
    return row;
}

- (NSArray<NSDictionary *> *)features {
    return @[
        @{@"image" : @"at",
          @"title" : FBPL(@"welcome.notify.title"),
          @"desc"  : FBPL(@"welcome.notify.desc")},
        @{@"image" : @"incognito",
          @"title" : FBPL(@"welcome.stories.title"),
          @"desc"  : FBPL(@"welcome.stories.desc")},
        @{@"image" : @"download",
          @"title" : FBPL(@"welcome.save.title"),
          @"desc"  : FBPL(@"welcome.save.desc")},
        @{@"image" : @"alert",
          @"title" : FBPL(@"welcome.confirm.title"),
          @"desc"  : FBPL(@"welcome.confirm.desc")},
        @{@"image" : @"setting",
          @"title" : FBPL(@"welcome.panel.title"),
          @"desc"  : FBPL(@"welcome.panel.desc")},
        @{@"image" : @"magic",
          @"title" : FBPL(@"welcome.calm.title"),
          @"desc"  : FBPL(@"welcome.calm.desc")},
    ];
}

#pragma mark - Footer

- (UIView *)footerView {
    UIView *footer = [[UIView alloc] init];
    footer.translatesAutoresizingMaskIntoConstraints = NO;

    UIView *github = [self linkCard:@"GitHub" image:@"github" monochrome:YES
                             action:@selector(openGitHub)];
    UIView *telegram = [self linkCard:@"Telegram" image:@"telegram" monochrome:NO
                               action:@selector(openTelegram)];

    UIStackView *pair = [[UIStackView alloc] initWithArrangedSubviews:@[ github, telegram ]];
    pair.axis = UILayoutConstraintAxisHorizontal;
    pair.distribution = UIStackViewDistributionFillEqually;
    pair.spacing = 10;

    UIStackView *column = [[UIStackView alloc] initWithArrangedSubviews:@[
        pair, [self dontShowCard], [self startButton]
    ]];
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
                                            constant:-10],
    ]];
    return footer;
}

/// The icon beside its label, the way every other row down here reads. Brand
/// names are not translated, so the titles are written here.
- (UIView *)linkCard:(NSString *)title
               image:(NSString *)image
          monochrome:(BOOL)monochrome
              action:(SEL)action {
    UIView *host = nil;
    UIView *content = FBPWelcomeGlass(20, &host);

    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 9;
    row.userInteractionEnabled = NO;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:row];

    UIImage *icon = [UIImage imageNamed:image
                               inBundle:NSBundle.fbp_resourceBundle
          compatibleWithTraitCollection:nil];
    if (icon) {
        // Drawn down to size: the bundled artwork is far larger than it shows at.
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        CGSize target = CGSizeMake(21, 21);
        icon = [[[UIGraphicsImageRenderer alloc] initWithSize:target format:format]
                   imageWithActions:^(UIGraphicsImageRendererContext *context) {
                       [icon drawInRect:CGRectMake(0, 0, target.width, target.height)];
                   }];
        UIImageView *glyph = [[UIImageView alloc]
            initWithImage:[icon imageWithRenderingMode:
                               monochrome ? UIImageRenderingModeAlwaysTemplate
                                          : UIImageRenderingModeAlwaysOriginal]];
        glyph.tintColor = FBPWelcomeInk();
        glyph.contentMode = UIViewContentModeScaleAspectFit;
        [row addArrangedSubview:glyph];
    }

    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    label.textColor = FBPWelcomeInk();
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

/// The switch sits in a card like everything else down here, so the foot of the
/// screen reads as one set of surfaces. Leading and trailing, not left and
/// right, so the row turns around with the language.
- (UIView *)dontShowCard {
    UIView *host = nil;
    UIView *content = FBPWelcomeGlass(20, &host);

    // Filled, at the weight the marks beside it carry: an outline glyph next to
    // two solid logos reads as the thin one out.
    UIImageView *glyph = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:@"eye.slash.fill"]];
    glyph.tintColor = FBPWelcomeInk();
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    glyph.preferredSymbolConfiguration =
        [UIImageSymbolConfiguration configurationWithPointSize:17
                                                        weight:UIImageSymbolWeightSemibold];
    [glyph setContentHuggingPriority:UILayoutPriorityRequired
                             forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *label = [[UILabel alloc] init];
    label.text = FBPL(@"welcome.dontShow");
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    label.textColor = FBPWelcomeInk();
    label.adjustsFontSizeToFitWidth = YES;   // one line in every language
    label.minimumScaleFactor = 0.7;

    UISwitch *toggle = [[UISwitch alloc] init];
    toggle.onTintColor = FBPWelcomeAccent();
    toggle.on = NO;
    [toggle setContentHuggingPriority:UILayoutPriorityRequired
                              forAxis:UILayoutConstraintAxisHorizontal];
    self.dontShowSwitch = toggle;

    UIStackView *row =
        [[UIStackView alloc] initWithArrangedSubviews:@[ glyph, label, toggle ]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:row];

    [NSLayoutConstraint activateConstraints:@[
        [host.heightAnchor constraintEqualToConstant:kActionHeight],
        [row.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
        [row.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:18],
        [row.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
    ]];
    return host;
}

/// The one thing this screen is for, so it is the only filled surface on it.
- (UIButton *)startButton {
    UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
    configuration.baseBackgroundColor = FBPWelcomeAccent();
    configuration.baseForegroundColor = UIColor.whiteColor;
    configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
    configuration.attributedTitle = [[NSAttributedString alloc]
        initWithString:FBPL(@"welcome.start")
            attributes:@{ NSFontAttributeName :
                              [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold] }];

    UIButton *button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintEqualToConstant:kActionHeight].active = YES;
    [button addTarget:self action:@selector(continueTapped)
     forControlEvents:UIControlEventTouchUpInside];
    return button;
}

#pragma mark - Actions

- (void)continueTapped {
    // The toggle is the user's choice about future auto-shows: on = never again.
    [FBPPrefs.shared setBool:self.dontShowSwitch.isOn forKey:FBPKeyIntroduced];
    [FBPPrefs.shared commit];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)openTelegram { [self openURLString:kTelegramURL]; }
- (void)openGitHub   { [self openURLString:[FBPUpdateChecker githubProfileURL]]; }

- (void)openURLString:(NSString *)string {
    NSURL *url = [NSURL URLWithString:string];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

@end
