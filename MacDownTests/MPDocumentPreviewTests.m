//
//  MPDocumentPreviewTests.m
//  MacDownTests
//
//  End-to-end checks of the WKWebView preview through the real document
//  path: NSDocumentController opens a file, MPDocument loads its nib, the
//  renderer produces HTML and the preview displays it. Nothing is stubbed.
//

#import <XCTest/XCTest.h>
#import <WebKit/WebKit.h>
#import <PDFKit/PDFKit.h>
#import "MPDocument.h"
#import "MPDocumentKind.h"
#import "MPPageScriptPermissions.h"
#import <CoreServices/CoreServices.h>
#import "MPPreviewBridge.h"
#import "MPPreferences.h"

// MPDocument keeps its panes private; these are its existing accessors.
@interface MPDocument (PreviewTesting)
- (WKWebView *)preview;
- (BOOL)isPreviewReady;
- (NSTextView *)editor;
- (NSArray<NSNumber *> *)webViewHeaderLocations;
- (void)refreshPreviewMetrics:(void (^)(MPDocument *document))completion;
- (IBAction)render:(id)sender;
- (IBAction)togglePreviewPane:(id)sender;
- (BOOL)previewVisible;
- (NSArray<NSNumber *> *)editorHeaderLocations;
- (void)updateHeaderLocations;
- (void)syncScrollers;
- (void)setPreviewContentHeight:(CGFloat)height;
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView;
- (void)previewBridgeDidReceiveEvent:(MPPreviewBridgeEvent)event
                               value:(CGFloat)value;
- (void)previewDidFinishRendering;
- (id)renderer;
@end

@interface NSObject (RendererTesting)
- (void)render;
@end


@interface MPDocumentPreviewTests : XCTestCase
@property (strong) NSURL *directory;
@property (strong) MPDocument *document;
@property (strong) XCTestExpectation *printed;
@property BOOL printSucceeded;
@end


@implementation MPDocumentPreviewTests

- (void)setUp
{
    [super setUp];
    NSString *name = [NSString stringWithFormat:@"MPDocumentPreviewTests-%@",
                      [NSUUID UUID].UUIDString];
    self.directory = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:name]
                                isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:self.directory
                             withIntermediateDirectories:YES
                                              attributes:nil error:NULL];
}

- (void)tearDown
{
    [self.document close];
    self.document = nil;
    [[NSFileManager defaultManager] removeItemAtURL:self.directory error:NULL];
    [super tearDown];
}

- (void)openMarkdown:(NSString *)markdown
{
    [self openText:markdown named:@"doc.md"];
}

// Opens `text` saved under `name` in the test folder, through the document
// controller, so the app's declared document types pick the document's kind.
- (void)openText:(NSString *)text named:(NSString *)name
{
    NSURL *url = [self.directory URLByAppendingPathComponent:name];
    [text writeToURL:url atomically:YES encoding:NSUTF8StringEncoding
               error:NULL];

    XCTestExpectation *opened = [self expectationWithDescription:@"opened"];
    NSDocumentController *controller =
        [NSDocumentController sharedDocumentController];
    [controller openDocumentWithContentsOfURL:url display:YES
                            completionHandler:
        ^(NSDocument *document, BOOL alreadyOpen, NSError *error) {
            XCTAssertNil(error);
            self.document = (MPDocument *)document;
            [opened fulfill];
        }];
    [self waitForExpectations:@[opened] timeout:10.0];

    NSPredicate *ready = [NSPredicate predicateWithBlock:
        ^BOOL(MPDocumentPreviewTests *test, NSDictionary *bindings) {
            return test.document.isPreviewReady
                && !test.document.preview.loading;
        }];
    [self waitForExpectations:@[[self expectationForPredicate:ready
                                          evaluatedWithObject:self
                                                      handler:nil]]
                      timeout:20.0];
}

- (id)evaluateInPage:(NSString *)script
{
    __block id value = nil;
    XCTestExpectation *done = [self expectationWithDescription:script];
    [self.document.preview evaluateJavaScript:script inFrame:nil
                               inContentWorld:WKContentWorld.pageWorld
                            completionHandler:^(id result, NSError *error) {
        value = error ? error : result;
        [done fulfill];
    }];
    [self waitForExpectations:@[done] timeout:10.0];
    return value;
}

- (void)waitUntil:(BOOL (^)(MPDocumentPreviewTests *test))condition
{
    NSPredicate *predicate = [NSPredicate predicateWithBlock:
        ^BOOL(MPDocumentPreviewTests *test, NSDictionary *bindings) {
            return condition(test);
        }];
    [self waitForExpectations:@[[self expectationForPredicate:predicate
                                          evaluatedWithObject:self
                                                      handler:nil]]
                      timeout:10.0];
}

// Sets a preference for one test, and puts back exactly what was there:
// a key that was unset is removed again, not written with its old value.
- (void)setPreference:(NSString *)key to:(id)value
{
    NSUserDefaults *defaults = [MPPreferences sharedInstance].userDefaults;
    id saved = [defaults objectForKey:key];
    [defaults setObject:value forKey:key];
    [self addTeardownBlock:^{
        if (saved)
            [defaults setObject:saved forKey:key];
        else
            [defaults removeObjectForKey:key];
    }];
}

- (NSClipView *)editorClipView
{
    return self.document.editor.enclosingScrollView.contentView;
}

- (void)document:(NSDocument *)document didPrint:(BOOL)ok
     contextInfo:(void *)contextInfo
{
    self.printSucceeded = ok;
    [self.printed fulfill];
}


// Clicks the middle of the preview as the reader would: mouse events
// delivered to the web view, which WebKit marks trusted.
- (void)clickPreviewCentre
{
    WKWebView *preview = self.document.preview;
    NSRect bounds = preview.bounds;
    NSPoint point = [preview convertPoint:NSMakePoint(NSMidX(bounds),
                                                      NSMidY(bounds))
                                   toView:nil];
    NSInteger window = preview.window.windowNumber;
    NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
        location:point modifierFlags:0
        timestamp:[NSProcessInfo processInfo].systemUptime
        windowNumber:window context:nil eventNumber:0 clickCount:1
        pressure:1.0];
    NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
        location:point modifierFlags:0
        timestamp:[NSProcessInfo processInfo].systemUptime
        windowNumber:window context:nil eventNumber:0 clickCount:1
        pressure:0.0];
    [preview mouseDown:down];
    [preview mouseUp:up];
}

// Closes any document opened at `url` when the test ends.
- (void)closeDocumentAtURLOnTeardown:(NSURL *)url
{
    [self addTeardownBlock:^{
        for (NSDocument *document in
                [NSDocumentController sharedDocumentController].documents)
        {
            if ([document.fileURL.path isEqualToString:url.path])
                [document close];
        }
    }];
}


#pragma mark - Tests

- (void)testHTMLDocumentIsShownAsWrittenAndRunsItsScripts
{
    // The page lives in site/; the test folder above it is outside it.
    NSURL *site = [self.directory URLByAppendingPathComponent:@"site"
                                                  isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:site
                             withIntermediateDirectories:YES attributes:nil
                                                   error:NULL];
    [@"window.outsideRan = true;" writeToURL:
        [self.directory URLByAppendingPathComponent:@"outside.js"]
        atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [@"document.getElementById('beside').textContent = 'ran';"
        writeToURL:[site URLByAppendingPathComponent:@"app.js"]
        atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSString *outside = @"../outside.js";
    [self openText:[NSString stringWithFormat:
        @"<!DOCTYPE html><html><head><title>Page</title></head><body>"
        @"<h1 id=\"inline\">waiting</h1><p id=\"beside\">waiting</p>"
        @"<script>document.getElementById('inline').textContent = 'ran';"
        @"</script><script src=\"app.js\"></script>"
        @"<script src=\"%@\"></script></body></html>", outside]
             named:@"site/page.html"];

    XCTAssertFalse(self.document.kind.isMarkdown);
    XCTAssertNotNil(self.document.kind.previewPage,
                    @"public.html must open as an HTML page document");
    NSDictionary *state = [self evaluateInPage:
        @"({inline: document.getElementById('inline').textContent,"
        @"  beside: document.getElementById('beside').textContent,"
        @"  outside: !!window.outsideRan,"
        @"  macdownAssets: document.querySelectorAll("
        @"      '[href^=\"x-macdown-asset\"], [src^=\"x-macdown-asset\"]')"
        @"      .length,"
        @"  title: document.title,"
        @"  rootSize: getComputedStyle(document.documentElement).fontSize})"];
    XCTAssertEqualObjects(state[@"inline"], @"ran",
                          @"the page's inline script did not run");
    XCTAssertEqualObjects(state[@"beside"], @"ran",
                          @"the page's own script file did not run");
    XCTAssertEqualObjects(state[@"outside"], @NO,
                          @"the page loaded a file outside its folder");
    XCTAssertEqualObjects(state[@"macdownAssets"], @0,
                          @"MacDown's template or assets wrapped the page");
    XCTAssertEqualObjects(state[@"title"], @"Page");
    XCTAssertEqualObjects(state[@"rootSize"], @"16px",
                          @"MacDown's 12px default reached the page");
}

// Writes a page that reports whether its scripts ran, marked as a download
// when `downloaded` is YES, and returns its URL.
- (NSURL *)writeReportingPageNamed:(NSString *)name
                        downloaded:(BOOL)downloaded
{
    NSURL *url = [self.directory URLByAppendingPathComponent:name];
    [@"<!DOCTYPE html><html><body><p id=\"state\">off</p><script>"
     @"document.getElementById('state').textContent = 'on';</script>"
     @"</body></html>" writeToURL:url atomically:YES
                         encoding:NSUTF8StringEncoding error:NULL];
    if (downloaded)
    {
        NSDictionary *properties = @{
            (__bridge NSString *)kLSQuarantineTypeKey:
                (__bridge NSString *)kLSQuarantineTypeWebDownload,
            (__bridge NSString *)kLSQuarantineAgentNameKey: @"MacDownTests",
        };
        NSError *error = nil;
        XCTAssertTrue([url setResourceValue:properties
                                     forKey:NSURLQuarantinePropertiesKey
                                      error:&error], @"%@", error);
    }
    return url;
}

- (void)openURL:(NSURL *)url
{
    XCTestExpectation *opened = [self expectationWithDescription:@"opened"];
    [[NSDocumentController sharedDocumentController]
        openDocumentWithContentsOfURL:url display:YES completionHandler:
        ^(NSDocument *document, BOOL alreadyOpen, NSError *error) {
            XCTAssertNil(error);
            self.document = (MPDocument *)document;
            [opened fulfill];
        }];
    [self waitForExpectations:@[opened] timeout:10.0];
    [self waitUntilPreviewReady];
}

- (void)waitUntilPreviewReady
{
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.isPreviewReady && !test.document.preview.loading;
    }];
}

- (NSString *)pageScriptState
{
    return [self evaluateInPage:
        @"document.getElementById('state').textContent"];
}

- (NSMenuItem *)allowJavaScriptItem
{
    NSMenuItem *item = [[NSMenuItem alloc]
        initWithTitle:@"Allow JavaScript"
               action:@selector(toggleAllowJavaScript:) keyEquivalent:@""];
    [self.document validateUserInterfaceItem:item];
    return item;
}

- (void)testDownloadedPageOpensWithScriptsOffAndTheToggleIsRemembered
{
    NSURL *url = [self writeReportingPageNamed:@"downloaded.html"
                                    downloaded:YES];
    [self openURL:url];
    XCTAssertFalse(self.document.pageScriptsAllowed);
    XCTAssertEqualObjects([self pageScriptState], @"off",
                          @"a downloaded page ran before the reader allowed it");
    XCTAssertEqual(self.allowJavaScriptItem.state, NSControlStateValueOff);

    [self.document toggleAllowJavaScript:nil];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.isPreviewReady
            && [[test pageScriptState] isEqualToString:@"on"];
    }];
    XCTAssertEqual(self.allowJavaScriptItem.state, NSControlStateValueOn);
    XCTAssertEqualObjects([[[MPPageScriptPermissions alloc] init]
                           recordedChoiceForFileAtURL:url], @YES,
                          @"the reader's choice must be kept on the file");

    // Opened again, the file keeps the reader's choice over its quarantine.
    [self.document close];
    self.document = nil;
    [self openURL:url];
    XCTAssertTrue(self.document.pageScriptsAllowed);
    XCTAssertEqualObjects([self pageScriptState], @"on");
}

- (void)testLocalPageRunsScriptsAndCanBeTurnedOff
{
    NSURL *url = [self writeReportingPageNamed:@"local.html" downloaded:NO];
    [self openURL:url];
    XCTAssertEqualObjects([self pageScriptState], @"on");

    [self.document toggleAllowJavaScript:nil];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.isPreviewReady
            && [[test pageScriptState] isEqualToString:@"off"];
    }];
    XCTAssertEqualObjects([[[MPPageScriptPermissions alloc] init]
                           recordedChoiceForFileAtURL:url], @NO);
}

- (void)testSavingKeepsTheReadersChoice
{
    NSURL *url = [self writeReportingPageNamed:@"saved.html" downloaded:NO];
    [self openURL:url];
    [self.document toggleAllowJavaScript:nil];
    [self waitUntilPreviewReady];

    [self.document.editor insertText:@"<!-- edited -->"
                    replacementRange:NSMakeRange(0, 0)];
    XCTestExpectation *saved = [self expectationWithDescription:@"saved"];
    [self.document saveToURL:url ofType:@"public.html"
            forSaveOperation:NSSaveOperation
           completionHandler:^(NSError *error) {
        XCTAssertNil(error);
        [saved fulfill];
    }];
    [self waitForExpectations:@[saved] timeout:10.0];

    NSString *written = [NSString stringWithContentsOfURL:url
        encoding:NSUTF8StringEncoding error:NULL];
    XCTAssertTrue([written hasPrefix:@"<!-- edited -->"], @"%@", written);
    XCTAssertEqualObjects([[[MPPageScriptPermissions alloc] init]
                           recordedChoiceForFileAtURL:url], @NO,
                          @"saving replaced the file and lost the choice");
}

- (void)testSavingAsElsewhereTakesTheReadersChoiceAlong
{
    NSURL *url = [self writeReportingPageNamed:@"original.html"
                                    downloaded:NO];
    NSURL *copy = [self.directory URLByAppendingPathComponent:@"copy.html"];
    [self openURL:url];
    [self.document toggleAllowJavaScript:nil];
    [self waitUntilPreviewReady];

    XCTestExpectation *saved = [self expectationWithDescription:@"saved as"];
    [self.document saveToURL:copy ofType:@"public.html"
            forSaveOperation:NSSaveAsOperation
           completionHandler:^(NSError *error) {
        XCTAssertNil(error);
        [saved fulfill];
    }];
    [self waitForExpectations:@[saved] timeout:10.0];

    XCTAssertEqualObjects([[[MPPageScriptPermissions alloc] init]
                           recordedChoiceForFileAtURL:copy], @NO,
                          @"the saved copy must keep scripts off");
}

static NSMenuItem *MPFindMenuItem(NSMenu *menu, SEL action)
{
    for (NSMenuItem *item in menu.itemArray)
    {
        if (item.action == action)
            return item;
        NSMenuItem *found = MPFindMenuItem(item.submenu, action);
        if (found)
            return found;
    }
    return nil;
}

- (void)testViewMenuOffersAllowJavaScript
{
    NSMenuItem *item =
        MPFindMenuItem(NSApp.mainMenu, @selector(toggleAllowJavaScript:));
    XCTAssertNotNil(item, @"the app's menu has no Allow JavaScript item");
    XCTAssertNil(item.target, @"it must go to the active document");
    XCTAssertEqualObjects(item.menu.title, @"View");
}

- (void)testAllowJavaScriptIsUnavailableForMarkdown
{
    [self openMarkdown:@"# Title\n"];
    NSMenuItem *item = [[NSMenuItem alloc]
        initWithTitle:@"Allow JavaScript"
               action:@selector(toggleAllowJavaScript:) keyEquivalent:@""];
    XCTAssertFalse([self.document validateUserInterfaceItem:item]);
    XCTAssertGreaterThan(item.toolTip.length, 0,
                         @"a greyed item must say what it needs");
    XCTAssertEqual(item.state, NSControlStateValueOff);
}

- (void)testScriptedClickInAnHTMLDocumentOpensNothingButTheReadersDoes
{
    // A missing link target is created when this preference is on, so the
    // file's appearance shows that the link was followed. Neither outcome
    // involves a modal alert or another application.
    [self setPreference:@"createFileForLinkTarget" to:@YES];
    NSURL *target = [self.directory URLByAppendingPathComponent:@"created.md"];
    [self closeDocumentAtURLOnTeardown:target];

    // The #1050 proof of concept, in a document whose scripts now run.
    [self openText:
        @"<!DOCTYPE html><html><body style=\"margin: 0\">"
        @"<a id=\"l\" href=\"created.md\" style=\"position: fixed;"
        @" inset: 0; display: block\">created</a>"
        @"<script>document.getElementById('l').click();"
        @" setTimeout(function () { document.getElementById('l').click(); },"
        @" 50); window.clicked = true;</script></body></html>"
             named:@"page.html"];
    XCTAssertEqualObjects([self evaluateInPage:@"!!window.clicked"], @YES);
    [[NSRunLoop currentRunLoop] runUntilDate:
        [NSDate dateWithTimeIntervalSinceNow:1.0]];
    XCTAssertFalse([[NSFileManager defaultManager]
                    fileExistsAtPath:target.path],
                   @"a page script followed a link for the reader (#1050)");

    [self clickPreviewCentre];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return [[NSFileManager defaultManager] fileExistsAtPath:target.path];
    }];
}

- (void)testMarkdownLinkActivationStillOpens
{
    // The strict policy keeps trusting link activations: scripts cannot run
    // there, so each one is the reader's.
    [self setPreference:@"createFileForLinkTarget" to:@YES];
    NSURL *target = [self.directory URLByAppendingPathComponent:@"next.md"];
    [self closeDocumentAtURLOnTeardown:target];
    [self openMarkdown:
        @"<a href=\"next.md\" style=\"position: fixed; inset: 0;"
        @" display: block\">next</a>\n"];
    [self clickPreviewCentre];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return [[NSFileManager defaultManager] fileExistsAtPath:target.path];
    }];
}

- (void)testRawHTMLRendersButDocumentScriptsDoNotRun
{
    // The #1050 proof of concept, plus legitimate raw HTML.
    [self openMarkdown:
        @"# Title\n\n"
        @"<div id=\"raw\"><kbd>Raw</kbd> HTML</div>\n\n"
        @"<a href=\"file:\\\\\\Applications\\Calculator.app\" id=exploit>x</a>"
        @"\n\n<script>window.pwned = true;"
        @" document.getElementById('exploit').click();</script>\n"];

    NSDictionary *state = [self evaluateInPage:
        @"({raw: !!document.querySelector('#raw > kbd'),"
        @"  pwned: !!window.pwned,"
        @"  url: location.href})"];
    XCTAssertEqualObjects(state[@"raw"], @YES,
                          @"raw HTML must render, not be escaped");
    XCTAssertEqualObjects(state[@"pwned"], @NO,
                          @"a document script ran in the preview (#1050)");
    XCTAssertTrue([state[@"url"] hasPrefix:@"x-macdown-file:"],
                  @"the preview must stay on the document it rendered");
    XCTAssertEqualObjects(self.document.html.length ? @YES : @NO, @YES);
}

- (PDFDocument *)exportPDF
{
    NSURL *pdfUrl = [self.directory URLByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.pdf", [NSUUID UUID].UUIDString]];
    NSDictionary *settings = @{
        NSPrintJobDisposition: NSPrintSaveJob,
        NSPrintJobSavingURL: pdfUrl,
    };
    self.printed = [self expectationWithDescription:@"printed"];
    [self.document printDocumentWithSettings:settings showPrintPanel:NO
                                    delegate:self
                            didPrintSelector:
        @selector(document:didPrint:contextInfo:)
                                 contextInfo:NULL];
    [self waitForExpectations:@[self.printed] timeout:30.0];
    XCTAssertTrue(self.printSucceeded);
    return [[PDFDocument alloc] initWithURL:pdfUrl];
}

- (NSString *)longMarkdown
{
    NSMutableString *markdown = [NSMutableString stringWithString:@"# Long\n\n"];
    for (int i = 0; i < 150; i++)
        [markdown appendFormat:@"Paragraph %d of a long document.\n\n", i];
    [markdown appendString:@"The final paragraph.\n"];
    return markdown;
}

- (void)testExportedPDFContainsTheWholeDocument
{
    [self openMarkdown:[self longMarkdown]];

    PDFDocument *pdf = [self exportPDF];
    XCTAssertNotNil(pdf, @"no PDF was written");
    XCTAssertGreaterThan(pdf.pageCount, 1,
                         @"a long document must paginate");
    XCTAssertTrue([pdf.string containsString:@"The final paragraph."],
                  @"the PDF is missing the end of the document");
    XCTAssertTrue([pdf.string containsString:@"Paragraph 0 of"]);
}

// The print view takes the preview pane's size, which is zero wide while the
// pane is collapsed; the export must still be complete.
- (void)testExportedPDFIsCompleteWithThePreviewHidden
{
    [self openMarkdown:[self longMarkdown]];
    [self.document togglePreviewPane:nil];
    XCTAssertFalse(self.document.previewVisible);

    PDFDocument *pdf = [self exportPDF];
    XCTAssertNotNil(pdf, @"no PDF was written");
    XCTAssertGreaterThan(pdf.pageCount, 1);
    XCTAssertTrue([pdf.string containsString:@"Paragraph 0 of"]);
    XCTAssertTrue([pdf.string containsString:@"The final paragraph."]);
}

// A reply from the web process can arrive after the window has closed; the
// document's completion work reads the editor, which is gone by then.
- (void)testPreviewRepliesAfterCloseAreDropped
{
    [self openMarkdown:@"# Title\n\nText.\n"];
    WKWebView *preview = self.document.preview;

    __block BOOL completed = NO;
    [self.document refreshPreviewMetrics:^(MPDocument *document) {
        completed = YES;
    }];
    // Replies come back in the order the scripts were sent, so once this
    // one arrives the metrics reply has been handled.
    XCTestExpectation *drained = [self expectationWithDescription:@"drained"];
    [preview evaluateJavaScript:@"0" completionHandler:^(id r, NSError *e) {
        [drained fulfill];
    }];
    [self.document close];
    [self waitForExpectations:@[drained] timeout:10.0];

    XCTAssertFalse(completed, @"a preview reply ran after the document closed");
}

// Scroll sync pairs the editor's headers with the preview's by index; a
// `# comment` inside a code block is code, not a header, in both.
- (void)testHeadersInsideCodeBlocksAreNotScrollAnchors
{
    NSMutableString *markdown = [NSMutableString string];
    for (int i = 0; i < 40; i++)
        [markdown appendFormat:@"## Section %d\n\n```sh\n# comment %d\n"
                               @"echo %d\n```\n\n~~~\n# tilde %d\n~~~\n\n",
                               i, i, i, i];
    [self openMarkdown:markdown];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.webViewHeaderLocations.count == 40;
    }];
    NSTextView *editor = self.document.editor;
    [editor.layoutManager ensureLayoutForTextContainer:editor.textContainer];
    [self.document updateHeaderLocations];

    NSUInteger anchors = self.document.editorHeaderLocations.count;
    XCTAssertGreaterThan(anchors, 0u);
    XCTAssertLessThanOrEqual(anchors, 40u,
        @"code-block comments were taken for headers");
}

- (NSNumber *)pollPage:(NSString *)script until:(BOOL (^)(NSNumber *))done
{
    NSNumber *value = nil;
    for (int attempt = 0; attempt < 100; attempt++)
    {
        value = [self evaluateInPage:script];
        if ([value isKindOfClass:[NSNumber class]] && done(value))
            break;
        [[NSRunLoop currentRunLoop] runUntilDate:
            [NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return value;
}

// With scroll syncing off, a re-render must leave the preview where the
// reader put it, even when images make the page grow after it has parsed.
- (void)testRerenderKeepsThePreviewWhereTheReaderLeftIt
{
    [self setPreference:@"editorSyncScrolling" to:@NO];

    // Images without declared sizes are 0 tall until they load.
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL pixelsWide:20 pixelsHigh:600
        bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG
                                    properties:@{}];
    [png writeToURL:[self.directory URLByAppendingPathComponent:@"tall.png"]
         atomically:YES];
    // Images that grow the page as they load, with enough text that the
    // page is taller than the window before they do: where the restore runs
    // before the images arrive, it is clamped part of the way down. Whether
    // it does depends on the machine's speed; CI runners are slow enough
    // (run 39659742447 settled at 1590 instead of 7657 without the fix).
    NSMutableString *markdown = [NSMutableString string];
    for (int i = 0; i < 12; i++)
    {
        [markdown appendFormat:@"![](tall.png)\n\n"];
        for (int j = 0; j < 6; j++)
            [markdown appendFormat:@"Paragraph %d.%d of text.\n\n", i, j];
    }
    [self openMarkdown:markdown];

    NSString *loaded = @"Array.from(document.images).every("
                       @"function (i) { return i.complete; }) ? 1 : 0";
    [self pollPage:loaded until:^BOOL(NSNumber *v) { return v.intValue; }];
    double limit = [[self evaluateInPage:
        @"document.documentElement.scrollHeight - window.innerHeight"]
        doubleValue];
    NSNumber *top = @(round(limit * 0.8));
    [self evaluateInPage:[NSString stringWithFormat:
        @"window.scrollTo(0, %@); window.macdownTestPage = 1; 0", top]];

    [self.document render:nil];
    [self pollPage:@"window.macdownTestPage ? 0 : 1"
             until:^BOOL(NSNumber *v) { return v.intValue; }];
    [self pollPage:loaded until:^BOOL(NSNumber *v) { return v.intValue; }];
    NSNumber *settled = [self pollPage:@"window.scrollY"
        until:^BOOL(NSNumber *v) { return v.doubleValue == top.doubleValue; }];
    XCTAssertEqualObjects(settled, top,
        @"the re-render moved the preview from where the reader left it");
}

// The reader's scroll message can still be in flight when a render starts.
// While the old page is on screen it is where the new one should settle.
// Delivered here in the same turn the load is issued, so before it commits.
- (void)testReaderScrollDuringARenderIsWhereThePageSettles
{
    [self setPreference:@"editorSyncScrolling" to:@NO];
    [self openMarkdown:[self longMarkdown]];
    double limit = [[self evaluateInPage:
        @"document.documentElement.scrollHeight - window.innerHeight"]
        doubleValue];
    NSNumber *top = @(round(limit * 0.7));
    [self evaluateInPage:@"window.macdownTestPage = 1; 0"];

    [[self.document renderer] render];
    [self.document previewBridgeDidReceiveEvent:MPPreviewBridgeEventUserScroll
                                          value:top.doubleValue];
    [self pollPage:@"window.macdownTestPage ? 0 : 1"
             until:^BOOL(NSNumber *v) { return v.intValue; }];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.isPreviewReady && !test.document.preview.loading;
    }];
    XCTestExpectation *fenced = [self expectationWithDescription:@"fence"];
    [self.document refreshPreviewMetrics:^(MPDocument *document) {
        [fenced fulfill];
    }];
    [self waitForExpectations:@[fenced] timeout:10.0];
    NSNumber *settled = [self pollPage:@"window.scrollY"
        until:^BOOL(NSNumber *v) { return v.doubleValue == top.doubleValue; }];
    XCTAssertEqualObjects(settled, top,
                          @"a scroll made just before the render was lost");
}

// On a slow machine the restore's own scroll message, clamped because the
// page was still short, can arrive after the load has finished. Delivered
// late here on purpose: it must not become the position to settle on.
- (void)testLateRestoreScrollDoesNotReplaceTheReadersPosition
{
    [self setPreference:@"editorSyncScrolling" to:@NO];
    [self openMarkdown:[self longMarkdown]];
    double limit = [[self evaluateInPage:
        @"document.documentElement.scrollHeight - window.innerHeight"]
        doubleValue];
    NSNumber *top = @(round(limit * 0.8));
    [self evaluateInPage:[NSString stringWithFormat:
        @"window.scrollTo(0, %@); window.macdownTestPage = 1; 0", top]];
    [self pollPage:@"window.scrollY" until:^BOOL(NSNumber *v) {
        return v.doubleValue == top.doubleValue; }];

    [self.document render:nil];
    [self pollPage:@"window.macdownTestPage ? 0 : 1"
             until:^BOOL(NSNumber *v) { return v.intValue; }];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.isPreviewReady && !test.document.preview.loading;
    }];

    [self.document previewBridgeDidReceiveEvent:MPPreviewBridgeEventScroll
                                          value:round(limit * 0.2)];
    [self.document previewDidFinishRendering];
    // Script calls run in order: once a second metrics request is answered,
    // the scroll the first one's reply issued has been sent ahead of the
    // read below.
    XCTestExpectation *fenced = [self expectationWithDescription:@"fence"];
    [self.document refreshPreviewMetrics:^(MPDocument *document) {
        [fenced fulfill];
    }];
    [self waitForExpectations:@[fenced] timeout:10.0];
    XCTAssertEqualObjects([self evaluateInPage:@"window.scrollY"], top,
                          @"settled on a late, clamped restore position");
}

// #114, #287, #1023: with scroll syncing on, either pane drives the other.
- (void)testScrollingEitherPaneSyncsTheOther
{
    [self setPreference:@"editorSyncScrolling" to:@YES];

    NSMutableString *markdown = [NSMutableString string];
    for (int i = 0; i < 60; i++)
        [markdown appendFormat:@"## Section %d\n\nParagraph %d of a long "
                               @"document.\n\n", i, i];
    [self openMarkdown:markdown];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.webViewHeaderLocations.count == 60;
    }];
    // On a cold launch the editor lays its text out in the background, and
    // each time that grows its frame NSTextView keeps the insertion point in
    // view, which can move the editor. Finish layout before the reader acts.
    NSTextView *editor = self.document.editor;
    [editor.layoutManager ensureLayoutForTextContainer:editor.textContainer];
    [editor.window layoutIfNeeded];
    CGFloat settledY = NSMinY(self.editorClipView.bounds);

    // The window keeps the size it was last given, so aim at fractions of
    // whatever the preview can scroll rather than at fixed offsets.
    double limit = [[self evaluateInPage:
        @"document.documentElement.scrollHeight - window.innerHeight"]
        doubleValue];
    XCTAssertGreaterThan(limit, 0.0, @"the preview must be scrollable");
    NSNumber *firstTop = @(round(limit * 0.3));
    NSNumber *secondTop = @(round(limit * 0.6));

    // The reader scrolls the preview: the editor follows, and the preview
    // stays where the reader left it rather than being synced back.
    [self evaluateInPage:[NSString stringWithFormat:
        @"window.scrollTo(0, %@); 0", firstTop]];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return NSMinY(test.editorClipView.bounds) > settledY;
    }];
    CGFloat editorY = NSMinY(self.editorClipView.bounds);
    XCTAssertEqualObjects([self evaluateInPage:@"window.scrollY"], firstTop);

    // Scrolling further down the preview moves the editor further down.
    [self evaluateInPage:[NSString stringWithFormat:
        @"window.scrollTo(0, %@); 0", secondTop]];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return NSMinY(test.editorClipView.bounds) > editorY;
    }];
    XCTAssertEqualObjects([self evaluateInPage:@"window.scrollY"], secondTop);

    // The editor drives the preview, as it always has.
    NSClipView *clipView = self.editorClipView;
    [clipView scrollToPoint:NSMakePoint(0.0, 0.0)];
    [self.document.editor.enclosingScrollView reflectScrolledClipView:clipView];
    NSNumber *previewTop = nil;
    for (int attempt = 0; attempt < 100; attempt++)
    {
        previewTop = [self evaluateInPage:@"window.scrollY"];
        if (previewTop.doubleValue == 0.0)
            break;
        [[NSRunLoop currentRunLoop] runUntilDate:
            [NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    XCTAssertEqualObjects(previewTop, @0);
}

// Before the preview is measured the sync map puts every editor offset at
// the preview's top; syncing then would throw away where the preview is.
- (void)testSyncWaitsUntilThePreviewIsMeasured
{
    [self setPreference:@"editorSyncScrolling" to:@YES];
    [self openMarkdown:[self longMarkdown]];
    [self evaluateInPage:@"window.scrollTo(0, 900); 0"];
    NSNumber *before = [self evaluateInPage:@"window.scrollY"];
    XCTAssertGreaterThan(before.doubleValue, 0);

    [self.document setPreviewContentHeight:0];
    [self.document syncScrollers];
    // Let a scroll the sync may have sent reach the page.
    [self evaluateInPage:@"0"];
    XCTAssertEqualObjects([self evaluateInPage:@"window.scrollY"], before);
}

// Content that makes WebKit's process quit would do so on every re-render.
// WebKit cannot be made to crash on demand without private API, so this
// calls the navigation delegate the way WebKit does when the process dies.
- (void)testPreviewStopsRetryingAfterRepeatedCrashesAndSaysWhy
{
    [self openMarkdown:@"# Crashing\n\nThe document text.\n"];
    WKWebView *preview = self.document.preview;

    for (int crash = 0; crash < 3; crash++)
    {
        [self.document webViewWebContentProcessDidTerminate:preview];
        [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
            return !test.document.preview.loading;
        }];
    }
    [self pollPage:@"document.body.innerText.indexOf('stopped working') >= 0"
             until:^BOOL(NSNumber *v) { return v.boolValue; }];
    NSString *text = [self evaluateInPage:@"document.body.innerText"];
    XCTAssertTrue([text containsString:@"stopped working"], @"%@", text);
    XCTAssertTrue([text containsString:@"edit the document"], @"%@", text);
    XCTAssertFalse(self.document.isPreviewReady,
                   @"the failure page is not something to sync or count");

    // An edit tries again.
    [self.document.editor insertText:@"More." replacementRange:
        NSMakeRange(self.document.editor.string.length, 0)];
    [self waitUntil:^BOOL(MPDocumentPreviewTests *test) {
        return test.document.isPreviewReady && !test.document.preview.loading;
    }];
    text = [self evaluateInPage:@"document.body.innerText"];
    XCTAssertTrue([text containsString:@"The document text."], @"%@", text);
}

@end
