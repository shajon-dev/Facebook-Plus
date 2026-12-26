// Marketplace's "Suggested for you" units, on the path RCTNetworking never sees.
//
// Facebook prefetches the tab's first queries natively (MarketplaceHomeQuery,
// MarketplaceHomeFeedQueryRendererQuery) and hands the text to Relay through
// FBRelayChunkedPrefetcherModule. Each chunk is stored as a response object for
// a reader that comes late, and also emitted raw to one already listening, so
// both are filtered. Later pages use RCTNetworking: see FBPAdsHooks.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"
#import "FBPMarketplaceSuggestions.h"

#import <objc/runtime.h>

NSSet<NSString *> *FBPMarketplaceActiveSuggestions(void) {
    return FBPMarketplaceSuggestionTypes(FBPEnabled(FBPKeyNoGroupSuggestions),
                                         FBPEnabled(FBPKeyNoSuggestedPages));
}

/// Every prefetched query passes here, not only Marketplace's: a response that
/// names no suggestion costs a text search and is never parsed.
static NSString *FBPFilterPrefetched(NSString *text) {
    if (![text isKindOfClass:NSString.class]) return text;
    NSString *filtered = FBPMarketplaceFilterSuggestions(text, FBPMarketplaceActiveSuggestions());
    if (filtered != text) {
        FBPTraceFire("marketplace.suggestions.prefetchCleared");
    }
    return filtered;
}

%group FBPMarketplacePrefetchStored

%hook FBRelayPrefetcherNetworkResponse

- (instancetype)initWithJsonString:(NSString *)jsonString error:(NSError *)error {
    return %orig(FBPFilterPrefetched(jsonString), error);
}

%end

%end // FBPMarketplacePrefetchStored

%group FBPMarketplacePrefetchEmitted

%hook FBRelayChunkedPrefetcherModule

- (void)_emitResponse:(id)queryID response:(NSString *)response error:(id)error {
    %orig(queryID, FBPFilterPrefetched(response), error);
}

%end

%end // FBPMarketplacePrefetchEmitted

#pragma mark - Init

void FBPInitMarketplaceSuggestionHooks(void) {
    Class stored = objc_getClass("FBRelayPrefetcherNetworkResponse");
    if (stored && [stored instancesRespondToSelector:@selector(initWithJsonString:error:)]) {
        FBP_ONCE(gMarketplacePrefetchStored) { %init(FBPMarketplacePrefetchStored); }
    } else {
        FBPLogOnce(@"FBRelayPrefetcherNetworkResponse not found — stored Marketplace suggestions not removed");
    }

    Class prefetcher = objc_getClass("FBRelayChunkedPrefetcherModule");
    if (prefetcher && [prefetcher instancesRespondToSelector:@selector(_emitResponse:response:error:)]) {
        FBP_ONCE(gMarketplacePrefetchEmitted) { %init(FBPMarketplacePrefetchEmitted); }
    } else {
        FBPLogOnce(@"FBRelayChunkedPrefetcherModule not found — emitted Marketplace suggestions not removed");
    }
}
