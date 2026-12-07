//
//  MPDocumentKind.h
//  MacDown
//
//  What a document is, decided once from its file type: which type it saves
//  as, whether Markdown applies to it (rendering, editor highlighting,
//  formatting commands, scroll anchors), and, when it does not, what draws
//  its preview: a body inside MacDown's page, or the whole page. MPDocument and MPRenderer ask the kind instead of assuming
//  Markdown, so a new text format is a new kind plus a document type in
//  Info.plist.
//

#import <Foundation/Foundation.h>
@protocol MPDataReader;
@class MPDataTreeHTML;

NS_ASSUME_NONNULL_BEGIN

/// Draws the preview body of a document the Markdown pipeline does not.
@protocol MPPreviewBody <NSObject>

/// The HTML placed in the preview template's body for @c text.
- (NSString *)bodyHTMLForText:(NSString *)text;

/// Stylesheets the body needs, added after the user's preview style.
@property (readonly, copy) NSArray<NSURL *> *stylesheetURLs;

@end


/// Draws a document that is itself a web page. The preview is the page as
/// written, with its own head and styles, not a body in MacDown's template.
@protocol MPPreviewPage <NSObject>

/// The complete page shown for @c text.
- (NSString *)pageHTMLForText:(NSString *)text;

/// YES when the page's own scripts may run in the preview; whether they do
/// for a given file is the reader's choice (MPPageScriptPermissions,
/// ADR-006). While they run, the preview serves the page under
/// kMPPreviewScriptedPageContentSecurityPolicy, lets it load local files
/// only from its own folder, and takes a link activation as the reader's
/// only when the reader clicked that link (ADR-005).
@property (readonly) BOOL runsScripts;

@end


@protocol MPDocumentKind <NSObject>

/// The uniform type identifier documents of this kind are saved as.
@property (readonly, copy) NSString *typeIdentifier;

/// YES when Markdown applies: the renderer's Markdown pipeline draws the
/// preview, and the editor's Markdown highlighting, formatting commands,
/// list continuation and header scroll anchors are in effect.
@property (readonly, getter=isMarkdown) BOOL markdown;

/// Draws the preview body when the kind is not Markdown and is drawn inside
/// MacDown's page; nil otherwise.
@property (readonly, nullable) id<MPPreviewBody> previewBody;

/// Draws the whole preview page when the document is itself a web page; nil
/// otherwise. A kind has at most one of previewBody and previewPage.
@property (readonly, nullable) id<MPPreviewPage> previewPage;

@end


@interface MPMarkdownDocumentKind : NSObject <MPDocumentKind>
@end


/// A structured data format (JSON, YAML): the preview is the data's tree.
///
/// A kind instance belongs to one document. While the text does not parse,
/// the preview shows the error above the last version that did, so the view
/// does not collapse on every keystroke of an edit in progress.
@interface MPDataDocumentKind : NSObject <MPDocumentKind, MPPreviewBody>

- (instancetype)initWithTypeIdentifier:(NSString *)typeIdentifier
                                reader:(id<MPDataReader>)reader
                              treeHTML:(MPDataTreeHTML *)treeHTML
                        stylesheetURLs:(NSArray<NSURL *> *)stylesheetURLs
    NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end


/// An HTML document (public.html): the preview is the page itself, and its
/// scripts run.
@interface MPHTMLDocumentKind : NSObject <MPDocumentKind, MPPreviewPage>
@end


typedef id<MPDocumentKind> _Nonnull (^MPDocumentKindFactory)(void);

/// Maps file types to kinds. A type is matched by conformance, in
/// registration order; a type nothing claims is Markdown, which is how plain
/// text has always been opened.
@interface MPDocumentKindRegistry : NSObject

/// JSON (public.json) and YAML (public.yaml), drawing with the bundled
/// data-view stylesheet, and HTML (public.html) as a page.
+ (instancetype)defaultRegistry;

- (instancetype)init;

/// Kinds made for documents of @c typeIdentifier or any type conforming to
/// it. Each document gets its own instance from @c factory.
- (void)registerTypeIdentifier:(NSString *)typeIdentifier
                       factory:(MPDocumentKindFactory)factory;

/// A new kind for a document of @c typeIdentifier.
- (id<MPDocumentKind>)kindForTypeIdentifier:(nullable NSString *)typeIdentifier;

/// The registered types whose kinds show a page that runs its own scripts,
/// in registration order.
- (NSArray<NSString *> *)typeIdentifiersRunningScripts;

@end

NS_ASSUME_NONNULL_END
