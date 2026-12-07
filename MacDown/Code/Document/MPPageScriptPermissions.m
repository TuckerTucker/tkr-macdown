//
//  MPPageScriptPermissions.m
//  MacDown
//

#import "MPPageScriptPermissions.h"
#include <sys/xattr.h>

NSString * const kMPPageScriptsAttributeName =
    @"com.uranusjr.macdown.page-scripts";

static NSString * const kMPPageScriptsAllow = @"allow";
static NSString * const kMPPageScriptsBlock = @"block";

// Longer than either value; anything longer is not one of them.
static const size_t kMPPageScriptsValueLimit = 16;


@implementation MPPageScriptPermissions

- (BOOL)scriptsAllowedForFileAtURL:(NSURL *)url
{
    if (!url.isFileURL)
        return YES;
    NSNumber *choice = [self recordedChoiceForFileAtURL:url];
    if (choice)
        return choice.boolValue;
    return ![self isQuarantinedFileAtURL:url];
}

- (NSNumber *)recordedChoiceForFileAtURL:(NSURL *)url
{
    if (!url.isFileURL)
        return nil;
    char buffer[kMPPageScriptsValueLimit];
    ssize_t length = getxattr(url.fileSystemRepresentation,
                              kMPPageScriptsAttributeName.UTF8String,
                              buffer, sizeof(buffer), 0, 0);
    if (length <= 0)
        return nil;
    NSString *value = [[NSString alloc] initWithBytes:buffer
                                               length:(NSUInteger)length
                                             encoding:NSUTF8StringEncoding];
    if ([value isEqualToString:kMPPageScriptsAllow])
        return @YES;
    if ([value isEqualToString:kMPPageScriptsBlock])
        return @NO;
    return nil;
}

- (BOOL)recordScriptsAllowed:(BOOL)allowed forFileAtURL:(NSURL *)url
                       error:(NSError **)error
{
    if (!url.isFileURL)
    {
        if (error)
            *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                         code:NSFileWriteUnsupportedSchemeError
                                     userInfo:@{NSURLErrorKey: url}];
        return NO;
    }
    NSData *value = [(allowed ? kMPPageScriptsAllow : kMPPageScriptsBlock)
                     dataUsingEncoding:NSUTF8StringEncoding];
    int result = setxattr(url.fileSystemRepresentation,
                          kMPPageScriptsAttributeName.UTF8String,
                          value.bytes, value.length, 0, 0);
    if (result != 0)
    {
        if (error)
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno
                                     userInfo:@{NSURLErrorKey: url}];
        return NO;
    }
    return YES;
}

- (BOOL)isQuarantinedFileAtURL:(NSURL *)url
{
    if (!url.isFileURL)
        return NO;
    // A fresh URL, so a cached value from before a download finished (or
    // before the reader cleared the quarantine) is not used.
    NSURL *fresh = [NSURL fileURLWithPath:url.path];
    NSDictionary *properties = nil;
    [fresh getResourceValue:&properties
                     forKey:NSURLQuarantinePropertiesKey error:NULL];
    return properties != nil;
}

@end
