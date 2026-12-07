//
//  MPPreviewBridge.h
//  MacDown
//
//  The only channel between the preview page and native code. It lives in an
//  isolated content world, so scripts running in the page itself cannot see
//  or call it (TB-5).
//

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MPPreviewBridgeEvent)
{
    MPPreviewBridgeEventMathJaxEnd,     // MathJax finished (or gave up).
    MPPreviewBridgeEventScroll,         // Native code scrolled the page;
                                        // value is scrollY.
    MPPreviewBridgeEventUserScroll,     // The reader scrolled the page;
                                        // value is scrollY.
};

@protocol MPPreviewBridgeDelegate <NSObject>
- (void)previewBridgeDidReceiveEvent:(MPPreviewBridgeEvent)event
                               value:(CGFloat)value;

// The reader activated a link to `url` (an absolute URL) with a click or the
// keyboard. Only input from the reader is reported: the bridge reads the
// event's isTrusted flag in its own world, where page scripts cannot forge
// it. Sent before WebKit asks the navigation delegate about the same link.
- (void)previewBridgeDidReportUserActivationOfURL:(NSURL *)url;
@end


@interface MPPreviewBridge : NSObject

// The world every native-issued script runs in.
@property (class, readonly) WKContentWorld *contentWorld;

// Held weakly; the user content controller only retains the bridge.
@property (weak) id<MPPreviewBridgeDelegate> delegate;

// Whether pages get the legacy 12px root font size when their styles set
// none. YES (the default) for pages MacDown draws; NO for a document that is
// itself a page, which keeps the browser's default. Read by
// -prepareForLoadRestoringScrollTop:.
@property BOOL providesRootFontSize;

// Whether the reader's link activations are reported to the delegate. NO by
// default; set for pages whose own scripts run. Read by
// -prepareForLoadRestoringScrollTop:.
@property BOOL reportsLinkActivations;

- (instancetype)initWithUserContentController:(WKUserContentController *)c
    NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// Re-installs the bridge scripts as currently configured; the next page load
// scrolls to `scrollTop` as soon as its content is parsed, so a re-render
// does not jump to the top.
- (void)prepareForLoadRestoringScrollTop:(CGFloat)scrollTop;

// A script that scrolls the page from native code. Run it in contentWorld;
// the scroll it causes is reported as MPPreviewBridgeEventScroll, never as
// MPPreviewBridgeEventUserScroll.
+ (NSString *)scriptScrollingToTop:(CGFloat)top;

// Detaches from the user content controller. Call before the web view goes.
- (void)invalidate;

// Parses a message body posted by the bridge script. Returns NO for anything
// the bridge did not send. Exposed for testing.
+ (BOOL)parseMessageBody:(id)body event:(MPPreviewBridgeEvent *)event
                   value:(CGFloat *)value;

// The URL a link-activation message body names, or nil for any other body
// (including one whose URL is not absolute). Exposed for testing.
+ (nullable NSURL *)linkActivationURLFromMessageBody:(id)body;

@end

NS_ASSUME_NONNULL_END
