//
//  MPPreviewBridge.m
//  MacDown
//

#import "MPPreviewBridge.h"

static NSString * const kMPPreviewBridgeHandlerName = @"macdown";

// Runs at document start in the isolated world. DOM events cross worlds, so
// the page's MathJax configuration announces completion with a DOM event and
// never touches a native handler itself. Scroll events are already coalesced to one per frame, and an extra
// requestAnimationFrame throttle would stall in windows that are not visible.
//
// Native code scrolls the page only through macdownScrollTo, which remembers
// where it left the page. The scroll event that lands there is reported as
// 'scroll'; any other is the reader's and is reported as 'user-scroll', so
// syncing the editor to the preview never echoes a sync the other way. The
// jump is instant even when a document's CSS asks for smooth scrolling;
// animated, it would land after the check and every frame would read as the
// reader's.
static NSString * const kMPPreviewBridgeScript =
    @"(function () {\n"
    @"  var post = function (event, value) {\n"
    @"    window.webkit.messageHandlers.macdown.postMessage(\n"
    @"        {event: event, value: value || 0});\n"
    @"  };\n"
    @"  var nativeTop = null;\n"
    @"  window.macdownScrollTo = function (top) {\n"
    @"    var before = window.scrollY;\n"
    @"    window.scrollTo({top: top, left: 0, behavior: 'instant'});\n"
    @"    if (window.scrollY !== before)\n"
    @"      nativeTop = window.scrollY;\n"
    @"  };\n"
    @"  document.addEventListener('macdown:mathjax-end', function () {\n"
    @"    post('mathjax-end');\n"
    @"  });\n"
    @"  window.addEventListener('scroll', function () {\n"
    @"    var top = window.scrollY;\n"
    @"    var fromNative = nativeTop !== null && Math.abs(top - nativeTop) < 1;\n"
    @"    nativeTop = null;\n"
    @"    post(fromNative ? 'scroll' : 'user-scroll', top);\n"
    @"  }, {passive: true});\n"
    @"})();\n";

// The zero-specificity root font size keeps the 12px default the legacy
// preview had, for styles that set none.
static NSString * const kMPPreviewRootFontSizeScript =
    @"(function () {\n"
    @"  var style = document.createElement('style');\n"
    @"  style.textContent = ':where(:root) { font-size: 12px; }';\n"
    @"  document.documentElement.appendChild(style);\n"
    @"})();\n";

// Installed for pages whose own scripts run (ADR-005). WebKit reports a
// scripted .click() as a link activation, so the navigation type alone
// cannot say the reader asked to leave the page. This listener can: it runs
// in the isolated world, capturing on window before any page listener, and
// reads isTrusted, which is true only for input from the reader (a click,
// or Return on a focused link). Middle clicks arrive as auxclick. The URL is
// resolved here so native code compares it with the navigation's URL.
static NSString * const kMPPreviewLinkActivationScript =
    @"(function () {\n"
    @"  var XLINK = 'http://www.w3.org/1999/xlink';\n"
    @"  var report = function (e) {\n"
    @"    if (!e.isTrusted)\n"
    @"      return;\n"
    @"    var node = e.target;\n"
    @"    if (node && node.nodeType !== 1)\n"
    @"      node = node.parentElement;\n"
    @"    var link = node && node.closest ? node.closest('a, area') : null;\n"
    @"    if (!link)\n"
    @"      return;\n"
    @"    var href = link.getAttribute('href');\n"
    @"    if (href === null)\n"
    @"      href = link.getAttributeNS(XLINK, 'href');\n"
    @"    if (href === null)\n"
    @"      return;\n"
    @"    var url;\n"
    @"    try { url = new URL(href, document.baseURI).href; }\n"
    @"    catch (x) { return; }\n"
    @"    window.webkit.messageHandlers.macdown.postMessage(\n"
    @"        {event: 'link', url: url});\n"
    @"  };\n"
    @"  window.addEventListener('click', report, true);\n"
    @"  window.addEventListener('auxclick', report, true);\n"
    @"})();\n";


@interface MPPreviewBridge () <WKScriptMessageHandler>
@property (weak) WKUserContentController *userContentController;
@end


@implementation MPPreviewBridge

+ (WKContentWorld *)contentWorld
{
    static WKContentWorld *world = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        world = [WKContentWorld worldWithName:@"MacDown"];
    });
    return world;
}

- (instancetype)initWithUserContentController:(WKUserContentController *)c
{
    self = [super init];
    if (!self)
        return nil;
    self.userContentController = c;
    self.providesRootFontSize = YES;
    [c addScriptMessageHandler:self contentWorld:[self.class contentWorld]
                          name:kMPPreviewBridgeHandlerName];
    [self prepareForLoadRestoringScrollTop:0.0];
    return self;
}

- (void)prepareForLoadRestoringScrollTop:(CGFloat)scrollTop
{
    WKUserContentController *controller = self.userContentController;
    WKContentWorld *world = [self.class contentWorld];
    [controller removeAllUserScripts];

    NSMutableArray<NSString *> *sources =
        [NSMutableArray arrayWithObject:kMPPreviewBridgeScript];
    if (self.providesRootFontSize)
        [sources insertObject:kMPPreviewRootFontSizeScript atIndex:0];
    if (self.reportsLinkActivations)
        [sources addObject:kMPPreviewLinkActivationScript];
    for (NSString *source in sources)
    {
        WKUserScript *script = [[WKUserScript alloc]
            initWithSource:source
             injectionTime:WKUserScriptInjectionTimeAtDocumentStart
          forMainFrameOnly:YES inContentWorld:world];
        [controller addUserScript:script];
    }

    if (scrollTop > 0.0)
    {
        WKUserScript *restore = [[WKUserScript alloc]
            initWithSource:[self.class scriptScrollingToTop:scrollTop]
             injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
          forMainFrameOnly:YES inContentWorld:world];
        [controller addUserScript:restore];
    }
}

+ (NSString *)scriptScrollingToTop:(CGFloat)top
{
    return [NSString stringWithFormat:@"macdownScrollTo(%f);", (double)top];
}

- (void)invalidate
{
    WKUserContentController *controller = self.userContentController;
    [controller removeAllUserScripts];
    [controller removeScriptMessageHandlerForName:kMPPreviewBridgeHandlerName
                                     contentWorld:[self.class contentWorld]];
    self.userContentController = nil;
}

+ (NSURL *)linkActivationURLFromMessageBody:(id)body
{
    if (![body isKindOfClass:[NSDictionary class]])
        return nil;
    id name = body[@"event"];
    id string = body[@"url"];
    if (![name isKindOfClass:[NSString class]]
            || ![name isEqualToString:@"link"]
            || ![string isKindOfClass:[NSString class]])
        return nil;
    NSURL *url = [NSURL URLWithString:string];
    if (!url.scheme.length)
        return nil;
    return url;
}

+ (BOOL)parseMessageBody:(id)body event:(MPPreviewBridgeEvent *)event
                   value:(CGFloat *)value
{
    if (![body isKindOfClass:[NSDictionary class]])
        return NO;
    id name = body[@"event"];
    id number = body[@"value"];
    if (![name isKindOfClass:[NSString class]]
            || ![number isKindOfClass:[NSNumber class]])
        return NO;

    if ([name isEqualToString:@"mathjax-end"])
        *event = MPPreviewBridgeEventMathJaxEnd;
    else if ([name isEqualToString:@"scroll"])
        *event = MPPreviewBridgeEventScroll;
    else if ([name isEqualToString:@"user-scroll"])
        *event = MPPreviewBridgeEventUserScroll;
    else
        return NO;
    *value = [number doubleValue];
    return YES;
}


#pragma mark - WKScriptMessageHandler

- (void)userContentController:(WKUserContentController *)controller
      didReceiveScriptMessage:(WKScriptMessage *)message
{
    // Only the main frame's isolated world can reach this handler, but check
    // anyway so a future configuration change cannot widen it silently.
    if (!message.frameInfo.isMainFrame
            || message.world != [self.class contentWorld])
        return;

    NSURL *link = [self.class linkActivationURLFromMessageBody:message.body];
    if (link)
    {
        [self.delegate previewBridgeDidReportUserActivationOfURL:link];
        return;
    }

    MPPreviewBridgeEvent event;
    CGFloat value = 0.0;
    if (![self.class parseMessageBody:message.body event:&event value:&value])
        return;
    [self.delegate previewBridgeDidReceiveEvent:event value:value];
}

@end
