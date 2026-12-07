//
//  MPDocument.m
//  MacDown
//
//  Created by Tzu-ping Chung  on 6/06/2014.
//  Copyright (c) 2014 Tzu-ping Chung . All rights reserved.
//

#import "MPDocument.h"
#import <WebKit/WebKit.h>
#import <JJPluralForm/JJPluralForm.h>
#import <hoedown/html.h>
#import "hoedown_html_patch.h"
#import "HGMarkdownHighlighter.h"
#import "MPUtilities.h"
#import "MPAutosaving.h"
#import "MPDocumentKind.h"
#import "MPPageScriptPermissions.h"
#import "NSColor+HTML.h"
#import "NSDocumentController+Document.h"
#import "NSPasteboard+Types.h"
#import "NSString+Lookup.h"
#import "NSTextView+Autocomplete.h"
#import "MPPreferences.h"
#import "MPDocumentSplitView.h"
#import "MPEditorView.h"
#import "MPRenderer.h"
#import "MPPreferencesViewController.h"
#import "MPEditorPreferencesViewController.h"
#import "MPExportPanelAccessoryViewController.h"
#import "MPToolbarController.h"
#import "MPPreviewBridge.h"
#import "MPPreviewNavigationPolicy.h"
#import "MPPreviewSchemeHandler.h"
#import "MPPreviewTextCount.h"
#import "MPScrollSyncMap.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString * const kMPDefaultAutosaveName = @"Untitled";

// How many times in a row the preview is re-rendered after its web process
// quits. Content that crashes WebKit would crash it on every attempt.
static const NSUInteger kMPPreviewCrashRetryLimit = 2;


NS_INLINE NSString *MPEditorPreferenceKeyWithValueKey(NSString *key)
{
    if (!key.length)
        return @"editor";
    NSString *first = [[key substringToIndex:1] uppercaseString];
    NSString *rest = [key substringFromIndex:1];
    return [NSString stringWithFormat:@"editor%@%@", first, rest];
}

NS_INLINE NSDictionary *MPEditorKeysToObserve()
{
    static NSDictionary *keys = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        keys = @{@"automaticDashSubstitutionEnabled": @NO,
                 @"automaticDataDetectionEnabled": @NO,
                 @"automaticQuoteSubstitutionEnabled": @NO,
                 @"automaticSpellingCorrectionEnabled": @NO,
                 @"automaticTextReplacementEnabled": @NO,
                 @"continuousSpellCheckingEnabled": @NO,
                 @"enabledTextCheckingTypes": @(NSTextCheckingAllTypes),
                 @"grammarCheckingEnabled": @NO};
    });
    return keys;
}

NS_INLINE NSSet *MPEditorPreferencesToObserve()
{
    static NSSet *keys = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        keys = [NSSet setWithObjects:
            @"editorBaseFontInfo", @"extensionFootnotes",
            @"editorHorizontalInset", @"editorVerticalInset",
            @"editorWidthLimited", @"editorMaximumWidth", @"editorLineSpacing",
            @"editorOnRight", @"editorStyleName", @"editorShowWordCount",
            @"editorScrollsPastEnd", nil
        ];
    });
    return keys;
}

/// Editing commands that write Markdown syntax. They are unavailable in a
/// document whose kind is not Markdown, where they would corrupt the data.
NS_INLINE NSSet<NSString *> *MPMarkdownEditingActions(void)
{
    static NSSet *actions = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        actions = [NSSet setWithArray:@[
            @"convertToH1:", @"convertToH2:", @"convertToH3:",
            @"convertToH4:", @"convertToH5:", @"convertToH6:",
            @"convertToParagraph:", @"insertNewParagraph:",
            @"toggleStrong:", @"toggleEmphasis:", @"toggleInlineCode:",
            @"toggleStrikethrough:", @"toggleUnderline:", @"toggleHighlight:",
            @"toggleComment:", @"toggleLink:", @"toggleImage:",
            @"toggleOrderedList:", @"toggleUnorderedList:",
            @"toggleBlockquote:",
        ]];
    });
    return actions;
}

NS_INLINE NSString *MPRectStringForAutosaveName(NSString *name)
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *key = [NSString stringWithFormat:@"NSWindow Frame %@", name];
    NSString *rectString = [defaults objectForKey:key];
    return rectString;
}

// Collects everything native code needs to know about the preview's layout in
// one round trip: the reference nodes scroll syncing aligns on, the scrollable
// geometry, and the page background (used to tint the split view divider).
static NSString * const kMPPreviewMetricsScript =
    @"(function () {\n"
    @"  var selector = 'h1, h2, h3, h4, h5, h6, img:only-child';\n"
    @"  var nodes = document.querySelectorAll(selector);\n"
    @"  var headers = [];\n"
    @"  for (var i = 0; i < nodes.length; i++)\n"
    @"    headers.push(nodes[i].getBoundingClientRect().top + window.scrollY);\n"
    @"  var body = document.body;\n"
    @"  return {\n"
    @"    headers: headers,\n"
    @"    contentHeight: document.documentElement.scrollHeight,\n"
    @"    visibleHeight: window.innerHeight,\n"
    @"    background: body ? getComputedStyle(body).backgroundColor : ''\n"
    @"  };\n"
    @"})();";


@implementation NSURL (Convert)

- (NSString *)absoluteBaseURLString
{
    // Remove fragment (#anchor) and query string.
    NSString *base = self.absoluteString;
    base = [base componentsSeparatedByString:@"?"].firstObject;
    base = [base componentsSeparatedByString:@"#"].firstObject;
    return base;
}

@end


@implementation MPPreferences (Hoedown)
- (int)extensionFlags
{
    int flags = 0;
    if (self.extensionAutolink)
        flags |= HOEDOWN_EXT_AUTOLINK;
    if (self.extensionFencedCode)
        flags |= HOEDOWN_EXT_FENCED_CODE;
    if (self.extensionFootnotes)
        flags |= HOEDOWN_EXT_FOOTNOTES;
    if (self.extensionHighlight)
        flags |= HOEDOWN_EXT_HIGHLIGHT;
    if (!self.extensionIntraEmphasis)
        flags |= HOEDOWN_EXT_NO_INTRA_EMPHASIS;
    if (self.extensionQuote)
        flags |= HOEDOWN_EXT_QUOTE;
    if (self.extensionStrikethough)
        flags |= HOEDOWN_EXT_STRIKETHROUGH;
    if (self.extensionSuperscript)
        flags |= HOEDOWN_EXT_SUPERSCRIPT;
    if (self.extensionTables)
        flags |= HOEDOWN_EXT_TABLES;
    if (self.extensionUnderline)
        flags |= HOEDOWN_EXT_UNDERLINE;
    if (self.htmlMathJax)
        flags |= HOEDOWN_EXT_MATH;
    if (self.htmlMathJaxInlineDollar)
        flags |= HOEDOWN_EXT_MATH_EXPLICIT;
    return flags;
}

- (int)rendererFlags
{
    int flags = 0;
    if (self.htmlTaskList)
        flags |= HOEDOWN_HTML_USE_TASK_LIST;
    if (self.htmlLineNumbers)
        flags |= HOEDOWN_HTML_BLOCKCODE_LINE_NUMBERS;
    if (self.htmlHardWrap)
        flags |= HOEDOWN_HTML_HARD_WRAP;
    if (self.htmlCodeBlockAccessory == MPCodeBlockAccessoryCustom)
        flags |= HOEDOWN_HTML_BLOCKCODE_INFORMATION;
    return flags;
}
@end


@interface MPDocument ()
    <NSSplitViewDelegate, NSTextViewDelegate, WKNavigationDelegate,
     WKUIDelegate, MPAutosaving, MPPreviewBridgeDelegate, MPRendererDataSource,
     MPRendererDelegate>

typedef NS_ENUM(NSUInteger, MPWordCountType) {
    MPWordCountTypeWord,
    MPWordCountTypeCharacter,
    MPWordCountTypeCharacterNoSpaces,
};

@property (weak) IBOutlet NSToolbar *toolbar;
@property (weak) IBOutlet MPDocumentSplitView *splitView;
@property (weak) IBOutlet NSView *editorContainer;
@property (weak) IBOutlet MPEditorView *editor;
@property (weak) IBOutlet NSLayoutConstraint *editorPaddingBottom;
@property (weak) IBOutlet NSView *previewPlaceholder;
@property (strong) WKWebView *preview;
@property (strong) MPPreviewSchemeHandler *previewAssetHandler;
@property (strong) MPPreviewSchemeHandler *previewFileHandler;
@property (strong) MPPreviewBridge *previewBridge;
@property (strong) MPPreviewNavigationPolicy *navigationPolicy;
// The reader's link activations on a page whose own scripts run; consulted
// only while previewRunsScripts.
@property (strong) MPPreviewLinkActivations *linkActivations;
// Whether the page in the preview runs its own scripts (ADR-005). Set when a
// page is handed to the preview, from the document's kind.
@property BOOL previewRunsScripts;
@property (readwrite) BOOL pageScriptsAllowed;
// The reader's choice for this page, once made or read from the file; nil
// while the default (from the file's quarantine) applies. Written to the
// file after each save, so Save As takes it to the new file.
@property (strong) NSNumber *recordedScriptChoice;
@property (strong) NSURL *currentPreviewUrl;
@property (copy, nonatomic) NSString *untitledPreviewName;
@property (strong) NSColor *previewBackgroundColor;
@property CGFloat previewContentHeight;
@property CGFloat previewVisibleHeight;
@property (weak) IBOutlet NSPopUpButton *wordCountWidget;
@property (strong) IBOutlet MPToolbarController *toolbarController;
@property (copy, nonatomic) NSString *autosaveName;
@property (strong) HGMarkdownHighlighter *highlighter;
// Whether -setupEditor: has finished. Editor KVO and preference changes are
// ignored until then (and while it runs), so setup does not write back the
// values it is applying.
@property BOOL editorSetUp;
@property (strong) MPRenderer *renderer;
@property CGFloat previousSplitRatio;
@property BOOL manualRender;
@property BOOL copying;
@property BOOL printing;
@property BOOL shouldHandleBoundsChange;
@property BOOL isPreviewReady;
@property (strong) NSURL *currentBaseUrl;
@property CGFloat lastPreviewScrollTop;
// Where the page being loaded is settled: the reader's position when the
// render starts, or the last place they scrolled the old page to before the
// new one replaced it.
@property CGFloat restoreScrollTop;
// Whether the page being loaded has replaced the one on screen.
@property BOOL previewCommitted;
@property (nonatomic, readonly) BOOL needsHtml;
@property (nonatomic) NSUInteger totalWords;
@property (nonatomic) NSUInteger totalCharacters;
@property (nonatomic) NSUInteger totalCharactersNoSpaces;
@property (strong) NSMenuItem *wordsMenuItem;
@property (strong) NSMenuItem *charMenuItem;
@property (strong) NSMenuItem *charNoSpacesMenuItem;
@property (nonatomic) BOOL needsToUnregister;
// Set by -close. Replies from the preview's web process can arrive after it,
// and must not touch the editor or the window any more.
@property (nonatomic) BOOL closed;
@property (nonatomic) BOOL alreadyRenderingInWeb;
@property (nonatomic) BOOL renderToWebPending;
// Web process terminations since the text last changed, and whether the
// preview is showing why it gave up instead of the document.
@property (nonatomic) NSUInteger previewCrashCount;
@property (nonatomic) BOOL previewFailed;
// Scroll syncing aligns on the preview's measurements, which only exist
// once the page has been laid out and measured.
@property (nonatomic, readonly) BOOL previewMeasured;
@property (strong) NSArray<NSNumber *> *webViewHeaderLocations;
@property (strong) NSArray<NSNumber *> *editorHeaderLocations;
@property (nonatomic) BOOL inLiveScroll;

// Store file content in initializer until nib is loaded.
@property (copy) NSString *loadedString;

- (void)scaleWebview;
- (void)syncScrollers;
-(void) updateHeaderLocations;

@end

@implementation MPDocument

#pragma mark - Accessor

- (MPPreferences *)preferences
{
    return [MPPreferences sharedInstance];
}

- (NSString *)markdown
{
    return self.editor.string;
}

- (void)setMarkdown:(NSString *)markdown
{
    self.editor.string = markdown;
}

- (NSString *)html
{
    return self.renderer.currentHtml;
}

- (BOOL)toolbarVisible
{
    return self.windowForSheet.toolbar.visible;
}

- (BOOL)previewVisible
{
    return (self.preview.frame.size.width != 0.0);
}

- (BOOL)editorVisible
{
    return (self.editorContainer.frame.size.width != 0.0);
}

- (BOOL)needsHtml
{
    if (self.preferences.markdownManualRender)
        return NO;
    return (self.previewVisible || self.preferences.editorShowWordCount);
}

- (void)setTotalWords:(NSUInteger)value
{
    _totalWords = value;
    NSString *key = NSLocalizedString(@"WORDS_PLURAL_STRING", @"");
    NSInteger rule = kJJPluralFormRule.integerValue;
    self.wordsMenuItem.title =
        [JJPluralForm pluralStringForNumber:value withPluralForms:key
                            usingPluralRule:rule localizeNumeral:NO];
}

- (void)setTotalCharacters:(NSUInteger)value
{
    _totalCharacters = value;
    NSString *key = NSLocalizedString(@"CHARACTERS_PLURAL_STRING", @"");
    NSInteger rule = kJJPluralFormRule.integerValue;
    self.charMenuItem.title =
        [JJPluralForm pluralStringForNumber:value withPluralForms:key
                            usingPluralRule:rule localizeNumeral:NO];
}

- (void)setTotalCharactersNoSpaces:(NSUInteger)value
{
    _totalCharactersNoSpaces = value;
    NSString *key = NSLocalizedString(@"CHARACTERS_NO_SPACES_PLURAL_STRING",
                                      @"");
    NSInteger rule = kJJPluralFormRule.integerValue;
    self.charNoSpacesMenuItem.title =
        [JJPluralForm pluralStringForNumber:value withPluralForms:key
                            usingPluralRule:rule localizeNumeral:NO];
}

- (NSString *)untitledPreviewName
{
    // An unsaved document has only a directory to resolve its links against.
    // Its page gets a name inside that directory no real file will have.
    if (!_untitledPreviewName)
    {
        _untitledPreviewName = [NSString stringWithFormat:@".MacDown-%@.html",
                                [NSUUID UUID].UUIDString];
    }
    return _untitledPreviewName;
}

- (void)setAutosaveName:(NSString *)autosaveName
{
    _autosaveName = autosaveName;
    self.splitView.autosaveName = autosaveName;
}


#pragma mark - Override

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;

    self.isPreviewReady = NO;
    self.shouldHandleBoundsChange = YES;
    self.previousSplitRatio = -1.0;
    self.kindRegistry = [MPDocumentKindRegistry defaultRegistry];
    self.kind = [[MPMarkdownDocumentKind alloc] init];
    self.scriptPermissions = [[MPPageScriptPermissions alloc] init];
    self.pageScriptsAllowed = YES;

    return self;
}

- (NSString *)windowNibName
{
    return @"MPDocument";
}

- (void)windowControllerDidLoadNib:(NSWindowController *)controller
{
    [super windowControllerDidLoadNib:controller];
    [self setupPreview];

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    // All files use their absolute path to keep their window states.
    NSString *autosaveName = kMPDefaultAutosaveName;
    if (self.fileURL)
        autosaveName = self.fileURL.absoluteString;
    controller.window.frameAutosaveName = autosaveName;
    self.autosaveName = autosaveName;

    // Perform initial resizing manually because for some reason untitled
    // documents do not pick up the autosaved frame automatically in 10.10.
    NSString *rectString = MPRectStringForAutosaveName(autosaveName);
    if (!rectString)
        rectString = MPRectStringForAutosaveName(kMPDefaultAutosaveName);
    if (rectString)
        [controller.window setFrameFromString:rectString];

    self.highlighter =
        [[HGMarkdownHighlighter alloc] initWithTextView:self.editor
                                           waitInterval:0.0];
    self.renderer = [[MPRenderer alloc] init];
    self.renderer.dataSource = self;
    self.renderer.delegate = self;

    for (NSString *key in MPEditorPreferencesToObserve())
    {
        [defaults addObserver:self forKeyPath:key
                      options:NSKeyValueObservingOptionNew context:NULL];
    }
    for (NSString *key in MPEditorKeysToObserve())
    {
        [self.editor addObserver:self forKeyPath:key
                         options:NSKeyValueObservingOptionNew context:NULL];
    }

    self.editor.postsFrameChangedNotifications = YES;
    self.preview.postsFrameChangedNotifications = YES;

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(editorTextDidChange:)
                   name:NSTextDidChangeNotification object:self.editor];
    [center addObserver:self selector:@selector(userDefaultsDidChange:)
                   name:NSUserDefaultsDidChangeNotification
                 object:[NSUserDefaults standardUserDefaults]];
    [center addObserver:self selector:@selector(editorBoundsDidChange:)
                   name:NSViewBoundsDidChangeNotification
                 object:self.editor.enclosingScrollView.contentView];
    [center addObserver:self selector:@selector(editorFrameDidChange:)
                   name:NSViewFrameDidChangeNotification object:self.editor];
    [center addObserver:self selector:@selector(didRequestEditorReload:)
                   name:MPDidRequestEditorSetupNotification object:nil];
    [center addObserver:self selector:@selector(didRequestPreviewReload:)
                   name:MPDidRequestPreviewRenderNotification object:nil];
    [center addObserver:self selector:@selector(willStartLiveScroll:)
                   name:NSScrollViewWillStartLiveScrollNotification
                 object:self.editor.enclosingScrollView];
    [center addObserver:self selector:@selector(didEndLiveScroll:)
                   name:NSScrollViewDidEndLiveScrollNotification
                 object:self.editor.enclosingScrollView];
    [center addObserver:self selector:@selector(previewFrameDidChange:)
                   name:NSViewFrameDidChangeNotification object:self.preview];

    self.needsToUnregister = YES;

    self.wordsMenuItem = [[NSMenuItem alloc] initWithTitle:@"" action:NULL
                                             keyEquivalent:@""];
    self.charMenuItem = [[NSMenuItem alloc] initWithTitle:@"" action:NULL
                                            keyEquivalent:@""];
    self.charNoSpacesMenuItem = [[NSMenuItem alloc] initWithTitle:@""
                                                           action:NULL
                                                    keyEquivalent:@""];

    NSPopUpButton *wordCountWidget = self.wordCountWidget;
    [wordCountWidget removeAllItems];
    [wordCountWidget.menu addItem:self.wordsMenuItem];
    [wordCountWidget.menu addItem:self.charMenuItem];
    [wordCountWidget.menu addItem:self.charNoSpacesMenuItem];
    [wordCountWidget selectItemAtIndex:self.preferences.editorWordCountType];
    wordCountWidget.alphaValue = 0.9;
    wordCountWidget.hidden = !self.preferences.editorShowWordCount;
    wordCountWidget.enabled = NO;

    // These needs to be queued until after the window is shown, so that editor
    // can have the correct dimention for size-limiting and stuff. See
    // https://github.com/uranusjr/macdown/issues/236
    [[NSOperationQueue mainQueue] addOperationWithBlock:^{
        [self setupEditor:nil];
        [self redrawDivider];
        [self reloadFromLoadedString];
    }];
    [self updateToolbarAvailability];
}

- (BOOL)isActionAvailable:(SEL)action
{
    if (self.kind.isMarkdown)
        return YES;
    return ![MPMarkdownEditingActions()
        containsObject:NSStringFromSelector(action)];
}

- (void)updateToolbarAvailability
{
    __weak MPDocument *weakSelf = self;
    [self.toolbarController updateItemAvailability:^BOOL(SEL action) {
        return [weakSelf isActionAvailable:action];
    }];
}

- (void)reloadFromLoadedString
{
    if (self.loadedString && self.editor && self.renderer && self.highlighter)
    {
        self.editor.string = self.loadedString;
        self.loadedString = nil;
        [self.renderer parseAndRenderNow];
        if (self.kind.isMarkdown)
            [self.highlighter parseAndHighlightNow];
    }
}

- (void)close
{
    if (self.needsToUnregister) 
    {
        // Close can be called multiple times, but this can only be done once.
        // http://www.cocoabuilder.com/archive/cocoa/240166-nsdocument-close-method-calls-itself.html
        self.needsToUnregister = NO;
        self.closed = YES;

        // Need to cleanup these so that callbacks won't crash the app.
        [self.highlighter deactivate];
        self.highlighter.targetTextView = nil;
        self.highlighter = nil;
        self.renderer = nil;
        [self.previewBridge invalidate];
        self.preview.navigationDelegate = nil;
        [self.preview stopLoading];

        [[NSNotificationCenter defaultCenter] removeObserver:self];

        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

        for (NSString *key in MPEditorPreferencesToObserve())
            [defaults removeObserver:self forKeyPath:key];
        for (NSString *key in MPEditorKeysToObserve())
            [self.editor removeObserver:self forKeyPath:key];
    }

    [super close];
}

+ (BOOL)autosavesInPlace
{
    return YES;
}

+ (NSArray *)writableTypes
{
    return @[@"net.daringfireball.markdown", UTTypeJSON.identifier,
             UTTypeYAML.identifier, UTTypeHTML.identifier];
}

// A document saves as its own kind: a JSON file is never offered as Markdown,
// nor a Markdown file as YAML.
- (NSArray *)writableTypesForSaveOperation:(NSSaveOperationType)saveOperation
{
    return @[self.kind.typeIdentifier];
}

- (BOOL)isDocumentEdited
{
    // Prevent save dialog on an unnamed, empty document. The file will still
    // show as modified (because it is), but no save dialog will be presented
    // when the user closes it.
    if (!self.presentedItemURL && !self.editor.string.length)
        return NO;
    return [super isDocumentEdited];
}

- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName
             error:(NSError *__autoreleasing *)outError
{
    if (self.preferences.editorEnsuresNewlineAtEndOfFile)
    {
        NSCharacterSet *newline = [NSCharacterSet newlineCharacterSet];
        NSString *text = self.editor.string;
        NSUInteger end = text.length;
        if (end && ![newline characterIsMember:[text characterAtIndex:end - 1]])
        {
            NSRange selection = self.editor.selectedRange;
            [self.editor insertText:@"\n" replacementRange:NSMakeRange(end, 0)];
            self.editor.selectedRange = selection;
        }
    }
    return [super writeToURL:url ofType:typeName error:outError];
}

- (NSData *)dataOfType:(NSString *)typeName error:(NSError **)outError
{
    return [self.editor.string dataUsingEncoding:NSUTF8StringEncoding];
}

- (BOOL)readFromURL:(NSURL *)url ofType:(NSString *)typeName
              error:(NSError **)outError
{
    // Decided before the text is read, so the first render already obeys it.
    // A revert reads the file's choice again.
    self.recordedScriptChoice =
        [self.scriptPermissions recordedChoiceForFileAtURL:url];
    self.pageScriptsAllowed =
        [self.scriptPermissions scriptsAllowedForFileAtURL:url];
    return [super readFromURL:url ofType:typeName error:outError];
}

- (BOOL)writeSafelyToURL:(NSURL *)url ofType:(NSString *)typeName
        forSaveOperation:(NSSaveOperationType)saveOperation
                   error:(NSError **)outError
{
    if (![super writeSafelyToURL:url ofType:typeName
                forSaveOperation:saveOperation error:outError])
        return NO;
    // Save As and Save To write a new file, which has none of the original's
    // attributes; the reader's choice goes with it. (An in-place save keeps
    // the file's attributes already; writing the same value is harmless.)
    // Failing to keep it does not fail the save: the text is written, and
    // the choice still applies until the document closes.
    NSNumber *choice = self.recordedScriptChoice;
    if (choice && self.kind.previewPage.runsScripts)
        [self.scriptPermissions recordScriptsAllowed:choice.boolValue
                                        forFileAtURL:url error:NULL];
    return YES;
}

- (BOOL)readFromData:(NSData *)data ofType:(NSString *)typeName
               error:(NSError **)outError
{
    NSString *content = [[NSString alloc] initWithData:data
                                              encoding:NSUTF8StringEncoding];
    if (!content)
        return NO;

    id<MPDocumentKind> kind = [self.kindRegistry kindForTypeIdentifier:typeName];
    BOOL kindChanged = kind.isMarkdown != self.kind.isMarkdown
        || ![kind.typeIdentifier isEqualToString:self.kind.typeIdentifier];
    self.kind = kind;
    if (kindChanged && self.editorSetUp)
    {
        // Read again after the window was set up (revert to a file whose
        // type changed on disk): bring the editor in line with the new kind.
        [self setupEditor:nil];
        [self updateToolbarAvailability];
    }

    self.loadedString = content;
    [self reloadFromLoadedString];
    return YES;
}

- (BOOL)prepareSavePanel:(NSSavePanel *)savePanel
{
    savePanel.extensionHidden = NO;
    if (self.fileURL && self.fileURL.isFileURL)
    {
        NSString *path = self.fileURL.path;

        // Use path of parent directory if this is a file. Otherwise this is it.
        BOOL isDir = NO;
        BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path
                                                           isDirectory:&isDir];
        if (!exists || !isDir)
            path = [path stringByDeletingLastPathComponent];

        savePanel.directoryURL = [NSURL fileURLWithPath:path];
    }
    else
    {
        // Suggest a file name for new documents.
        NSString *fileName = self.presumedFileName;
        if (fileName && ![fileName hasExtension:@"md"])
        {
            fileName = [fileName stringByAppendingPathExtension:@"md"];
            savePanel.nameFieldStringValue = fileName;
        }
    }
    
    // The document's own type, so each of its extensions (md and markdown;
    // json; yaml and yml) is accepted without a prompt.
    UTType *type = [UTType typeWithIdentifier:self.kind.typeIdentifier];
    if (type)
        savePanel.allowedContentTypes = @[type];
    savePanel.allowsOtherFileTypes = YES; // Allow all extensions.
    
    return [super prepareSavePanel:savePanel];
}

- (NSPrintInfo *)printInfo
{
    NSPrintInfo *info = [super printInfo];
    if (!info)
        info = [[NSPrintInfo sharedPrintInfo] copy];
    info.horizontalPagination = NSAutoPagination;
    info.verticalPagination = NSAutoPagination;
    info.verticallyCentered = NO;
    info.topMargin = 50.0;
    info.leftMargin = 0.0;
    info.rightMargin = 0.0;
    info.bottomMargin = 50.0;
    return info;
}

- (NSPrintOperation *)printOperationWithSettings:(NSDictionary *)printSettings
                                           error:(NSError *__autoreleasing *)e
{
    NSPrintInfo *info = [self.printInfo copy];
    [info.dictionary addEntriesFromDictionary:printSettings];

    NSPrintOperation *op = [self.preview printOperationWithPrintInfo:info];
    // WKWebView hands back a print view with no size, which prints nothing.
    op.view.frame = self.preview.bounds;
    return op;
}

- (void)printDocumentWithSettings:(NSDictionary *)printSettings
                   showPrintPanel:(BOOL)showPrintPanel delegate:(id)delegate
                 didPrintSelector:(SEL)selector contextInfo:(void *)contextInfo
{
    self.printing = YES;

    // The caller's callback is -document:didPrint:contextInfo:; arguments 2-4
    // are the document, the result and the caller's context (0 and 1 are self
    // and _cmd). The document and result are filled in when printing ends.
    NSInvocation *invocation = nil;
    NSMethodSignature *signature = [delegate methodSignatureForSelector:selector];
    if (delegate && selector && signature)
    {
        invocation = [NSInvocation invocationWithMethodSignature:signature];
        invocation.target = delegate;
        invocation.selector = selector;
        [invocation setArgument:&contextInfo atIndex:4];
        [invocation retainArguments];
    }
    // The invocation rides through a void * until -document:didPrint:context:
    // takes ownership back.
    [super printDocumentWithSettings:printSettings
                      showPrintPanel:showPrintPanel delegate:self
                    didPrintSelector:@selector(document:didPrint:context:)
                         contextInfo:(__bridge_retained void *)invocation];
}

- (BOOL)validateUserInterfaceItem:(id<NSValidatedUserInterfaceItem>)item
{
    BOOL result = [super validateUserInterfaceItem:item];
    SEL action = item.action;
    if (![self isActionAvailable:action])
        return NO;
    if (action == @selector(toggleAllowJavaScript:))
    {
        // Shown for every document, so it is findable; usable only for a
        // page, whose scripts are the only ones it governs.
        BOOL applies = self.kind.previewPage.runsScripts;
        if ([(id)item isKindOfClass:[NSMenuItem class]])
        {
            NSMenuItem *it = (NSMenuItem *)item;
            it.state = applies && self.pageScriptsAllowed ?
                NSControlStateValueOn : NSControlStateValueOff;
            it.toolTip = applies ? nil : NSLocalizedString(
                @"Applies to HTML documents, whose pages can run their own "
                @"scripts.",
                @"Allow JavaScript menu item: why it is unavailable");
        }
        return applies;
    }
    if (action == @selector(toggleToolbar:))
    {
        NSMenuItem *it = ((NSMenuItem *)item);
        it.title = self.toolbarVisible ?
            NSLocalizedString(@"Hide Toolbar",
                              @"Toggle reveal toolbar") :
            NSLocalizedString(@"Show Toolbar",
                              @"Toggle reveal toolbar");
    }
    else if (action == @selector(togglePreviewPane:))
    {
        NSMenuItem *it = ((NSMenuItem *)item);
        it.hidden = (!self.previewVisible && self.previousSplitRatio < 0.0);
        it.title = self.previewVisible ?
            NSLocalizedString(@"Hide Preview Pane",
                              @"Toggle preview pane menu item") :
            NSLocalizedString(@"Restore Preview Pane",
                              @"Toggle preview pane menu item");

    }
    else if (action == @selector(toggleEditorPane:))
    {
        NSMenuItem *it = (NSMenuItem*)item;
        it.title = self.editorVisible ?
        NSLocalizedString(@"Hide Editor Pane",
                          @"Toggle editor pane menu item") :
        NSLocalizedString(@"Restore Editor Pane",
                          @"Toggle editor pane menu item");
    }
    return result;
}


#pragma mark - NSSplitViewDelegate

- (void)splitViewDidResizeSubviews:(NSNotification *)notification
{
    [self redrawDivider];
    self.editor.editable = self.editorVisible;
}


#pragma mark - NSTextViewDelegate

- (BOOL)textView:(NSTextView *)textView doCommandBySelector:(SEL)commandSelector
{
    if (commandSelector == @selector(insertTab:))
        return ![self textViewShouldInsertTab:textView];
    else if (commandSelector == @selector(insertBacktab:))
        return ![self textViewShouldInsertBacktab:textView];
    else if (commandSelector == @selector(insertNewline:))
        return ![self textViewShouldInsertNewline:textView];
    else if (commandSelector == @selector(deleteBackward:))
        return ![self textViewShouldDeleteBackward:textView];
    else if (commandSelector == @selector(moveToLeftEndOfLine:))
        return ![self textViewShouldMoveToLeftEndOfLine:textView];
    return NO;
}

- (BOOL)textView:(NSTextView *)textView shouldChangeTextInRange:(NSRange)range
                                              replacementString:(NSString *)str
{
    // Ignore if this originates from an IM marked text commit event.
    if (NSIntersectionRange(textView.markedRange, range).length)
        return YES;

    if (self.preferences.editorCompleteMatchingCharacters)
    {
        BOOL strikethrough = self.preferences.extensionStrikethough;
        if ([textView completeMatchingCharactersForTextInRange:range
                                                    withString:str
                                          strikethroughEnabled:strikethrough])
            return NO;
    }
    
	// For every change, set the typing attributes
	if (range.location > 0) {
		NSRange prevRange = range;
		prevRange.location -= 1;
		prevRange.length = 1;

		NSDictionary *attr = [[textView attributedString] fontAttributesInRange:prevRange];
		[textView setTypingAttributes:attr];
	}

    return YES;
}

#pragma mark - Fake NSTextViewDelegate

- (BOOL)textViewShouldInsertTab:(NSTextView *)textView
{
    if (textView.selectedRange.length != 0)
    {
        [self indent:nil];
        return NO;
    }
    else if (self.preferences.editorConvertTabs)
    {
        [textView insertSpacesForTab];
        return NO;
    }
    return YES;
}

- (BOOL)textViewShouldInsertBacktab:(NSTextView *)textView
{
    [self unindent:nil];
    return NO;
}

- (BOOL)textViewShouldInsertNewline:(NSTextView *)textView
{
    if ([textView insertMappedContent])
        return NO;

    BOOL inserts = self.preferences.editorInsertPrefixInBlock
        && self.kind.isMarkdown;
    if (inserts && [textView completeNextListItem:
            self.preferences.editorAutoIncrementNumberedLists])
        return NO;
    if (inserts && [textView completeNextBlockquoteLine])
        return NO;
    if ([textView completeNextIndentedLine])
        return NO;
    return YES;
}

- (BOOL)textViewShouldDeleteBackward:(NSTextView *)textView
{
    NSRange selectedRange = textView.selectedRange;
    if (self.preferences.editorCompleteMatchingCharacters)
    {
        NSUInteger location = selectedRange.location;
        if ([textView deleteMatchingCharactersAround:location])
            return NO;
    }
    if (self.preferences.editorConvertTabs && !selectedRange.length)
    {
        NSUInteger location = selectedRange.location;
        if ([textView unindentForSpacesBefore:location])
            return NO;
    }
    return YES;
}

- (BOOL)textViewShouldMoveToLeftEndOfLine:(NSTextView *)textView
{
    if (!self.preferences.editorSmartHome)
        return YES;
    NSUInteger cur = textView.selectedRange.location;
    NSUInteger location =
        [textView.string locationOfFirstNonWhitespaceCharacterInLineBefore:cur];
    if (location == cur || cur == 0)
        return YES;
    else if (cur >= textView.string.length)
        cur = textView.string.length - 1;

    // We don't want to jump rows when the line is wrapped. (#103)
    // If the line is wrapped, the target will be higher than the current glyph.
    NSLayoutManager *manager = textView.layoutManager;
    NSTextContainer *container = textView.textContainer;
    NSRect targetRect =
        [manager boundingRectForGlyphRange:NSMakeRange(location, 1)
                           inTextContainer:container];
    NSRect currentRect =
        [manager boundingRectForGlyphRange:NSMakeRange(cur, 1)
                           inTextContainer:container];
    if (targetRect.origin.y != currentRect.origin.y)
        return YES;

    textView.selectedRange = NSMakeRange(location, 0);
    return NO;
}


#pragma mark - WKUIDelegate

// A page whose own scripts run may ask for the camera or microphone; the
// preview never grants either. Other UI requests (window.open, alert, file
// pickers) go unanswered because this delegate does not implement them.
- (void)webView:(WKWebView *)webView
        requestMediaCapturePermissionForOrigin:(WKSecurityOrigin *)origin
        initiatedByFrame:(WKFrameInfo *)frame type:(WKMediaCaptureType)type
        decisionHandler:(void (^)(WKPermissionDecision))decisionHandler
{
    decisionHandler(WKPermissionDecisionDeny);
}


#pragma mark - WKNavigationDelegate

// MathJax is in the page only for Markdown with the preference on; only
// then does rendering wait for the bridge to report it finished.
- (BOOL)previewWaitsForMathJax
{
    return self.kind.isMarkdown && self.preferences.htmlMathJax;
}

- (void)webView:(WKWebView *)webView
        decidePolicyForNavigationAction:(WKNavigationAction *)action
        decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler
{
    // A nil target frame is a link that asked for a new window; treat it as a
    // navigation of the page itself.
    WKFrameInfo *frame = action.targetFrame;
    BOOL isMainFrame = !frame || frame.isMainFrame;
    // Where the page's own scripts run, a link activation may be a scripted
    // .click(); it is the reader's only if the bridge saw the reader make it.
    BOOL byUser = YES;
    if (self.previewRunsScripts && isMainFrame
            && action.navigationType == WKNavigationTypeLinkActivated)
        byUser = [self.linkActivations
                  consumeActivationOfURL:action.request.URL];
    MPPreviewNavigationDecision *decision =
        [self.navigationPolicy decisionForURL:action.request.URL
                               navigationType:action.navigationType
                                  isMainFrame:isMainFrame
                            sourceIsMainFrame:action.sourceFrame.isMainFrame
                              activatedByUser:byUser
                                   currentURL:self.currentPreviewUrl];
    switch (decision.action)
    {
        case MPPreviewNavigationActionAllow:
            decisionHandler(WKNavigationActionPolicyAllow);
            return;
        case MPPreviewNavigationActionOpen:
            [self openOrCreateFileForUrl:decision.targetURL];
            break;
        case MPPreviewNavigationActionReveal:
        {
            // Never launch code from a link in a document (#1050).
            NSWorkspace *workspace = [NSWorkspace sharedWorkspace];
            [workspace activateFileViewerSelectingURLs:@[decision.targetURL]];
            break;
        }
        case MPPreviewNavigationActionCancel:
            break;
    }
    decisionHandler(WKNavigationActionPolicyCancel);
}

- (void)webView:(WKWebView *)webView
        didCommitNavigation:(WKNavigation *)navigation
{
    self.previewCommitted = YES;
}

- (void)webView:(WKWebView *)webView
        didFinishNavigation:(WKNavigation *)navigation
{
    // If the page carries MathJax, rendering completes when the bridge
    // reports MathJax has finished typesetting.
    if (!self.previewWaitsForMathJax)
        [self previewDidFinishRendering];
    [self previewDidFinishLoading];
}

- (void)webView:(WKWebView *)webView
        didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    [self previewDidFinishRendering];
    [self previewDidFinishLoading];
}

- (void)webView:(WKWebView *)webView
        didFailProvisionalNavigation:(WKNavigation *)navigation
        withError:(NSError *)error
{
    [self previewDidFinishRendering];
    [self previewDidFinishLoading];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
    // The page's process is gone; render into a fresh one, a bounded number
    // of times. Past that, say so in the preview and wait for an edit.
    self.alreadyRenderingInWeb = NO;
    self.renderToWebPending = NO;
    self.previewCrashCount += 1;
    if (self.previewCrashCount <= kMPPreviewCrashRetryLimit)
        [self.renderer parseAndRenderNow];
    else
        [self showPreviewFailure];
}

- (void)showPreviewFailure
{
    self.previewFailed = YES;
    NSString *title = NSLocalizedString(@"The preview stopped working",
                                        @"Preview failure page: title");
    NSString *detail = NSLocalizedString(
        @"The process that draws the preview quit each time it showed this "
        @"document, so MacDown stopped trying. Your text is safe. The preview "
        @"tries again as soon as you edit the document.",
        @"Preview failure page: what happened and what to do");
    NSString *html = [NSString stringWithFormat:
        @"<!DOCTYPE html><html><head><meta charset=\"utf-8\"><style>"
        @"body { font: 13px -apple-system, sans-serif; margin: 2em; "
        @"color: #555; } h1 { font-size: 1.3em; color: #333; }"
        @"@media (prefers-color-scheme: dark) { body { color: #bbb; "
        @"background: #1e1e1e; } h1 { color: #ddd; } }"
        @"</style></head><body role=\"alert\"><h1>%@</h1><p>%@</p>"
        @"</body></html>", title, detail];
    NSURL *url = self.currentPreviewUrl
        ?: [self previewUrlForBaseUrl:self.preferences.htmlDefaultDirectoryUrl];
    // The failure page is MacDown's own, under the strict policy.
    self.previewRunsScripts = NO;
    [self.linkActivations reset];
    [self.previewFileHandler setPageHTML:html forURL:url];
    self.currentPreviewUrl = url;
    [self.preview loadRequest:[NSURLRequest requestWithURL:url]];
}


#pragma mark - MPPreviewBridgeDelegate

- (void)previewBridgeDidReportUserActivationOfURL:(NSURL *)url
{
    if (self.previewRunsScripts)
        [self.linkActivations recordActivationOfURL:url];
}

- (void)previewBridgeDidReceiveEvent:(MPPreviewBridgeEvent)event
                               value:(CGFloat)value
{
    switch (event)
    {
        case MPPreviewBridgeEventMathJaxEnd:
            // Without MathJax in the page, rendering finished with the load;
            // the event can only come from the page's own script.
            if (self.previewWaitsForMathJax)
                [self previewDidFinishRendering];
            break;
        case MPPreviewBridgeEventScroll:
            // A native scroll is where the app put the page, not where the
            // reader left it. With sync off the only native scroll is the
            // restore after a render, which runs before images and MathJax
            // have laid out and so can come back clamped; its message can
            // arrive after the load has finished. It must never replace the
            // reader's position. With sync on it is the synced position,
            // kept so the next render starts there.
            if (self.preferences.editorSyncScrolling
                    && !self.alreadyRenderingInWeb)
                self.lastPreviewScrollTop = value;
            break;
        case MPPreviewBridgeEventUserScroll:
            // Between commit and finish the page being loaded is laying out
            // (and may clamp); its scrolls are not the reader's.
            if (self.alreadyRenderingInWeb && self.previewCommitted)
                break;
            self.lastPreviewScrollTop = value;
            // The old page is still on screen: this is where the reader
            // wants the page being loaded to settle.
            if (self.alreadyRenderingInWeb)
                self.restoreScrollTop = value;
            if (self.preferences.editorSyncScrolling)
                [self syncEditorToPreviewScrollTop:value];
            break;
    }
}

#pragma mark - MPRendererDataSource

- (BOOL)rendererLoading {
    return self.preview.loading;
}
    
- (NSString *)rendererMarkdown:(MPRenderer *)renderer
{
    return self.editor.string;
}

- (NSString *)rendererHTMLTitle:(MPRenderer *)renderer
{
    NSString *n = self.fileURL.lastPathComponent.stringByDeletingPathExtension;
    return n ? n : @"";
}

- (id<MPDocumentKind>)rendererDocumentKind:(MPRenderer *)renderer
{
    return self.kind;
}


#pragma mark - MPRendererDelegate

- (int)rendererExtensions:(MPRenderer *)renderer
{
    return self.preferences.extensionFlags;
}

- (BOOL)rendererHasSmartyPants:(MPRenderer *)renderer
{
    return self.preferences.extensionSmartyPants;
}

- (BOOL)rendererRendersTOC:(MPRenderer *)renderer
{
    return self.preferences.htmlRendersTOC;
}

- (NSString *)rendererStyleName:(MPRenderer *)renderer
{
    return self.preferences.htmlStyleName;
}

- (BOOL)rendererDetectsFrontMatter:(MPRenderer *)renderer
{
    return self.preferences.htmlDetectFrontMatter;
}

- (BOOL)rendererHasSyntaxHighlighting:(MPRenderer *)renderer
{
    return self.preferences.htmlSyntaxHighlighting;
}

- (BOOL)rendererHasMermaid:(MPRenderer *)renderer
{
    return self.preferences.htmlMermaid;
}

- (BOOL)rendererHasGraphviz:(MPRenderer *)renderer
{
    return self.preferences.htmlGraphviz;
}

- (MPCodeBlockAccessoryType)rendererCodeBlockAccesory:(MPRenderer *)renderer
{
    return self.preferences.htmlCodeBlockAccessory;
}

- (BOOL)rendererHasMathJax:(MPRenderer *)renderer
{
    return self.preferences.htmlMathJax;
}

- (NSString *)rendererHighlightingThemeName:(MPRenderer *)renderer
{
    return self.preferences.htmlHighlightingThemeName;
}

- (void)renderer:(MPRenderer *)renderer didProduceHTMLOutput:(NSString *)html
{
    if (self.alreadyRenderingInWeb)
    {
        self.renderToWebPending = YES;
        return;
    }
    
    if (self.printing)
        return;
    
    self.alreadyRenderingInWeb = YES;
    self.previewFailed = NO;

    // Delayed copying for -copyHtml.
    if (self.copying)
    {
        self.copying = NO;
        NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
        [pasteboard clearContents];
        [pasteboard writeObjects:@[self.renderer.currentHtml]];
    }

    NSURL *baseUrl = self.fileURL;
    if (!baseUrl)   // Unsaved doument; just use the default URL.
        baseUrl = self.preferences.htmlDefaultDirectoryUrl;

    self.manualRender = self.preferences.markdownManualRender;


    // Reload the page if there's not valid tree to work with.
    NSURL *previewUrl = [self previewUrlForBaseUrl:baseUrl];
    if (self.currentPreviewUrl && ![self.currentPreviewUrl isEqual:previewUrl])
        [self.previewFileHandler setPageHTML:nil forURL:self.currentPreviewUrl];

    // A document that is itself a page is shown as written. One whose
    // scripts run gets the scripted-page policy and may load local files
    // only from its own folder (ADR-005). One whose scripts the reader has
    // turned off gets the same page policy without scripts (ADR-006);
    // everything else keeps the strict policy. Where no script runs, the
    // page reads any file it references, as Markdown does.
    id<MPPreviewPage> page = self.kind.previewPage;
    BOOL runsScripts = page.runsScripts && self.pageScriptsAllowed;
    self.previewRunsScripts = runsScripts;
    [self.linkActivations reset];
    if (runsScripts)
    {
        NSURL *folder = self.fileURL.URLByDeletingLastPathComponent;
        [self.previewFileHandler setAllowedRoots:folder ? @[folder] : @[]];
    }
    else
    {
        [self.previewFileHandler setAllowedRoots:nil];
    }
    NSString *policy = kMPPreviewContentSecurityPolicy;
    if (runsScripts)
        policy = kMPPreviewScriptedPageContentSecurityPolicy;
    else if (page)
        policy = kMPPreviewStaticPageContentSecurityPolicy;
    [self.previewFileHandler setPageHTML:html forURL:previewUrl
                   contentSecurityPolicy:policy];
    self.previewBridge.providesRootFontSize = !page;
    self.previewBridge.reportsLinkActivations = runsScripts;
    self.restoreScrollTop = self.lastPreviewScrollTop;
    self.previewCommitted = NO;
    [self.previewBridge prepareForLoadRestoringScrollTop:
        self.restoreScrollTop];
    [self.preview loadRequest:[NSURLRequest requestWithURL:previewUrl]];
    self.currentBaseUrl = baseUrl;
    self.currentPreviewUrl = previewUrl;
}


#pragma mark - Notification handler

- (void)editorTextDidChange:(NSNotification *)notification
{
    // The edit may have removed whatever made the preview's process quit.
    self.previewCrashCount = 0;
    if (self.needsHtml)
        [self.renderer parseAndRenderLater];
}

- (void)userDefaultsDidChange:(NSNotification *)notification
{
    MPRenderer *renderer = self.renderer;

    // Force update if we're switching from manual to auto, or renderer settings
    // changed.
    int rendererFlags = self.preferences.rendererFlags;
    if ((!self.preferences.markdownManualRender && self.manualRender)
            || renderer.rendererFlags != rendererFlags)
    {
        renderer.rendererFlags = rendererFlags;
        [renderer parseAndRenderLater];
    }
    else
    {
        [renderer parseIfPreferencesChanged];
        [renderer renderIfPreferencesChanged];
    }
}

- (void)editorFrameDidChange:(NSNotification *)notification
{
    if (self.preferences.editorWidthLimited)
        [self adjustEditorInsets];
}

- (void)willStartLiveScroll:(NSNotification *)notification
{
    [self updateHeaderLocations];
    _inLiveScroll = YES;
}

-(void)didEndLiveScroll:(NSNotification *)notification
{
    _inLiveScroll = NO;
}

- (void)editorBoundsDidChange:(NSNotification *)notification
{
    if (!self.shouldHandleBoundsChange)
        return;

    if (self.preferences.editorSyncScrolling)
    {
        @synchronized(self) {
            self.shouldHandleBoundsChange = NO;
            if(!_inLiveScroll){
                [self updateHeaderLocations];
            }
            
            [self syncScrollers];
            self.shouldHandleBoundsChange = YES;
        }
    }
}

- (void)didRequestEditorReload:(NSNotification *)notification
{
    NSString *key =
        notification.userInfo[MPDidRequestEditorSetupNotificationKeyName];
    [self setupEditor:key];
}

- (void)didRequestPreviewReload:(NSNotification *)notification
{
    [self render:nil];
}

- (void)previewFrameDidChange:(NSNotification *)notification
{
    // The page reflows when the preview resizes; re-measure what scroll
    // syncing aligns on.
    if (!self.isPreviewReady || !self.previewVisible)
        return;
    [self refreshPreviewMetrics:^(MPDocument *document) {
        if (document.preferences.editorSyncScrolling)
            [document syncScrollers];
    }];
}


#pragma mark - KVO

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context
{
    if (object == self.editor)
    {
        if (!self.editorSetUp)
            return;
        id value = change[NSKeyValueChangeNewKey];
        NSString *preferenceKey = MPEditorPreferenceKeyWithValueKey(keyPath);
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        [defaults setObject:value forKey:preferenceKey];
    }
    else if (object == [NSUserDefaults standardUserDefaults])
    {
        if (self.editorSetUp)
            [self setupEditor:keyPath];
        [self redrawDivider];
    }
}


#pragma mark - IBAction

- (IBAction)copyHtml:(id)sender
{
    // Dis-select things in the preview so that it's more obvious we're NOT
    // respecting the selection range.
    [self.preview evaluateJavaScript:@"window.getSelection().removeAllRanges();"
                             inFrame:nil
                      inContentWorld:MPPreviewBridge.contentWorld
                   completionHandler:nil];

    // If the preview is hidden, the HTML are not updating on text change.
    // Perform one extra rendering so that the HTML is up to date, and do the
    // copy in the rendering callback.
    if (!self.needsHtml)
    {
        self.copying = YES;
        [self.renderer parseAndRenderNow];
        return;
    }
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard clearContents];
    [pasteboard writeObjects:@[self.renderer.currentHtml]];
}

- (IBAction)exportHtml:(id)sender
{
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.allowedFileTypes = @[@"html"];
    if (self.presumedFileName)
        panel.nameFieldStringValue = self.presumedFileName;

    MPExportPanelAccessoryViewController *controller =
        [[MPExportPanelAccessoryViewController alloc] init];
    controller.stylesIncluded = (BOOL)self.preferences.htmlStyleName;
    controller.highlightingIncluded = self.preferences.htmlSyntaxHighlighting;
    panel.accessoryView = controller.view;

    NSWindow *w = self.windowForSheet;
    [panel beginSheetModalForWindow:w completionHandler:^(NSInteger result) {
        if (result != NSFileHandlingPanelOKButton)
            return;
        BOOL styles = controller.stylesIncluded;
        BOOL highlighting = controller.highlightingIncluded;
        NSString *html = [self.renderer HTMLForExportWithStyles:styles
                                                   highlighting:highlighting];
        [html writeToURL:panel.URL atomically:NO encoding:NSUTF8StringEncoding
                   error:NULL];
    }];
}

- (IBAction)exportPdf:(id)sender
{
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.allowedFileTypes = @[@"pdf"];
    if (self.presumedFileName)
        panel.nameFieldStringValue = self.presumedFileName;
    
    NSWindow *w = nil;
    NSArray *windowControllers = self.windowControllers;
    if (windowControllers.count > 0)
        w = [windowControllers[0] window];

    [panel beginSheetModalForWindow:w completionHandler:^(NSInteger result) {
        if (result != NSFileHandlingPanelOKButton)
            return;

        NSDictionary *settings = @{
            NSPrintJobDisposition: NSPrintSaveJob,
            NSPrintJobSavingURL: panel.URL,
        };
        [self printDocumentWithSettings:settings showPrintPanel:NO delegate:nil
                       didPrintSelector:NULL contextInfo:NULL];
    }];
}

- (IBAction)convertToH1:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:1];
}

- (IBAction)convertToH2:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:2];
}

- (IBAction)convertToH3:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:3];
}

- (IBAction)convertToH4:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:4];
}

- (IBAction)convertToH5:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:5];
}

- (IBAction)convertToH6:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:6];
}

- (IBAction)convertToParagraph:(id)sender
{
    [self.editor makeHeaderForSelectedLinesWithLevel:0];
}

- (IBAction)toggleStrong:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"**" suffix:@"**"];
}

- (IBAction)toggleEmphasis:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"*" suffix:@"*"];
}

- (IBAction)toggleInlineCode:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"`" suffix:@"`"];
}

- (IBAction)toggleStrikethrough:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"~~" suffix:@"~~"];
}

- (IBAction)toggleUnderline:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"_" suffix:@"_"];
}

- (IBAction)toggleHighlight:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"==" suffix:@"=="];
}

- (IBAction)toggleComment:(id)sender
{
    [self.editor toggleForMarkupPrefix:@"<!--" suffix:@"-->"];
}

- (IBAction)toggleLink:(id)sender
{
    BOOL inserted = [self.editor toggleForMarkupPrefix:@"[" suffix:@"]()"];
    if (!inserted)
        return;

    NSRange selectedRange = self.editor.selectedRange;
    NSUInteger location = selectedRange.location + selectedRange.length + 2;
    selectedRange = NSMakeRange(location, 0);

    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *url = [pb URLForType:NSPasteboardTypeString].absoluteString;
    if (url)
    {
        [self.editor insertText:url replacementRange:selectedRange];
        selectedRange.length = url.length;
    }
    self.editor.selectedRange = selectedRange;
}

- (IBAction)toggleImage:(id)sender
{
    BOOL inserted = [self.editor toggleForMarkupPrefix:@"![" suffix:@"]()"];
    if (!inserted)
        return;

    NSRange selectedRange = self.editor.selectedRange;
    NSUInteger location = selectedRange.location + selectedRange.length + 2;
    selectedRange = NSMakeRange(location, 0);

    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    NSString *url = [pb URLForType:NSPasteboardTypeString].absoluteString;
    if (url)
    {
        [self.editor insertText:url replacementRange:selectedRange];
        selectedRange.length = url.length;
    }
    self.editor.selectedRange = selectedRange;
}

- (IBAction)toggleOrderedList:(id)sender
{
    [self.editor toggleBlockWithPattern:@"^[0-9]+ \\S" prefix:@"1. "];
}

- (IBAction)toggleUnorderedList:(id)sender
{
    NSString *marker = self.preferences.editorUnorderedListMarker;
    [self.editor toggleBlockWithPattern:@"^[\\*\\+-] \\S" prefix:marker];
}

- (IBAction)toggleBlockquote:(id)sender
{
    [self.editor toggleBlockWithPattern:@"^> \\S" prefix:@"> "];
}

- (IBAction)indent:(id)sender
{
    NSString *padding = @"\t";
    if (self.preferences.editorConvertTabs)
        padding = @"    ";
    [self.editor indentSelectedLinesWithPadding:padding];
}

- (IBAction)unindent:(id)sender
{
    [self.editor unindentSelectedLines];
}

- (IBAction)insertNewParagraph:(id)sender
{
    NSRange range = self.editor.selectedRange;
    NSUInteger location = range.location;
    NSUInteger length = range.length;
    NSString *content = self.editor.string;
    NSInteger newlineBefore = [content locationOfFirstNewlineBefore:location];
    NSUInteger newlineAfter =
        [content locationOfFirstNewlineAfter:location + length - 1];

    // If we are on an empty line, treat as normal return key; otherwise insert
    // two newlines.
    if (location == newlineBefore + 1 && location == newlineAfter)
        [self.editor insertNewline:self];
    else
        [self.editor insertText:@"\n\n"];
}

- (IBAction)setEditorOneQuarter:(id)sender
{
    [self setSplitViewDividerLocation:0.25];
}

- (IBAction)setEditorThreeQuarters:(id)sender
{
    [self setSplitViewDividerLocation:0.75];
}

- (IBAction)setEqualSplit:(id)sender
{
    [self setSplitViewDividerLocation:0.5];
}

- (IBAction)toggleToolbar:(id)sender
{
    [self.windowForSheet toggleToolbarShown:sender];
}

- (IBAction)togglePreviewPane:(id)sender
{
    [self toggleSplitterCollapsingEditorPane:NO];
}

- (IBAction)toggleEditorPane:(id)sender
{
    [self toggleSplitterCollapsingEditorPane:YES];
}

- (IBAction)toggleAllowJavaScript:(id)sender
{
    if (!self.kind.previewPage.runsScripts)
        return;
    BOOL allowed = !self.pageScriptsAllowed;
    self.pageScriptsAllowed = allowed;
    self.recordedScriptChoice = @(allowed);
    // Preference re-renders skip pages (their scripts would restart for
    // nothing); this changes the page itself, so render it now.
    self.previewCrashCount = 0;
    [self.renderer parseAndRenderNow];

    NSURL *url = self.fileURL;
    if (!url)
        return;
    NSError *error = nil;
    if ([self.scriptPermissions recordScriptsAllowed:allowed
                                        forFileAtURL:url error:&error])
        return;
    // The choice holds for this window either way; say why it will not
    // be there next time, and what to do about it.
    NSString *description = NSLocalizedString(
        @"MacDown couldn't remember this setting for the file.",
        @"Allow JavaScript: the choice could not be saved on the file");
    NSString *suggestion = NSLocalizedString(
        @"JavaScript stays as you set it until you close this document. To "
        @"keep the setting, move the file to a folder you can write to.",
        @"Allow JavaScript: what the reader can do instead");
    NSError *shown = [NSError errorWithDomain:error.domain code:error.code
        userInfo:@{NSLocalizedDescriptionKey: description,
                   NSLocalizedRecoverySuggestionErrorKey: suggestion,
                   NSUnderlyingErrorKey: error}];
    if (self.windowForSheet)
        [self presentError:shown modalForWindow:self.windowForSheet
                  delegate:nil didPresentSelector:NULL contextInfo:NULL];
    else
        [self presentError:shown];
}

- (IBAction)render:(id)sender
{
    self.previewCrashCount = 0;
    [self.renderer parseAndRenderLater];
}


#pragma mark - Private

- (void)setupPreview
{
    WKWebViewConfiguration *configuration =
        [[WKWebViewConfiguration alloc] init];

    // Nothing the preview loads may outlive it; files change on disk (#931).
    configuration.websiteDataStore =
        [WKWebsiteDataStore nonPersistentDataStore];

    // The document and what it references come through one scheme, MacDown's
    // own assets through another; the page's Content-Security-Policy lets
    // scripts load only from the latter, which serves nothing but the app
    // bundle and MacDown's data directory.
    NSURL *dataUrl = [NSURL fileURLWithPath:MPDataDirectory(nil)
                                isDirectory:YES];
    NSArray *assetRoots = @[[NSBundle mainBundle].resourceURL, dataUrl];
    self.previewAssetHandler =
        [[MPPreviewSchemeHandler alloc] initWithAllowedRoots:assetRoots];
    self.previewFileHandler =
        [[MPPreviewSchemeHandler alloc] initWithAllowedRoots:nil];
    [configuration setURLSchemeHandler:self.previewAssetHandler
                          forURLScheme:kMPPreviewAssetScheme];
    [configuration setURLSchemeHandler:self.previewFileHandler
                          forURLScheme:kMPPreviewFileScheme];

    self.previewBridge = [[MPPreviewBridge alloc]
        initWithUserContentController:configuration.userContentController];
    self.previewBridge.delegate = self;
    self.navigationPolicy = [[MPPreviewNavigationPolicy alloc] init];
    self.linkActivations = [[MPPreviewLinkActivations alloc] init];

    NSView *placeholder = self.previewPlaceholder;
    WKWebView *preview = [[WKWebView alloc] initWithFrame:placeholder.frame
                                            configuration:configuration];
    preview.autoresizingMask = placeholder.autoresizingMask;
    preview.navigationDelegate = self;
    preview.UIDelegate = self;

    // Dropping a file on the preview must not navigate it away.
    [preview unregisterDraggedTypes];

    [self.splitView replaceSubview:placeholder with:preview];
    self.preview = preview;
}

- (NSURL *)previewUrlForBaseUrl:(NSURL *)baseUrl
{
    NSString *path = baseUrl.path;
    if (!self.fileURL || baseUrl.hasDirectoryPath)
        path = [path stringByAppendingPathComponent:self.untitledPreviewName];
    return MPPreviewURLForPath(kMPPreviewFileScheme, path);
}

- (void)previewDidFinishRendering
{
    [self scaleWebview];
    if (self.previewFailed)
        return;
    [self refreshPreviewMetrics:^(MPDocument *document) {
        [document redrawDivider];
        if (document.preferences.editorSyncScrolling)
        {
            [document updateHeaderLocations];
            [document syncScrollers];
        }
        else
        {
            // Content laid out after the page loaded (MathJax, images) can
            // move things; settle on the position the user left it at.
            [document scrollPreviewTo:document.restoreScrollTop];
        }
    }];
}

- (void)previewDidFinishLoading
{
    // The failure page is not the document: nothing to count or sync on.
    self.isPreviewReady = !self.previewFailed;

    // Update word count
    if (self.preferences.editorShowWordCount && !self.previewFailed)
        [self updateWordCount];

    self.alreadyRenderingInWeb = NO;

    if (self.renderToWebPending)
        [self.renderer parseAndRenderNow];

    self.renderToWebPending = NO;
}

- (void)refreshPreviewMetrics:(void (^)(MPDocument *document))completion
{
    // The completion is handed the document rather than capturing it, so a
    // reply that arrives after -close finds nothing to keep alive or touch.
    __weak MPDocument *weakSelf = self;
    [self.preview evaluateJavaScript:kMPPreviewMetricsScript inFrame:nil
                      inContentWorld:MPPreviewBridge.contentWorld
                   completionHandler:^(id result, NSError *error) {
        MPDocument *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.closed)
            return;
        if ([result isKindOfClass:[NSDictionary class]])
        {
            NSMutableArray<NSNumber *> *headers = [NSMutableArray array];
            id values = result[@"headers"];
            if ([values isKindOfClass:[NSArray class]])
            {
                for (id value in values)
                {
                    if ([value isKindOfClass:[NSNumber class]])
                        [headers addObject:value];
                }
            }
            strongSelf.webViewHeaderLocations = headers;

            id height = result[@"contentHeight"];
            if ([height isKindOfClass:[NSNumber class]])
                strongSelf.previewContentHeight = [height doubleValue];
            height = result[@"visibleHeight"];
            if ([height isKindOfClass:[NSNumber class]])
                strongSelf.previewVisibleHeight = [height doubleValue];

            id background = result[@"background"];
            if ([background isKindOfClass:[NSString class]])
            {
                strongSelf.previewBackgroundColor =
                    [NSColor colorWithHTMLName:background];
            }
        }
        if (completion)
            completion(strongSelf);
    }];
}

- (void)scrollPreviewTo:(CGFloat)y
{
    NSString *script = [MPPreviewBridge scriptScrollingToTop:y];
    [self.preview evaluateJavaScript:script inFrame:nil
                      inContentWorld:MPPreviewBridge.contentWorld
                   completionHandler:nil];
}

- (void)toggleSplitterCollapsingEditorPane:(BOOL)forEditorPane
{
    BOOL isVisible = forEditorPane ? self.editorVisible : self.previewVisible;
    BOOL editorOnRight = self.preferences.editorOnRight;

    float targetRatio = ((forEditorPane == editorOnRight) ? 1.0 : 0.0);

    if (isVisible)
    {
        CGFloat oldRatio = self.splitView.dividerLocation;
        if (oldRatio != 0.0 && oldRatio != 1.0)
        {
            // We don't want to save these values, since they are meaningless.
            // The user should be able to switch between 100% editor and 100%
            // preview without losing the old ratio.
            self.previousSplitRatio = oldRatio;
        }
        [self setSplitViewDividerLocation:targetRatio];
    }
    else
    {
        // We have an inconsistency here, let's just go back to 0.5,
        // otherwise nothing will happen
        if (self.previousSplitRatio < 0.0)
            self.previousSplitRatio = 0.5;

        [self setSplitViewDividerLocation:self.previousSplitRatio];
    }
}

- (void)setupEditor:(NSString *)changedKey
{
    self.editorSetUp = NO;
    [self.highlighter deactivate];

    if (!changedKey || [changedKey isEqualToString:@"extensionFootnotes"])
    {
        int extensions = pmh_EXT_NOTES;
        if (self.preferences.extensionFootnotes)
            extensions = pmh_EXT_NONE;
        self.highlighter.extensions = extensions;
    }

    if (!changedKey || [changedKey isEqualToString:@"editorHorizontalInset"]
            || [changedKey isEqualToString:@"editorVerticalInset"]
            || [changedKey isEqualToString:@"editorWidthLimited"]
            || [changedKey isEqualToString:@"editorMaximumWidth"])
    {
        [self adjustEditorInsets];
    }

    if (!changedKey || [changedKey isEqualToString:@"editorBaseFontInfo"]
            || [changedKey isEqualToString:@"editorStyleName"]
            || [changedKey isEqualToString:@"editorLineSpacing"])
    {
        NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
        style.lineSpacing = self.preferences.editorLineSpacing;
        self.editor.defaultParagraphStyle = [style copy];
        NSFont *font = [self.preferences.editorBaseFont copy];
        if (font)
            self.editor.font = font;
        self.editor.textColor = nil;
        self.editor.backgroundColor = [NSColor clearColor];
        self.highlighter.styles = nil;
        [self.highlighter readClearTextStylesFromTextView];

        NSString *themeName = [self.preferences.editorStyleName copy];
        if (themeName.length)
        {
            NSString *path = MPThemePathForName(themeName);
            NSString *themeString = MPReadFileOfPath(path);
            [self.highlighter applyStylesFromStylesheet:themeString
                                       withErrorHandler:
                ^(NSArray *errorMessages) {
                    self.preferences.editorStyleName = nil;
                }];
        }

        CALayer *layer = [CALayer layer];
        CGColorRef backgroundCGColor = self.editor.backgroundColor.CGColor;
        if (backgroundCGColor)
            layer.backgroundColor = backgroundCGColor;
        self.editorContainer.layer = layer;
    }
    
    if ([changedKey isEqualToString:@"editorBaseFontInfo"])
    {
        [self scaleWebview];
    }

    if (!changedKey || [changedKey isEqualToString:@"editorShowWordCount"])
    {
        if (self.preferences.editorShowWordCount)
        {
            self.wordCountWidget.hidden = NO;
            self.editorPaddingBottom.constant = 35.0;
            [self updateWordCount];
        }
        else
        {
            self.wordCountWidget.hidden = YES;
            self.editorPaddingBottom.constant = 0.0;
        }
    }

    if (!changedKey || [changedKey isEqualToString:@"editorScrollsPastEnd"])
    {
        self.editor.scrollsPastEnd = self.preferences.editorScrollsPastEnd;
        NSRect contentRect = self.editor.contentRect;
        NSSize minSize = self.editor.enclosingScrollView.contentSize;
        if (contentRect.size.height < minSize.height)
            contentRect.size.height = minSize.height;
        if (contentRect.size.width < minSize.width)
            contentRect.size.width = minSize.width;
        self.editor.frame = contentRect;
    }

    if (!changedKey)
    {
        NSClipView *contentView = self.editor.enclosingScrollView.contentView;
        contentView.postsBoundsChangedNotifications = YES;

        NSDictionary *keysAndDefaults = MPEditorKeysToObserve();
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        for (NSString *key in keysAndDefaults)
        {
            NSString *preferenceKey = MPEditorPreferenceKeyWithValueKey(key);
            id value = [defaults objectForKey:preferenceKey];
            value = value ? value : keysAndDefaults[key];
            [self.editor setValue:value forKey:key];
        }
    }

    if (!changedKey || [changedKey isEqualToString:@"editorOnRight"])
    {
        BOOL editorOnRight = self.preferences.editorOnRight;
        NSArray *subviews = self.splitView.subviews;
        if ((!editorOnRight && subviews[0] == self.preview)
            || (editorOnRight && subviews[1] == self.preview))
        {
            [self.splitView swapViews];
            if (!self.previewVisible && self.previousSplitRatio >= 0.0)
                self.previousSplitRatio = 1.0 - self.previousSplitRatio;

            // Need to queue this or the views won't be initialised correctly.
            // Don't really know why, but this works.
            [[NSOperationQueue mainQueue] addOperationWithBlock:^{
                self.splitView.needsLayout = YES;
            }];
        }
    }

    // The editor theme (colours, caret, selection) is applied above for every
    // kind; Markdown element highlighting only for Markdown, where a YAML
    // "# comment" is not a heading.
    if (self.kind.isMarkdown)
        [self.highlighter activate];
    else
        [self.highlighter clearHighlighting];
    self.editor.automaticLinkDetectionEnabled = NO;
    self.editorSetUp = YES;
}

- (void)adjustEditorInsets
{
    CGFloat x = self.preferences.editorHorizontalInset;
    CGFloat y = self.preferences.editorVerticalInset;
    if (self.preferences.editorWidthLimited)
    {
        CGFloat editorWidth = self.editor.frame.size.width;
        CGFloat maxWidth = self.preferences.editorMaximumWidth;
        if (editorWidth > 2 * x + maxWidth)
            x = (editorWidth - maxWidth) * 0.45;
        // We tend to expect things in an editor to shift to left a bit.
        // Hence the 0.45 instead of 0.5 (which whould feel a bit too much).
    }
    self.editor.textContainerInset = NSMakeSize(x, y);
}

- (void)redrawDivider
{
    if (!self.editorVisible)
    {
        // If the editor is not visible, detect preview's background color via
        // DOM query and use it instead. This is more expensive; we should try
        // to avoid it.
        // TODO: Is it possible to cache this until the user switches the style?
        // Will need to take account of the user MODIFIES the style without
        // switching. Complicated. This will do for now.
        self.splitView.dividerColor = self.previewBackgroundColor;
    }
    else if (!self.previewVisible)
    {
        // If the editor is visible, match its background color.
        self.splitView.dividerColor = self.editor.backgroundColor;
    }
    else
    {
        // If both sides are visible, draw a default "transparent" divider.
        // This works around the possibile problem of divider's color being too
        // similar to both the editor and preview and being obscured.
        self.splitView.dividerColor = nil;
    }
}

- (void)scaleWebview
{
    CGFloat scale = 1.0;
    CGFloat fontSize = self.preferences.editorBaseFontSize;
    if (self.preferences.previewZoomRelativeToBaseFontSize && fontSize > 0.0)
    {
        static const CGFloat defaultSize = 14.0;
        scale = fontSize / defaultSize;
    }
    if (self.preview.pageZoom != scale)
        self.preview.pageZoom = scale;
}

-(void) updateHeaderLocations
{
    // The preview's reference nodes are measured when it finishes rendering
    // or resizes (-refreshPreviewMetrics:); only the editor's move here.
    if (!self.kind.isMarkdown)
    {
        // Headers and images are Markdown anchors; in data a "# comment" is
        // neither. With no anchors the panes sync proportionally.
        _editorHeaderLocations = @[];
        return;
    }
    NSMutableArray<NSNumber *> *locations = [NSMutableArray array];
    NSInteger characterCount = 0;
    NSLayoutManager *layoutManager = [self.editor layoutManager];
    NSArray<NSString *> *documentLines = [self.editor.string componentsSeparatedByString:@"\n"];

    // These are the patterns for markdown headers and images respectively. we're only going to
    // handle images that are not inline with other text/images
    NSRegularExpression *dashRegex = [NSRegularExpression regularExpressionWithPattern:@"^([-]+)$" options:0 error:nil];
    NSRegularExpression *headerRegex = [NSRegularExpression regularExpressionWithPattern:@"^(#+)\\s" options:0 error:nil];
    NSRegularExpression *imgRegex = [NSRegularExpression regularExpressionWithPattern:@"^!\\[[^\\]]*\\]\\([^)]*\\)$" options:0 error:nil];
    // Lines inside fenced code blocks render as code, not headers, so they
    // are no reference nodes: a `# comment` in a shell block must not shift
    // every later header against the preview's.
    NSRegularExpression *fenceRegex = [NSRegularExpression regularExpressionWithPattern:@"^ {0,3}(`{3,}|~{3,})(.*)$" options:0 error:nil];
    NSString *openFence = nil;
    BOOL previousLineHadContent = NO;
    
    CGFloat editorContentHeight = ceilf(NSHeight(self.editor.enclosingScrollView.documentView.bounds));
    CGFloat editorVisibleHeight = ceilf(NSHeight(self.editor.enclosingScrollView.contentView.bounds));

    // We start by splitting our document into lines, and then searching
    // line by line for headers or images.
    for (NSInteger lineNumber = 0; lineNumber < [documentLines count]; lineNumber++)
    {
        NSString *line = documentLines[lineNumber];

        NSTextCheckingResult *fence = [fenceRegex firstMatchInString:line options:0 range:NSMakeRange(0, [line length])];
        BOOL isFenceLine = NO;
        if (fence)
        {
            NSString *marker = [line substringWithRange:[fence rangeAtIndex:1]];
            NSString *rest = [line substringWithRange:[fence rangeAtIndex:2]];
            if (!openFence)
            {
                openFence = marker;
                isFenceLine = YES;
            }
            else if ([marker characterAtIndex:0] == [openFence characterAtIndex:0]
                     && marker.length >= openFence.length
                     && ![rest stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].length)
            {
                openFence = nil;
                isFenceLine = YES;
            }
        }

        if (!openFence && !isFenceLine && ((previousLineHadContent && [dashRegex numberOfMatchesInString:line options:0 range:NSMakeRange(0, [line length])]) ||
            [imgRegex numberOfMatchesInString:line options:0 range:NSMakeRange(0, [line length])] ||
            [headerRegex numberOfMatchesInString:line options:0 range:NSMakeRange(0, [line length])]))
        {
            // Calculate where this header/image appears vertically in the editor
            NSRange glyphRange = [layoutManager glyphRangeForCharacterRange:NSMakeRange(characterCount, [line length]) actualCharacterRange:nil];
            NSRect topRect = [layoutManager boundingRectForGlyphRange:glyphRange inTextContainer:[self.editor textContainer]];
            CGFloat headerY = NSMidY(topRect);

            if(headerY <= editorContentHeight - editorVisibleHeight){
                [locations addObject:@(headerY)];
            }
        }
        
        previousLineHadContent = [line length] && ![dashRegex numberOfMatchesInString:line options:0 range:NSMakeRange(0, [line length])];
        
        characterCount += [line length] + 1;
    }

    _editorHeaderLocations = [locations copy];
}

- (MPScrollSyncMap *)scrollSyncMap
{
    NSScrollView *scrollView = self.editor.enclosingScrollView;
    MPScrollSyncPane editor = MPScrollSyncPaneMake(
        NSHeight(scrollView.documentView.bounds),
        NSHeight(scrollView.contentView.bounds));
    MPScrollSyncPane preview = MPScrollSyncPaneMake(
        self.previewContentHeight, self.previewVisibleHeight);
    return [[MPScrollSyncMap alloc]
        initWithEditorAnchors:_editorHeaderLocations ?: @[]
                       editor:editor
               previewAnchors:_webViewHeaderLocations ?: @[]
                      preview:preview];
}

- (BOOL)previewMeasured
{
    return self.previewContentHeight > 0 && self.previewVisibleHeight > 0;
}

- (void)syncScrollers
{
    // Unmeasured, the map would put every editor offset at the preview's
    // top.
    if (!self.previewMeasured)
        return;
    CGFloat editorY = NSMinY(self.editor.enclosingScrollView.contentView.bounds);
    [self scrollPreviewTo:[self.scrollSyncMap previewOffsetForEditorOffset:editorY]];
}

- (void)syncEditorToPreviewScrollTop:(CGFloat)previewY
{
    // Only sync once the preview has been measured, and only when the reader
    // can see both panes.
    if (!self.isPreviewReady || !self.previewMeasured || !self.editorVisible
            || !self.previewVisible)
        return;
    if (!_editorHeaderLocations)
        [self updateHeaderLocations];

    NSScrollView *scrollView = self.editor.enclosingScrollView;
    NSClipView *clipView = scrollView.contentView;
    CGFloat editorY = [self.scrollSyncMap editorOffsetForPreviewOffset:previewY];
    if (fabs(editorY - NSMinY(clipView.bounds)) < 0.5)
        return;

    // Moving the editor must not sync the preview back to it.
    self.shouldHandleBoundsChange = NO;
    [clipView scrollToPoint:NSMakePoint(NSMinX(clipView.bounds), editorY)];
    [scrollView reflectScrolledClipView:clipView];
    self.shouldHandleBoundsChange = YES;
}

- (void)setSplitViewDividerLocation:(CGFloat)ratio
{
    BOOL wasVisible = self.previewVisible;
    [self.splitView setDividerLocation:ratio];
    if (!wasVisible && self.previewVisible
            && !self.preferences.markdownManualRender)
        [self.renderer parseAndRenderNow];
    [self setupEditor:NSStringFromSelector(@selector(editorHorizontalInset))];
}

- (NSString *)presumedFileName
{
    if (self.fileURL)
        return self.fileURL.lastPathComponent.stringByDeletingPathExtension;

    NSString *title = nil;
    NSString *string = self.editor.string;
    if (self.preferences.htmlDetectFrontMatter)
        title = [[[string frontMatter:NULL] objectForKey:@"title"] description];
    if (title)
        return title;

    title = string.titleString;
    if (!title)
        return NSLocalizedString(@"Untitled", @"default filename if no title can be determined");

    static NSRegularExpression *regex = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"[/|:]"
                                                          options:0 error:NULL];
    });

    NSRange range = NSMakeRange(0, title.length);
    title = [regex stringByReplacingMatchesInString:title options:0 range:range
                                       withTemplate:@"-"];
    return title;
}

- (void)updateWordCount
{
    __weak MPDocument *weakSelf = self;
    MPPreviewEvaluateTextCount(self.preview,
                               ^(MPPreviewTextCount count, NSError *error) {
        MPDocument *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.closed || error)
            return;

        strongSelf.totalWords = count.words;
        strongSelf.totalCharacters = count.characters;
        strongSelf.totalCharactersNoSpaces = count.charactersWithoutSpaces;

        if (strongSelf.isPreviewReady)
            strongSelf.wordCountWidget.enabled = YES;
    });
}

- (BOOL)isCurrentBaseUrl:(NSURL *)another
{
    NSString *mine = self.currentBaseUrl.absoluteBaseURLString;
    NSString *theirs = another.absoluteBaseURLString;
    return mine == theirs || [mine isEqualToString:theirs];
}


#define OPEN_FAIL_ALERT_INFORMATIVE NSLocalizedString( \
@"Please check the path of your link is correct. Turn on \
“Automatically create link targets” If you want MacDown to \
create nonexistent link targets for you.", \
@"preview navigation error information")

#define AUTO_CREATE_FAIL_ALERT_INFORMATIVE NSLocalizedString( \
@"MacDown can’t create a file for the clicked link because \
the current file is not saved anywhere yet. Save the \
current file somewhere to enable this feature.", \
@"preview navigation error information")


- (void)openOrCreateFileForUrl:(NSURL *)url
{
    // Simply open the file if it is not local, or exists already. Open
    // exactly the URL given: the navigation policy has already resolved a
    // link to its Markdown file and checked that it cannot launch code
    // (#1050), so substituting another file here would skip that check.
    BOOL file = url.isFileURL;
    BOOL reachable = !file || [url checkResourceIsReachableAndReturnError:NULL];

    if (reachable)
    {
        [[NSWorkspace sharedWorkspace] openURL:url];
        return;
    }

    // Show an error if the user doesn't want us to create it automatically.
    if (!self.preferences.createFileForLinkTarget)
    {
        NSAlert *alert = [[NSAlert alloc] init];
        NSString *template = NSLocalizedString(
            @"File not found at path:\n%@",
            @"preview navigation error message");
        alert.messageText = [NSString stringWithFormat:template, url.path];
        alert.informativeText = OPEN_FAIL_ALERT_INFORMATIVE;
        [alert runModal];
        return;
    }

    // We can only create a file if the current file is saved. (Why?)
    if (!self.fileURL)
    {
        NSAlert *alert = [[NSAlert alloc] init];
        NSString *template = NSLocalizedString(
            @"Can’t create file:\n%@", @"preview navigation error message");
        alert.messageText = [NSString stringWithFormat:template,
                             url.lastPathComponent];
        alert.informativeText = AUTO_CREATE_FAIL_ALERT_INFORMATIVE;
        [alert runModal];
        return;
    }

    // Try to created the file.
    NSDocumentController *controller =
        [NSDocumentController sharedDocumentController];

    NSError *error = nil;
    id doc = [controller createNewEmptyDocumentForURL:url
                                              display:YES error:&error];
    if (!doc)
    {
        NSAlert *alert = [[NSAlert alloc] init];
        NSString *template = NSLocalizedString(
            @"Can’t create file:\n%@",
            @"preview navigation error message");
        alert.messageText =
            [NSString stringWithFormat:template, url.lastPathComponent];
        template = NSLocalizedString(
            @"An error occurred while creating the file:\n%@",
            @"preview navigation error information");
        alert.informativeText =
            [NSString stringWithFormat:template, error.localizedDescription];
        [alert runModal];
    }
}


- (void)document:(NSDocument *)doc didPrint:(BOOL)ok context:(void *)context
{
    if ([doc respondsToSelector:@selector(setPrinting:)])
        ((MPDocument *)doc).printing = NO;
    if (context)
    {
        NSInvocation *invocation = (__bridge_transfer NSInvocation *)context;
        if ([invocation isKindOfClass:[NSInvocation class]])
        {
            [invocation setArgument:&doc atIndex:2];
            [invocation setArgument:&ok atIndex:3];
            [invocation invoke];
        }
    }
}

@end
