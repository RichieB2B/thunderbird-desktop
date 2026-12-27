/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import "TBShareViewController.h"

@implementation TBShareViewController

- (void)beginRequestWithExtensionContext:(NSExtensionContext *)context {
  NSLog(@"TBShareViewController: begin request with %lu item(s)",
        (unsigned long)context.inputItems.count);
  [context completeRequestReturningItems:@[]
                        completionHandler:^(BOOL expired) {
    NSLog(@"TBShareViewController: request completed (expired=%d)", expired);
  }];
}

@end