//
//  MPJSONDataReader.h
//  MacDown
//
//  A strict RFC 8259 reader. Foundation's NSJSONSerialization is not used
//  because it returns NSDictionary, which loses the order keys are written in
//  and folds duplicate keys; a viewer has to show the file as written.
//

#import <Foundation/Foundation.h>
#import "MPDataNode.h"

NS_ASSUME_NONNULL_BEGIN

@interface MPJSONDataReader : NSObject <MPDataReader>

/// Containers nested deeper than this are refused with
/// MPDataReaderErrorTooDeep, so a hostile file cannot exhaust the stack.
@property (nonatomic) NSUInteger maximumDepth;

- (instancetype)init;   // maximumDepth = 512

@end

NS_ASSUME_NONNULL_END
