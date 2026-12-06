//
//  MPDataTreeHTMLTests.m
//  MacDownTests
//
//  MPDataTreeHTML: the structured view's HTML — escaped, in source order,
//  tables for flat records, bounded output, and errors that point at the
//  offending column.
//

#import <XCTest/XCTest.h>
#import "MPDataNode.h"
#import "MPDataTreeHTML.h"
#import "MPJSONDataReader.h"


@interface MPDataTreeHTMLTests : XCTestCase
@property (nonatomic, strong) MPDataTreeHTML *tree;
@end


@implementation MPDataTreeHTMLTests

- (void)setUp
{
    [super setUp];
    self.tree = [[MPDataTreeHTML alloc] init];
}

- (NSString *)HTMLForJSON:(NSString *)json
{
    NSError *error = nil;
    NSArray *documents = [[[MPJSONDataReader alloc] init]
        documentsFromString:json error:&error];
    XCTAssertNotNil(documents, @"%@", error);
    return [self.tree HTMLForDocuments:documents];
}

- (NSUInteger)occurrencesOf:(NSString *)needle in:(NSString *)haystack
{
    return [haystack componentsSeparatedByString:needle].count - 1;
}

- (void)testKeysAndValuesAreEscaped
{
    NSString *html =
        [self HTMLForJSON:@"{\"<script>\": \"</span><img src=x>\"}"];
    XCTAssertFalse([html containsString:@"<script>"]);
    XCTAssertFalse([html containsString:@"<img"]);
    XCTAssertTrue([html containsString:@"&lt;script&gt;"]);
    XCTAssertTrue([html containsString:@"&lt;/span&gt;&lt;img src=x&gt;"]);
}

- (void)testEntriesAppearInSourceOrder
{
    NSString *html = [self HTMLForJSON:@"{\"zeta\": 1, \"alpha\": 2}"];
    NSRange zeta = [html rangeOfString:@">zeta<"];
    NSRange alpha = [html rangeOfString:@">alpha<"];
    XCTAssertNotEqual(zeta.location, NSNotFound);
    XCTAssertLessThan(zeta.location, alpha.location);
}

- (void)testValuesCarryTheirTypeClass
{
    NSString *html =
        [self HTMLForJSON:@"{\"s\": \"x\", \"n\": 1, \"b\": true, \"z\": null}"];
    for (NSString *cls in @[@"mp-data-string", @"mp-data-number",
                            @"mp-data-boolean", @"mp-data-null"])
        XCTAssertTrue([html containsString:cls], @"%@", cls);
}

- (void)testContainersFoldWithDetails
{
    NSString *html = [self HTMLForJSON:@"{\"inner\": {\"a\": 1}}"];
    XCTAssertTrue([html containsString:@"<details open><summary>"]);
    XCTAssertTrue([html containsString:@"1 key"]);
}

- (void)testFlatRecordsBecomeATable
{
    NSString *html = [self HTMLForJSON:
        @"[{\"name\": \"a\", \"size\": 1}, {\"name\": \"b\", \"tag\": \"t\"}]"];
    XCTAssertTrue([html containsString:@"<table class=\"mp-data-table\">"]);
    XCTAssertTrue([html containsString:@"<th scope=\"col\">name</th>"
                                       @"<th scope=\"col\">size</th>"
                                       @"<th scope=\"col\">tag</th>"],
                  @"columns in first-seen order: %@", html);
    XCTAssertEqual([self occurrencesOf:@"mp-data-missing" in:html], 2u);
}

- (void)testNestedRecordsStayATree
{
    NSString *html =
        [self HTMLForJSON:@"[{\"a\": {\"b\": 1}}, {\"a\": {\"b\": 2}}]"];
    XCTAssertFalse([html containsString:@"<table"]);
    XCTAssertTrue([html containsString:@"mp-data-children"]);
}

- (void)testOutputStopsAtTheValueBudget
{
    self.tree.maximumRenderedValues = 3;
    NSString *html = [self HTMLForJSON:@"[1,2,3,4,5,6,7,8,9,10]"];
    XCTAssertEqual([self occurrencesOf:@"<li class=\"mp-data-entry\"" in:html],
                   3u);
    XCTAssertTrue([html containsString:@"mp-data-truncated"]);
}

// An alias bomb: ten levels, each a list of ten references to the level
// below. 10^10 values if drawn in full; the budget must bound it.
- (void)testSharedNodesAreBoundedByTheBudget
{
    self.tree.maximumRenderedValues = 1000;
    MPDataNode *level = [MPDataNode scalarWithType:MPDataNodeTypeString
                                              text:@"lol" line:1];
    for (NSUInteger i = 0; i < 10; i++)
    {
        NSMutableArray *items = [NSMutableArray array];
        for (NSUInteger j = 0; j < 10; j++)
            [items addObject:level];
        level = [MPDataNode sequenceWithItems:items line:1];
    }
    NSString *html = [self.tree HTMLForDocuments:@[level]];
    XCTAssertLessThan(html.length, 400000u);
    XCTAssertTrue([html containsString:@"mp-data-truncated"]);
}

- (void)testStreamDocumentsAreTitled
{
    MPDataNode *a = [MPDataNode scalarWithType:MPDataNodeTypeNumber text:@"1"
                                          line:1];
    MPDataNode *b = [MPDataNode scalarWithType:MPDataNodeTypeNumber text:@"2"
                                          line:3];
    NSString *html = [self.tree HTMLForDocuments:@[a, b]];
    XCTAssertTrue([html containsString:@"Document 1"]);
    XCTAssertTrue([html containsString:@"Document 2"]);
}

- (void)testNoDocumentsIsTheEmptyState
{
    XCTAssertTrue([[self.tree HTMLForDocuments:@[]]
                   containsString:@"mp-data-empty-state"]);
}

- (void)testErrorQuotesTheLineAndMarksTheColumn
{
    NSError *error = MPDataReaderError(MPDataReaderErrorSyntax,
                                       @"Expected “,” or “}”.", 2, 5);
    NSString *html = [self.tree HTMLForError:error
                                  sourceText:@"{\n  \"a<\" 1\n}"];
    XCTAssertTrue([html containsString:@"Line 2, column 5"]);
    XCTAssertTrue([html containsString:@"2 |   &quot;a&lt;&quot; 1"],
                  @"the source line, escaped: %@", html);
    // "2 | " is four characters, then four to reach column 5.
    XCTAssertTrue([html containsString:@"\n        ^</code>"], @"%@", html);
}

- (void)testErrorWithoutPositionShowsTheMessageOnly
{
    NSError *error = [NSError errorWithDomain:@"Other" code:1 userInfo:@{
        NSLocalizedDescriptionKey: @"Something <bad>"}];
    NSString *html = [self.tree HTMLForError:error sourceText:@"x"];
    XCTAssertTrue([html containsString:@"Something &lt;bad&gt;"]);
    XCTAssertFalse([html containsString:@"mp-data-error-excerpt"]);
}

@end
