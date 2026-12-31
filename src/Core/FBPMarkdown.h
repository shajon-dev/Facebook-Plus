#import <UIKit/UIKit.h>

/// What a line of a release note turned out to be.
typedef NS_ENUM(NSInteger, FBPMarkdownKind) {
    FBPMarkdownKindSection,   ///< "## New"
    FBPMarkdownKindHeading,   ///< "### Tab Bar"
    FBPMarkdownKindBullet,    ///< "- text"
    FBPMarkdownKindParagraph,
    FBPMarkdownKindRule,      ///< "---"
};

@interface FBPMarkdownBlock : NSObject
@property (nonatomic, assign) FBPMarkdownKind kind;
/// Inline spans already applied: bold, code, links.
@property (nonatomic, copy) NSAttributedString *text;
/// The leading emoji of a section heading, kept out of the text so the heading
/// can set it beside the words rather than inside them.
@property (nonatomic, copy) NSString *symbol;
@end

@interface FBPMarkdown : NSObject

/// Release notes as blocks, in order. Anything it does not recognise comes back
/// as a paragraph rather than being dropped, so a note is never shown empty.
+ (NSArray<FBPMarkdownBlock *> *)blocksFromString:(NSString *)markdown
                                             font:(UIFont *)font
                                            color:(UIColor *)color
                                            accent:(UIColor *)accent;

@end
