//
//  MPDocumentKind.m
//  MacDown
//

#import "MPDocumentKind.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "MPDataNode.h"
#import "MPDataTreeHTML.h"
#import "MPJSONDataReader.h"
#import "MPYAMLDataReader.h"

static NSString * const kMPMarkdownTypeIdentifier =
    @"net.daringfireball.markdown";


@implementation MPMarkdownDocumentKind

- (NSString *)typeIdentifier
{
    return kMPMarkdownTypeIdentifier;
}

- (BOOL)isMarkdown
{
    return YES;
}

- (id<MPPreviewBody>)previewBody
{
    return nil;
}

- (id<MPPreviewPage>)previewPage
{
    return nil;
}

@end


@interface MPDataDocumentKind ()
@property (copy) NSString *typeIdentifier;
@property (copy) NSArray<NSURL *> *stylesheetURLs;
@property (strong) id<MPDataReader> reader;
@property (strong) MPDataTreeHTML *treeHTML;
// The body of the last text that parsed. Read and written under @synchronized:
// the renderer parses on its queue and, after a preference change, on the
// main thread.
@property (copy) NSString *lastValidBody;
@end


@implementation MPDataDocumentKind

- (instancetype)initWithTypeIdentifier:(NSString *)typeIdentifier
                                reader:(id<MPDataReader>)reader
                              treeHTML:(MPDataTreeHTML *)treeHTML
                        stylesheetURLs:(NSArray<NSURL *> *)stylesheetURLs
{
    self = [super init];
    if (!self)
        return nil;
    _typeIdentifier = [typeIdentifier copy];
    _reader = reader;
    _treeHTML = treeHTML;
    _stylesheetURLs = [stylesheetURLs copy];
    return self;
}

- (BOOL)isMarkdown
{
    return NO;
}

- (id<MPPreviewBody>)previewBody
{
    return self;
}

- (id<MPPreviewPage>)previewPage
{
    return nil;
}

- (NSString *)bodyHTMLForText:(NSString *)text
{
    NSCharacterSet *space = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *trimmed = [text stringByTrimmingCharactersInSet:space];
    // U+FEFF is a byte order mark the decoder left in place.
    trimmed = [trimmed stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"﻿"]];
    if (!trimmed.length)
    {
        @synchronized (self) {
            self.lastValidBody = nil;
        }
        return [self.treeHTML HTMLForEmptyDocument];
    }

    NSError *error = nil;
    NSArray<MPDataNode *> *documents =
        [self.reader documentsFromString:text error:&error];
    if (documents)
    {
        NSString *body = [self.treeHTML HTMLForDocuments:documents];
        @synchronized (self) {
            self.lastValidBody = body;
        }
        return body;
    }

    NSMutableString *body = [[self.treeHTML HTMLForError:error
                                              sourceText:text] mutableCopy];
    NSString *previous = nil;
    @synchronized (self) {
        previous = self.lastValidBody;
    }
    if (previous)
    {
        NSString *note = NSLocalizedString(
            @"Showing the last version that could be read.",
            @"Data preview: stale tree under a parse error");
        [body appendFormat:
            @"<div class=\"mp-data-stale\"><p class=\"mp-data-stale-note\">"
            @"%@</p>%@</div>", MPDataEscapeHTML(note), previous];
    }
    return body;
}

@end


@implementation MPHTMLDocumentKind

- (NSString *)typeIdentifier
{
    return UTTypeHTML.identifier;
}

- (BOOL)isMarkdown
{
    return NO;
}

- (id<MPPreviewBody>)previewBody
{
    return nil;
}

- (id<MPPreviewPage>)previewPage
{
    return self;
}

- (NSString *)pageHTMLForText:(NSString *)text
{
    return text;
}

- (BOOL)runsScripts
{
    return YES;
}

@end


@interface MPDocumentKindRegistration : NSObject
@property (strong) UTType *type;
@property (copy) MPDocumentKindFactory factory;
@end

@implementation MPDocumentKindRegistration
@end


@interface MPDocumentKindRegistry ()
@property (strong) NSMutableArray<MPDocumentKindRegistration *> *registrations;
@end


@implementation MPDocumentKindRegistry

+ (instancetype)defaultRegistry
{
    static MPDocumentKindRegistry *registry = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        NSURL *css = [[NSBundle mainBundle] URLForResource:@"data-view"
                                             withExtension:@"css"
                                              subdirectory:@"Extensions"];
        NSArray<NSURL *> *stylesheets = css ? @[css] : @[];

        registry = [[self alloc] init];
        NSString *json = UTTypeJSON.identifier;
        [registry registerTypeIdentifier:json factory:^id<MPDocumentKind>{
            return [[MPDataDocumentKind alloc]
                initWithTypeIdentifier:json
                                reader:[[MPJSONDataReader alloc] init]
                              treeHTML:[[MPDataTreeHTML alloc] init]
                        stylesheetURLs:stylesheets];
        }];
        NSString *yaml = UTTypeYAML.identifier;
        [registry registerTypeIdentifier:yaml factory:^id<MPDocumentKind>{
            return [[MPDataDocumentKind alloc]
                initWithTypeIdentifier:yaml
                                reader:[[MPYAMLDataReader alloc] init]
                              treeHTML:[[MPDataTreeHTML alloc] init]
                        stylesheetURLs:stylesheets];
        }];
        [registry registerTypeIdentifier:UTTypeHTML.identifier
                                 factory:^id<MPDocumentKind>{
            return [[MPHTMLDocumentKind alloc] init];
        }];
    });
    return registry;
}

- (instancetype)init
{
    self = [super init];
    if (!self)
        return nil;
    _registrations = [NSMutableArray array];
    return self;
}

- (void)registerTypeIdentifier:(NSString *)typeIdentifier
                       factory:(MPDocumentKindFactory)factory
{
    UTType *type = [UTType typeWithIdentifier:typeIdentifier];
    NSAssert(type, @"Unknown type identifier %@", typeIdentifier);
    if (!type)
        return;
    MPDocumentKindRegistration *registration =
        [[MPDocumentKindRegistration alloc] init];
    registration.type = type;
    registration.factory = factory;
    @synchronized (self) {
        [self.registrations addObject:registration];
    }
}

- (id<MPDocumentKind>)kindForTypeIdentifier:(NSString *)typeIdentifier
{
    UTType *type = typeIdentifier ?
        [UTType typeWithIdentifier:typeIdentifier] : nil;
    if (type)
    {
        NSArray *registrations = nil;
        @synchronized (self) {
            registrations = [self.registrations copy];
        }
        for (MPDocumentKindRegistration *registration in registrations)
        {
            if ([type conformsToType:registration.type])
                return registration.factory();
        }
    }
    return [[MPMarkdownDocumentKind alloc] init];
}

- (NSArray<NSString *> *)typeIdentifiersRunningScripts
{
    NSArray *registrations = nil;
    @synchronized (self) {
        registrations = [self.registrations copy];
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (MPDocumentKindRegistration *registration in registrations)
    {
        // Asked of a kind made for the purpose; kinds are cheap and each
        // document gets its own anyway.
        if (registration.factory().previewPage.runsScripts)
            [identifiers addObject:registration.type.identifier];
    }
    return identifiers;
}

@end
