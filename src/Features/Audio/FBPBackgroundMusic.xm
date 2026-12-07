%config(generator=internal);

#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

%group BackgroundMusic
%hook AVAudioSession

- (BOOL)setCategory:(AVAudioSessionCategory)category
        withOptions:(AVAudioSessionCategoryOptions)options
              error:(NSError **)error {
    // Preserve explicit category options and only switch when other audio is playing.
    if (options == 0 && [category isEqualToString:AVAudioSessionCategoryPlayback] &&
        self.isOtherAudioPlaying) {
        category = AVAudioSessionCategoryAmbient;
    }
    return %orig(category, options, error);
}

%end
%end

%ctor {
    @autoreleasepool {
        // Sideloaders can rewrite the bundle identifier.
        NSString *executable = NSBundle.mainBundle.executableURL.lastPathComponent;
        if ([executable isEqualToString:@"Facebook"]) {
            %init(BackgroundMusic);
        }
    }
}
