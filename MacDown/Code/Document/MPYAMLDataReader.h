//
//  MPYAMLDataReader.h
//  MacDown
//
//  Reads a YAML stream from LibYAML's event parser, building the tree with an
//  explicit stack. Neither YAMLSerialization (used for front matter) nor
//  LibYAML's document loader is used:
//  - YAMLSerialization reports every failure as "Parse error" with no
//    position, turns every scalar into a string, and throws on a stream with
//    no documents.
//  - The bundled LibYAML (0.1.4) loader recurses once per nesting level with
//    no limit, so a deeply nested file overflows the stack before any depth
//    check can run. Its event parser keeps an explicit state stack and does
//    not recurse.
//
//  Declared narrowings:
//  - Untagged plain scalars are typed by the YAML 1.2 core schema (null,
//    booleans, integers, floats); quoted and block scalars are strings.
//    YAML 1.1 words such as yes/no/on/off are strings, as in 1.2.
//  - A merge key (<<) is shown as the key it is written as, not merged.
//  - An alias of a node that contains it is shown as an unrepresentable
//    value instead of recursing.
//

#import <Foundation/Foundation.h>
#import "MPDataNode.h"

NS_ASSUME_NONNULL_BEGIN

@interface MPYAMLDataReader : NSObject <MPDataReader>

/// Containers nested deeper than this are refused with
/// MPDataReaderErrorTooDeep.
@property (nonatomic) NSUInteger maximumDepth;

- (instancetype)init;   // maximumDepth = 512

@end

NS_ASSUME_NONNULL_END
