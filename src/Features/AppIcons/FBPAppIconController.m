// Lists and applies Facebook's built-in alternate app icons.

#import "FBPAppIconController.h"
#import "FBPResources.h"
#import "FBPAlert.h"
#import "FBPToast.h"
#import "FBPUpdateChecker.h"

#import <objc/runtime.h>

#pragma mark - System icon-change alert suppression

// -setAlternateIconName: makes UIKit present its own unstyled "You have changed
// the icon for …" alert. The tweak replaces it with a toast, so the stock alert
// is dropped — but only the single alert that immediately follows the tweak's own
// icon change, guarded by this flag so no other alert in the app is ever affected.
static BOOL gFBPSuppressIconAlert = NO;

@implementation UIViewController (FBPIconAlert)

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method original = class_getInstanceMethod(
            self, @selector(presentViewController:animated:completion:));
        Method replacement = class_getInstanceMethod(
            self, @selector(fbp_presentViewController:animated:completion:));
        if (original && replacement) {
            method_exchangeImplementations(original, replacement);
        }
    });
}

- (void)fbp_presentViewController:(UIViewController *)viewControllerToPresent
                        animated:(BOOL)flag
                      completion:(void (^)(void))completion {
    if (gFBPSuppressIconAlert &&
        [viewControllerToPresent isKindOfClass:UIAlertController.class]) {
        gFBPSuppressIconAlert = NO;
        if (completion) completion();
        return;   // swallow the stock icon-change alert
    }
    // Not a swizzle recursion: names are exchanged, so this calls the original.
    [self fbp_presentViewController:viewControllerToPresent
                          animated:flag
                        completion:completion];
}

@end

// name  : the value passed to -setAlternateIconName: (nil = the default icon)
// title : what the row shows
// image : the icon file in Facebook's own bundle used for the preview
static NSString *const kName  = @"name";
static NSString *const kTitle = @"title";
static NSString *const kImage = @"image";

static NSString *const kCell = @"fbp.appicon.gridrow";

#pragma mark - Tiles

static const CGFloat kTileSpacing = 12.0;
static const CGFloat kTileInset   = 4.0;
static const CGFloat kTileArt     = 84.0;

static UIColor *FBPTileFill(void)   { return [UIColor colorWithWhite:1.0 alpha:0.06]; }
static UIColor *FBPTileBorder(void) { return [UIColor colorWithWhite:1.0 alpha:0.09]; }

/// One icon's own card: the artwork, its name under it, and a tick in the
/// corner when it is the one in use. A control rather than a view, so the whole
/// square is the tap target and the highlight comes for free.
@interface FBPAppIconTile : UIControl
@property (nonatomic, strong) UIImageView *art;
@property (nonatomic, strong) UILabel *name;
@property (nonatomic, strong) UIImageView *tick;
@end

@implementation FBPAppIconTile

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = FBPTileFill();
        self.layer.cornerRadius = 16.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = FBPTileBorder().CGColor;

        _art = [[UIImageView alloc] init];
        _art.contentMode = UIViewContentModeScaleAspectFill;
        _art.clipsToBounds = YES;
        // The home screen's own corner on a 84pt icon.
        _art.layer.cornerRadius = 19.0;
        _art.layer.cornerCurve = kCACornerCurveContinuous;
        _art.userInteractionEnabled = NO;
        _art.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_art];

        _name = [[UILabel alloc] init];
        _name.font = FBPFont(13, UIFontWeightMedium);
        _name.textColor = UIColor.labelColor;
        _name.textAlignment = NSTextAlignmentCenter;
        _name.numberOfLines = 1;
        _name.adjustsFontSizeToFitWidth = YES;
        _name.minimumScaleFactor = 0.75;
        _name.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_name];

        _tick = [[UIImageView alloc] initWithImage:
            [UIImage fbp_symbolNamed:@"checkmark.circle.fill" size:21]];
        _tick.tintColor = FBPTintColor();
        _tick.hidden = YES;
        _tick.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_tick];

        [NSLayoutConstraint activateConstraints:@[
            [_art.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [_art.widthAnchor constraintEqualToConstant:kTileArt],
            [_art.heightAnchor constraintEqualToConstant:kTileArt],
            [_art.topAnchor constraintEqualToAnchor:self.topAnchor constant:14],

            [_name.topAnchor constraintEqualToAnchor:_art.bottomAnchor constant:10],
            [_name.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [_name.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
            // The card ends under the name. It used to be squared off instead,
            // which left a band of nothing below every icon.
            [self.bottomAnchor constraintEqualToAnchor:_name.bottomAnchor constant:14],

            [_tick.topAnchor constraintEqualToAnchor:self.topAnchor constant:8],
            [_tick.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-8],
        ]];
    }
    return self;
}

- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    self.tick.hidden = !selected;
    self.layer.borderWidth = selected ? 2.0 : 1.0;
    self.layer.borderColor = selected ? FBPTintColor().CGColor : FBPTileBorder().CGColor;
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.6 : 1.0;
}

@end

/// Two tiles abreast. The grid is a table of these rather than a collection
/// view: the page is already a table, and the card behind it, the dark override
/// and the navigation chrome all come with that.
@interface FBPAppIconRowCell : UITableViewCell
@property (nonatomic, copy) NSArray<FBPAppIconTile *> *tiles;
@end

@implementation FBPAppIconRowCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:UITableViewCellStyleDefault
                     reuseIdentifier:reuseIdentifier])) {
        // No card behind the grid. A card around a row of cards was a frame
        // around a frame, and the one that carries meaning is the tile.
        self.backgroundColor = UIColor.clearColor;
        self.backgroundView = [[UIView alloc] init];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _tiles = @[[[FBPAppIconTile alloc] init], [[FBPAppIconTile alloc] init]];

        UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:_tiles];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.distribution = UIStackViewDistributionFillEqually;
        row.spacing = kTileSpacing;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:row];

        [NSLayoutConstraint activateConstraints:@[
            [row.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor
                                              constant:kTileInset],
            [row.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor
                                               constant:-kTileInset],
            [row.topAnchor constraintEqualToAnchor:self.contentView.topAnchor],
            [row.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor
                                             constant:-kTileSpacing],
        ]];
    }
    return self;
}

@end

@interface FBPAppIconController ()
@property (nonatomic, copy) NSArray<NSDictionary *> *icons;
// The applied icon name (nil = default), tracked locally so the checkmark
// updates the instant a row is tapped instead of waiting on -alternateIconName,
// which does not reliably reflect the change inside the completion handler.
@property (nonatomic, copy, nullable) NSString *selectedName;
@end

@implementation FBPAppIconController

- (instancetype)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        // The default icon carries no name; every other entry matches a key in
        // Facebook's CFBundleAlternateIcons and a PNG shipped in the app bundle.
        NSMutableArray<NSDictionary *> *icons = [@[
            @{ kTitle : @"Default",   kImage : @"Icon-Production60x60" },
            @{ kName : @"AltAppIconChill",     kTitle : @"Chill",     kImage : @"AltAppIconChill@2x" },
            @{ kName : @"AltAppIconDreamy",    kTitle : @"Dreamy",    kImage : @"AltAppIconDreamy@2x" },
            @{ kName : @"AltAppIconFab",       kTitle : @"Fab",       kImage : @"AltAppIconFab@2x" },
            @{ kName : @"AltAppIconFierce",    kTitle : @"Fierce",    kImage : @"AltAppIconFierce@2x" },
            @{ kName : @"AltAppIconLovey",     kTitle : @"Lovey",     kImage : @"AltAppIconLovey@2x" },
            @{ kName : @"AltAppIconVaporwave", kTitle : @"Vaporwave", kImage : @"AltAppIconVaporwave@2x" },
        ] mutableCopy];

        // Custom logos injected by build.py (its cyan step) show up as extra
        // "fbplus_" entries in the app's own CFBundleAlternateIcons; discover them
        // at runtime so they only appear when actually present in the bundle.
        [icons addObjectsFromArray:[self customIconEntries]];

        _icons = icons;
    }
    return self;
}

/// The fbplus_* alternate icons declared in the app's Info.plist, as row models.
/// Empty on any build where no custom logo was injected.
- (NSArray<NSDictionary *> *)customIconEntries {
    NSDictionary *bundleIcons = NSBundle.mainBundle.infoDictionary[@"CFBundleIcons"];
    NSDictionary *alternates = bundleIcons[@"CFBundleAlternateIcons"];
    if (![alternates isKindOfClass:NSDictionary.class]) return @[];

    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    for (NSString *name in alternates) {
        if (![name hasPrefix:@"fbplus_"]) continue;
        entries[entries.count] = @{ kName : name, kImage : name,
                                    kTitle : [self displayNameForIcon:name] };
    }
    // Stable, alphabetical order by display name.
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[kTitle] localizedCaseInsensitiveCompare:b[kTitle]];
    }];
    return entries;
}

/// "fbplus_neon_glow" -> "Neon Glow".
- (NSString *)displayNameForIcon:(NSString *)name {
    NSString *base = [name substringFromIndex:@"fbplus_".length];
    base = [base stringByReplacingOccurrencesOfString:@"_" withString:@" "];
    base = [base stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    return base.localizedCapitalizedString;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = FBPL(@"row.appicon.title");
    self.selectedName = [UIApplication.sharedApplication alternateIconName];

    // Match the main settings screen: a fixed dark panel that never shifts with
    // the host app's OLED / dark / light state.
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.tintColor = FBPTintColor();
    self.tableView.backgroundColor = FBPPanelColor();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;

    [self.tableView registerClass:FBPAppIconRowCell.class forCellReuseIdentifier:kCell];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 210.0;
    // The same mark every other page of the tweak carries. It used to be a
    // Done item, which on a pushed page sat where the mark does everywhere
    // else and dismissed the whole settings sheet rather than going back.
    self.navigationItem.rightBarButtonItem =
        FBPRepositoryBarButtonItem(self, @selector(openRepository));
    [self applyNavigationChrome];
}

/// A black, opaque navigation bar with a white rounded title, so the pushed page
/// reads as part of the same tweak UI in every theme.
- (void)applyNavigationChrome {
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (!bar) return;
    self.navigationController.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    bar.tintColor = FBPTintColor();
    if (@available(iOS 13.0, *)) {
        UINavigationBarAppearance *appearance = [[UINavigationBarAppearance alloc] init];
        [appearance configureWithOpaqueBackground];
        appearance.backgroundColor = FBPPanelColor();
        appearance.shadowColor = UIColor.clearColor;
        appearance.titleTextAttributes = @{
            NSForegroundColorAttributeName : FBPIconColor(),
            NSFontAttributeName : FBPFont(17, UIFontWeightSemibold),
        };
        bar.standardAppearance = appearance;
        bar.scrollEdgeAppearance = appearance;
        bar.compactAppearance = appearance;
    }
}

- (void)openRepository {
    NSURL *url = [NSURL URLWithString:[FBPUpdateChecker githubRepoURL]];
    if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

/// The value -setAlternateIconName: expects for the currently applied icon, or
/// nil for the default. Read from the controller's own optimistic state.
- (nullable NSString *)currentIconName {
    return self.selectedName;
}

#pragma mark - Table

// One section, so the inset-grouped style draws one card, and the tiles are
// the cards inside it.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)((self.icons.count + 1) / 2);
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return 4.0;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    return [[UIView alloc] init];
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return 8.0;
}

- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    return [[UIView alloc] init];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FBPAppIconRowCell *cell = [tableView dequeueReusableCellWithIdentifier:kCell
                                                             forIndexPath:indexPath];
    NSString *current = [self currentIconName];

    for (NSUInteger slot = 0; slot < cell.tiles.count; slot++) {
        FBPAppIconTile *tile = cell.tiles[slot];
        [tile removeTarget:nil action:NULL forControlEvents:UIControlEventAllEvents];

        NSUInteger index = (NSUInteger)indexPath.row * cell.tiles.count + slot;
        if (index >= self.icons.count) {
            // Emptied rather than hidden: a hidden view leaves the stack, and
            // the one tile left would then stretch across the whole row.
            tile.alpha = 0.0;
            tile.userInteractionEnabled = NO;
            tile.art.image = nil;
            tile.name.text = nil;
            tile.selected = NO;
            continue;
        }

        NSDictionary *entry = self.icons[index];
        NSString *name = entry[kName];   // nil for the default icon
        tile.alpha = 1.0;
        tile.userInteractionEnabled = YES;
        tile.tag = (NSInteger)index;
        // Only the default entry's title is localized; the alternates are
        // proper names (Chill, Dreamy, …) and stay as they are.
        tile.name.text = name ? entry[kTitle] : FBPL(@"appicon.default");
        tile.art.image = [UIImage imageNamed:entry[kImage]];
        tile.selected = name ? [name isEqualToString:current] : (current == nil);
        [tile addTarget:self action:@selector(tileTapped:)
       forControlEvents:UIControlEventTouchUpInside];
    }
    return cell;
}

- (void)tileTapped:(FBPAppIconTile *)tile {
    NSUInteger index = (NSUInteger)tile.tag;
    if (index >= self.icons.count) return;

    NSString *name = self.icons[index][kName];   // nil = default
    if (![UIApplication.sharedApplication supportsAlternateIcons]) {
        [self showError:FBPL(@"appicon.error.unsupported")];
        return;
    }

    NSString *title = name ? self.icons[index][kTitle] : FBPL(@"appicon.default");
    NSString *previous = self.selectedName;
    if (previous == name || [previous isEqualToString:name]) return;   // already applied

    // Move the tick immediately, then apply. Suppress the stock alert; a toast
    // confirms the change instead.
    self.selectedName = name;
    [self.tableView reloadData];

    // The stock alert is presented around (often just after) the completion, so
    // the flag stays armed until the swizzle catches that alert; a safety timer
    // disarms it if none arrives, so no later alert is ever swallowed.
    gFBPSuppressIconAlert = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ gFBPSuppressIconAlert = NO; });

    [UIApplication.sharedApplication setAlternateIconName:name
                                       completionHandler:^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (error) {
                gFBPSuppressIconAlert = NO;
                self.selectedName = previous;   // revert the optimistic move
                [self.tableView reloadData];
                [self showError:FBPL(@"appicon.error.failed")];
            } else {
                [FBPToastManager.shared
                    showMessage:[NSString stringWithFormat:FBPL(@"appicon.applied"), title]
                        success:YES];
            }
        });
    }];
}

#pragma mark - Helpers

- (void)showError:(NSString *)message {
    [FBPAlert showWithTitle:FBPL(@"row.appicon.title")
                    message:message
                cancelTitle:nil
               confirmTitle:FBPL(@"common.ok")
                destructive:NO
                  onConfirm:nil
                   onCancel:nil];
}

@end
