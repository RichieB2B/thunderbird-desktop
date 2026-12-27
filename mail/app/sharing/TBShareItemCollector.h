/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>

#import "TBShareEmlBuilder.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^TBShareItemCollectionCompletion)(NSArray<TBShareItem*>* items,
                                                NSError* _Nullable error);

/* Contract:
 * - Completion runs exactly once, on an arbitrary thread, items in input
 *   order; the controller must call cleanupOwnedFiles on every path.
 * - maxAggregateBytes bounds accepted input bytes, not process memory. */
@interface TBShareItemCollector : NSObject

@property(nonatomic) NSUInteger maxAggregateBytes;
@property(nonatomic) NSTimeInterval collectionDeadlineSeconds;
@property(nonatomic) NSUInteger maxConcurrentLoads;

// Nil until a collection starts.
@property(nonatomic, readonly, nullable) NSString* ownedFilesDirectory;

// Idempotent cleanup: deletes the owned directory; safe to call multiple
// times and safe against late callbacks (in-flight copies check the cancelled
// flag before writing).
- (void)cleanupOwnedFiles;

- (void)collectFromExtensionItems:(NSArray<NSExtensionItem*>*)extensionItems
                       completion:(TBShareItemCollectionCompletion)completion;

@end

NS_ASSUME_NONNULL_END
