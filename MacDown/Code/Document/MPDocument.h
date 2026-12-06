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

/// NO for an action that edits Markdown syntax when the document is not
/// Markdown. Menus and the toolbar are validated through this.
- (BOOL)isActionAvailable:(SEL)action;

@end
