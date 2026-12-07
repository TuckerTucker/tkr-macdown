//
//  MPPageScriptPermissionsTests.m
//  MacDownTests
//
//  MPPageScriptPermissions against real files: the extended attribute is
//  written and read on disk, and quarantine is set through the same public
//  property browsers use, so nothing here stands in for the file system.
//

#import <XCTest/XCTest.h>
#import <CoreServices/CoreServices.h>
#include <sys/xattr.h>
#import "MPPageScriptPermissions.h"


@interface MPPageScriptPermissionsTests : XCTestCase
@property (strong) NSURL *directory;
@property (strong) MPPageScriptPermissions *permissions;
@end


@implementation MPPageScriptPermissionsTests

- (void)setUp
{
    [super setUp];
    NSString *name = [NSString stringWithFormat:@"MPPageScripts-%@",
                      [NSUUID UUID].UUIDString];
    self.directory = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:name]
                                isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:self.directory
                             withIntermediateDirectories:YES attributes:nil
                                                   error:NULL];
    self.permissions = [[MPPageScriptPermissions alloc] init];
}

- (void)tearDown
{
    [[NSFileManager defaultManager] removeItemAtURL:self.directory error:NULL];
    [super tearDown];
}

- (NSURL *)pageNamed:(NSString *)name
{
    NSURL *url = [self.directory URLByAppendingPathComponent:name];
    XCTAssertTrue([@"<p>page</p>" writeToURL:url atomically:YES
                                    encoding:NSUTF8StringEncoding error:NULL]);
    return url;
}

// Marks the file the way a browser marks a download.
- (void)quarantine:(NSURL *)url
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

- (void)testLocalPageRunsScriptsUntilTheReaderSaysOtherwise
{
    NSURL *url = [self pageNamed:@"local.html"];
    XCTAssertFalse([self.permissions isQuarantinedFileAtURL:url]);
    XCTAssertNil([self.permissions recordedChoiceForFileAtURL:url]);
    XCTAssertTrue([self.permissions scriptsAllowedForFileAtURL:url]);

    XCTAssertTrue([self.permissions recordScriptsAllowed:NO forFileAtURL:url
                                                   error:NULL]);
    XCTAssertEqualObjects([self.permissions recordedChoiceForFileAtURL:url],
                          @NO);
    XCTAssertFalse([self.permissions scriptsAllowedForFileAtURL:url]);
}

- (void)testDownloadedPageStartsWithScriptsOffAndTheReaderCanAllowThem
{
    NSURL *url = [self pageNamed:@"downloaded.html"];
    [self quarantine:url];
    XCTAssertTrue([self.permissions isQuarantinedFileAtURL:url]);
    XCTAssertFalse([self.permissions scriptsAllowedForFileAtURL:url],
                   @"a page from the internet must not run until allowed");

    XCTAssertTrue([self.permissions recordScriptsAllowed:YES forFileAtURL:url
                                                   error:NULL]);
    XCTAssertTrue([self.permissions scriptsAllowedForFileAtURL:url],
                  @"the reader's choice outranks the quarantine default");
}

- (void)testChoiceIsTheAttributeAShellCanSet
{
    NSURL *url = [self pageNamed:@"shell.html"];
    [self.permissions recordScriptsAllowed:NO forFileAtURL:url error:NULL];
    char buffer[16] = {0};
    ssize_t length = getxattr(url.fileSystemRepresentation,
                              kMPPageScriptsAttributeName.UTF8String,
                              buffer, sizeof(buffer) - 1, 0, 0);
    XCTAssertEqualObjects([NSString stringWithUTF8String:buffer], @"block");
    XCTAssertEqual(length, 5);

    const char *allow = "allow";
    XCTAssertEqual(setxattr(url.fileSystemRepresentation,
                            kMPPageScriptsAttributeName.UTF8String,
                            allow, strlen(allow), 0, 0), 0);
    XCTAssertEqualObjects([self.permissions recordedChoiceForFileAtURL:url],
                          @YES);
}

- (void)testUnrecognisedValueIsNoChoice
{
    NSURL *url = [self pageNamed:@"odd.html"];
    [self quarantine:url];
    for (NSString *value in @[@"yes", @"allow\n", @"ALLOW",
                              @"allow-and-then-some-more-text"])
    {
        NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
        XCTAssertEqual(setxattr(url.fileSystemRepresentation,
                                kMPPageScriptsAttributeName.UTF8String,
                                data.bytes, data.length, 0, 0), 0);
        XCTAssertNil([self.permissions recordedChoiceForFileAtURL:url],
                     @"%@", value);
        XCTAssertFalse([self.permissions scriptsAllowedForFileAtURL:url],
                       @"%@ must fall back to the quarantine default", value);
    }
}

- (void)testRecordingOnAMissingFileFailsWithAReason
{
    NSURL *url = [self.directory URLByAppendingPathComponent:@"gone.html"];
    NSError *error = nil;
    XCTAssertFalse([self.permissions recordScriptsAllowed:YES
                                             forFileAtURL:url error:&error]);
    XCTAssertEqualObjects(error.domain, NSPOSIXErrorDomain);
    XCTAssertEqual(error.code, ENOENT);
}

- (void)testPageThatIsNotAFileRunsScripts
{
    XCTAssertTrue([self.permissions scriptsAllowedForFileAtURL:nil]);
    NSURL *web = [NSURL URLWithString:@"https://example.com/page.html"];
    XCTAssertTrue([self.permissions scriptsAllowedForFileAtURL:web]);
    XCTAssertNil([self.permissions recordedChoiceForFileAtURL:web]);
    XCTAssertFalse([self.permissions recordScriptsAllowed:YES
                                             forFileAtURL:web error:NULL]);
}

@end
