//
//  MPPageScriptPermissions.h
//  MacDown
//
//  Whether a web page document's own scripts run in the preview, decided per
//  file (ADR-006). The reader's choice, once made, is kept on the file itself
//  in the extended attribute kMPPageScriptsAttributeName, so it travels with
//  the file and is gone when the file is. Until the reader chooses, a file
//  that arrived from the internet (it carries the system's quarantine
//  properties) opens with scripts off, and any other file with them on.
//
//  Retention: one attribute per file, replaced on every write and deleted
//  with the file; nothing is kept anywhere else.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The extended attribute holding the reader's choice: "allow" or "block".
/// Anything else, or its absence, means no choice was made. Set it from a
/// shell with `xattr -w <name> allow|block <file>`.
extern NSString * const kMPPageScriptsAttributeName;


@interface MPPageScriptPermissions : NSObject

/// Whether scripts run for the page at @c url: the recorded choice if there
/// is one, otherwise NO for a quarantined file and YES for any other. YES
/// for a nil URL (a page that is not a file came from nowhere else).
- (BOOL)scriptsAllowedForFileAtURL:(nullable NSURL *)url;

/// @YES or @NO when the reader recorded a choice for the file, nil when not.
- (nullable NSNumber *)recordedChoiceForFileAtURL:(NSURL *)url;

/// Records the reader's choice on the file. Returns NO with @c error set
/// when the attribute cannot be written (a read-only volume, a file system
/// without extended attributes).
- (BOOL)recordScriptsAllowed:(BOOL)allowed forFileAtURL:(NSURL *)url
                       error:(NSError **)error;

/// YES when the file carries the system's quarantine properties, which
/// browsers, mail and messaging apps attach to what they download.
- (BOOL)isQuarantinedFileAtURL:(NSURL *)url;

@end

NS_ASSUME_NONNULL_END
