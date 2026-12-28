// The repository's contributors.
//
// Asked of ungh.cc, which answers from its own copy of GitHub's replies and
// needs no token: GitHub itself allows an address sixty requests an hour
// without one, and a list of names is not worth spending that on. GitHub is
// still asked where ungh does not answer, and the answer is kept in the caches
// directory for six hours either way, so opening the page again costs nothing.
// Pulling the list down asks again whatever the cache says.

#import "FBPContributorsController.h"
#import "FBPResources.h"
#import "FBPGlass.h"
#import "FBPUpdateChecker.h"

#import <CoreText/SFNTLayoutTypes.h>

/// How long an answer stands before it is asked for again.
static const NSTimeInterval kCacheLife = 6 * 60 * 60;
/// GitHub pages its endpoint; one page is far more than this repository has.
static const NSInteger kPageSize = 100;
/// How many accounts are asked for their display name.
static const NSUInteger kNameLimit = 40;

static NSString *const kUngh = @"https://ungh.cc";
static NSString *const kGitHub = @"https://api.github.com";

static const CGFloat kRowHeight = 68.0;
static const CGFloat kInset = 16.0;
static const CGFloat kAvatar = 44.0;
/// Where a row's text begins, which is where the line between rows starts too.
static const CGFloat kTextInset = 12 + 22 + 8 + kAvatar + 12;

static NSString *const kCell = @"fbp.contributor.row";
static NSString *const kLogin = @"login";
static NSString *const kAvatarURL = @"avatar_url";
static NSString *const kProfileURL = @"html_url";
static NSString *const kCommits = @"contributions";
static NSString *const kName = @"name";

#pragma mark - Asking

static NSString *FBPEscaped(NSString *text) {
    return [text stringByAddingPercentEncodingWithAllowedCharacters:
            NSCharacterSet.URLPathAllowedCharacterSet] ?: @"";
}

/// JSON from one address, on a background queue. @c nil where nothing usable
/// came back, which is how the caller knows to ask the other service.
static void FBPFetchJSON(NSString *api, void (^then)(id json)) {
    NSURL *url = [NSURL URLWithString:api];
    NSMutableURLRequest *request = url ? [NSMutableURLRequest requestWithURL:url] : nil;
    if (!request) { then(nil); return; }
    request.timeoutInterval = 15.0;
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"Facebook-Plus" forHTTPHeaderField:@"User-Agent"];

    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithRequest:request
          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        if (error || status != 200 || data.length == 0) { then(nil); return; }
        then([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
    }];
    [task resume];
}

#pragma mark - The list, on disk

static NSString *FBPContributorsCachePath(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(
        NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [caches stringByAppendingPathComponent:@"fbplus-contributors.json"];
}

/// What was written last, however old. @c age is how long ago, or a number
/// past kCacheLife where there is nothing to read, so a missing file reads as
/// a stale one and is fetched.
static NSArray<NSDictionary *> *FBPCachedContributors(NSTimeInterval *age) {
    if (age) *age = kCacheLife + 1;
    NSString *path = FBPContributorsCachePath();
    NSDictionary *attributes =
        [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    NSDate *written = attributes[NSFileModificationDate];
    NSData *data = written ? [NSData dataWithContentsOfFile:path] : nil;
    if (!data) return nil;

    id list = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![list isKindOfClass:NSArray.class]) return nil;
    if (age) *age = -written.timeIntervalSinceNow;
    return list;
}

/// The names in the last answer, so they are not asked for twice.
static NSDictionary<NSString *, NSString *> *FBPKnownNames(void) {
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSDictionary *row in FBPCachedContributors(NULL)) {
        if ([row isKindOfClass:NSDictionary.class] &&
            [row[kLogin] isKindOfClass:NSString.class] &&
            [row[kName] isKindOfClass:NSString.class]) {
            known[row[kLogin]] = row[kName];
        }
    }
    return known;
}

#pragma mark - Reading an answer

/// ungh names an account and counts its commits; the picture and the profile
/// are addresses built from what it gives, since both follow from the account
/// id and the username and need no request of their own.
static NSMutableArray<NSMutableDictionary *> *FBPRowsFromUngh(id json) {
    if (![json isKindOfClass:NSDictionary.class]) return nil;
    id list = json[@"contributors"];
    if (![list isKindOfClass:NSArray.class]) return nil;

    NSMutableArray<NSMutableDictionary *> *kept = [NSMutableArray array];
    for (id entry in (NSArray *)list) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *login = entry[@"username"];
        NSNumber *account = entry[@"id"];
        if (![login isKindOfClass:NSString.class] || login.length == 0) continue;

        NSMutableDictionary *row = [@{
            kLogin : login,
            kProfileURL : [NSString stringWithFormat:@"https://github.com/%@",
                           FBPEscaped(login)],
        } mutableCopy];
        if ([account isKindOfClass:NSNumber.class]) {
            row[kAvatarURL] = [NSString stringWithFormat:
                @"https://avatars.githubusercontent.com/u/%lld?v=4", account.longLongValue];
        }
        if ([entry[@"contributions"] isKindOfClass:NSNumber.class]) {
            row[kCommits] = entry[@"contributions"];
        }
        [kept addObject:row];
    }
    return kept;
}

/// GitHub's own answer, which carries the addresses itself. Only the fields
/// the page draws are kept, so nothing else about an account is written down.
static NSMutableArray<NSMutableDictionary *> *FBPRowsFromGitHub(id json) {
    if (![json isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<NSMutableDictionary *> *kept = [NSMutableArray array];
    for (id entry in (NSArray *)json) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *login = entry[kLogin];
        if (![login isKindOfClass:NSString.class] || login.length == 0) continue;
        NSMutableDictionary *row = [@{ kLogin : login } mutableCopy];
        for (NSString *key in @[ kAvatarURL, kProfileURL ]) {
            if ([entry[key] isKindOfClass:NSString.class]) row[key] = entry[key];
        }
        if ([entry[kCommits] isKindOfClass:NSNumber.class]) row[kCommits] = entry[kCommits];
        [kept addObject:row];
    }
    return kept;
}

#pragma mark - Display names

/// One account's name. @c answered is NO only where neither service replied,
/// which is what stops the rest from being asked for; an account that simply
/// has no name set answers with nil and YES.
static void FBPFetchName(NSString *login, void (^then)(NSString *name, BOOL answered)) {
    NSString *path = [NSString stringWithFormat:@"/users/%@", FBPEscaped(login)];
    FBPFetchJSON([kUngh stringByAppendingString:path], ^(id json) {
        id account = [json isKindOfClass:NSDictionary.class] ? json[@"user"] : nil;
        if ([account isKindOfClass:NSDictionary.class]) {
            NSString *name = account[kName];
            then([name isKindOfClass:NSString.class] && name.length ? name : nil, YES);
            return;
        }
        FBPFetchJSON([kGitHub stringByAppendingString:path], ^(id own) {
            if (![own isKindOfClass:NSDictionary.class]) { then(nil, NO); return; }
            NSString *name = own[kName];
            then([name isKindOfClass:NSString.class] && name.length ? name : nil, YES);
        });
    });
}

/// Neither list carries a display name, so each account is asked for its own,
/// one at a time, and a name already known from the last answer is taken from
/// there. The walk stops at the first account that goes unanswered: a service
/// that is down or has had enough will not do better on the next one.
static void FBPFillNames(NSMutableArray<NSMutableDictionary *> *list,
                         NSUInteger index,
                         NSDictionary<NSString *, NSString *> *known,
                         void (^then)(void)) {
    if (index >= list.count || index >= kNameLimit) { then(); return; }
    NSMutableDictionary *row = list[index];
    NSString *seen = known[row[kLogin]];
    if (seen.length) {
        row[kName] = seen;
        FBPFillNames(list, index + 1, known, then);
        return;
    }
    FBPFetchName(row[kLogin], ^(NSString *name, BOOL answered) {
        if (!answered) { then(); return; }
        if (name.length) row[kName] = name;
        FBPFillNames(list, index + 1, known, then);
    });
}

#pragma mark - The whole list

/// Asks ungh first and GitHub second, fills in the names, writes what came
/// back and answers on the main queue. The repository is read from the one the
/// updater already points at.
static void FBPFetchContributors(void (^then)(NSArray<NSDictionary *> *list)) {
    NSDictionary<NSString *, NSString *> *known = FBPKnownNames();
    NSString *path = [NSURL URLWithString:[FBPUpdateChecker githubRepoURL]].path;
    void (^reply)(NSArray *) = ^(NSArray *list) {
        dispatch_async(dispatch_get_main_queue(), ^{ then(list); });
    };
    if (path.length == 0) { reply(nil); return; }

    void (^finish)(NSMutableArray<NSMutableDictionary *> *) =
        ^(NSMutableArray<NSMutableDictionary *> *list) {
        if (list.count == 0) { reply(nil); return; }
        FBPFillNames(list, 0, known, ^{
            NSData *keep = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
            [keep writeToFile:FBPContributorsCachePath() atomically:YES];
            reply(list);
        });
    };

    NSString *ungh = [NSString stringWithFormat:@"%@/repos%@/contributors", kUngh, path];
    FBPFetchJSON(ungh, ^(id json) {
        NSMutableArray<NSMutableDictionary *> *list = FBPRowsFromUngh(json);
        if (list.count) { finish(list); return; }

        NSString *own = [NSString stringWithFormat:@"%@/repos%@/contributors?per_page=%ld",
                         kGitHub, path, (long)kPageSize];
        FBPFetchJSON(own, ^(id fallback) { finish(FBPRowsFromGitHub(fallback)); });
    });
}

#pragma mark - Avatars

/// Decoration: fetched once per URL, never retried, never written to disk. A
/// row without one keeps its glyph.
static NSCache<NSString *, UIImage *> *FBPAvatarCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 60;
        cache.totalCostLimit = 4 * 1024 * 1024;
    });
    return cache;
}

/// Pictures already on their way, so redrawing a row mid-fetch does not ask
/// for the same one again.
static NSMutableSet<NSString *> *FBPAvatarsInFlight(void) {
    static NSMutableSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

static void FBPLoadAvatar(NSString *link, void (^then)(UIImage *image)) {
    NSURL *url = link.length ? [NSURL URLWithString:link] : nil;
    if (!url) return;

    UIImage *cached = [FBPAvatarCache() objectForKey:link];
    if (cached) { then(cached); return; }
    if ([FBPAvatarsInFlight() containsObject:link]) return;
    [FBPAvatarsInFlight() addObject:link];

    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithURL:url
      completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = !error && data.length > 0 && data.length < 2 * 1024 * 1024;
        UIImage *image = ok ? [UIImage imageWithData:data] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            [FBPAvatarsInFlight() removeObject:link];
            if (!image) return;
            [FBPAvatarCache() setObject:image forKey:link cost:(NSUInteger)data.length];
            then(image);
        });
    }];
    [task resume];
}

#pragma mark - Looks

/// Gold, silver and bronze for the first three, and the page's own grey below.
static UIColor *FBPRankColor(NSInteger rank) {
    switch (rank) {
        case 1:  return [UIColor colorWithRed:0.91 green:0.78 blue:0.47 alpha:1.0];
        case 2:  return [UIColor colorWithRed:0.80 green:0.83 blue:0.87 alpha:1.0];
        case 3:  return [UIColor colorWithRed:0.82 green:0.57 blue:0.42 alpha:1.0];
        default: return [UIColor colorWithWhite:1 alpha:0.45];
    }
}

static NSString *FBPCommitsText(NSInteger count) {
    return count == 1
        ? FBPL(@"contributors.commit")
        : [NSString stringWithFormat:FBPL(@"contributors.commits"), (long)count];
}

/// Figures that keep their column as the numbers change.
static UIFont *FBPFigureFont(CGFloat size, UIFontWeight weight) {
    UIFont *font = FBPFont(size, weight);
    UIFontDescriptor *figures = [font.fontDescriptor fontDescriptorByAddingAttributes:@{
        UIFontDescriptorFeatureSettingsAttribute : @[@{
            UIFontFeatureTypeIdentifierKey : @(kNumberSpacingType),
            UIFontFeatureSelectorIdentifierKey : @(kMonospacedNumbersSelector),
        }],
    }];
    return [UIFont fontWithDescriptor:figures size:font.pointSize];
}

static NSString *FBPDisplayName(NSDictionary *row) {
    NSString *name = row[kName];
    return name.length ? name : row[kLogin];
}

#pragma mark - A row

@interface FBPContributorCell : UITableViewCell
@property (nonatomic, strong) UILabel *rankLabel;
@property (nonatomic, strong) UIImageView *avatarView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *loginLabel;
@property (nonatomic, strong) UILabel *countLabel;
/// What the avatar on its way belongs to, so a row reused mid-fetch does not
/// end up wearing someone else's picture.
@property (nonatomic, copy) NSString *avatarLink;
@end

@implementation FBPContributorCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = FBPRowColor();
        UIView *selected = [[UIView alloc] init];
        selected.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06];
        self.selectedBackgroundView = selected;

        _rankLabel = [[UILabel alloc] init];
        _rankLabel.font = FBPFigureFont(13, UIFontWeightSemibold);
        _rankLabel.textAlignment = NSTextAlignmentCenter;
        _rankLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_rankLabel];

        _avatarView = [[UIImageView alloc] init];
        _avatarView.contentMode = UIViewContentModeScaleAspectFill;
        _avatarView.clipsToBounds = YES;
        _avatarView.layer.cornerRadius = kAvatar / 2;
        _avatarView.layer.borderWidth = 1.0;
        _avatarView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
        _avatarView.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_avatarView];

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = FBPFont(16, UIFontWeightMedium);
        _nameLabel.textColor = UIColor.labelColor;
        _nameLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_nameLabel];

        _loginLabel = [[UILabel alloc] init];
        _loginLabel.font = FBPFont(13, UIFontWeightRegular);
        _loginLabel.textColor = [UIColor colorWithWhite:1 alpha:0.42];
        _loginLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:_loginLabel];

        _countLabel = [[UILabel alloc] init];
        _countLabel.font = FBPFigureFont(13, UIFontWeightRegular);
        _countLabel.textColor = [UIColor colorWithWhite:1 alpha:0.45];
        _countLabel.textAlignment = NSTextAlignmentRight;
        _countLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_countLabel setContentHuggingPriority:UILayoutPriorityRequired
                                       forAxis:UILayoutConstraintAxisHorizontal];
        [_countLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                     forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:_countLabel];

        [NSLayoutConstraint activateConstraints:@[
            [_rankLabel.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor
                                                     constant:12],
            [_rankLabel.widthAnchor constraintEqualToConstant:22],
            [_rankLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],

            [_avatarView.leadingAnchor constraintEqualToAnchor:_rankLabel.trailingAnchor
                                                      constant:8],
            [_avatarView.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
            [_avatarView.widthAnchor constraintEqualToConstant:kAvatar],
            [_avatarView.heightAnchor constraintEqualToConstant:kAvatar],

            [_nameLabel.leadingAnchor constraintEqualToAnchor:_avatarView.trailingAnchor
                                                     constant:12],
            [_nameLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_countLabel.leadingAnchor
                                                                constant:-10],
            [_nameLabel.bottomAnchor constraintEqualToAnchor:self.contentView.centerYAnchor
                                                    constant:-1],

            [_loginLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_loginLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_countLabel.leadingAnchor
                                                                 constant:-10],
            [_loginLabel.topAnchor constraintEqualToAnchor:self.contentView.centerYAnchor
                                                  constant:3],

            [_countLabel.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor
                                                       constant:-14],
            [_countLabel.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor],
        ]];
    }
    return self;
}

- (void)showContributor:(NSDictionary *)row rank:(NSInteger)rank {
    UIColor *colour = FBPRankColor(rank);
    self.rankLabel.text = [NSString stringWithFormat:@"%ld", (long)rank];
    self.rankLabel.textColor = colour;
    self.avatarView.layer.borderColor =
        (rank <= 3 ? [colour colorWithAlphaComponent:0.5]
                   : [UIColor colorWithWhite:1 alpha:0.10]).CGColor;
    self.nameLabel.text = FBPDisplayName(row);
    self.loginLabel.text = [@"@" stringByAppendingString:row[kLogin] ?: @""];
    self.countLabel.text = FBPCommitsText([row[kCommits] integerValue]);

    NSString *link = row[kAvatarURL];
    self.avatarLink = link;
    self.avatarView.image = nil;
    __weak FBPContributorCell *weakCell = self;
    FBPLoadAvatar(link, ^(UIImage *image) {
        FBPContributorCell *cell = weakCell;
        if ([cell.avatarLink isEqualToString:link]) cell.avatarView.image = image;
    });
}

@end

#pragma mark - Page

@implementation FBPContributorsController {
    NSArray<NSDictionary *> *_rows;
    UILabel *_message;
    UIRefreshControl *_refresh;
    BOOL _fetching;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = FBPL(@"info.contributors");

    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.view.tintColor = FBPTintColor();
    FBPInstallPanel(self.tableView);
    self.tableView.rowHeight = kRowHeight;
    self.tableView.separatorColor = [UIColor colorWithWhite:1 alpha:0.14];
    self.tableView.separatorInset = UIEdgeInsetsMake(0, kTextInset, 0, 0);
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, kInset, 0);
    if (@available(iOS 15.0, *)) self.tableView.sectionHeaderTopPadding = 0;
    [self.tableView registerClass:FBPContributorCell.class forCellReuseIdentifier:kCell];

    _message = [[UILabel alloc] init];
    _message.font = FBPFont(15, UIFontWeightRegular);
    _message.textColor = UIColor.secondaryLabelColor;
    _message.textAlignment = NSTextAlignmentCenter;
    _message.numberOfLines = 0;
    _message.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *panel = self.tableView.backgroundView;
    [panel addSubview:_message];
    [NSLayoutConstraint activateConstraints:@[
        [_message.centerXAnchor constraintEqualToAnchor:panel.centerXAnchor],
        [_message.centerYAnchor constraintEqualToAnchor:panel.centerYAnchor],
        [_message.widthAnchor constraintLessThanOrEqualToAnchor:panel.widthAnchor],
    ]];

    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self
                 action:@selector(refreshTapped)
       forControlEvents:UIControlEventValueChanged];
    self.refreshControl = _refresh;

    NSTimeInterval age = 0;
    _rows = FBPCachedContributors(&age);
    [self.tableView reloadData];
    if (_rows.count == 0 || age > kCacheLife) [self fetch];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    FBPLayoutGlassCards(self.tableView);
}

#pragma mark Contents

- (void)refreshTapped {
    [self fetch];
}

- (void)fetch {
    if (_fetching) return;
    _fetching = YES;
    _message.text = @"";
    __weak FBPContributorsController *weakPage = self;
    FBPFetchContributors(^(NSArray<NSDictionary *> *list) {
        FBPContributorsController *page = weakPage;
        if (!page) return;
        page->_fetching = NO;
        [page->_refresh endRefreshing];
        if (list.count) page->_rows = list;
        page->_message.text = page->_rows.count ? @"" : FBPL(@"common.error");
        [page.tableView reloadData];
    });
}

#pragma mark Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    FBPContributorCell *cell =
        [tableView dequeueReusableCellWithIdentifier:kCell forIndexPath:indexPath];
    [cell showContributor:_rows[(NSUInteger)indexPath.row] rank:indexPath.row + 1];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *link = _rows[(NSUInteger)indexPath.row][kProfileURL];
    NSURL *profile = link.length ? [NSURL URLWithString:link] : nil;
    if (profile) {
        [UIApplication.sharedApplication openURL:profile options:@{} completionHandler:nil];
    }
}

@end
