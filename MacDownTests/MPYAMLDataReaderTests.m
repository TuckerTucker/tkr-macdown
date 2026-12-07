//
//  MPYAMLDataReaderTests.m
//  MacDownTests
//
//  MPYAMLDataReader: YAML streams into ordered data trees, typed by the
//  YAML 1.2 core schema, with aliases and errors handled without recursion.
//

#import <XCTest/XCTest.h>
#import "MPDataNode.h"
#import "MPYAMLDataReader.h"


@interface MPYAMLDataReaderTests : XCTestCase
@property (nonatomic, strong) MPYAMLDataReader *reader;
@end


@implementation MPYAMLDataReaderTests

- (void)setUp
{
    [super setUp];
    self.reader = [[MPYAMLDataReader alloc] init];
}

- (NSArray<MPDataNode *> *)documentsOf:(NSString *)text
{
    NSError *error = nil;
    NSArray *documents = [self.reader documentsFromString:text error:&error];
    XCTAssertNotNil(documents, @"%@ should parse: %@", text, error);
    return documents;
}

- (MPDataNode *)rootOf:(NSString *)text
{
    NSArray *documents = [self documentsOf:text];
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

- (MPDataNode *)valueForKey:(NSString *)key in:(MPDataNode *)mapping
{
    for (MPDataEntry *entry in mapping.entries)
    {
        if ([entry.key.text isEqualToString:key])
            return entry.value;
    }
    XCTFail(@"no key %@", key);
    return nil;
}

#pragma mark - Structure

- (void)testKeysKeepSourceOrder
{
    MPDataNode *root = [self rootOf:@"zeta: 1\nalpha: 2\nmid: 3\n"];
    XCTAssertEqualObjects([root.entries valueForKeyPath:@"key.text"],
                          (@[@"zeta", @"alpha", @"mid"]));
}

- (void)testCoreSchemaTypesPlainScalars
{
    MPDataNode *root = [self rootOf:
        @"int: 12\nquoted: \"12\"\nbool: true\nnull: ~\nempty:\n"
        @"yes11: yes\nhex: 0x1F\ninf: -.inf\nfloat: 1.5e3\nword: hello\n"
        @"block: |\n  12\n"];
    NSDictionary *expected = @{
        @"int": @(MPDataNodeTypeNumber),
        @"quoted": @(MPDataNodeTypeString),
        @"bool": @(MPDataNodeTypeBoolean),
        @"null": @(MPDataNodeTypeNull),
        @"empty": @(MPDataNodeTypeNull),
        @"yes11": @(MPDataNodeTypeString),
        @"hex": @(MPDataNodeTypeNumber),
        @"inf": @(MPDataNodeTypeNumber),
        @"float": @(MPDataNodeTypeNumber),
        @"word": @(MPDataNodeTypeString),
        @"block": @(MPDataNodeTypeString),
    };
    for (NSString *key in expected)
    {
        XCTAssertEqual([self valueForKey:key in:root].type,
                       [expected[key] integerValue], @"%@", key);
    }
}

- (void)testExplicitTagsWin
{
    MPDataNode *root = [self rootOf:@"a: !!str 12\nb: !!int \"7\"\n"];
    XCTAssertEqual([self valueForKey:@"a" in:root].type,
                   MPDataNodeTypeString);
    XCTAssertEqual([self valueForKey:@"b" in:root].type,
                   MPDataNodeTypeNumber);
}

- (void)testStreamYieldsEveryDocument
{
    NSArray *documents = [self documentsOf:@"a: 1\n---\nb: 2\n---\n- 3\n"];
    XCTAssertEqual(documents.count, 3u);
    XCTAssertEqual(((MPDataNode *)documents[2]).type, MPDataNodeTypeSequence);
}

- (void)testCommentsOnlyStreamHasNoDocuments
{
    XCTAssertEqual([self documentsOf:@"# nothing here\n"].count, 0u);
    XCTAssertEqual([self documentsOf:@""].count, 0u);
}

- (void)testAliasSharesTheAnchoredNode
{
    MPDataNode *root =
        [self rootOf:@"base: &b {x: 1}\nother: *b\n"];
    XCTAssertEqual([self valueForKey:@"base" in:root],
                   [self valueForKey:@"other" in:root],
                   @"an alias must not copy its target");
}

- (void)testRecursiveAliasIsUnrepresentableNotInfinite
{
    MPDataNode *root = [self rootOf:@"&a [1, *a]\n"];
    XCTAssertEqual(root.items.count, 2u);
    XCTAssertEqual(root.items[1].type, MPDataNodeTypeUnrepresentable);
}

- (void)testNodesRecordTheirLine
{
    MPDataNode *root = [self rootOf:@"a: 1\nb:\n  - x\n  - y\n"];
    MPDataNode *list = [self valueForKey:@"b" in:root];
    XCTAssertEqual([self valueForKey:@"a" in:root].line, 1u);
    XCTAssertEqual(list.items[1].line, 4u);
}

#pragma mark - Errors

- (void)testSyntaxErrorCarriesItsPosition
{
    NSError *error = [self errorFor:@"a: 1\nb: c: d\n"];
    XCTAssertEqual(error.code, MPDataReaderErrorSyntax);
    XCTAssertEqual([error.userInfo[MPDataReaderLineKey] integerValue], 2);
    XCTAssertGreaterThan(
        [error.userInfo[MPDataReaderColumnKey] integerValue], 0);
}

- (void)testUndefinedAliasIsRefused
{
    NSError *error = [self errorFor:@"a: *nowhere\n"];
    XCTAssertTrue([error.localizedDescription containsString:@"nowhere"],
                  @"%@", error.localizedDescription);
}

- (void)testErrorInALaterDocumentRefusesTheStream
{
    [self errorFor:@"a: 1\n---\nb: [\n"];
}

- (void)testNestingPastTheLimitIsRefused
{
    self.reader.maximumDepth = 3;
    XCTAssertNotNil([self.reader documentsFromString:@"[[[1]]]" error:NULL]);
    NSError *error = [self errorFor:@"[[[[1]]]]"];
    XCTAssertEqual(error.code, MPDataReaderErrorTooDeep);
}

// LibYAML 0.1.4's document loader recurses per level with no limit; reading
// from events must reach the depth check instead of overflowing the stack.
- (void)testDeepNestingDoesNotExhaustTheStack
{
    NSString *deep = [@"" stringByPaddingToLength:200000 withString:@"["
                                  startingAtIndex:0];
    NSError *error = [self errorFor:deep];
    XCTAssertEqual(error.code, MPDataReaderErrorTooDeep);
}

@end
