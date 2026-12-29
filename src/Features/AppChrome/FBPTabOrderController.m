// The tab bar's own buttons, in a list that can be dragged into any order.
//
// The tabs come from the bar itself rather than from a list written here: which
// ones an account has differs, Facebook names them in the reader's language,
// and a tab added in a later version should appear on its own. A hidden tab is
// still offered, since hiding one and moving it are separate choices.

#import "FBPTabOrderController.h"
#import "FBPTabOrder.h"
#import "FBPPrefs.h"
#import "FBPResources.h"

static NSString *const kCell = @"fbp.taborder.row";

#pragma mark - Cell

/// FBP-prefixed so the OLED sweep leaves its card colour alone.
@interface FBPTabOrderCell : UITableViewCell
@end
@implementation FBPTabOrderCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:UITableViewCellStyleDefault
                     reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = FBPCardColor();
        self.textLabel.font = FBPFont(16, UIFontWeightRegular);
        self.textLabel.textColor = UIColor.labelColor;
        self.showsReorderControl = YES;
    }
    return self;
}
@end

#pragma mark - Controller

@interface FBPTabOrderController ()
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, NSString *> *> *tabs;
@end

@implementation FBPTabOrderController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = FBPL(@"row.taborder.title");
    self.tabs = [self orderedTabs];

    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.tintColor = FBPTintColor();
    self.tableView.backgroundColor = FBPPanelColor();
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    // Always editing: the handles are the whole point of the screen, so there
    // is nothing for an Edit button to reveal.
    self.tableView.editing = YES;
    self.tableView.allowsSelectionDuringEditing = NO;

    [self.tableView registerClass:FBPTabOrderCell.class forCellReuseIdentifier:kCell];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:FBPL(@"row.taborder.reset")
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(resetTapped)];
    [self applyNavigationChrome];
}

/// A black, opaque navigation bar with a white rounded title.
- (void)applyNavigationChrome {
    UINavigationBar *bar = self.navigationController.navigationBar;
    if (!bar) return;
    self.navigationController.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    bar.tintColor = FBPTintColor();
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

/// What the bar last held, arranged by the saved order. A tab the order does
/// not name goes last, which is where the bar itself puts it.
- (NSArray<NSDictionary<NSString *, NSString *> *> *)orderedTabs {
    NSMutableArray *left = [FBPTabBarSeenTabs() mutableCopy];
    // Ours is not one of Facebook's, so the bar never reports it, but it moves
    // like the rest and belongs in the same list.
    if (FBPEnabled(FBPKeyFeedsTab)) {
        [left addObject:@{ FBPTabIdentifierKey : FBPFeedsTabIdentifier,
                           FBPTabNameKey : FBPL(@"tab.feeds") }];
    }
    NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:left.count];
    for (NSString *identifier in FBPTabBarOrder()) {
        for (NSDictionary *tab in left) {
            if (![identifier isEqualToString:tab[FBPTabIdentifierKey]]) continue;
            [sorted addObject:tab];
            [left removeObject:tab];
            break;
        }
    }
    [sorted addObjectsFromArray:left];
    return sorted;
}

- (void)save {
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (NSDictionary *tab in self.tabs) [identifiers addObject:tab[FBPTabIdentifierKey]];
    FBPTabBarSetOrder(identifiers);
}

- (void)resetTapped {
    FBPTabBarSetOrder(@[]);
    self.tabs = [self orderedTabs];
    [self.tableView reloadData];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.tabs.count;
}

- (NSString *)tableView:(UITableView *)tableView
    titleForFooterInSection:(NSInteger)section {
    return self.tabs.count ? FBPL(@"footer.taborder") : FBPL(@"row.taborder.empty");
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FBPTabOrderCell *cell = [tableView dequeueReusableCellWithIdentifier:kCell
                                                           forIndexPath:indexPath];
    cell.textLabel.text = self.tabs[indexPath.row][FBPTabNameKey];
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    return YES;
}

/// No delete button and no inset for one: the rows only move.
- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView
           editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView
    shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    return NO;
}

- (void)tableView:(UITableView *)tableView
    moveRowAtIndexPath:(NSIndexPath *)from
           toIndexPath:(NSIndexPath *)to {
    NSMutableArray *tabs = [self.tabs mutableCopy];
    NSDictionary *moved = tabs[from.row];
    [tabs removeObjectAtIndex:from.row];
    [tabs insertObject:moved atIndex:to.row];
    self.tabs = tabs;
    [self save];
}

@end
