//
//  MPDataNode.h
//  MacDown
//
//  The format-neutral tree a structured data file (JSON, YAML) is read into
//  before the preview renders it. Readers produce it; MPDataTreeHTML consumes
//  it. Keeping the two apart means a new format is one new reader, and the
//  preview never learns which syntax a value came from.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MPDataNodeType)
{
    MPDataNodeTypeMapping,
    MPDataNodeTypeSequence,
    MPDataNodeTypeString,
    MPDataNodeTypeNumber,
    MPDataNodeTypeBoolean,
    MPDataNodeTypeNull,
    // A value the reader could not represent as a tree: a YAML alias that
    // refers to a node containing itself, or nesting past the depth bound.
    // Its text says which.
    MPDataNodeTypeUnrepresentable,
};

@class MPDataEntry;


@interface MPDataNode : NSObject

@property (readonly) MPDataNodeType type;

/// For scalars: the value as the file spells it (strings are decoded, so
/// escapes are resolved; numbers and booleans keep their source spelling).
/// Empty for containers.
@property (readonly, copy) NSString *text;

/// Children of a sequence, in source order. Empty for any other type.
@property (readonly, copy) NSArray<MPDataNode *> *items;

/// Children of a mapping, in source order, duplicates kept. Empty for any
/// other type.
@property (readonly, copy) NSArray<MPDataEntry *> *entries;

/// 1-based line the value starts on in the source; 0 when unknown.
@property (readonly) NSUInteger line;

@property (readonly) BOOL isContainer;

+ (instancetype)scalarWithType:(MPDataNodeType)type text:(NSString *)text
                          line:(NSUInteger)line;
+ (instancetype)sequenceWithItems:(NSArray<MPDataNode *> *)items
                             line:(NSUInteger)line;
+ (instancetype)mappingWithEntries:(NSArray<MPDataEntry *> *)entries
                              line:(NSUInteger)line;

- (instancetype)init NS_UNAVAILABLE;

@end


@interface MPDataEntry : NSObject

@property (readonly) MPDataNode *key;
@property (readonly) MPDataNode *value;

+ (instancetype)entryWithKey:(MPDataNode *)key value:(MPDataNode *)value;

- (instancetype)init NS_UNAVAILABLE;

@end


extern NSErrorDomain const MPDataReaderErrorDomain;

/// NSNumber, 1-based. Present on every MPDataReaderErrorDomain error that
/// points at a place in the source.
extern NSString * const MPDataReaderLineKey;
extern NSString * const MPDataReaderColumnKey;

typedef NS_ENUM(NSInteger, MPDataReaderErrorCode)
{
    MPDataReaderErrorSyntax = 1,
    MPDataReaderErrorTooDeep,
};


/// Reads one format into data trees.
@protocol MPDataReader <NSObject>

/// Every document in @c text, in order. JSON holds exactly one; a YAML stream
/// may hold several or none. Returns nil and sets @c error when the text is
/// not well formed.
- (nullable NSArray<MPDataNode *> *)documentsFromString:(NSString *)text
                                                  error:(NSError **)error;

@end


/// Builds an MPDataReaderErrorDomain error carrying a 1-based position.
FOUNDATION_EXPORT NSError *MPDataReaderError(
    MPDataReaderErrorCode code, NSString *message,
    NSUInteger line, NSUInteger column);

NS_ASSUME_NONNULL_END
