//
//  MPDataNode.m
//  MacDown
//

#import "MPDataNode.h"

NSErrorDomain const MPDataReaderErrorDomain = @"MPDataReaderErrorDomain";
NSString * const MPDataReaderLineKey = @"MPDataReaderLine";
NSString * const MPDataReaderColumnKey = @"MPDataReaderColumn";


NSError *MPDataReaderError(
    MPDataReaderErrorCode code, NSString *message,
    NSUInteger line, NSUInteger column)
{
    NSDictionary *info = @{
        NSLocalizedDescriptionKey: message,
        MPDataReaderLineKey: @(line),
        MPDataReaderColumnKey: @(column),
    };
    return [NSError errorWithDomain:MPDataReaderErrorDomain code:code
                           userInfo:info];
}


@interface MPDataNode ()
@property (readwrite) MPDataNodeType type;
@property (readwrite, copy) NSString *text;
@property (readwrite, copy) NSArray<MPDataNode *> *items;
@property (readwrite, copy) NSArray<MPDataEntry *> *entries;
@property (readwrite) NSUInteger line;
@end


@implementation MPDataNode

- (instancetype)initWithType:(MPDataNodeType)type line:(NSUInteger)line
{
    self = [super init];
    if (!self)
        return nil;
    _type = type;
    _line = line;
    _text = @"";
    _items = @[];
    _entries = @[];
    return self;
}

+ (instancetype)scalarWithType:(MPDataNodeType)type text:(NSString *)text
                          line:(NSUInteger)line
{
    NSParameterAssert(type != MPDataNodeTypeMapping
                      && type != MPDataNodeTypeSequence);
    MPDataNode *node = [[self alloc] initWithType:type line:line];
    node.text = text;
    return node;
}

+ (instancetype)sequenceWithItems:(NSArray<MPDataNode *> *)items
                             line:(NSUInteger)line
{
    MPDataNode *node = [[self alloc] initWithType:MPDataNodeTypeSequence
                                             line:line];
    node.items = items;
    return node;
}

+ (instancetype)mappingWithEntries:(NSArray<MPDataEntry *> *)entries
                              line:(NSUInteger)line
{
    MPDataNode *node = [[self alloc] initWithType:MPDataNodeTypeMapping
                                             line:line];
    node.entries = entries;
    return node;
}

- (BOOL)isContainer
{
    return self.type == MPDataNodeTypeMapping
        || self.type == MPDataNodeTypeSequence;
}

- (NSString *)description
{
    switch (self.type)
    {
        case MPDataNodeTypeMapping:
            return [NSString stringWithFormat:@"<mapping %lu entries>",
                    (unsigned long)self.entries.count];
        case MPDataNodeTypeSequence:
            return [NSString stringWithFormat:@"<sequence %lu items>",
                    (unsigned long)self.items.count];
        default:
            return [NSString stringWithFormat:@"<scalar %ld %@>",
                    (long)self.type, self.text];
    }
}

@end


@implementation MPDataEntry

- (instancetype)initWithKey:(MPDataNode *)key value:(MPDataNode *)value
{
    self = [super init];
    if (!self)
        return nil;
    _key = key;
    _value = value;
    return self;
}

+ (instancetype)entryWithKey:(MPDataNode *)key value:(MPDataNode *)value
{
    return [[self alloc] initWithKey:key value:value];
}

@end
