//
//  MPToolbarController.h
//  MacDown
//
//  Created by Niklas Berglund on 2017-02-12.
//  Copyright © 2017 Tzu-ping Chung . All rights reserved.
//

#import <Foundation/Foundation.h>
#import "MPDocument.h"

@interface MPToolbarController : NSObject<NSToolbarDelegate>

@property (weak) IBOutlet MPDocument *document;

/// Enables each item, or segment of a grouped item, whose action
/// @c isAvailable accepts, and disables the rest, so a command that does not
/// apply to the document is greyed out rather than hidden or silently inert.
- (void)updateItemAvailability:(BOOL (^)(SEL action))isAvailable;

@end
