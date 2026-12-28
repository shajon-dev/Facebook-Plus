// What the two halves of the notification workaround say to each other:
// FBPNotifClientSync asks Facebook's list, FBPLocalNotify reads the answer.

#import <Foundation/Foundation.h>

/// The push's answer left a placeholder standing, so the list is asked again.
/// YES the first time for a push, NO once that second ask has been spent.
extern BOOL fbpAskListOnceMore(void);

/// Holds the process for that long, or until iOS says the time is up.
extern void fbpStayAwake(NSTimeInterval seconds);
