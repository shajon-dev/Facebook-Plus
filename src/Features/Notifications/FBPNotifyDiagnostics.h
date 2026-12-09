// Why a notification arrived as "You have a new notification" instead of the
// sentence the sender wrote.
//
// Facebook pushes most notifications silently and has its Notification Service
// Extension rewrite them into the text the user reads. Four things have to hold
// for that to work, and when one of them does not the symptom is identical in
// every case — a generic notification — so each is reported on its own.
//
// Everything here is read from the running app; nothing is assumed from how the
// build was made.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// What a single check found. @c FBPNotifyStateUnknown is for a question that
/// could not be answered rather than one that failed: iOS has not answered yet,
/// or what the check reads is not there to read.
typedef NS_ENUM(NSInteger, FBPNotifyState) {
    FBPNotifyStateUnknown = 0,
    FBPNotifyStatePass,
    FBPNotifyStateFail,
};

@interface FBPNotifyCheck : NSObject
/// What was checked, already localized.
@property (nonatomic, copy, readonly) NSString *title;
/// What was found, as a short phrase for the row's value.
@property (nonatomic, copy, readonly) NSString *value;
@property (nonatomic, readonly) FBPNotifyState state;
/// The long form, for the row's own page: what the check means and what a
/// failure costs. Each one is the same whether it passed or failed, so the page
/// explains the check rather than only the complaint.
@property (nonatomic, copy, readonly) NSString *detail;
/// Checks that make up this one, shown as its page's rows instead of a single
/// repeat of the status. nil for a check that stands alone.
@property (nonatomic, copy, readonly, nullable) NSArray<FBPNotifyCheck *> *children;
@end

@interface FBPNotifyDiagnostics : NSObject

/// The checks, in the order they should be shown. Cheap enough to call each
/// time the page is built: only the permission read is asynchronous, and that
/// one is answered from the last refresh.
+ (NSArray<FBPNotifyCheck *> *)checks;

/// Ask iOS for the notification permission again. Call it at launch and when
/// the page opens — the user may have changed it in Settings meanwhile.
+ (void)refreshPermission;

/// One sentence for the page's footer: what the checks above add up to. Built
/// from the same results, so it never disagrees with the rows.
+ (NSString *)summaryOf:(NSArray<FBPNotifyCheck *> *)checks;

/// Writes the whole report as JSON into a temporary file and returns it, or nil
/// if it could not be written. For a bug report: the page's own words, in a
/// form someone can read without the phone in front of them.
+ (nullable NSURL *)writeReportFile;

@end

NS_ASSUME_NONNULL_END
