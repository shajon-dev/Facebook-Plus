// Ad telemetry, background ad prefetch and screen-capture detection.
//
// Three things Facebook does whether or not the user ever reaches an ad: it
// watches for screenshots of one, it downloads the next batch in the
// background, and it reports every screenshot as a ranking signal. Each has a
// chokepoint whose whole job is that side effect, so a bare return is enough —
// none of them answers a caller that needs a value. The SKAdNetwork postback
// is deliberately left alone: its first argument is a long long, and ARC on a
// mis-declared enum is how we crashed last time.
//
// Screen capture is cut off where iOS hands it over rather than at each
// consumer. Facebook's own capture watchers are pure Swift with no ObjC
// surface, so no per-class hook can reach them, and a consumer added in the
// next build would be missed again. Both notifications and the polled
// UIScreen state cover every present and future reader at once, Swift
// included. The registration hook is the broadest thing in our tree, so it
// compares the name first and only then reads the preference: every other
// name, and a nil name, goes through untouched.
//
// A group per class, because a rename should cost one surface, not the file.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

#pragma mark - Ad screenshot watching

// Class methods, three object arguments each, read from the method_t types
// (v40@0:8@16@24@32) rather than guessed from the selector.
%group FBPTelemetryAdScreenshot

%hook AdsScreenshotVisibilityEmitter

+ (void)onAdFocus:(id)arg1 adId:(id)arg2 analyticsModule:(id)arg3 {
    FBPTraceFire("telemetry.AdsScreenshotVisibilityEmitter.onAdFocus");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

+ (void)onAdUnfocus:(id)arg1 adId:(id)arg2 analyticsModule:(id)arg3 {
    FBPTraceFire("telemetry.AdsScreenshotVisibilityEmitter.onAdUnfocus");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryAdScreenshot

#pragma mark - Background ad prefetch gates

// Both are one-byte ivar reads of a server config, so NO is a value Facebook
// already ships. They sit on an address four unrelated getters share, which is
// why this is a logos %hook on the class and never a hook on the address.
%group FBPTelemetryPrefetchConfig

%hook FBSnacksAdsDeliveryConfig

- (BOOL)enablePrefetchAdsOnBackground {
    FBPTraceFire("telemetry.FBSnacksAdsDeliveryConfig.enablePrefetchAdsOnBackground");
    if (FBPEnabled(FBPKeyNoTelemetry)) return NO;
    return %orig;
}

- (BOOL)enablePrefetchAdsBackgroundTask {
    FBPTraceFire("telemetry.FBSnacksAdsDeliveryConfig.enablePrefetchAdsBackgroundTask");
    if (FBPEnabled(FBPKeyNoTelemetry)) return NO;
    return %orig;
}

%end

%end // FBPTelemetryPrefetchConfig

// -handlePrefetchAdsAndHeadloadWithSponsoredBuckets:… is deliberately absent:
// the headload half fills the viewer the user is already looking at.
%group FBPTelemetryPrefetchCoordinator

%hook FBSnacksAdsFetchCoordinator

- (void)handlePrefetchAds {
    FBPTraceFire("telemetry.FBSnacksAdsFetchCoordinator.handlePrefetchAds");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryPrefetchCoordinator

#pragma mark - Screen capture: the handover from iOS

// A name nothing in the process ever posts, so the token the block variant
// hands back is a genuine observer that -removeObserver: accepts and that can
// never fire.
static NSNotificationName const FBPCaptureSinkNotification =
    @"com.shajon.fbplus.captureSink";

static BOOL FBPIsCaptureNotification(NSNotificationName _Nullable name) {
    if (name == nil) return NO;
    return [name isEqualToString:UIApplicationUserDidTakeScreenshotNotification] ||
           [name isEqualToString:UIScreenCapturedDidChangeNotification];
}

%group FBPTelemetryCaptureBlackout

%hook NSNotificationCenter

- (void)addObserver:(id)observer
           selector:(SEL)selector
               name:(NSNotificationName)name
             object:(id)object {
    if (FBPIsCaptureNotification(name) && FBPEnabled(FBPKeyNoTelemetry)) {
        FBPTraceFire("telemetry.NSNotificationCenter.addObserver.capture");
        return;
    }
    %orig;
}

- (id)addObserverForName:(NSNotificationName)name
                  object:(id)object
                   queue:(NSOperationQueue *)queue
              usingBlock:(void (^)(NSNotification *))block {
    if (FBPIsCaptureNotification(name) && FBPEnabled(FBPKeyNoTelemetry)) {
        FBPTraceFire("telemetry.NSNotificationCenter.addObserverForName.capture");
        return %orig(FBPCaptureSinkNotification, nil, queue,
                     ^(NSNotification *note) {});
    }
    return %orig;
}

%end

// Nothing in these images implements -isCaptured, so this only answers callers
// of UIKit's own. Forcing NO can only remove a blackout, never add one.
%hook UIScreen

- (BOOL)isCaptured {
    FBPTraceFire("telemetry.UIScreen.isCaptured");
    if (FBPEnabled(FBPKeyNoTelemetry)) return NO;
    return %orig;
}

%end

%end // FBPTelemetryCaptureBlackout

#pragma mark - Screenshot detection: per-surface handlers

// Emits a "screenshot" signal into the Odin ingester and a story screenshot
// event. Nothing reads its result; the class keeps its own state through
// -videosOnScreenDisplayDidUpdateActiveContainer:, which is left running.
%group FBPTelemetryScreenshotSignal

%hook FBPSignalScreenshotDetector

- (void)handleScreenshotNotification {
    FBPTraceFire("telemetry.FBSignalScreenshotDetector.handleScreenshotNotification");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryScreenshotSignal

// The handler, not -start: -start registers this observer's other
// notifications in the same call, and -stop is folded onto a shared address.
%group FBPTelemetryScreenshotObserver

%hook FBMetricsUsageAnalyticsNotificationsObserver

- (void)_onUserDidTakeScreenshot:(id)notification {
    FBPTraceFire("telemetry.FBMetricsUsageAnalytics._onUserDidTakeScreenshot");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryScreenshotObserver

// A one-line forwarder: a single objc_msgSend and nothing else.
%group FBPTelemetryWebViewScreenshot

%hook FBWebViewContainerController

- (void)userDidTakeScreenshot {
    FBPTraceFire("telemetry.FBWebViewContainerController.userDidTakeScreenshot");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryWebViewScreenshot

// Re-inflates a CKComponent on the profile when a screenshot lands, so with
// this on the profile simply does not react.
%group FBPTelemetryProfileScreenshot

%hook FBProfileComponentPropManager

- (void)userDidTakeScreenshot {
    FBPTraceFire("telemetry.FBProfileComponentPropManager.userDidTakeScreenshot");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryProfileScreenshot

// Takes the widget's own capture through AIWidgetScreenshotUtils.
%group FBPTelemetryGenAIScreenshot

%hook FBPGenAIWidgetsViewerViewController

- (void)handleUserDidTakeScreenshot {
    FBPTraceFire("telemetry.FBGenAIWidgetsViewer.handleUserDidTakeScreenshot");
    if (FBPEnabled(FBPKeyNoTelemetry)) return;
    %orig;
}

%end

%end // FBPTelemetryGenAIScreenshot

#pragma mark - Init

void FBPInitTelemetryHooks(void) {
    // The emitter and the two ads classes live in the main executable, the
    // analytics observer and two handlers in FBSharedFramework, the GenAI one
    // in FBRarelyUsedFramework, so the gates are separate and FBPEntry's
    // per-image re-run is what finally catches the late ones.
    Class emitter = objc_getClass("AdsScreenshotVisibilityEmitter");
    if (FBPClassDefinesSelector(object_getClass(emitter),
                                @selector(onAdFocus:adId:analyticsModule:))) {
        FBP_ONCE(gTelemetryAdScreenshot) { %init(FBPTelemetryAdScreenshot); }
    } else {
        FBPLogOnce(@"telemetry: AdsScreenshotVisibilityEmitter not found — "
                   @"ad screenshot watching left running");
    }

    Class deliveryConfig = objc_getClass("FBSnacksAdsDeliveryConfig");
    if (FBPClassDefinesSelector(deliveryConfig,
                                @selector(enablePrefetchAdsOnBackground)) &&
        FBPClassDefinesSelector(deliveryConfig,
                                @selector(enablePrefetchAdsBackgroundTask))) {
        FBP_ONCE(gTelemetryPrefetchConfig) { %init(FBPTelemetryPrefetchConfig); }
    } else {
        FBPLogOnce(@"telemetry: FBSnacksAdsDeliveryConfig prefetch gates not found — "
                   @"background ad prefetch left running");
    }

    Class fetchCoordinator = objc_getClass("FBSnacksAdsFetchCoordinator");
    if (FBPClassDefinesSelector(fetchCoordinator, @selector(handlePrefetchAds))) {
        FBP_ONCE(gTelemetryPrefetchCoordinator) { %init(FBPTelemetryPrefetchCoordinator); }
    } else {
        FBPLogOnce(@"telemetry: FBSnacksAdsFetchCoordinator -handlePrefetchAds not found");
    }

    // Asked through the runtime and never by message. This runs from a dylib
    // initializer, before main, and the first message to UIScreen runs its
    // +initialize, which waits on a dispatch_once UIKit cannot complete until
    // the app has started: the launch parks there until the watchdog kills it
    // at twenty seconds. class_getInstanceMethod answers without touching it.
    Class centre = objc_getClass("NSNotificationCenter");
    Class screen = objc_getClass("UIScreen");
    if (FBPClassDefinesSelector(
            centre, @selector(addObserverForName:object:queue:usingBlock:)) &&
        FBPClassDefinesSelector(
            centre, @selector(addObserver:selector:name:object:)) &&
        FBPClassDefinesSelector(screen, @selector(isCaptured))) {
        FBP_ONCE(gTelemetryCaptureBlackout) { %init(FBPTelemetryCaptureBlackout); }
    } else {
        FBPLogOnce(@"telemetry: capture notification/state entry points not found — "
                   @"screen capture detection left running");
    }

    // Mangled Swift name, then the demangled form, then a plain ObjC class.
    Class detector =
        NSClassFromString(@"_TtC22FBOrphanSignalProvider26FBSignalScreenshotDetector")
        ?: NSClassFromString(@"FBOrphanSignalProvider.FBSignalScreenshotDetector")
        ?: objc_getClass("FBSignalScreenshotDetector");

    if (FBPClassDefinesSelector(detector, @selector(handleScreenshotNotification))) {
        FBP_ONCE(gTelemetryScreenshotSignal) {
            %init(FBPTelemetryScreenshotSignal, FBPSignalScreenshotDetector = detector);
        }
    } else {
        FBPLogOnce(@"telemetry: FBSignalScreenshotDetector not found — "
                   @"screenshot signal left running");
    }

    Class usageObserver = objc_getClass("FBMetricsUsageAnalyticsNotificationsObserver");
    if (FBPClassDefinesSelector(usageObserver, @selector(_onUserDidTakeScreenshot:))) {
        FBP_ONCE(gTelemetryScreenshotObserver) { %init(FBPTelemetryScreenshotObserver); }
    } else {
        FBPLogOnce(@"telemetry: FBMetricsUsageAnalyticsNotificationsObserver "
                   @"screenshot handler not found");
    }

    Class webContainer = objc_getClass("FBWebViewContainerController");
    if (FBPClassDefinesSelector(webContainer, @selector(userDidTakeScreenshot))) {
        FBP_ONCE(gTelemetryWebViewScreenshot) { %init(FBPTelemetryWebViewScreenshot); }
    } else {
        FBPLogOnce(@"telemetry: FBWebViewContainerController -userDidTakeScreenshot not found");
    }

    Class profileProps = objc_getClass("FBProfileComponentPropManager");
    if (FBPClassDefinesSelector(profileProps, @selector(userDidTakeScreenshot))) {
        FBP_ONCE(gTelemetryProfileScreenshot) { %init(FBPTelemetryProfileScreenshot); }
    } else {
        FBPLogOnce(@"telemetry: FBProfileComponentPropManager -userDidTakeScreenshot not found");
    }

    Class genAIViewer =
        NSClassFromString(@"_TtC20FBGenAIWidgetsViewer34FBGenAIWidgetsViewerViewController")
        ?: NSClassFromString(@"FBGenAIWidgetsViewer.FBGenAIWidgetsViewerViewController")
        ?: objc_getClass("FBGenAIWidgetsViewerViewController");

    if (FBPClassDefinesSelector(genAIViewer, @selector(handleUserDidTakeScreenshot))) {
        FBP_ONCE(gTelemetryGenAIScreenshot) {
            %init(FBPTelemetryGenAIScreenshot,
                  FBPGenAIWidgetsViewerViewController = genAIViewer);
        }
    } else {
        FBPLogOnce(@"telemetry: FBGenAIWidgetsViewer screenshot handler not found");
    }
}
