#import "FBPMarkdown.h"

@implementation FBPMarkdownBlock
@end

/// Whether the character at an index is escaped by a backslash before it.
static BOOL FBPEscaped(NSString *line, NSUInteger index) {
    return index > 0 && [line characterAtIndex:index - 1] == '\\';
}

/// The emoji a section heading opens with, or nil. Release notes write one
/// before the words; it belongs beside the heading, not inside the sentence.
static NSString *FBPLeadingSymbol(NSString *text, NSString **rest) {
    if (text.length == 0) return nil;
    NSRange first = [text rangeOfComposedCharacterSequenceAtIndex:0];
    NSString *head = [text substringWithRange:first];
    // One composed character that is not a letter, a digit or punctuation.
    NSCharacterSet *plain = [NSCharacterSet alphanumericCharacterSet];
    NSCharacterSet *marks = [NSCharacterSet punctuationCharacterSet];
    unichar c = [head characterAtIndex:0];
    if ([plain characterIsMember:c] || [marks characterIsMember:c]) return nil;
    if (head.length == 1 && c < 0x2000) return nil;

    NSString *tail = [[text substringFromIndex:NSMaxRange(first)]
                         stringByTrimmingCharactersInSet:
                             NSCharacterSet.whitespaceCharacterSet];
    if (rest) *rest = tail;
    return head;
}

/// One line's inline spans. Only what release notes actually use: **bold**,
/// `code` and [text](url). An unmatched marker is left as written rather than
/// swallowing the rest of the line.
static NSAttributedString *FBPInline(NSString *line, UIFont *font,
                                     UIColor *color, UIColor *accent) {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSDictionary *base = @{ NSFontAttributeName : font,
                            NSForegroundColorAttributeName : color };

    UIFont *boldFont = [UIFont fontWithDescriptor:
                            [font.fontDescriptor fontDescriptorWithSymbolicTraits:
                                 UIFontDescriptorTraitBold]
                                             size:font.pointSize]
                       ?: font;
    UIFont *codeFont = [UIFont monospacedSystemFontOfSize:font.pointSize - 1
                                                   weight:UIFontWeightRegular];

    NSUInteger i = 0;
    NSMutableString *plain = [NSMutableString string];

    void (^flush)(void) = ^{
        if (plain.length == 0) return;
        [out appendAttributedString:
            [[NSAttributedString alloc] initWithString:plain attributes:base]];
        [plain setString:@""];
    };

    while (i < line.length) {
        unichar c = [line characterAtIndex:i];

        if (c == '\\' && i + 1 < line.length) {
            [plain appendString:[line substringWithRange:NSMakeRange(i + 1, 1)]];
            i += 2;
            continue;
        }

        if (c == '*' && i + 1 < line.length && [line characterAtIndex:i + 1] == '*' &&
            !FBPEscaped(line, i)) {
            NSRange close = [line rangeOfString:@"**"
                                        options:0
                                          range:NSMakeRange(i + 2, line.length - i - 2)];
            if (close.location != NSNotFound) {
                flush();
                NSString *inner = [line substringWithRange:
                                       NSMakeRange(i + 2, close.location - i - 2)];
                [out appendAttributedString:
                    [[NSAttributedString alloc] initWithString:inner
                                                    attributes:@{ NSFontAttributeName : boldFont,
                                                                  NSForegroundColorAttributeName : color }]];
                i = NSMaxRange(close);
                continue;
            }
        }

        if (c == '`' && !FBPEscaped(line, i)) {
            NSRange close = [line rangeOfString:@"`"
                                        options:0
                                          range:NSMakeRange(i + 1, line.length - i - 1)];
            if (close.location != NSNotFound) {
                flush();
                NSString *inner = [line substringWithRange:
                                       NSMakeRange(i + 1, close.location - i - 1)];
                [out appendAttributedString:
                    [[NSAttributedString alloc] initWithString:inner
                                                    attributes:@{ NSFontAttributeName : codeFont,
                                                                  NSForegroundColorAttributeName : accent }]];
                i = NSMaxRange(close);
                continue;
            }
        }

        if (c == '[' && !FBPEscaped(line, i)) {
            NSRange shut = [line rangeOfString:@"]("
                                       options:0
                                         range:NSMakeRange(i + 1, line.length - i - 1)];
            if (shut.location != NSNotFound) {
                NSRange end = [line rangeOfString:@")"
                                          options:0
                                            range:NSMakeRange(NSMaxRange(shut),
                                                              line.length - NSMaxRange(shut))];
                if (end.location != NSNotFound) {
                    flush();
                    NSString *label = [line substringWithRange:
                                           NSMakeRange(i + 1, shut.location - i - 1)];
                    NSString *target = [line substringWithRange:
                                            NSMakeRange(NSMaxRange(shut),
                                                        end.location - NSMaxRange(shut))];
                    NSMutableDictionary *attrs = [@{ NSFontAttributeName : font,
                                                     NSForegroundColorAttributeName : accent } mutableCopy];
                    NSURL *url = [NSURL URLWithString:target];
                    if (url) attrs[NSLinkAttributeName] = url;
                    [out appendAttributedString:
                        [[NSAttributedString alloc] initWithString:label attributes:attrs]];
                    i = NSMaxRange(end);
                    continue;
                }
            }
        }

        [plain appendString:[line substringWithRange:NSMakeRange(i, 1)]];
        i++;
    }

    flush();
    return out;
}

@implementation FBPMarkdown

+ (NSArray<FBPMarkdownBlock *> *)blocksFromString:(NSString *)markdown
                                             font:(UIFont *)font
                                            color:(UIColor *)color
                                           accent:(UIColor *)accent {
    NSMutableArray<FBPMarkdownBlock *> *blocks = [NSMutableArray array];
    if (markdown.length == 0) return blocks;

    NSArray<NSString *> *lines = [markdown componentsSeparatedByCharactersInSet:
                                      NSCharacterSet.newlineCharacterSet];

    for (NSString *raw in lines) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
                              NSCharacterSet.whitespaceCharacterSet];
        if (line.length == 0) continue;

        FBPMarkdownBlock *block = [[FBPMarkdownBlock alloc] init];

        if ([line isEqualToString:@"---"] || [line isEqualToString:@"***"]) {
            block.kind = FBPMarkdownKindRule;
            block.text = [[NSAttributedString alloc] initWithString:@""];
            [blocks addObject:block];
            continue;
        }

        NSString *body = line;
        if ([line hasPrefix:@"### "]) {
            block.kind = FBPMarkdownKindHeading;
            body = [line substringFromIndex:4];
        } else if ([line hasPrefix:@"## "]) {
            block.kind = FBPMarkdownKindSection;
            body = [line substringFromIndex:3];
        } else if ([line hasPrefix:@"# "]) {
            block.kind = FBPMarkdownKindSection;
            body = [line substringFromIndex:2];
        } else if ([line hasPrefix:@"- "] || [line hasPrefix:@"* "]) {
            block.kind = FBPMarkdownKindBullet;
            body = [line substringFromIndex:2];
        } else {
            block.kind = FBPMarkdownKindParagraph;
        }

        if (block.kind == FBPMarkdownKindSection) {
            NSString *rest = nil;
            NSString *symbol = FBPLeadingSymbol(body, &rest);
            if (symbol) {
                block.symbol = symbol;
                body = rest;
            }
        }

        block.text = FBPInline(body, font, color, accent);
        [blocks addObject:block];
    }

    return blocks;
}

@end
