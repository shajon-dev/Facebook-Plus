// The rail is an ordinary feed edge. Marketplace picks its renderer by the
// node's story_type, so that is what is matched: the GraphQL type behind the
// groups unit is an interface, and its __typename is not one fixed name.
//
// The node is set to null and the edge stays. Marketplace's feed is an @stream
// connection, so later edges arrive one document at a time, addressed by index:
// removing one leaves a hole, and the list builder reads edges[i].node without
// checking edges[i]. It does check node, and skips the edge when it is null.

#import "FBPMarketplaceSuggestions.h"

NSSet<NSString *> *FBPMarketplaceSuggestionTypes(BOOL groups, BOOL pages) {
    static NSArray<NSSet<NSString *> *> *sets;   // none, groups, pages, both
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Four tokens, one renderer: MarketplaceRecommendedGroupsModule.
        NSSet<NSString *> *groupTypes = [NSSet setWithArray:@[
            @"MARKETPLACE_GROUPS_GYSJ_MODULE",
            @"MARKETPLACE_GROUPS_CONTEXTUAL_GYSJ_MODULE",
            @"MARKETPLACE_GROUPS_LOCAL_GYSJ_MODULE",
            @"RECOMMENDED_BUY_NOTHING_GROUPS_MODULE",
        ]];
        NSSet<NSString *> *pageTypes = [NSSet setWithObject:@"MARKETPLACE_PYML_MODULE"];
        sets = @[[NSSet set], groupTypes, pageTypes,
                 [groupTypes setByAddingObjectsFromSet:pageTypes]];
    });
    return sets[(groups ? 1 : 0) + (pages ? 2 : 0)];
}

BOOL FBPMarketplaceMentionsSuggestion(NSString *text, NSSet<NSString *> *types) {
    for (NSString *type in types) {
        if ([text rangeOfString:type options:NSLiteralSearch].location != NSNotFound) return YES;
    }
    return NO;
}

NSUInteger FBPMarketplaceClearSuggestions(id json, NSSet<NSString *> *types) {
    NSUInteger cleared = 0;
    if ([json isKindOfClass:NSArray.class]) {
        for (id item in json) cleared += FBPMarketplaceClearSuggestions(item, types);
    } else if ([json isKindOfClass:NSMutableDictionary.class]) {
        id node = json[@"node"];
        if ([node isKindOfClass:NSDictionary.class]) {
            id type = node[@"story_type"];
            if ([type isKindOfClass:NSString.class] && [types containsObject:type]) {
                json[@"node"] = NSNull.null;
                cleared++;
            }
        }
        for (id value in [json allValues]) cleared += FBPMarketplaceClearSuggestions(value, types);
    }
    return cleared;
}

NSString *FBPMarketplaceFilterSuggestions(NSString *text, NSSet<NSString *> *types) {
    if (text.length == 0 || !FBPMarketplaceMentionsSuggestion(text, types)) return text;

    // JSON escapes line breaks inside strings, so splitting on them is safe and
    // a trailing \r is only whitespace to the parser.
    NSMutableArray<NSString *> *documents = [[text componentsSeparatedByString:@"\n"] mutableCopy];
    NSUInteger cleared = 0;
    for (NSUInteger i = 0; i < documents.count; i++) {
        NSString *document = documents[i];
        if (!FBPMarketplaceMentionsSuggestion(document, types)) continue;

        id json = [NSJSONSerialization
            JSONObjectWithData:[document dataUsingEncoding:NSUTF8StringEncoding]
                       options:NSJSONReadingMutableContainers
                         error:NULL];
        NSUInteger units = json ? FBPMarketplaceClearSuggestions(json, types) : 0;
        if (units == 0) continue;

        NSData *data = [NSJSONSerialization dataWithJSONObject:json options:0 error:NULL];
        if (!data) continue;
        NSString *rebuilt = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        documents[i] = [document hasSuffix:@"\r"] ? [rebuilt stringByAppendingString:@"\r"] : rebuilt;
        cleared += units;
    }
    return cleared ? [documents componentsJoinedByString:@"\n"] : text;
}
