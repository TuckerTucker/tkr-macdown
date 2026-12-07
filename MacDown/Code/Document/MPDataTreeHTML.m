//
//  MPDataTreeHTML.m
//  MacDown
//

#import "MPDataTreeHTML.h"
#import "MPDataNode.h"

static const NSUInteger kMPDataDefaultMaximumRenderedValues = 20000;
// A list is drawn as a table only when it holds at least this many records.
static const NSUInteger kMPDataMinimumTableRows = 2;


NSString *MPDataEscapeHTML(NSString *text)
{
    NSMutableString *escaped =
        [NSMutableString stringWithCapacity:text.length];
    NSUInteger length = text.length;
    for (NSUInteger i = 0; i < length; i++)
    {
        unichar c = [text characterAtIndex:i];
        switch (c)
        {
            case '&':  [escaped appendString:@"&amp;"];  break;
            case '<':  [escaped appendString:@"&lt;"];   break;
            case '>':  [escaped appendString:@"&gt;"];   break;
            case '"':  [escaped appendString:@"&quot;"]; break;
            case '\'': [escaped appendString:@"&#39;"];  break;
            default:   [escaped appendFormat:@"%C", c];  break;
        }
    }
    return escaped;
}

NS_INLINE NSString *MPDataCountLabel(MPDataNode *node)
{
    NSUInteger n;
    NSString *format;
    if (node.type == MPDataNodeTypeMapping)
    {
        n = node.entries.count;
        format = (n == 1) ?
            NSLocalizedString(@"%lu key", @"Data preview: one mapping key") :
            NSLocalizedString(@"%lu keys", @"Data preview: mapping key count");
    }
    else
    {
        n = node.items.count;
        format = (n == 1) ?
            NSLocalizedString(@"%lu item", @"Data preview: one list item") :
            NSLocalizedString(@"%lu items", @"Data preview: list item count");
    }
    return [NSString stringWithFormat:format, (unsigned long)n];
}

NS_INLINE NSString *MPDataTypeClass(MPDataNodeType type)
{
    switch (type)
    {
        case MPDataNodeTypeString:          return @"mp-data-string";
        case MPDataNodeTypeNumber:          return @"mp-data-number";
        case MPDataNodeTypeBoolean:         return @"mp-data-boolean";
        case MPDataNodeTypeNull:            return @"mp-data-null";
        case MPDataNodeTypeUnrepresentable: return @"mp-data-unrepresentable";
        case MPDataNodeTypeMapping:         return @"mp-data-mapping";
        case MPDataNodeTypeSequence:        return @"mp-data-sequence";
    }
    return @"";
}

/// A key is almost always a scalar; YAML allows a container as a key, which
/// is labelled by what it is rather than drawn inline.
NS_INLINE NSString *MPDataKeyText(MPDataNode *key)
{
    if (!key.isContainer)
        return key.text;
    return [NSString stringWithFormat:@"%@ (%@)",
        NSLocalizedString(@"complex key", @"Data preview: non-scalar key"),
        MPDataCountLabel(key)];
}

/// The columns of a list of flat records, in first-seen order, or nil when
/// the list is not one: fewer than two rows, a row that is not a mapping, or
/// a key or value that is a container.
NS_INLINE NSArray<NSString *> *MPDataRecordColumns(MPDataNode *sequence)
{
    if (sequence.items.count < kMPDataMinimumTableRows)
        return nil;
    NSMutableOrderedSet<NSString *> *columns = [NSMutableOrderedSet orderedSet];
    for (MPDataNode *row in sequence.items)
    {
        if (row.type != MPDataNodeTypeMapping || !row.entries.count)
            return nil;
        NSMutableSet *seen = [NSMutableSet set];
        for (MPDataEntry *entry in row.entries)
        {
            if (entry.key.isContainer || entry.value.isContainer)
                return nil;
            // A row that repeats a key cannot be one row of a table.
            if ([seen containsObject:entry.key.text])
                return nil;
            [seen addObject:entry.key.text];
            [columns addObject:entry.key.text];
        }
    }
    return columns.array;
}


/// The state of one render: the remaining value budget.
@interface MPDataTreeRender : NSObject
@property (nonatomic) NSUInteger remaining;
@property (nonatomic) BOOL truncated;
@property (nonatomic, strong) NSMutableString *html;
@end

@implementation MPDataTreeRender

- (BOOL)spend
{
    if (!self.remaining)
    {
        self.truncated = YES;
        return NO;
    }
    self.remaining--;
    return YES;
}

- (void)appendScalar:(MPDataNode *)node
{
    NSString *text = node.text;
    if (node.type == MPDataNodeTypeNull && !text.length)
        text = @"null";
    NSString *extra = @"";
    if (node.type == MPDataNodeTypeString && !text.length)
        extra = @" mp-data-empty-string";
    [self.html appendFormat:
        @"<span class=\"mp-data-value %@%@\">%@</span>",
        MPDataTypeClass(node.type), extra, MPDataEscapeHTML(text)];
}

- (void)appendLabel:(NSString *)label isIndex:(BOOL)isIndex
{
    [self.html appendFormat:@"<span class=\"%@\">%@</span>",
        isIndex ? @"mp-data-index" : @"mp-data-key", MPDataEscapeHTML(label)];
}

/// One row of the tree: a label (key or list index) and its value.
- (void)appendEntryLabel:(NSString *)label isIndex:(BOOL)isIndex
                   value:(MPDataNode *)value
{
    if (![self spend])
        return;
    [self.html appendFormat:@"<li class=\"mp-data-entry\" data-line=\"%lu\">",
        (unsigned long)value.line];
    if (!value.isContainer)
    {
        [self appendLabel:label isIndex:isIndex];
        [self appendScalar:value];
    }
    else
    {
        [self.html appendString:@"<details open><summary>"];
        [self appendLabel:label isIndex:isIndex];
        [self.html appendFormat:@"<span class=\"mp-data-meta %@\">%@</span>",
            MPDataTypeClass(value.type),
            MPDataEscapeHTML(MPDataCountLabel(value))];
        [self.html appendString:@"</summary>"];
        [self appendContents:value];
        [self.html appendString:@"</details>"];
    }
    [self.html appendString:@"</li>"];
}

/// The children of a container, as a table or a nested list.
- (void)appendContents:(MPDataNode *)container
{
    if (container.type == MPDataNodeTypeSequence)
    {
        NSArray *columns = MPDataRecordColumns(container);
        if (columns)
        {
            [self appendTable:container columns:columns];
            return;
        }
    }
    if (container.type == MPDataNodeTypeMapping && !container.entries.count)
    {
        [self.html appendString:@"<p class=\"mp-data-empty-container\">"];
        [self.html appendString:MPDataEscapeHTML(NSLocalizedString(
            @"No keys", @"Data preview: empty mapping"))];
        [self.html appendString:@"</p>"];
        return;
    }
    if (container.type == MPDataNodeTypeSequence && !container.items.count)
    {
        [self.html appendString:@"<p class=\"mp-data-empty-container\">"];
        [self.html appendString:MPDataEscapeHTML(NSLocalizedString(
            @"No items", @"Data preview: empty list"))];
        [self.html appendString:@"</p>"];
        return;
    }

    [self.html appendString:@"<ul class=\"mp-data-children\">"];
    if (container.type == MPDataNodeTypeMapping)
    {
        for (MPDataEntry *entry in container.entries)
        {
            if (self.truncated)
                break;
            [self appendEntryLabel:MPDataKeyText(entry.key) isIndex:NO
                             value:entry.value];
        }
    }
    else
    {
        NSUInteger index = 0;
        for (MPDataNode *item in container.items)
        {
            if (self.truncated)
                break;
            [self appendEntryLabel:[NSString stringWithFormat:@"%lu",
                                    (unsigned long)index++]
                           isIndex:YES value:item];
        }
    }
    [self.html appendString:@"</ul>"];
}

- (void)appendTable:(MPDataNode *)sequence columns:(NSArray<NSString *> *)columns
{
    [self.html appendString:@"<div class=\"mp-data-table-wrap\">"
                            @"<table class=\"mp-data-table\"><thead><tr>"
                            @"<th scope=\"col\" class=\"mp-data-index\">#</th>"];
    for (NSString *column in columns)
    {
        [self.html appendFormat:@"<th scope=\"col\">%@</th>",
            MPDataEscapeHTML(column)];
    }
    [self.html appendString:@"</tr></thead><tbody>"];
    NSUInteger index = 0;
    for (MPDataNode *row in sequence.items)
    {
        if (![self spend])
            break;
        NSMutableDictionary<NSString *, MPDataNode *> *cells =
            [NSMutableDictionary dictionary];
        for (MPDataEntry *entry in row.entries)
            cells[entry.key.text] = entry.value;
        [self.html appendFormat:
            @"<tr data-line=\"%lu\"><th scope=\"row\" class=\"mp-data-index\">"
            @"%lu</th>", (unsigned long)row.line, (unsigned long)index++];
        for (NSString *column in columns)
        {
            MPDataNode *cell = cells[column];
            if (!cell)
            {
                [self.html appendString:@"<td class=\"mp-data-missing\"></td>"];
                continue;
            }
            [self.html appendString:@"<td>"];
            [self appendScalar:cell];
            [self.html appendString:@"</td>"];
        }
        [self.html appendString:@"</tr>"];
    }
    [self.html appendString:@"</tbody></table></div>"];
}

/// A document's root: a container shows its contents under a summary line;
/// a scalar shows itself.
- (void)appendRoot:(MPDataNode *)root
{
    if (!root.isContainer)
    {
        if ([self spend])
        {
            [self.html appendString:@"<p class=\"mp-data-scalar-root\">"];
            [self appendScalar:root];
            [self.html appendString:@"</p>"];
        }
        return;
    }
    NSString *kind = root.type == MPDataNodeTypeMapping ?
        NSLocalizedString(@"Object", @"Data preview: root mapping") :
        NSLocalizedString(@"List", @"Data preview: root sequence");
    [self.html appendFormat:@"<p class=\"mp-data-summary\">%@ · %@</p>",
        MPDataEscapeHTML(kind), MPDataEscapeHTML(MPDataCountLabel(root))];
    [self appendContents:root];
}

@end


@implementation MPDataTreeHTML

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;
    _maximumRenderedValues = kMPDataDefaultMaximumRenderedValues;
    return self;
}

- (NSString *)HTMLForDocuments:(NSArray<MPDataNode *> *)documents
{
    if (!documents.count)
        return [self HTMLForEmptyDocument];

    MPDataTreeRender *render = [[MPDataTreeRender alloc] init];
    render.remaining = self.maximumRenderedValues;
    render.html = [NSMutableString stringWithString:@"<div class=\"mp-data\">"];
    BOOL stream = documents.count > 1;
    NSUInteger number = 0;
    for (MPDataNode *document in documents)
    {
        if (render.truncated)
            break;
        number++;
        if (stream)
        {
            NSString *format = NSLocalizedString(
                @"Document %lu", @"Data preview: YAML stream document title");
            [render.html appendFormat:
                @"<section class=\"mp-data-document\" data-line=\"%lu\">"
                @"<h2 class=\"mp-data-document-title\">%@</h2>",
                (unsigned long)document.line,
                MPDataEscapeHTML([NSString stringWithFormat:format,
                                  (unsigned long)number])];
        }
        [render appendRoot:document];
        if (stream)
            [render.html appendString:@"</section>"];
    }
    if (render.truncated)
    {
        NSString *format = NSLocalizedString(
            @"The preview stops after %lu values. Everything is still in the "
            @"editor.", @"Data preview: render budget reached");
        [render.html appendFormat:@"<p class=\"mp-data-truncated\">%@</p>",
            MPDataEscapeHTML([NSString stringWithFormat:format,
                (unsigned long)self.maximumRenderedValues])];
    }
    [render.html appendString:@"</div>"];
    return render.html;
}

- (NSString *)HTMLForEmptyDocument
{
    return [NSString stringWithFormat:
        @"<div class=\"mp-data\"><p class=\"mp-data-empty-state\">%@</p></div>",
        MPDataEscapeHTML(NSLocalizedString(
            @"Nothing to show yet. Values you add appear here.",
            @"Data preview: file has no values"))];
}

- (NSString *)HTMLForError:(NSError *)error sourceText:(NSString *)text
{
    NSUInteger line = [error.userInfo[MPDataReaderLineKey] unsignedIntegerValue];
    NSUInteger column =
        [error.userInfo[MPDataReaderColumnKey] unsignedIntegerValue];
    NSString *message = error.localizedDescription;

    NSMutableString *html = [NSMutableString stringWithString:
        @"<div class=\"mp-data-error\">"];
    if (line)
    {
        NSString *format = NSLocalizedString(
            @"Line %lu, column %lu", @"Data preview: error position");
        [html appendFormat:@"<p class=\"mp-data-error-position\">%@</p>",
            MPDataEscapeHTML([NSString stringWithFormat:format,
                (unsigned long)line, (unsigned long)column])];
    }
    [html appendFormat:@"<p class=\"mp-data-error-message\">%@</p>",
        MPDataEscapeHTML(message)];

    // Readers count lines by \n; a \r\n line keeps its \r, trimmed below.
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    if (line && line <= lines.count)
    {
        NSString *source = lines[line - 1];
        if ([source hasSuffix:@"\r"])
            source = [source substringToIndex:source.length - 1];
        // Tabs would misalign the caret under the column; show them as one
        // space each so the marker stays under the character it names.
        source = [source stringByReplacingOccurrencesOfString:@"\t"
                                                   withString:@" "];
        NSUInteger caret = column ? MIN(column - 1, source.length) : 0;
        NSString *gutter = [NSString stringWithFormat:@"%lu | ",
                            (unsigned long)line];
        NSString *pad = [@"" stringByPaddingToLength:gutter.length + caret
                                          withString:@" " startingAtIndex:0];
        [html appendFormat:
            @"<pre class=\"mp-data-error-excerpt\" aria-hidden=\"true\">"
            @"<code>%@%@\n%@^</code></pre>",
            MPDataEscapeHTML(gutter), MPDataEscapeHTML(source), pad];
    }
    [html appendString:@"</div>"];
    return html;
}

@end
