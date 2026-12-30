// Specialised ad blocking for surfaces that do not flow through the News Feed
// model path (FBPFeedHooks handles that one).
//
//  * Watch / video feed ads come from FBVideoFeedAdsPool, which hands the player
//    an array of ad items to interleave. Returning an empty array leaves the
//    organic videos untouched and inserts nothing.
//  * In-video ads — the pre-roll, mid-roll and pod breaks inside a Watch video —
//    never reach a feed model either: FBInstreamAdController decides whether to
//    fetch them at all, and it already ships a kill switch of its own.
//  * Story ("Snacks") ads are loaded by FBSnacksAdsPaginatingFetcher ahead of
//    time; no-oping its fetch entry points means an ad is never requested, so no
//    gap is left between stories.
//  * Marketplace is React Native / Relay: its ads never reach a native model, so
//    they are dropped at the GraphQL layer instead (see the Marketplace section).
//
// Each hook installs only when its target class and selector are present, so a
// build that renames one degrades just that surface. Every ad rule here is gated
// on the single "Remove Ads" preference (FBPKeyNoAds) — there is no separate
// toggle. The Marketplace hook also clears the group and Page suggestion units,
// which answer to their own two switches (see FBPMarketplaceSuggestions).

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"
#import "FBPMarketplaceSuggestions.h"

#import <objc/runtime.h>

#pragma mark - Feed-model ad detection
//
// The News Feed ad units flow through the single FBMemModelObject filter in
// FBPFeedHooks. Rather than hook that model class a second time here — which
// would mean two installers racing on one method — the ad-specific test lives in
// this function and the feed filter calls it. So every ad rule stays in this
// file, and the model is still hooked exactly once.

/// The advertiser's pitch dressed as a comment: commentCtaData under a story's
/// sponsoredData. FBCommentStreamAdsCTAPlugin draws it as a comment bubble whose
/// tap opens Messenger, and FBUFICommentButtonComponent adds one to the comment
/// count for it. Every reader treats nil as "no such comment", so dropping the
/// model removes the bubble and the phantom count and leaves real comments be.
/// Compared by class: this runs for every object the Pando tree materialises.
static BOOL FBPIsCommentCTA(id model) {
    static Class commentCTA;
    if (!commentCTA) {
        Class found = objc_getClass("FBMemFBFeedCommentCTAData");
        if (!found) {
            return NO;
        }
        commentCTA = found;
        FBPLogOnce(@"FBMemFBFeedCommentCTAData resolved — "
                   @"Messenger ad comments blocked");
    }
    return [model class] == commentCTA;
}

/// YES when a feed-unit model is a paid/ad unit the user has chosen to block.
BOOL FBPModelIsBlockedAd(id model) {
    if (!model) return NO;

    // Both an ad and a Messenger prompt, so either switch removes it.
    if (FBPIsCommentCTA(model) &&
        (FBPEnabled(FBPKeyNoAds) || FBPEnabled(FBPKeyNoMessengerBar))) {
        FBPTraceFire("ads.commentCTA.dropped");
        return YES;
    }

    // "SPONSORED" category token, and any unit carrying sponsoredData (a paid
    // unit even when its category token says otherwise).
    if (FBPEnabled(FBPKeyNoAds)) {
        if ([model respondsToSelector:@selector(category)]) {
            NSString *category = [model category];
            if ([category isKindOfClass:NSString.class] &&
                [category isEqualToString:@"SPONSORED"]) {
                return YES;
            }
        }
        if ([model respondsToSelector:@selector(sponsoredData)] &&
            [model sponsoredData] != nil) {
            return YES;
        }
    }

    return NO;
}

#pragma mark - Watch / video feed ads

%group FBPVideoAds

%hook FBVideoFeedAdsPool

- (NSArray *)insertedItems {
    FBPTraceFire("ads.FBVideoFeedAdsPool.insertedItems");
    if (FBPEnabled(FBPKeyNoAds)) return @[];
    return %orig;
}

%end

%end // FBPVideoAds

#pragma mark - In-video (in-stream) ads

%group FBPInstreamAds

%hook FBInstreamAdController

- (BOOL)disableInstreamAd {
    FBPTraceFire("ads.FBInstreamAdController.disableInstreamAd");
    if (FBPEnabled(FBPKeyNoAds)) return YES;
    return %orig;
}

- (BOOL)shouldShowAdPod {
    if (FBPEnabled(FBPKeyNoAds)) return NO;
    return %orig;
}

%end

%end // FBPInstreamAds

#pragma mark - Story ("Snacks") ads

%group FBPStoryAds

%hook FBSnacksAdsPaginatingFetcher

- (void)startFetch:(id)arg1 organicConsumption:(id)arg2 {
    FBPTraceFire("ads.FBSnacksAdsPaginatingFetcher.startFetch");
    if (FBPEnabled(FBPKeyNoAds)) return;
    %orig;
}

- (void)fetchAdsForStoryWithRequestPayload:(id)payload {
    FBPTraceFire("ads.FBSnacksAdsPaginatingFetcher.fetchAdsForStoryWithRequestPayload");
    if (FBPEnabled(FBPKeyNoAds)) return;
    %orig;
}

- (void)fetchAdsForStoryWithRequestPayloadAsync:(id)payload {
    FBPTraceFire("ads.FBSnacksAdsPaginatingFetcher.fetchAdsForStoryWithRequestPayloadAsync");
    if (FBPEnabled(FBPKeyNoAds)) return;
    %orig;
}

%end

%end // FBPStoryAds

#pragma mark - Marketplace ads (React Native / Relay)
//
// Marketplace is a React Native surface: Relay fetches with GraphQL over
// RCTNetworking, and every request names its query in an "X-FB-Friendly-Name"
// header or an fb_api_req_friendly_name body param. While Remove Ads is on,
// -[RCTNetworking handlerForRequest:] does two things with that name:
// a dedicated ad or sponsored-feed query is handed a handler that fails it at
// once, so its QueryRenderer renders nothing; every other Marketplace query is
// wrapped, buffered and stripped of items whose __typename is an ad type or
// that carry a sponsored/boosted marker, since the home-pagination, search and
// category grids blend ads in without "Feed" anywhere in their name.
// Prefetched responses never reach either path: see the prefetch cache below.
//
// The core GraphQL-layer logic is adapted from a third-party source; see
// THIRD_PARTY_NOTICES.md. Restyled here as a toggle-gated port in the tweak's own
// conventions.

// A census, not a filter. Every story_type a Marketplace response carries is
// reported the first time it is seen, with whether it sat under an edge's
// "node" and whether the switches name it. One capture then answers all three
// questions the binary could not: whether these responses carry story_type at
// all, which values they really carry, and whether a unit is always reached
// through "node", which is the one place the filter looks.
static void FBPMarketplaceCensusStoryTypes(id json, NSSet<NSString *> *types, BOOL underNode) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });

    if ([json isKindOfClass:[NSArray class]]) {
        for (id item in json) FBPMarketplaceCensusStoryTypes(item, types, NO);
        return;
    }
    if (![json isKindOfClass:[NSDictionary class]]) return;

    id type = ((NSDictionary *)json)[@"story_type"];
    if ([type isKindOfClass:[NSString class]]) {
        BOOL fresh = NO;
        @synchronized (seen) {
            if (seen.count < 60 && ![seen containsObject:type]) {
                [seen addObject:type];
                fresh = YES;
            }
        }
        if (fresh) {
            FBPLog(@"marketplace: story_type %@ · under node: %@ · named by a switch: %@",
                   type, underNode ? @"yes" : @"no",
                   [types containsObject:type] ? @"yes" : @"no");
        }
    }
    for (NSString *key in [(NSDictionary *)json allKeys]) {
        FBPMarketplaceCensusStoryTypes(((NSDictionary *)json)[key], types,
                                       [key isEqualToString:@"node"]);
    }
}

// The suggestion units whose switches are on. One answer, so every door below
// agrees about what a payload is being filtered for. Declared in the header,
// which keeps FBPMarketplaceSuggestions.m free of the preferences.
NSSet<NSString *> *FBPMarketplaceActiveSuggestions(void) {
    return FBPMarketplaceSuggestionTypes(FBPEnabled(FBPKeyNoGroupSuggestions),
                                         FBPEnabled(FBPKeyNoSuggestedPages));
}

// A dedicated ad surface to fail outright. Two families: "…Ads…Query" (Home/Local/
// PDP/InstantIntent/Themed/Pagination/BoostedListing…) and the pure
// "…SponsoredFeed…Query" surfaces, which carry only ads. "Ads" needs an uppercase
// letter or the end after it so Address/Adsomething never match; only queries are
// failed, never mutations.
static BOOL FBPMarketplaceIsAdQuery(NSString *name) {
    if (name.length == 0) return NO;

    static NSSet<NSString *> *names;
    static NSRegularExpression *adsRe;
    static NSRegularExpression *sponsoredRe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"MarketplaceHomeFeedAdsQueryRendererQuery",
            @"MarketplaceHomeFeedAdsPaginationQuery",
            @"MarketplaceHomeFeedBoostedListingAdsQuery",
            @"MarketplaceHomeFeedBoostedListingAdsPaginationQuery",
            @"MarketplaceContextualSponsoredFeedSurfaceQuery",
            @"MarketplacePersonalizedSponsoredFeedQuery",
        ]];
        adsRe = [NSRegularExpression
            regularExpressionWithPattern:@"^Marketplace\\w*Ads(?:[A-Z]\\w*)?Query$"
                                 options:0
                                   error:nil];
        sponsoredRe = [NSRegularExpression
            regularExpressionWithPattern:@"^Marketplace\\w*SponsoredFeed\\w*Query$"
                                 options:0
                                   error:nil];
    });

    if ([names containsObject:name]) return YES;
    NSRange full = NSMakeRange(0, name.length);
    return [adsRe firstMatchInString:name options:0 range:full] != nil ||
           [sponsoredRe firstMatchInString:name options:0 range:full] != nil;
}

// Any Marketplace query that was not failed may still blend ads into its response,
// so filter them all rather than only the "…Feed…" names. The strip no-ops when a
// response has no ads, so wrapping a listing/PDP/mutation query is harmless.
static BOOL FBPMarketplaceShouldFilterQuery(NSString *name) {
    // Not a prefix: the binary also carries FBMarketplaceFeedQuery,
    // FBMarketplacePlainHomeAppQuery and MBQMarketplace… names, which a prefix
    // test walked straight past.
    return [name rangeOfString:@"Marketplace"].location != NSNotFound;
}

// An ad __typename: MarketplaceAdStory, MarketplaceSearchAdStory, …AdsBlended…,
// SponsoredX. Requires an uppercase letter after "Ad"/"Ads" so Additional/Address
// never match.
static BOOL FBPMarketplaceIsAdTypename(NSString *typeName) {
    if (typeName.length == 0) return NO;
    static NSRegularExpression *re;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"Ads?[A-Z]|Sponsored"
                                                      options:0
                                                        error:nil];
    });
    return [re firstMatchInString:typeName options:0 range:NSMakeRange(0, typeName.length)] != nil;
}

// The friendly name of a request: the header first, else the body's
// fb_api_req_friendly_name param.
static NSString *FBPMarketplaceFriendlyName(NSURLRequest *request) {
    NSString *name = [request valueForHTTPHeaderField:@"X-FB-Friendly-Name"];
    if (name.length) return name;

    NSData *body = request.HTTPBody;
    if (body.length == 0 || body.length > 512 * 1024) return nil;
    NSString *str = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    NSRange r = [str rangeOfString:@"fb_api_req_friendly_name="];
    if (r.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(r);
    NSRange end = [str rangeOfString:@"&" options:0 range:NSMakeRange(start, str.length - start)];
    NSString *value = [str substringWithRange:
        NSMakeRange(start, (end.location == NSNotFound ? str.length : end.location) - start)];
    return value.stringByRemovingPercentEncoding ?: value;
}

// A boosted listing can reach the grid with an ordinary listing __typename and
// only a sponsored/boosted marker field. These keys are ad-only: a truthy value
// on an edge node means the item is paid. Organic listings leave them null/absent.
static BOOL FBPMarketplaceDictIsSponsored(NSDictionary *dict) {
    static NSArray<NSString *> *presenceKeys;  // present and non-null => ad
    static NSArray<NSString *> *boolKeys;      // == YES => ad
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        presenceKeys = @[@"sponsored_data", @"sponsoredData",
                         @"boosted_listing", @"boostedListingAdsData",
                         @"ad_id", @"ad_client_token"];
        boolKeys = @[@"is_sponsored", @"isSponsored"];
    });
    for (NSString *k in presenceKeys) {
        id v = dict[k];
        if (!v || v == (id)NSNull.null) continue;
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] == 0) continue;
        return YES;
    }
    for (NSString *k in boolKeys) {
        id v = dict[k];
        if ([v isKindOfClass:[NSNumber class]] && [v boolValue]) return YES;
    }
    return NO;
}

// An edge is an ad if it, its node, or the node's story is an ad __typename, or if
// any of those carries a sponsored/boosted marker field. Returns the matched token
// (a __typename or a marker label) as a truthy "drop this" signal, else nil.
static NSString *FBPMarketplaceAdTypenameOfItem(id item) {
    if (![item isKindOfClass:[NSDictionary class]]) return nil;
    NSMutableArray *candidates = [NSMutableArray arrayWithObject:item];
    for (NSString *key in @[@"node", @"story"]) {
        id v = item[key];
        if ([v isKindOfClass:[NSDictionary class]]) {
            [candidates addObject:v];
            id story = v[@"story"];
            if ([story isKindOfClass:[NSDictionary class]]) [candidates addObject:story];
        }
    }
    for (NSDictionary *c in candidates) {
        id t = c[@"__typename"];
        if ([t isKindOfClass:[NSString class]] && FBPMarketplaceIsAdTypename(t)) return t;
        if (FBPMarketplaceDictIsSponsored(c)) return @"<sponsored-marker>";
    }
    return nil;
}

static NSUInteger FBPMarketplaceStripAds(id obj);

// A value can be a JSON document in a string rather than a parsed branch: the
// chunked payloads carry one, and a walker that only descends containers goes
// straight past the ads inside it. Returns the rewritten string, or nil.
static NSString *FBPMarketplaceStripAdsInJSONString(NSString *text, NSUInteger *removed) {
    if (text.length < 2) return nil;
    unichar first = [text characterAtIndex:0];
    if (first != '{' && first != '[') return nil;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id tree = data ? [NSJSONSerialization JSONObjectWithData:data
                                                     options:NSJSONReadingMutableContainers
                                                       error:nil]
                   : nil;
    if (!tree) return nil;
    NSUInteger n = FBPMarketplaceStripAds(tree);
    if (n == 0) return nil;
    NSData *out = [NSJSONSerialization dataWithJSONObject:tree options:0 error:nil];
    if (!out) return nil;
    *removed += n;
    return [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding];
}

// Recursively removes ad items from any array reached in the parsed response.
static NSUInteger FBPMarketplaceStripAds(id obj) {
    NSUInteger removed = 0;
    if ([obj isKindOfClass:[NSMutableArray class]]) {
        NSMutableArray *arr = obj;
        for (NSInteger i = (NSInteger)arr.count - 1; i >= 0; i--) {
            id item = arr[i];
            if (FBPMarketplaceAdTypenameOfItem(item)) {
                [arr removeObjectAtIndex:i];
                removed++;
            } else if ([item isKindOfClass:[NSString class]]) {
                NSString *rewritten = FBPMarketplaceStripAdsInJSONString(item, &removed);
                if (rewritten) arr[i] = rewritten;
            } else {
                removed += FBPMarketplaceStripAds(item);
            }
        }
    } else if ([obj isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *dict = obj;
        for (id key in [dict allKeys]) {
            id value = dict[key];
            if ([value isKindOfClass:[NSString class]]) {
                NSString *rewritten = FBPMarketplaceStripAdsInJSONString(value, &removed);
                if (rewritten) dict[key] = rewritten;
            } else {
                removed += FBPMarketplaceStripAds(value);
            }
        }
    }
    return removed;
}

// Returns a filtered copy of the response, or the original if nothing changed or
// it is not JSON. Handles single JSON documents and newline-separated streamed
// payloads; anything unexpected (multipart, etc.) is left untouched.
static NSData *FBPMarketplaceFilterResponse(NSData *data, NSString *name) {
    if (data.length == 0) return data;
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!body) return data;

    BOOL ads = FBPEnabled(FBPKeyNoAds);
    NSSet<NSString *> *suggestions = FBPMarketplaceActiveSuggestions();
    BOOL suggested = FBPMarketplaceMentionsSuggestion(body, suggestions);
    if (!ads && !suggested) return data;

    NSString *sep = [body containsString:@"\r\n"] ? @"\r\n" : @"\n";
    NSArray<NSString *> *parts = [body componentsSeparatedByString:sep];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:parts.count];
    NSUInteger removed = 0, cleared = 0;

    for (NSString *part in parts) {
        NSString *trimmed =
            [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (trimmed.length == 0) { [out addObject:part]; continue; }
        id json = [NSJSONSerialization
            JSONObjectWithData:[trimmed dataUsingEncoding:NSUTF8StringEncoding]
                       options:NSJSONReadingMutableContainers
                         error:nil];
        if (!json) return data; // not JSON (multipart / unexpected): leave untouched
        FBPMarketplaceCensusStoryTypes(json, suggestions, NO);
        NSUInteger units = FBPMarketplaceClearSuggestions(json, suggestions);
        NSUInteger n = ads ? FBPMarketplaceStripAds(json) : 0;
        if (n + units == 0) { [out addObject:part]; continue; }
        NSData *re = [NSJSONSerialization dataWithJSONObject:json options:0 error:nil];
        if (!re) return data;
        [out addObject:[[NSString alloc] initWithData:re encoding:NSUTF8StringEncoding]];
        removed += n;
        cleared += units;
    }

    if (removed + cleared == 0) {
        // One line per query name, so a surface that still shows something can
        // be told from one that was never seen here at all.
        FBPLogOnce(@"marketplace: %@ passed through clean (%lu bytes)", name,
                   (unsigned long)data.length);
        return data;
    }
    if (cleared) FBPTraceFire("marketplace.suggestions.networkCleared");
    FBPLog(@"marketplace: stripped %lu ad item(s) and %lu suggestion(s) from %@",
           (unsigned long)removed, (unsigned long)cleared, name);
    return [[out componentsJoinedByString:sep] dataUsingEncoding:NSUTF8StringEncoding];
}

#pragma mark Marketplace — request handlers

// The subset of RCTURLRequestDelegate called on the task RCTNetworking passes to
// a handler. Declared locally so the calls are typed; resolved at runtime.
@protocol FBPMarketplaceRequestDelegate <NSObject>
- (void)URLRequest:(id)token didReceiveData:(NSData *)data;
- (void)URLRequest:(id)token didCompleteWithError:(NSError *)error;
@end

// Stands in for a real RCTURLRequestHandler and fails the ad query immediately, so
// its QueryRenderer renders nothing.
@interface FBPMarketplaceBlockingHandler : NSObject
+ (instancetype)shared;
@end

@implementation FBPMarketplaceBlockingHandler

+ (instancetype)shared {
    static FBPMarketplaceBlockingHandler *h;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ h = [self new]; });
    return h;
}

+ (NSString *)moduleName { return @"FBPMarketplaceBlockingHandler"; }
- (BOOL)canHandleRequest:(NSURLRequest *)request { return YES; }
- (float)handlerPriority { return 0; }

- (id)sendRequest:(NSURLRequest *)request withDelegate:(id<FBPMarketplaceRequestDelegate>)delegate {
    id token = [NSUUID UUID];
    NSError *error = [NSError errorWithDomain:NSURLErrorDomain
                                         code:NSURLErrorNotConnectedToInternet
                                     userInfo:@{NSLocalizedDescriptionKey:
                                                    @"Blocked by Facebook Plus"}];
    // Complete asynchronously so RCTNetworkTask has stored the token first.
    dispatch_async(dispatch_get_main_queue(), ^{
        [delegate URLRequest:token didCompleteWithError:error];
    });
    return token;
}

- (void)cancelRequest:(id)requestToken {}

@end

// Stands in for RCTNetworkTask as the inner handler's delegate: buffers the body
// and hands the filtered result to the real delegate on completion, or with
// `streams` hands on each newline-ended document as it lands. Everything else the
// handler calls is forwarded untouched.
@interface FBPMarketplaceFilteringDelegate : NSObject <FBPMarketplaceRequestDelegate>
@property (nonatomic, strong) id realDelegate;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) NSMutableData *buffer;
@property (nonatomic, assign) BOOL streams;
@end

// Keeps in-flight proxies alive in case the inner handler holds its delegate weakly.
static NSMutableSet *FBPMarketplaceLiveDelegates(void) {
    static NSMutableSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

@implementation FBPMarketplaceFilteringDelegate

- (BOOL)respondsToSelector:(SEL)sel {
    return [super respondsToSelector:sel] || [self.realDelegate respondsToSelector:sel];
}

- (id)forwardingTargetForSelector:(SEL)sel { return self.realDelegate; }

- (void)URLRequest:(id)token didReceiveData:(NSData *)data {
    NSData *ready = nil;
    @synchronized (self) {
        [self.buffer appendData:data];
        if (self.streams) {
            NSRange end = [self.buffer rangeOfData:[NSData dataWithBytes:"\n" length:1]
                                           options:NSDataSearchBackwards
                                             range:NSMakeRange(0, self.buffer.length)];
            if (end.location != NSNotFound) {
                NSRange whole = NSMakeRange(0, NSMaxRange(end));
                ready = [self.buffer subdataWithRange:whole];
                [self.buffer replaceBytesInRange:whole withBytes:NULL length:0];
            }
        }
    }
    if (ready) {
        [self.realDelegate URLRequest:token
                       didReceiveData:FBPMarketplaceFilterResponse(ready, self.name)];
    }
}

- (void)URLRequest:(id)token didCompleteWithError:(NSError *)error {
    if (!error || self.streams) {
        NSData *body;
        @synchronized (self) { body = [self.buffer copy]; }
        body = FBPMarketplaceFilterResponse(body, self.name);
        if (body.length) [self.realDelegate URLRequest:token didReceiveData:body];
    }
    [self.realDelegate URLRequest:token didCompleteWithError:error];
    @synchronized (FBPMarketplaceLiveDelegates()) {
        [FBPMarketplaceLiveDelegates() removeObject:self];
    }
}

@end

// Per-request wrapper around the handler RCTNetworking picked, so the response can
// be buffered and filtered before it reaches Relay.
@interface FBPMarketplaceFilteringHandler : NSObject
@property (nonatomic, strong) id inner;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) BOOL streams;
@end

@implementation FBPMarketplaceFilteringHandler

- (BOOL)respondsToSelector:(SEL)sel {
    return [super respondsToSelector:sel] || [self.inner respondsToSelector:sel];
}

- (id)forwardingTargetForSelector:(SEL)sel { return self.inner; }

- (id)sendRequest:(NSURLRequest *)request withDelegate:(id)delegate {
    FBPMarketplaceFilteringDelegate *proxy = [FBPMarketplaceFilteringDelegate new];
    proxy.realDelegate = delegate;
    proxy.name = self.name;
    proxy.streams = self.streams;
    proxy.buffer = [NSMutableData data];
    @synchronized (FBPMarketplaceLiveDelegates()) {
        [FBPMarketplaceLiveDelegates() addObject:proxy];
    }
    return [self.inner sendRequest:request withDelegate:proxy];
}

@end

#pragma mark Marketplace — hook

%group FBPMarketplaceAds

%hook RCTNetworking

- (id)handlerForRequest:(NSURLRequest *)request {
    FBPTraceFire("ads.RCTNetworking.handlerForRequest");
    // Zero overhead and full fidelity when every switch it serves is off.
    BOOL ads = FBPEnabled(FBPKeyNoAds);
    if (!ads && FBPMarketplaceActiveSuggestions().count == 0) return %orig;

    NSString *name = FBPMarketplaceFriendlyName(request);

    if (ads && FBPMarketplaceIsAdQuery(name)) {
        FBPLog(@"marketplace: blocked %@", name);
        return [FBPMarketplaceBlockingHandler shared];
    }

    id handler = %orig;
    if (handler && FBPMarketplaceShouldFilterQuery(name)) {
        FBPMarketplaceFilteringHandler *wrapper = [FBPMarketplaceFilteringHandler new];
        wrapper.inner = handler;
        wrapper.name = name;
        // With only suggestions to clear, a feed still fills in as it streams.
        wrapper.streams = !ads;
        return wrapper;
    }
    return handler;
}

%end

%end // FBPMarketplaceAds

#pragma mark Marketplace — the native prefetch cache

// Blocking the ad queries above left two ads on the grid, and the trace said
// why: they WERE blocked, nothing was ever stripped, and the ads rendered
// anyway, so they never came over RCTNetworking. FBRelayChunkedPrefetcherModule
// (FBSharedFramework) fetches queries natively into _fetchedResponses, and
// Relay reads them through -provideResponseIfAvailableSync: with no request for
// a hook to see. That selector decompiles to a lock on +0x88 around a read of
// +0x48, the ivars FLEX names _queriesAndResponsesLock and _fetchedResponses;
// with -_emitResponse:response:error: it is the cache's only way out.
//
// Every prefetched response is filtered, not only Marketplace's: the key is a
// hash rather than a query name, and the strip keys on ad __typenames and
// sponsored markers, so running it everywhere costs a parse and protects more.
// The cache may hand JS containers, a JSON string or bytes, so each is handled
// and the class is logged once.
/// Both jobs in ONE pass over a payload, whatever shape the cache hands over:
/// a response reaches Relay through three doors and must be parsed at one of
/// them, not at each. FBPMarketplaceFilterResponse already does both for text
/// and bytes; only the parsed-container door has to ask for itself.
static id FBPMarketplaceFilterPayload(id payload, NSString *where) {
    if ([payload isKindOfClass:[NSData class]]) {
        return FBPMarketplaceFilterResponse(payload, where);
    }
    if ([payload isKindOfClass:[NSString class]]) {
        NSData *data = [(NSString *)payload dataUsingEncoding:NSUTF8StringEncoding];
        NSData *filtered = FBPMarketplaceFilterResponse(data, where);
        if (filtered == data) return payload;
        return [[NSString alloc] initWithData:filtered encoding:NSUTF8StringEncoding] ?: payload;
    }
    if (![payload isKindOfClass:[NSDictionary class]] && ![payload isKindOfClass:[NSArray class]]) {
        return payload;
    }
    // Re-parsed, not deep-copied: the shortest way to mutable containers.
    if (![NSJSONSerialization isValidJSONObject:payload]) return payload;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    id tree = data ? [NSJSONSerialization JSONObjectWithData:data
                                                     options:NSJSONReadingMutableContainers
                                                       error:nil]
                   : nil;
    if (!tree) return payload;
    NSSet<NSString *> *wanted = FBPMarketplaceActiveSuggestions();
    FBPMarketplaceCensusStoryTypes(tree, wanted, NO);
    NSUInteger removed = FBPEnabled(FBPKeyNoAds) ? FBPMarketplaceStripAds(tree) : 0;
    NSUInteger cleared = FBPMarketplaceClearSuggestions(tree, wanted);
    if (removed + cleared == 0) {
        FBPLogOnce(@"marketplace: %@ held %@ keys, %lu bytes, nothing to drop", where,
                   [payload isKindOfClass:[NSDictionary class]]
                       ? [[(NSDictionary *)payload allKeys] componentsJoinedByString:@","]
                       : @"(array)",
                   (unsigned long)data.length);
        return payload;
    }
    if (cleared) FBPTraceFire("marketplace.suggestions.prefetchCleared");
    FBPLog(@"marketplace: stripped %lu ad item(s) and %lu suggestion(s) from %@",
           (unsigned long)removed, (unsigned long)cleared, where);
    return tree;
}

/// Nothing to do: neither switch group wants anything dropped.
static BOOL FBPMarketplaceFilterWanted(void) {
    return FBPEnabled(FBPKeyNoAds) || FBPMarketplaceActiveSuggestions().count > 0;
}

%group FBPMarketplacePrefetch

%hook FBRelayChunkedPrefetcherModule

- (id)provideResponseIfAvailableSync:(id)key {
    id response = %orig;
    if (!response || !FBPMarketplaceFilterWanted()) return response;
    FBPLogOnce(@"marketplace: prefetch cache answers with %@",
               NSStringFromClass([response class]));
    return FBPMarketplaceFilterPayload(response, @"the prefetch cache");
}

- (void)_emitResponse:(id)queryID response:(id)response error:(id)error {
    if (response && FBPMarketplaceFilterWanted()) {
        FBPLogOnce(@"marketplace: prefetch emits %@", NSStringFromClass([response class]));
        response = FBPMarketplaceFilterPayload(response, @"a prefetch emit");
    }
    %orig(queryID, response, error);
}

%end

%end // FBPMarketplacePrefetch

// The third door, and the earliest: a chunk is wrapped in a response object as
// it is stored, for a reader that comes later. Its own class, so its own group.
%group FBPMarketplacePrefetchStored

%hook FBRelayPrefetcherNetworkResponse

// error: is an NSError the object keeps, not an out-parameter: the class
// declares @"NSError" _error beside @"NSString" _jsonString.
- (instancetype)initWithJsonString:(NSString *)jsonString error:(NSError *)error {
    if (!jsonString.length || !FBPMarketplaceFilterWanted()) return %orig;
    return %orig(FBPMarketplaceFilterPayload(jsonString, @"a stored prefetch"), error);
}

%end

%end // FBPMarketplacePrefetchStored

#pragma mark - Init

void FBPInitAdsHooks(void) {
    Class videoPool = objc_getClass("FBVideoFeedAdsPool");
    if (videoPool && [videoPool instancesRespondToSelector:@selector(insertedItems)]) {
        FBP_ONCE(gVideoAds) { %init(FBPVideoAds); }
    } else {
        FBPLogOnce(@"FBVideoFeedAdsPool not found — video ad blocking disabled");
    }

    // Facebook's own switch, so saying yes is a state the app already handles.
    Class instream = objc_getClass("FBInstreamAdController");
    if (instream &&
        [instream instancesRespondToSelector:@selector(disableInstreamAd)] &&
        [instream instancesRespondToSelector:@selector(shouldShowAdPod)]) {
        FBP_ONCE(gInstreamAds) { %init(FBPInstreamAds); }
    } else {
        FBPLogOnce(@"FBInstreamAdController not found — in-video ad blocking disabled");
    }

    Class storyFetcher = objc_getClass("FBSnacksAdsPaginatingFetcher");
    if (storyFetcher) {
        FBP_ONCE(gStoryAds) { %init(FBPStoryAds); }
    } else {
        FBPLogOnce(@"FBSnacksAdsPaginatingFetcher not found — story ad blocking disabled");
    }

    // RCTNetworking lives in FBReactNativeProductsFramework, which Facebook dlopens
    // on demand — so this installer is re-run from the dyld image-load callback and
    // latches once the class finally arrives.
    Class networking = objc_getClass("RCTNetworking");
    if (networking && [networking instancesRespondToSelector:@selector(handlerForRequest:)]) {
        FBP_ONCE(gMarketplaceAds) { %init(FBPMarketplaceAds); }
    }

    // In FBSharedFramework, linked at launch; the installer re-runs anyway.
    Class prefetcher = objc_getClass("FBRelayChunkedPrefetcherModule");
    if (prefetcher &&
        [prefetcher instancesRespondToSelector:@selector(provideResponseIfAvailableSync:)]) {
        FBP_ONCE(gMarketplacePrefetch) { %init(FBPMarketplacePrefetch); }
    }

    Class stored = objc_getClass("FBRelayPrefetcherNetworkResponse");
    if (stored && [stored instancesRespondToSelector:@selector(initWithJsonString:error:)]) {
        FBP_ONCE(gMarketplacePrefetchStored) { %init(FBPMarketplacePrefetchStored); }
    }
}
