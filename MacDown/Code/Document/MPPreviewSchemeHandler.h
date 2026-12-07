//
//  MPPreviewSchemeHandler.h
//  MacDown
//
//  Serves the preview's documents and assets to WKWebView through custom URL
//  schemes, so the preview never runs with file:// privileges.
//

#import <Foundation/Foundation.h>
#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN

// x-macdown-file:///<absolute path> — the rendered document and anything it
// references relative to itself (images, stylesheets, media).
extern NSString * const kMPPreviewFileScheme;

// x-macdown-asset:///<absolute path> — MacDown's own styles and scripts. Under
// kMPPreviewContentSecurityPolicy this is the only origin scripts may load
// from.
extern NSString * const kMPPreviewAssetScheme;

// The policy attached to every rendered page by default. Document-authored
// scripts, inline scripts and event-handler attributes never execute; only
// assets served under kMPPreviewAssetScheme do. Raw HTML therefore renders
// without being able to run code (#1050, #372).
extern NSString * const kMPPreviewContentSecurityPolicy;

// The policy for a document that is itself a web page and runs its own
// scripts (ADR-005): inline, document-relative and https: scripts execute, as
// they would opened in a browser. MacDown's assets are not reachable from
// such a page, local files cannot be fetched or framed (connect-src and
// frame-src admit only the network), and forms, plug-ins and <base> stay
// off. Pair it with a file handler whose roots are the page's own folder, so
// what the page can load from disk is bounded by where it lives.
extern NSString * const kMPPreviewScriptedPageContentSecurityPolicy;

// The policy for a document that is itself a web page whose scripts the
// reader has turned off (ADR-006): the page keeps everything the scripted
// policy gives it except scripts and workers, so turning JavaScript off
// removes only JavaScript. No script can run, so nothing can read what the
// page loads, and the file handler may serve the page any file it
// references, as for Markdown.
extern NSString * const kMPPreviewStaticPageContentSecurityPolicy;

// Builds <scheme>:///<path> for an absolute file path, percent-encoded.
NSURL *MPPreviewURLForPath(NSString *scheme, NSString *path);


@interface MPPreviewSchemeHandler : NSObject <WKURLSchemeHandler>

// Files are served only when their resolved path lies inside one of `roots`
// (symlinks and ".." are resolved first). Pass nil to serve any regular file
// the user can read; an empty array serves none.
- (instancetype)initWithAllowedRoots:(nullable NSArray<NSURL *> *)roots
    NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// Replaces the roots given at initialisation, with the same meaning. Takes
// effect for requests started after it returns. Call on the main thread.
- (void)setAllowedRoots:(nullable NSArray<NSURL *> *)roots;

// A virtual page: requests for exactly `url` (ignoring fragment and query)
// are answered with `html`, carrying `policy` as its Content-Security-Policy,
// instead of reading the file system. Setting nil html removes the page.
- (void)setPageHTML:(nullable NSString *)html forURL:(NSURL *)url
    contentSecurityPolicy:(NSString *)policy;

// The same, carrying kMPPreviewContentSecurityPolicy.
- (void)setPageHTML:(nullable NSString *)html forURL:(NSURL *)url;

@end

NS_ASSUME_NONNULL_END
