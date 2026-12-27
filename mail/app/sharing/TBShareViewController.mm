/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import <os/log.h>

#import "TBShareEmlBuilder.h"
#import "TBShareItemCollector.h"
#import "TBShareViewController.h"

static os_log_t TBShareHandoffLog(void) {
  static os_log_t log;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    log = os_log_create("org.mozilla.thunderbird.sharing", "handoff");
  });
  return log;
}

static NSError* TBShareHandoffError(NSString* description) {
  return [NSError errorWithDomain:@"TBShareViewController"
                             code:1
                         userInfo:@{NSLocalizedDescriptionKey : description}];
}

static NSURL* TBHostAppURL(void) {
  NSURL* url = NSBundle.mainBundle.bundleURL;
  while (url) {
    if ([url.pathExtension isEqualToString:@"app"]) {
      return url;
    }
    url = url.URLByDeletingLastPathComponent;
  }
  return nil;
}

@implementation TBShareViewController

- (void)beginRequestWithExtensionContext:(NSExtensionContext*)context {
  os_log(TBShareHandoffLog(), "begin request with %lu extension item(s)",
         (unsigned long)context.inputItems.count);
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  [collector
      collectFromExtensionItems:context.inputItems
                     completion:^(NSArray<TBShareItem*>* items,
                                  NSError* error) {
                       if (error || items.count == 0) {
                         os_log(TBShareHandoffLog(),
                                "collection failed: %{public}@",
                                error.localizedDescription
                                    ?: @"no items collected");
                         [collector cleanupOwnedFiles];
                         [context
                             cancelRequestWithError:
                                 error
                                     ?: TBShareHandoffError(
                                            @"no shareable items collected")];
                         return;
                       }
                       NSError* buildError = nil;
                       NSData* eml =
                           [TBShareEmlBuilder emlDataWithItems:items
                                                         error:&buildError];
                       if (!eml) {
                         os_log(TBShareHandoffLog(),
                                "eml build failed: %{public}@",
                                buildError.localizedDescription ?: @"?");
                         [collector cleanupOwnedFiles];
                         [context cancelRequestWithError:
                                      buildError
                                          ?: TBShareHandoffError(
                                                 @"eml build failed")];
                         return;
                       }
                       // The .eml is self-contained; the owned copies
                       // are no longer needed.
                       [collector cleanupOwnedFiles];

                       NSString* emlPath = [NSTemporaryDirectory()
                           stringByAppendingPathComponent:
                               [NSString
                                   stringWithFormat:@"ThunderbirdShare-%@.eml",
                                                    [[NSUUID UUID]
                                                        UUIDString]]];
                       if (![eml writeToFile:emlPath atomically:YES]) {
                         os_log(TBShareHandoffLog(),
                                "failed to write handoff .eml");
                         [context cancelRequestWithError:
                                      TBShareHandoffError(
                                          @"failed to write handoff .eml")];
                         return;
                       }

                       NSURL* hostApp = TBHostAppURL();
                       if (!hostApp) {
                         os_log(TBShareHandoffLog(),
                                "host app not found from bundle hierarchy");
                         [context
                             cancelRequestWithError:TBShareHandoffError(
                                                        @"host app not found")];
                         return;
                       }

                       NSWorkspaceOpenConfiguration* config =
                           [NSWorkspaceOpenConfiguration configuration];
                       [[NSWorkspace sharedWorkspace]
                                       openURLs:@[ [NSURL
                                                    fileURLWithPath:emlPath] ]
                           withApplicationAtURL:hostApp
                                  configuration:config
                              completionHandler:^(NSRunningApplication* app,
                                                  NSError* openError) {
                                if (openError) {
                                  os_log(
                                      TBShareHandoffLog(),
                                      "failed to open .eml with host app: "
                                      "%{public}@",
                                      openError.localizedDescription ?: @"?");
                                  [context cancelRequestWithError:openError];
                                } else {
                                  os_log(TBShareHandoffLog(),
                                         "handoff completed");
                                  // Share-sheet hosts can reclaim focus as
                                  // the sheet dismisses; re-activate the host
                                  // app here and after the request-completion
                                  // processing.
                                  if (app) {
                                    [app
                                        activateWithOptions:
                                            NSApplicationActivateAllWindows |
                                            NSApplicationActivateIgnoringOtherApps];
                                  }
                                  [context
                                      completeRequestReturningItems:@[]
                                                  completionHandler:^(
                                                      BOOL expired) {
                                                    if (app) {
                                                      [app
                                                          activateWithOptions:
                                                              NSApplicationActivateAllWindows |
                                                              NSApplicationActivateIgnoringOtherApps];
                                                    }
                                                  }];
                                }
                              }];
                     }];
}

@end