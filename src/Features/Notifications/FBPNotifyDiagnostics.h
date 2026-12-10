// Why a notification arrived generic instead of carrying the sender's words.
// Facebook pushes silently and has its service extension rewrite the text;
// several things must hold for that, and every failure looks the same, so each
// is reported on its own. All of it is read from the running app.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Unknown is a question that could not be answered, not one that failed.
typedef NS_ENUM(NSInteger, FBPNotifyState) {
    FBPNotifyStateUnknown = 0,
    FBPNotifyStatePass,
    FBPNotifyStateFail,
};

@interface FBPNotifyCheck : NSObject
/// Already localized.
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSString *value;
@property (nonatomic, readonly) FBPNotifyState state;
/// The row's own page. The same whether the check passed or failed.
@property (nonatomic, copy, readonly) NSString *detail;
/// The rows of this check's page; nil for a check that stands alone.
@property (nonatomic, copy, readonly, nullable) NSArray<FBPNotifyCheck *> *children;
@end

@interface FBPNotifyDiagnostics : NSObject

/// In display order, and cheap enough to call every time the page is built.
+ (NSArray<FBPNotifyCheck *> *)checks;

/// Call at launch and when the page opens: Settings may have changed.
+ (void)refreshPermission;

/// The footer sentence, built from these same results.
+ (NSString *)summaryOf:(NSArray<FBPNotifyCheck *> *)checks;

/// The whole report as JSON in a temporary file, for a bug report.
+ (nullable NSURL *)writeReportFile;

#if FBP_DIAG
/// Posts one through the app's own centre and reports what happened, in one
/// unlocalized sentence. What it can and cannot show is in the .mm.
+ (void)sendTestNotification:(void (^)(NSString *message, BOOL ok))report;
#endif

@end

NS_ASSUME_NONNULL_END
