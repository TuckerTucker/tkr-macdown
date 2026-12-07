//
//  MPPreviewNavigationPolicy.h
//  MacDown
//
//  Decides what the WKWebView preview does with each navigation request.
//
//  This is the second, independent layer of the #1050 fix (TM-1/TB-1). The
//  first layer is the preview's Content-Security-Policy, which blocks document
//  scripts. This layer holds even if that one fails: no decision it returns
//  ever lets the host hand a code-bearing local file (application, bundle,
//  executable, script, installer package, location file) to NSWorkspace to be
//  opened. Such files are revealed in Finder instead.
//
//  Rules, in the order they are applied:
//
//  1. A nil URL, a URL without a scheme, a local URL with no path, or a local
//     URL naming a remote host  -> Cancel.
//  2. Subframe: http, https, about:blank and about:srcdoc -> Allow; anything
//     else (file, x-macdown-file, x-macdown-asset, data, ...) -> Cancel.
//  3. Main frame, same document as `currentURL` (same scheme, same
//     percent-decoded path; host too for non-local schemes; fragment and query
//     ignored) -> Allow. This covers the host's own load and #anchor jumps.
//     Exception: a link activation whose URL is exactly `currentURL` ->
//     Cancel, as the legacy WebView policy did.
//  4. Main frame, any other target, navigation type other than link
//     activation (Other, form submit/resubmit, back/forward, reload; scripted
//     `location` changes and <meta http-equiv=refresh> arrive as Other)
//     -> Cancel. Never Open or Reveal.
//  5. Main frame link activation to another target, where the link is in
//     the document itself (the source frame is the main frame) and the reader
//     activated it (`activatedByUser`). A link in a subframe -> Cancel: a
//     remote iframe runs its own scripts, outside the preview's CSP, and must
//     not be able to make the host open anything. A link activation the
//     reader did not make -> Cancel: on a page whose own scripts run
//     (ADR-005), WebKit reports a scripted `.click()` as a link activation,
//     so the host says whether MPPreviewLinkActivations saw the reader do it.
//     - file, x-macdown-file -> translated to a file URL. A target with no
//       extension that does not exist means the Markdown file of that name
//       when one exists (`[Notes](notes)` -> notes.md), and that file is
//       the target from then on. Reveal when the code-bearing predicate
//       says YES for the target, otherwise Open.
//     - http, https, mailto -> Open.
//     - x-macdown-asset, javascript, data, blob, about -> Cancel.
//     - any other scheme (vscode:, x-macdown:, ...) -> Open. A link
//       activation that reaches this rule is the reader's, so handing an app
//       URL to the system is what a browser does. Note WebKit also reports a scripted `.click()` as a
//       link activation, which is why file targets are never trusted on the
//       navigation type alone and are always checked by the predicate. The
//       predicate always sees the exact URL the host is told to open.
//
//  Host integration notes: pass `currentURL` as the URL the host loaded the
//  document at (its base URL, without fragment). For a navigation action
//  whose `targetFrame` is nil (target=_blank, window.open), pass
//  `isMainFrame:YES` so it is decided like a main-frame link. The predicate
//  is evaluated when the decision is made; the host opens the file later, so
//  the check is advisory against a file swapped in between (accepted: the
//  attacker would already need local write access).
//

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>
#import "MPPreviewSchemeHandler.h"

NS_ASSUME_NONNULL_BEGIN


typedef NS_ENUM(NSInteger, MPPreviewNavigationAction)
{
    // Let the preview load it.
    MPPreviewNavigationActionAllow,
    // Drop it; do nothing.
    MPPreviewNavigationActionCancel,
    // Cancel in the preview; the host opens `targetURL` (a file or web URL)
    // as it does today (-openOrCreateFileForUrl:).
    MPPreviewNavigationActionOpen,
    // Cancel; the host reveals `targetURL` (a file URL) in Finder instead of
    // opening it.
    MPPreviewNavigationActionReveal,
};

// Returns YES when opening `fileURL` could launch or install code.
typedef BOOL (^MPCodeBearingPredicate)(NSURL *fileURL);

// The default predicate. Fails closed: YES for a non-file URL, an empty
// path, or an alias that cannot be resolved. Otherwise it follows symlinks
// and Finder aliases and returns YES if the link path or its resolved target
//  - is an existing directory that is a package or bundle, or
//  - is an existing regular file with an executable bit, or
//  - has a content type (NSURLContentTypeKey when the item exists, plus the
//    type of its filename extension) conforming to an application, bundle,
//    plug-in, app extension, executable, script, installer package,
//    Automator workflow or action, Terminal settings, or internet location
//    file (.webloc/.inetloc/.fileloc), or
//  - has one of a fixed list of code-bearing extensions (for types the
//    system has not declared, which resolve to dynamic UTIs).
// Markdown, text, images, PDF and HTML return NO. Scripts (including .js and
// .py) are deliberately included: some have system launchers that run them.
MPCodeBearingPredicate MPPreviewNavigationPolicyDefaultCodeBearingPredicate(
    void);


@interface MPPreviewNavigationDecision : NSObject
@property (readonly) MPPreviewNavigationAction action;
// Set only for Open and Reveal. Local targets are file URLs without
// fragment or query (x-macdown-file:///p#x -> file:///p).
@property (readonly, nullable) NSURL *targetURL;
- (instancetype)init NS_UNAVAILABLE;
@end


@interface MPPreviewNavigationPolicy : NSObject

- (instancetype)initWithCodeBearingPredicate:(MPCodeBearingPredicate)predicate
    NS_DESIGNATED_INITIALIZER;

// Uses MPPreviewNavigationPolicyDefaultCodeBearingPredicate().
- (instancetype)init;

// `isMainFrame` describes the frame being navigated (the target frame);
// `sourceIsMainFrame` the frame the navigation came from. `activatedByUser`
// says whether a link activation is the reader's (rule 5); it is not
// consulted for any other navigation type.
- (MPPreviewNavigationDecision *)decisionForURL:(nullable NSURL *)url
                                 navigationType:(WKNavigationType)type
                                    isMainFrame:(BOOL)isMainFrame
                              sourceIsMainFrame:(BOOL)sourceIsMainFrame
                                activatedByUser:(BOOL)activatedByUser
                                     currentURL:(nullable NSURL *)currentURL;

// For a page whose own scripts cannot run (kMPPreviewContentSecurityPolicy):
// every link activation in it is the reader's.
- (MPPreviewNavigationDecision *)decisionForURL:(nullable NSURL *)url
                                 navigationType:(WKNavigationType)type
                                    isMainFrame:(BOOL)isMainFrame
                              sourceIsMainFrame:(BOOL)sourceIsMainFrame
                                     currentURL:(nullable NSURL *)currentURL;

// x-macdown-file:///p -> file:///p, and file URLs normalised the same way.
// The fragment and query are dropped: they cannot be honoured by opening
// another file, and -openOrCreateFileForUrl: works on the path. Returns nil
// for any other scheme, an empty path, or a host other than localhost.
+ (nullable NSURL *)fileURLForPreviewURL:(NSURL *)url;

// The file a link to `fileURL` opens: `fileURL` itself, or for a target
// without an extension that does not exist, the existing Markdown file of
// that name (`notes` -> `notes.md`).
+ (NSURL *)linkTargetForFileURL:(NSURL *)fileURL;

@end

// The reader's recent link activations on a page whose own scripts run, as
// reported by MPPreviewBridge. The bridge's report and WebKit's navigation
// request for the same click travel in order over one connection, so the
// report is recorded before the request is decided; the request then
// consumes it. Only the latest activation is kept, and it lapses after
// `lifetime` seconds so a stale click cannot vouch for a later scripted
// navigation.
@interface MPPreviewLinkActivations : NSObject

// `clock` returns the current time; it is injected so lapse can be tested.
- (instancetype)initWithLifetime:(NSTimeInterval)lifetime
                           clock:(NSDate *(^)(void))clock
    NS_DESIGNATED_INITIALIZER;

// One second of lifetime, on the system clock.
- (instancetype)init;

- (void)recordActivationOfURL:(NSURL *)url;

// YES, and forgets the activation, when the latest one is of exactly `url`
// (compared as absolute strings) and has not lapsed. NO otherwise, leaving a
// different activation in place.
- (BOOL)consumeActivationOfURL:(nullable NSURL *)url;

// Forgets any activation; call when a new page is loaded.
- (void)reset;

@end

NS_ASSUME_NONNULL_END
