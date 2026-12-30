// Remove the prompts that open Messenger from an ordinary, unsponsored post or
// its comments. Each is stopped where it is decided:
//
//   * The "Opens in Messenger / Send message" bar under a photo or an album.
//   * The "Send message" card inside a comment.
//   * Every other bar and button, on links, shares and the photo viewer. They
//     share no component, only the action link in the post's data, so the link
//     is what goes and none of them is offered one.
//
// Nil from a bar's factory is the state of every post without one: its space
// goes with it and the photo, which another component draws, stays.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#pragma mark - Action links

/// KVC, because these models resolve their accessors lazily and an accessor not
/// yet materialised fails -respondsToSelector:. An absent key throws.
static NSString *FBPLinkField(id link, NSString *key) {
    @try {
        id value = [link valueForKey:key];
        return [value isKindOfClass:NSString.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/// An action link that opens a chat in Messenger, by the rule Facebook's own
/// FBIsMessengerOpenLinkActionLink uses. WhatsApp shares the MESSAGE_PAGE type
/// and is left alone, as is every link that goes anywhere else.
///
/// The class is compared first: this runs for every object the Pando tree
/// materialises, and all but a handful must cost one comparison.
BOOL FBPModelIsMessengerLink(id model) {
    static Class linkClass;
    if (!linkClass) {
        linkClass = objc_getClass("FBMemLinkOpenActionLink");
        if (!linkClass) return NO;
        FBPLogOnce(@"FBMemLinkOpenActionLink resolved — Messenger links blocked");
    }
    if ([model class] != linkClass || !FBPEnabled(FBPKeyNoMessengerBar)) return NO;

    NSString *destination = FBPLinkField(model, @"destinationType");
    if ([destination isEqualToString:@"MESSENGER"] ||
        [destination isEqualToString:@"MESSENGER_EXTENSIONS"]) {
        FBPTraceFire("feed.messengerBar.linkDropped");
        return YES;
    }
    if ([destination.uppercaseString containsString:@"WHATSAPP"]) return NO;
    if (![FBPLinkField(model, @"linkType") isEqualToString:@"MESSAGE_PAGE"]) return NO;
    FBPTraceFire("feed.messengerBar.pageLinkDropped");
    return YES;
}

#pragma mark - Bars and cards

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

// The factory asks this first and answers nil on NO, which is what every
// comment without the card gets, so the comment closes up around it.
%group FBPCommentMessengerCard

%hook FBCommentMessageInfoAttachmentComponent

+ (BOOL)canRenderAttachment:(id)attachment {
    if (FBPEnabled(FBPKeyNoMessengerBar)) {
        FBPTraceFire("comments.messengerCard.dropped");
        return NO;
    }
    return %orig;
}

%end

%end // FBPCommentMessengerCard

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

    Class card = objc_getClass("FBCommentMessageInfoAttachmentComponent");
    Method canRender = card
        ? class_getClassMethod(card, @selector(canRenderAttachment:)) : NULL;
    const char *types = canRender ? method_getTypeEncoding(canRender) : NULL;
    if (types && strcmp(types, "B24@0:8@16") == 0) {
        FBP_ONCE(gCommentMessengerCard) { %init(FBPCommentMessengerCard); }
    } else {
        FBPLogOnce(@"FBCommentMessageInfoAttachmentComponent check not found — Messenger card in comments not removed");
    }
}
