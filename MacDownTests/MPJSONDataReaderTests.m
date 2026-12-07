//
//  MPJSONDataReaderTests.m
//  MacDownTests
//
//  MPJSONDataReader: strict RFC 8259 reading into ordered data trees, with
//  1-based error positions the preview can point at.
//

#import <XCTest/XCTest.h>
#import "MPDataNode.h"
#import "MPJSONDataReader.h"


@interface MPJSONDataReaderTests : XCTestCase
@property (nonatomic, strong) MPJSONDataReader *reader;
@end


@implementation MPJSONDataReaderTests

- (void)setUp
{
    [super setUp];
    self.reader = [[MPJSONDataReader alloc] init];
}

- (MPDataNode *)rootOf:(NSString *)text
{
    NSError *error = nil;
    NSArray *documents = [self.reader documentsFromString:text error:&error];
    XCTAssertNotNil(documents, @"%@ should parse: %@", text, error);
    XCTAssertEqual(documents.count, 1u);
    return documents.firstObject;
}

- (NSError *)errorFor:(NSString *)text
{
    NSError *error = nil;
    NSArray *documents = [self.reader documentsFromString:text error:&error];
    XCTAssertNil(documents, @"%@ must be refused", text);
    XCTAssertEqualObjects(error.domain, MPDataReaderErrorDomain);
    XCTAssertGreaterThan(error.localizedDescription.length, 0);
    return error;
}

- (NSUInteger)lineOf:(NSError *)error
{
    return [error.userInfo[MPDataReaderLineKey] unsignedIntegerValue];
}

- (NSUInteger)columnOf:(NSError *)error
{
    return [error.userInfo[MPDataReaderColumnKey] unsignedIntegerValue];
}

#pragma mark - Structure

// NSJSONSerialization returns an NSDictionary and would lose both of these.
- (void)testKeysKeepSourceOrder
{
    MPDataNode *root = [self rootOf:@"{\"zeta\": 1, \"alpha\": 2, \"mid\": 3}"];
    XCTAssertEqual(root.type, MPDataNodeTypeMapping);
    NSArray *keys = [root.entries valueForKeyPath:@"key.text"];
    XCTAssertEqualObjects(keys, (@[@"zeta", @"alpha", @"mid"]));
}

- (void)testDuplicateKeysAreKept
{
    MPDataNode *root = [self rootOf:@"{\"a\": 1, \"a\": 2}"];
    XCTAssertEqual(root.entries.count, 2u);
    XCTAssertEqualObjects(root.entries[1].value.text, @"2");
}

- (void)testScalarTypes
{
    MPDataNode *root =
        [self rootOf:@"[\"s\", -1.50e+3, true, false, null, 0]"];
    NSArray *types = [root.items valueForKey:@"type"];
    XCTAssertEqualObjects(types, (@[@(MPDataNodeTypeString),
                                    @(MPDataNodeTypeNumber),
                                    @(MPDataNodeTypeBoolean),
                                    @(MPDataNodeTypeBoolean),
                                    @(MPDataNodeTypeNull),
                                    @(MPDataNodeTypeNumber)]));
    XCTAssertEqualObjects(root.items[1].text, @"-1.50e+3",
                          @"numbers keep the spelling the file uses");
}

- (void)testEscapesAreDecoded
{
    MPDataNode *root = [self rootOf:
        @"\"q\\\" b\\\\ s\\/ n\\n t\\t \\u00e9 \\ud83d\\ude00\""];
    XCTAssertEqualObjects(root.text, @"q\" b\\ s/ n\n t\t é 😀");
}

- (void)testScalarRootIsAllowed
{
    XCTAssertEqual([self rootOf:@"  42  "].type, MPDataNodeTypeNumber);
}

- (void)testByteOrderMarkIsSkipped
{
    XCTAssertEqual([self rootOf:@"\uFEFF{}"].type, MPDataNodeTypeMapping);
}

- (void)testNodesRecordTheirLine
{
    MPDataNode *root = [self rootOf:@"{\n  \"a\": 1,\n  \"b\": [\n    true\n  ]\n}"];
    XCTAssertEqual(root.line, 1u);
    XCTAssertEqual(root.entries[0].value.line, 2u);
    XCTAssertEqual(root.entries[1].value.line, 3u);
    XCTAssertEqual(root.entries[1].value.items[0].line, 4u);
}

#pragma mark - Errors

- (void)testMissingCommaPointsAtTheNextKey
{
    NSError *error = [self errorFor:@"{\n  \"a\": 1\n  \"b\": 2\n}"];
    XCTAssertEqual(error.code, MPDataReaderErrorSyntax);
    XCTAssertEqual([self lineOf:error], 3u);
    XCTAssertEqual([self columnOf:error], 3u);
}

- (void)testTrailingCommaIsRefused
{
    NSError *error = [self errorFor:@"{\"a\": 1,}"];
    XCTAssertEqual([self lineOf:error], 1u);
    XCTAssertEqual([self columnOf:error], 9u);
}

- (void)testInvalidInputsAreRefused
{
    for (NSString *text in @[@"", @"   ", @"{", @"[1 2]", @"01", @"1.",
                             @"-", @"1e", @"\"unterminated",
                             @"\"raw\nnewline\"", @"\"\\x\"", @"\"\\u12\"",
                             @"tru", @"nul", @"{a: 1}", @"{\"a\" 1}",
                             @"[1] [2]", @"'single'", @"NaN"])
    {
        [self errorFor:text];
    }
}

- (void)testNestingPastTheLimitIsRefused
{
    self.reader.maximumDepth = 3;
    XCTAssertNotNil([self.reader documentsFromString:@"[[[1]]]" error:NULL]);
    NSError *error = [self errorFor:@"[[[[1]]]]"];
    XCTAssertEqual(error.code, MPDataReaderErrorTooDeep);
}

- (void)testDeepNestingDoesNotExhaustTheStack
{
    NSString *deep = [@"" stringByPaddingToLength:200000 withString:@"["
                                  startingAtIndex:0];
    NSError *error = [self errorFor:deep];
    XCTAssertEqual(error.code, MPDataReaderErrorTooDeep);
}

@end
