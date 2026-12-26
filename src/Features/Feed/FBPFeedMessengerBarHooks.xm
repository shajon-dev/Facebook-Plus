// Remove the "Opens in Messenger / Send message" bar a Page can hang under a
// photo post. The post is an ordinary one with no sponsoredData, so the ad
// rules never see it.
//
// The bar is a FeedStoryCTASocket plugin. FBFeedStoryCTAComponent asks each
// eligible plugin for a component, moves on when one answers nil, and returns
// nil itself when none is left: the state of every post without a bar. So nil
// from the factory removes the bar and its space, and leaves the photo, which
// another component draws. Albums have a renderer of their own.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

/// The factory's options, declared in full so the argument lands where the
/// callee reads it. Unretained because Facebook's factory releases none of the
/// three: plain id members would have ARC release what this process never owned.
typedef struct {
    UIEdgeInsets insets;
    __unsafe_unretained id first;
    __unsafe_unretained id second;
    __unsafe_unretained id third;
} FBPStoryCTAOptions;

%group FBPFeedMessengerBar

%hook FBFeedStoryMessengerCTARenderingComponent

+ (id)newWithAttachment:(id)attachment options:(FBPStoryCTAOptions)options toolbox:(id)toolbox {
    if (FBPEnabled(FBPKeyNoMessengerBar)) {
        FBPTraceFire("feed.messengerBar.photoDropped");
        return nil;
    }
    return %orig;
}

%end

%end // FBPFeedMessengerBar

%group FBPFeedMessengerAlbumBar

%hook FBFeedStoryAlbumMessageCTARenderingComponent

+ (id)newWithAttachment:(id)attachment options:(FBPStoryCTAOptions)options toolbox:(id)toolbox {
    if (FBPEnabled(FBPKeyNoMessengerBar)) {
        FBPTraceFire("feed.messengerBar.albumDropped");
        return nil;
    }
    return %orig;
}

%end

%end // FBPFeedMessengerAlbumBar

#pragma mark - Init

/// The struct is passed by its layout, so a factory whose options changed shape
/// must not be hooked. "@88": the frame size of exactly this argument list.
static BOOL FBPHasKnownFactory(Class component) {
    Method factory = class_getClassMethod(component, @selector(newWithAttachment:options:toolbox:));
    const char *types = factory ? method_getTypeEncoding(factory) : NULL;
    return types && strcmp(types, "@88@0:8@16{?={UIEdgeInsets=dddd}@@@}24@80") == 0;
}

void FBPInitFeedMessengerBarHooks(void) {
    Class photo = objc_getClass("FBFeedStoryMessengerCTARenderingComponent");
    if (photo && FBPHasKnownFactory(photo)) {
        FBP_ONCE(gFeedMessengerBar) { %init(FBPFeedMessengerBar); }
    } else {
        FBPLogOnce(@"FBFeedStoryMessengerCTARenderingComponent factory not found — Messenger bar under photos not removed");
    }

    Class album = objc_getClass("FBFeedStoryAlbumMessageCTARenderingComponent");
    if (album && FBPHasKnownFactory(album)) {
        FBP_ONCE(gFeedMessengerAlbumBar) { %init(FBPFeedMessengerAlbumBar); }
    } else {
        FBPLogOnce(@"FBFeedStoryAlbumMessageCTARenderingComponent factory not found — Messenger bar under albums not removed");
    }
}
