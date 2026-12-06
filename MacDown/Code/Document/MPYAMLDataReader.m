//
//  MPYAMLDataReader.m
//  MacDown
//

#import "MPYAMLDataReader.h"
#import <yaml.h>

static const NSUInteger kMPYAMLDefaultMaximumDepth = 512;


NS_INLINE BOOL MPMatches(NSString *pattern, NSString *text)
{
    NSRange range = [text rangeOfString:pattern
                                options:NSRegularExpressionSearch];
    return range.location == 0 && range.length == text.length;
}

/// YAML 1.2 core schema resolution for an untagged plain scalar.
NS_INLINE MPDataNodeType MPCoreSchemaType(NSString *text)
{
    static NSSet *nulls = nil;
    static NSSet *booleans = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        nulls = [NSSet setWithArray:@[@"", @"~", @"null", @"Null", @"NULL"]];
        booleans = [NSSet setWithArray:@[@"true", @"True", @"TRUE",
                                         @"false", @"False", @"FALSE"]];
    });
    if ([nulls containsObject:text])
        return MPDataNodeTypeNull;
    if ([booleans containsObject:text])
        return MPDataNodeTypeBoolean;
    if (MPMatches(@"[-+]?[0-9]+", text)
            || MPMatches(@"0o[0-7]+", text)
            || MPMatches(@"0x[0-9a-fA-F]+", text)
            || MPMatches(@"[-+]?(\\.[0-9]+|[0-9]+(\\.[0-9]*)?)"
                         @"([eE][-+]?[0-9]+)?", text)
            || MPMatches(@"[-+]?\\.(inf|Inf|INF)", text)
            || MPMatches(@"\\.(nan|NaN|NAN)", text))
        return MPDataNodeTypeNumber;
    return MPDataNodeTypeString;
}

/// The type an explicit standard tag asks for; NSNotFound for any other tag.
NS_INLINE NSInteger MPTypeForTag(const char *tag)
{
    if (!tag)
        return NSNotFound;
    if (!strcmp(tag, YAML_STR_TAG))
        return MPDataNodeTypeString;
    if (!strcmp(tag, YAML_INT_TAG) || !strcmp(tag, YAML_FLOAT_TAG))
        return MPDataNodeTypeNumber;
    if (!strcmp(tag, YAML_BOOL_TAG))
        return MPDataNodeTypeBoolean;
    if (!strcmp(tag, YAML_NULL_TAG))
        return MPDataNodeTypeNull;
    return NSNotFound;
}

NS_INLINE NSString *MPStringFromYAML(const yaml_char_t *bytes, size_t length)
{
    if (!bytes)
        return nil;
    NSString *s = [[NSString alloc] initWithBytes:bytes length:length
                                         encoding:NSUTF8StringEncoding];
    return s ? s : @"";
}

NS_INLINE NSString *MPCStringFromYAML(const yaml_char_t *bytes)
{
    return bytes ? MPStringFromYAML(bytes, strlen((const char *)bytes)) : nil;
}


/// An open sequence or mapping on the build stack.
@interface MPYAMLFrame : NSObject
@property (nonatomic) BOOL mapping;
@property (nonatomic) NSUInteger line;
@property (nonatomic, copy) NSString *anchor;
@property (nonatomic, strong) NSMutableArray *children;
@property (nonatomic, strong) MPDataNode *pendingKey;
@end

@implementation MPYAMLFrame
@end


/// Builds the documents of one stream from its events.
@interface MPYAMLStreamBuild : NSObject
@property (nonatomic) NSUInteger maximumDepth;
@property (nonatomic, strong) NSError *error;
@property (nonatomic, strong) NSMutableArray<MPDataNode *> *documents;
@end

@implementation MPYAMLStreamBuild
{
    NSMutableArray<MPYAMLFrame *> *_stack;
    // Anchors are document-scoped. A node reached twice through aliases is
    // the same MPDataNode, so an alias bomb costs memory linear in the file;
    // the preview bounds how much of the repetition it draws.
    NSMutableDictionary<NSString *, MPDataNode *> *_anchors;
    MPDataNode *_root;
}

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;
    _stack = [NSMutableArray array];
    _anchors = [NSMutableDictionary dictionary];
    _documents = [NSMutableArray array];
    return self;
}

- (BOOL)failAtMark:(yaml_mark_t)mark code:(MPDataReaderErrorCode)code
           message:(NSString *)message
{
    self.error = MPDataReaderError(code, message, mark.line + 1,
                                   mark.column + 1);
    return NO;
}

- (void)attach:(MPDataNode *)node
{
    MPYAMLFrame *frame = _stack.lastObject;
    if (!frame)
    {
        _root = node;
        return;
    }
    if (!frame.mapping)
    {
        [frame.children addObject:node];
    }
    else if (!frame.pendingKey)
    {
        frame.pendingKey = node;
    }
    else
    {
        [frame.children addObject:[MPDataEntry entryWithKey:frame.pendingKey
                                                      value:node]];
        frame.pendingKey = nil;
    }
}

- (void)attach:(MPDataNode *)node anchor:(NSString *)anchor
{
    if (anchor)
        _anchors[anchor] = node;
    [self attach:node];
}

- (BOOL)openFrameMapping:(BOOL)mapping anchor:(NSString *)anchor
                    mark:(yaml_mark_t)mark
{
    if (_stack.count + 1 > self.maximumDepth)
    {
        NSString *format = NSLocalizedString(
            @"Values are nested more than %lu levels deep.",
            @"Data error: nesting limit");
        return [self failAtMark:mark code:MPDataReaderErrorTooDeep message:
            [NSString stringWithFormat:format,
                (unsigned long)self.maximumDepth]];
    }
    MPYAMLFrame *frame = [[MPYAMLFrame alloc] init];
    frame.mapping = mapping;
    frame.line = mark.line + 1;
    frame.anchor = anchor;
    frame.children = [NSMutableArray array];
    [_stack addObject:frame];
    return YES;
}

- (void)closeFrame
{
    MPYAMLFrame *frame = _stack.lastObject;
    [_stack removeLastObject];
    MPDataNode *node = frame.mapping ?
        [MPDataNode mappingWithEntries:frame.children line:frame.line] :
        [MPDataNode sequenceWithItems:frame.children line:frame.line];
    [self attach:node anchor:frame.anchor];
}

- (BOOL)isAnchorOpen:(NSString *)anchor
{
    for (MPYAMLFrame *frame in _stack)
    {
        if ([frame.anchor isEqualToString:anchor])
            return YES;
    }
    return NO;
}

- (BOOL)handleEvent:(yaml_event_t *)event
{
    yaml_mark_t mark = event->start_mark;
    NSUInteger line = mark.line + 1;
    switch (event->type)
    {
        case YAML_DOCUMENT_START_EVENT:
            [_anchors removeAllObjects];
            _root = nil;
            return YES;

        case YAML_DOCUMENT_END_EVENT:
            if (_root)
                [self.documents addObject:_root];
            _root = nil;
            return YES;

        case YAML_SCALAR_EVENT:
        {
            NSString *text = MPStringFromYAML(event->data.scalar.value,
                                              event->data.scalar.length);
            NSInteger tagged = MPTypeForTag(
                (const char *)event->data.scalar.tag);
            MPDataNodeType type = MPDataNodeTypeString;
            if (tagged != NSNotFound)
                type = tagged;
            else if (event->data.scalar.plain_implicit
                     && event->data.scalar.style == YAML_PLAIN_SCALAR_STYLE)
                type = MPCoreSchemaType(text);
            MPDataNode *node = [MPDataNode scalarWithType:type text:text
                                                     line:line];
            [self attach:node
                  anchor:MPCStringFromYAML(event->data.scalar.anchor)];
            return YES;
        }

        case YAML_ALIAS_EVENT:
        {
            NSString *anchor = MPCStringFromYAML(event->data.alias.anchor);
            MPDataNode *target = anchor ? _anchors[anchor] : nil;
            if (target)
            {
                [self attach:target];
                return YES;
            }
            if (anchor && [self isAnchorOpen:anchor])
            {
                [self attach:[MPDataNode
                    scalarWithType:MPDataNodeTypeUnrepresentable
                              text:NSLocalizedString(
                                  @"Alias of a value that contains itself",
                                  @"YAML preview: recursive alias")
                              line:line]];
                return YES;
            }
            NSString *format = NSLocalizedString(
                @"The alias *%@ refers to an anchor that is not defined "
                @"before it.", @"YAML error: undefined alias");
            return [self failAtMark:mark code:MPDataReaderErrorSyntax
                            message:[NSString stringWithFormat:format,
                                     anchor ? anchor : @""]];
        }

        case YAML_SEQUENCE_START_EVENT:
            return [self openFrameMapping:NO
                anchor:MPCStringFromYAML(event->data.sequence_start.anchor)
                  mark:mark];

        case YAML_MAPPING_START_EVENT:
            return [self openFrameMapping:YES
                anchor:MPCStringFromYAML(event->data.mapping_start.anchor)
                  mark:mark];

        case YAML_SEQUENCE_END_EVENT:
        case YAML_MAPPING_END_EVENT:
            [self closeFrame];
            return YES;

        default:
            return YES;
    }
}

@end


@implementation MPYAMLDataReader

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;
    _maximumDepth = kMPYAMLDefaultMaximumDepth;
    return self;
}

- (NSError *)errorFromParser:(yaml_parser_t *)parser
{
    NSString *problem = parser->problem ?
        [NSString stringWithUTF8String:parser->problem] : nil;
    if (!problem.length)
        problem = NSLocalizedString(@"The YAML could not be read.",
                                    @"YAML error: no detail from the parser");
    NSString *message = problem;
    if (parser->context)
    {
        NSString *context = [NSString stringWithUTF8String:parser->context];
        if (context.length)
            message = [NSString stringWithFormat:@"%@ %@", problem, context];
    }
    // LibYAML's messages are lower-case sentence fragments.
    message = [[[message substringToIndex:1] uppercaseString]
        stringByAppendingFormat:@"%@.", [message substringFromIndex:1]];
    return MPDataReaderError(MPDataReaderErrorSyntax, message,
                             parser->problem_mark.line + 1,
                             parser->problem_mark.column + 1);
}

- (NSArray<MPDataNode *> *)documentsFromString:(NSString *)text
                                         error:(NSError **)error
{
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    yaml_parser_t parser;
    if (!yaml_parser_initialize(&parser))
    {
        if (error)
            *error = MPDataReaderError(
                MPDataReaderErrorSyntax,
                NSLocalizedString(@"The YAML reader could not start.",
                                  @"YAML error: parser initialisation"),
                0, 0);
        return nil;
    }
    yaml_parser_set_input_string(&parser, data.bytes, data.length);

    MPYAMLStreamBuild *build = [[MPYAMLStreamBuild alloc] init];
    build.maximumDepth = self.maximumDepth;
    NSError *failure = nil;
    BOOL done = NO;
    while (!done)
    {
        yaml_event_t event;
        if (!yaml_parser_parse(&parser, &event))
        {
            failure = [self errorFromParser:&parser];
            break;
        }
        done = (event.type == YAML_STREAM_END_EVENT);
        BOOL ok = [build handleEvent:&event];
        yaml_event_delete(&event);
        if (!ok)
        {
            failure = build.error;
            break;
        }
    }
    yaml_parser_delete(&parser);

    if (failure)
    {
        if (error)
            *error = failure;
        return nil;
    }
    return [build.documents copy];
}

@end
