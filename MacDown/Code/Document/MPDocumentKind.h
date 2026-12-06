//
//  MPDocumentKind.h
//  MacDown
//
//  What a document is, decided once from its file type: which type it saves
//  as, whether Markdown applies to it (rendering, editor highlighting,
//  formatting commands, scroll anchors), and, when it does not, what draws
//  its preview. MPDocument and MPRenderer ask the kind instead of assuming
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


@protocol MPDocumentKind <NSObject>

/// The uniform type identifier documents of this kind are saved as.
@property (readonly, copy) NSString *typeIdentifier;

/// YES when Markdown applies: the renderer's Markdown pipeline draws the
/// preview, and the editor's Markdown highlighting, formatting commands,
/// list continuation and header scroll anchors are in effect.
@property (readonly, getter=isMarkdown) BOOL markdown;

/// Draws the preview when the kind is not Markdown; nil when it is.
@property (readonly, nullable) id<MPPreviewBody> previewBody;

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


typedef id<MPDocumentKind> _Nonnull (^MPDocumentKindFactory)(void);

/// Maps file types to kinds. A type is matched by conformance, in
/// registration order; a type nothing claims is Markdown, which is how plain
/// text has always been opened.
@interface MPDocumentKindRegistry : NSObject

/// JSON (public.json) and YAML (public.yaml), drawing with the bundled
/// data-view stylesheet.
+ (instancetype)defaultRegistry;

- (instancetype)init;

/// Kinds made for documents of @c typeIdentifier or any type conforming to
/// it. Each document gets its own instance from @c factory.
- (void)registerTypeIdentifier:(NSString *)typeIdentifier
                       factory:(MPDocumentKindFactory)factory;

/// A new kind for a document of @c typeIdentifier.
- (id<MPDocumentKind>)kindForTypeIdentifier:(nullable NSString *)typeIdentifier;

@end

NS_ASSUME_NONNULL_END
