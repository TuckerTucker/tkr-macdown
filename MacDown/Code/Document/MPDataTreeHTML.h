//
//  MPDataTreeHTML.h
//  MacDown
//
//  Renders data trees as the preview's structured view: a tree of keys and
//  values whose containers fold with native <details> elements (keyboard and
//  screen-reader accessible, no script, which the preview's CSP would block
//  inline anyway), and a table for a list of flat records. Styling lives in
//  Resources/Extensions/data-view.css.
//

#import <Foundation/Foundation.h>
@class MPDataNode;

NS_ASSUME_NONNULL_BEGIN

@interface MPDataTreeHTML : NSObject

/// Values drawn per render before the view stops and says so. Bounds both a
/// large file and a YAML alias bomb, whose shared nodes would otherwise be
/// drawn once per reference.
@property (nonatomic) NSUInteger maximumRenderedValues;

- (instancetype)init;   // maximumRenderedValues = 20000

/// The structured view of every document in a stream.
- (NSString *)HTMLForDocuments:(NSArray<MPDataNode *> *)documents;

/// Where a reader failed, with the offending source line quoted and the
/// column marked. @c error is expected in MPDataReaderErrorDomain; any other
/// error is shown by its description alone.
- (NSString *)HTMLForError:(NSError *)error sourceText:(NSString *)text;

/// Shown for a file with no values yet.
- (NSString *)HTMLForEmptyDocument;

@end

/// HTML-escapes text for element content and quoted attribute values.
FOUNDATION_EXPORT NSString *MPDataEscapeHTML(NSString *text);

NS_ASSUME_NONNULL_END
