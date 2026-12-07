//
//  MPDocumentKindTests.m
//  MacDownTests
//
//  MPDocumentKind end to end: the registry picks a kind from a file type,
//  MPDocument takes it from -readFromData:ofType:error:, the renderer draws a
//  data kind's preview without any of the Markdown pipeline, and the app
//  declares JSON and YAML as types it edits.
//

#import <XCTest/XCTest.h>
#import "MPDocument.h"
#import "MPDocumentKind.h"
#import "MPDataTreeHTML.h"
#import "MPJSONDataReader.h"
#import "MPOpenRequest.h"
#import "MPPreferences.h"
#import "MPRenderer.h"
#import "MPRendererStubs.h"

// The editing actions are IBActions MPDocument does not declare in a header.
#pragma clang diagnostic ignored "-Wundeclared-selector"


@interface MPRenderer (DocumentKindTesting)
- (void)parseMarkdown:(NSString *)markdown;
@end

@interface MPDocument (DocumentKindTesting)
@property (copy) NSString *loadedString;
@end


@interface MPDocumentKindTests : XCTestCase
@end


@implementation MPDocumentKindTests

- (MPDataDocumentKind *)JSONKind
{
    return [[MPDataDocumentKind alloc]
        initWithTypeIdentifier:@"public.json"
                        reader:[[MPJSONDataReader alloc] init]
                      treeHTML:[[MPDataTreeHTML alloc] init]
                stylesheetURLs:@[]];
}

#pragma mark - Registry

- (void)testDefaultRegistryMapsDataTypes
{
    MPDocumentKindRegistry *registry = [MPDocumentKindRegistry defaultRegistry];
    id<MPDocumentKind> json =
        [registry kindForTypeIdentifier:@"public.json"];
    id<MPDocumentKind> yaml =
        [registry kindForTypeIdentifier:@"public.yaml"];
    XCTAssertFalse(json.isMarkdown);
    XCTAssertFalse(yaml.isMarkdown);
    XCTAssertNotNil(json.previewBody);
    XCTAssertEqualObjects(json.typeIdentifier, @"public.json");
    XCTAssertEqualObjects(yaml.typeIdentifier, @"public.yaml");
    XCTAssertTrue([json.previewBody.stylesheetURLs.firstObject.lastPathComponent
                   isEqualToString:@"data-view.css"],
                  @"the data view stylesheet must be bundled");
}

- (void)testEverythingElseIsMarkdown
{
    MPDocumentKindRegistry *registry = [MPDocumentKindRegistry defaultRegistry];
    for (NSString *type in @[@"net.daringfireball.markdown",
                             @"public.plain-text", @"public.data",
                             @"no.such.type"])
    {
        id<MPDocumentKind> kind = [registry kindForTypeIdentifier:type];
        XCTAssertTrue(kind.isMarkdown, @"%@", type);
        XCTAssertNil(kind.previewBody, @"%@", type);
        XCTAssertNil(kind.previewPage, @"%@", type);
    }
    XCTAssertTrue([registry kindForTypeIdentifier:nil].isMarkdown);
}

- (void)testHTMLIsAPageThatRunsItsScripts
{
    MPDocumentKindRegistry *registry = [MPDocumentKindRegistry defaultRegistry];
    id<MPDocumentKind> html = [registry kindForTypeIdentifier:@"public.html"];
    XCTAssertEqualObjects(html.typeIdentifier, @"public.html");
    XCTAssertFalse(html.isMarkdown);
    XCTAssertNil(html.previewBody, @"a page is not drawn inside MacDown's");
    XCTAssertNotNil(html.previewPage);
    XCTAssertTrue(html.previewPage.runsScripts);
    XCTAssertEqualObjects([html.previewPage pageHTMLForText:@"<p>as is</p>"],
                          @"<p>as is</p>");

    XCTAssertNil([registry kindForTypeIdentifier:@"public.json"].previewPage,
                 @"data is drawn inside MacDown's page");
    XCTAssertEqualObjects([registry typeIdentifiersRunningScripts],
                          @[@"public.html"]);
    XCTAssertTrue([registry kindForTypeIdentifier:@"public.xhtml"].isMarkdown,
                  @"XHTML is not HTML (public.xhtml does not conform)");
}

// The stale-tree memory is per document; two JSON documents must not share it.
- (void)testEachDocumentGetsItsOwnKind
{
    MPDocumentKindRegistry *registry = [MPDocumentKindRegistry defaultRegistry];
    XCTAssertNotEqual([registry kindForTypeIdentifier:@"public.json"],
                      [registry kindForTypeIdentifier:@"public.json"]);
}

- (void)testRegistryMatchesByConformance
{
    MPDocumentKindRegistry *registry = [[MPDocumentKindRegistry alloc] init];
    MPDataDocumentKind *kind = [self JSONKind];
    [registry registerTypeIdentifier:@"public.text"
                             factory:^id<MPDocumentKind>{ return kind; }];
    XCTAssertEqual([registry kindForTypeIdentifier:@"public.json"], kind,
                   @"public.json conforms to public.text");
    XCTAssertTrue([registry kindForTypeIdentifier:@"public.data"].isMarkdown);
}

#pragma mark - Data kind preview body

- (void)testParseErrorKeepsTheLastValidTreeUnderIt
{
    MPDataDocumentKind *kind = [self JSONKind];
    NSString *valid = [kind bodyHTMLForText:@"{\"kept\": 1}"];
    XCTAssertTrue([valid containsString:@">kept<"]);
    XCTAssertFalse([valid containsString:@"mp-data-error"]);

    NSString *broken = [kind bodyHTMLForText:@"{\"kept\": 1,"];
    XCTAssertTrue([broken containsString:@"mp-data-error"]);
    XCTAssertTrue([broken containsString:@"mp-data-stale"]);
    XCTAssertTrue([broken containsString:@">kept<"],
                  @"the last valid tree stays visible below the error");
}

- (void)testEmptyTextShowsTheEmptyStateAndForgetsTheTree
{
    MPDataDocumentKind *kind = [self JSONKind];
    [kind bodyHTMLForText:@"{\"old\": 1}"];
    XCTAssertTrue([[kind bodyHTMLForText:@" \n "]
                   containsString:@"mp-data-empty-state"]);
    NSString *broken = [kind bodyHTMLForText:@"{"];
    XCTAssertTrue([broken containsString:@"mp-data-error"]);
    XCTAssertFalse([broken containsString:@">old<"]);
}

- (void)testErrorWithoutAPriorTreeShowsOnlyTheError
{
    NSString *html = [[self JSONKind] bodyHTMLForText:@"[1,"];
    XCTAssertTrue([html containsString:@"mp-data-error"]);
    XCTAssertFalse([html containsString:@"mp-data-stale"]);
}

#pragma mark - Renderer

- (void)pinDefaultHTMLTemplate
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *key = @"htmlTemplateName";
    id previous = [defaults objectForKey:key];
    [self addTeardownBlock:^{
        if (previous)
            [defaults setObject:previous forKey:key];
        else
            [defaults removeObjectForKey:key];
    }];
    [defaults setObject:@"Default" forKey:key];
}

- (MPRenderer *)rendererForKind:(id<MPDocumentKind>)kind
                     dataSource:(MPTestRendererDataSource *)dataSource
                       delegate:(MPTestRendererDelegate *)delegate
{
    dataSource.documentKind = kind;
    // Every Markdown asset switched on: none of it may reach a data preview.
    delegate.hasSyntaxHighlighting = YES;
    delegate.hasMermaid = YES;
    delegate.hasGraphviz = YES;
    delegate.hasMathJax = YES;
    delegate.detectsFrontMatter = YES;
    delegate.rendersTOC = YES;
    MPRenderer *renderer = [[MPRenderer alloc] init];
    renderer.dataSource = dataSource;
    renderer.delegate = delegate;
    return renderer;
}

- (void)testDataKindBypassesMarkdown
{
    MPTestRendererDataSource *dataSource =
        [[MPTestRendererDataSource alloc] init];
    MPTestRendererDelegate *delegate = [[MPTestRendererDelegate alloc] init];
    MPRenderer *renderer = [self rendererForKind:
        [[MPDocumentKindRegistry defaultRegistry]
            kindForTypeIdentifier:@"public.yaml"]
                                      dataSource:dataSource delegate:delegate];

    [renderer parseMarkdown:@"# a comment, not a heading\ntitle: \"**x**\"\n"];
    NSString *body = renderer.currentHtml;
    XCTAssertTrue([body containsString:@"class=\"mp-data\""], @"%@", body);
    XCTAssertFalse([body containsString:@"<h1"]);
    XCTAssertFalse([body containsString:@"<strong>"]);
    XCTAssertTrue([body containsString:@"**x**"]);
}

- (void)testDataPreviewLoadsOnlyTheDataStylesheet
{
    [self pinDefaultHTMLTemplate];
    MPTestRendererDataSource *dataSource =
        [[MPTestRendererDataSource alloc] init];
    MPTestRendererDelegate *delegate = [[MPTestRendererDelegate alloc] init];
    MPRenderer *renderer = [self rendererForKind:
        [[MPDocumentKindRegistry defaultRegistry]
            kindForTypeIdentifier:@"public.json"]
                                      dataSource:dataSource delegate:delegate];
    [renderer parseMarkdown:@"{\"a\": 1}"];
    [renderer render];

    NSString *html = delegate.capturedHTML;
    XCTAssertTrue([html containsString:@"data-view.css"], @"%@", html);
    XCTAssertFalse([html containsString:@"prism"]);
    XCTAssertFalse([html containsString:@"mermaid"]);
    XCTAssertFalse([html containsString:@"MathJax"]);
    XCTAssertFalse([html containsString:@"<script"]);
}

- (void)testExportedDataHTMLEmbedsTheDataStylesheet
{
    [self pinDefaultHTMLTemplate];
    MPTestRendererDataSource *dataSource =
        [[MPTestRendererDataSource alloc] init];
    MPTestRendererDelegate *delegate = [[MPTestRendererDelegate alloc] init];
    MPRenderer *renderer = [self rendererForKind:
        [[MPDocumentKindRegistry defaultRegistry]
            kindForTypeIdentifier:@"public.json"]
                                      dataSource:dataSource delegate:delegate];
    [renderer parseMarkdown:@"{\"a\": 1}"];

    NSString *html = [renderer HTMLForExportWithStyles:YES highlighting:YES];
    XCTAssertTrue([html containsString:@".mp-data-string"],
                  @"the stylesheet is embedded, not linked");
    XCTAssertFalse([html containsString:@"<script"]);
    XCTAssertTrue([html containsString:@">a<"]);
}

- (void)testMarkdownKindStillRendersMarkdown
{
    MPTestRendererDataSource *dataSource =
        [[MPTestRendererDataSource alloc] init];
    MPTestRendererDelegate *delegate = [[MPTestRendererDelegate alloc] init];
    MPRenderer *renderer = [[MPRenderer alloc] init];
    renderer.dataSource = dataSource;
    renderer.delegate = delegate;
    [renderer parseMarkdown:@"# Heading\n"];
    XCTAssertTrue([renderer.currentHtml containsString:@"<h1"]);
}

- (void)testPageIsProducedAndExportedAsWritten
{
    [self pinDefaultHTMLTemplate];
    MPTestRendererDataSource *dataSource =
        [[MPTestRendererDataSource alloc] init];
    MPTestRendererDelegate *delegate = [[MPTestRendererDelegate alloc] init];
    delegate.styleName = @"GitHub2";
    dataSource.htmlTitle = @"title";
    MPRenderer *renderer = [self rendererForKind:
        [[MPDocumentKindRegistry defaultRegistry]
            kindForTypeIdentifier:@"public.html"]
                                      dataSource:dataSource delegate:delegate];
    NSString *page = @"<!DOCTYPE html><html><head><title>Mine</title></head>"
                     @"<body># not a heading<script>go()</script></body></html>";
    [renderer parseMarkdown:page];
    [renderer render];

    XCTAssertEqualObjects(delegate.capturedHTML, page,
                          @"the preview must be the page as written: no "
                          @"template, styles, Markdown or MacDown scripts");
    XCTAssertEqualObjects([renderer HTMLForExportWithStyles:YES
                                               highlighting:YES], page);
}

- (void)testPreferenceChangesDoNotReloadAPage
{
    MPTestRendererDataSource *dataSource =
        [[MPTestRendererDataSource alloc] init];
    MPTestRendererDelegate *delegate = [[MPTestRendererDelegate alloc] init];
    MPRenderer *renderer = [self rendererForKind:
        [[MPDocumentKindRegistry defaultRegistry]
            kindForTypeIdentifier:@"public.html"]
                                      dataSource:dataSource delegate:delegate];
    [renderer parseMarkdown:@"<p>x</p>"];
    [renderer render];
    NSUInteger produced = delegate.produceCount;

    // Each of these re-renders a Markdown preview; reloading a page would
    // restart its scripts for a preference that does not reach it.
    delegate.styleName = @"Clearness";
    delegate.hasSyntaxHighlighting = NO;
    delegate.highlightingThemeName = @"prism-okaidia";
    [renderer renderIfPreferencesChanged];
    XCTAssertEqual(delegate.produceCount, produced);
}

#pragma mark - Document

- (void)testReadingJSONMakesAJSONDocument
{
    MPDocument *document = [[MPDocument alloc] init];
    XCTAssertTrue(document.kind.isMarkdown, @"untitled documents are Markdown");

    NSData *data = [@"{\"a\": 1}" dataUsingEncoding:NSUTF8StringEncoding];
    NSError *error = nil;
    XCTAssertTrue([document readFromData:data ofType:@"public.json"
                                   error:&error], @"%@", error);
    XCTAssertFalse(document.kind.isMarkdown);
    XCTAssertEqualObjects(document.loadedString, @"{\"a\": 1}");
    XCTAssertEqualObjects(
        [document writableTypesForSaveOperation:NSSaveOperation],
        @[@"public.json"], @"a JSON file saves as JSON");
}

- (void)testReadingYAMLMakesAYAMLDocument
{
    MPDocument *document = [[MPDocument alloc] init];
    NSData *data = [@"a: 1\n" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([document readFromData:data ofType:@"public.yaml"
                                   error:NULL]);
    XCTAssertEqualObjects(document.kind.typeIdentifier, @"public.yaml");
}

- (void)testReadingHTMLMakesAnHTMLDocument
{
    MPDocument *document = [[MPDocument alloc] init];
    NSData *data = [@"<p>x</p>" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([document readFromData:data ofType:@"public.html"
                                   error:NULL]);
    XCTAssertNotNil(document.kind.previewPage);
    XCTAssertEqualObjects(
        [document writableTypesForSaveOperation:NSSaveOperation],
        @[@"public.html"], @"an HTML file saves as HTML");
    XCTAssertTrue([[MPDocument writableTypes] containsObject:@"public.html"]);
    XCTAssertFalse([document isActionAvailable:@selector(toggleStrong:)],
                   @"Markdown commands would corrupt HTML");
}

- (void)testMarkdownDocumentStillSavesAsMarkdown
{
    MPDocument *document = [[MPDocument alloc] init];
    NSData *data = [@"# hi" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([document readFromData:data
                                  ofType:@"net.daringfireball.markdown"
                                   error:NULL]);
    XCTAssertEqualObjects(
        [document writableTypesForSaveOperation:NSSaveAsOperation],
        @[@"net.daringfireball.markdown"]);
}

- (void)testMarkdownEditingCommandsAreUnavailableForData
{
    MPDocument *document = [[MPDocument alloc] init];
    XCTAssertTrue([document isActionAvailable:@selector(toggleStrong:)]);

    NSData *data = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([document readFromData:data ofType:@"public.json"
                                   error:NULL]);
    for (NSString *name in @[@"toggleStrong:", @"convertToH1:",
                             @"toggleLink:", @"toggleUnorderedList:",
                             @"toggleBlockquote:", @"insertNewParagraph:"])
    {
        XCTAssertFalse([document isActionAvailable:NSSelectorFromString(name)],
                       @"%@", name);
    }
    for (NSString *name in @[@"indent:", @"unindent:", @"copyHtml:",
                             @"exportHtml:", @"togglePreviewPane:"])
    {
        XCTAssertTrue([document isActionAvailable:NSSelectorFromString(name)],
                      @"%@", name);
    }
}

- (void)testDocumentUsesItsInjectedRegistry
{
    MPDocument *document = [[MPDocument alloc] init];
    MPDataDocumentKind *kind = [self JSONKind];
    MPDocumentKindRegistry *registry = [[MPDocumentKindRegistry alloc] init];
    [registry registerTypeIdentifier:@"public.plain-text"
                             factory:^id<MPDocumentKind>{ return kind; }];
    document.kindRegistry = registry;
    NSData *data = [@"x" dataUsingEncoding:NSUTF8StringEncoding];
    XCTAssertTrue([document readFromData:data
                                  ofType:@"public.plain-text"
                                   error:NULL]);
    XCTAssertEqual(document.kind, kind);
}

#pragma mark - App declarations

- (NSDictionary *)editorEntryForType:(NSString *)type
{
    NSArray *entries =
        [NSBundle mainBundle].infoDictionary[@"CFBundleDocumentTypes"];
    for (NSDictionary *entry in entries)
    {
        if ([entry[@"LSItemContentTypes"] containsObject:type])
            return entry;
    }
    return nil;
}

- (void)testAppEditsJSONAndYAMLWithoutClaimingThem
{
    for (NSString *type in @[@"public.json", @"public.yaml", @"public.html"])
    {
        NSDictionary *entry = [self editorEntryForType:type];
        XCTAssertEqualObjects(entry[@"CFBundleTypeRole"], @"Editor", @"%@",
                              type);
        XCTAssertEqualObjects(entry[@"NSDocumentClass"], @"MPDocument");
        // Alternate: MacDown can open these, but does not become the
        // system's default app for them by being installed.
        XCTAssertEqualObjects(entry[@"LSHandlerRank"], @"Alternate");
    }
}

- (void)testOpenLinksAcceptJSONAndYAMLFiles
{
    MPOpenRequest *request = [[MPOpenRequest alloc]
        initWithInfoDictionary:[NSBundle mainBundle].infoDictionary];
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"macdown-kinds-%@", [NSUUID UUID]]];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES attributes:nil
                                                    error:NULL];
    [self addTeardownBlock:^{
        [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }];
    for (NSString *name in @[@"data.json", @"config.yaml", @"config.yml"])
    {
        NSString *path = [directory stringByAppendingPathComponent:name];
        XCTAssertTrue([@"{}\n" writeToFile:path atomically:YES
                                  encoding:NSUTF8StringEncoding error:NULL]);
        NSError *error = nil;
        NSURL *url = [request fileURLForTarget:
            [NSURL fileURLWithPath:path].absoluteString error:&error];
        XCTAssertNotNil(url, @"%@: %@", name, error);
    }
}

@end
