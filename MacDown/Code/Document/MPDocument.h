//
//  MPDocument.h
//  MacDown
//
//  Created by Tzu-ping Chung  on 6/06/2014.
//  Copyright (c) 2014 Tzu-ping Chung . All rights reserved.
//

#import <Cocoa/Cocoa.h>
@class MPPreferences;
@class MPDocumentKindRegistry;
@class MPPageScriptPermissions;
@protocol MPDocumentKind;


@interface MPDocument : NSDocument

@property (nonatomic, readonly) MPPreferences *preferences;
@property (readonly) BOOL previewVisible;
@property (readonly) BOOL editorVisible;

@property (nonatomic, readwrite) NSString *markdown;
@property (nonatomic, readonly) NSString *html;

/// What the document is, decided from its file type when it is read.
/// Untitled documents are Markdown.
@property (strong) id<MPDocumentKind> kind;

/// Where -readFromData:ofType:error: looks up the kind. Defaults to
/// +[MPDocumentKindRegistry defaultRegistry].
@property (strong) MPDocumentKindRegistry *kindRegistry;

/// Decides, and remembers on the file, whether a page document's own
/// scripts run (ADR-006). Consulted when the file is read; defaults to a new
/// MPPageScriptPermissions.
@property (strong) MPPageScriptPermissions *scriptPermissions;

/// Whether this page document's own scripts run in the preview. Meaningful
/// only when the kind's page runs scripts; toggled by -toggleAllowJavaScript:.
@property (readonly) BOOL pageScriptsAllowed;

/// Turns the page's own scripts on or off, re-renders the preview, and
/// records the choice on the file.
- (IBAction)toggleAllowJavaScript:(id)sender;

/// NO for an action that edits Markdown syntax when the document is not
/// Markdown. Menus and the toolbar are validated through this.
- (BOOL)isActionAvailable:(SEL)action;

@end
