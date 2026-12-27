/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import "TBShareItemCollector.h"

#import <os/log.h>

static os_log_t TBShareCollectorLog(void) {
  static os_log_t log;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    log = os_log_create("org.mozilla.thunderbird.sharing", "collector");
  });
  return log;
}

static NSString* const kTBErrorDomain = @"TBShareItemCollector";
static NSString* const kTBTypeFileURL = @"public.file-url";
static NSString* const kTBTypeURL = @"public.url";

static NSArray<NSString*>* TBTextTypeIdentifiers(void) {
  return
      @[ @"public.text", @"public.utf8-plain-text", @"public.utf-8-plaintext" ];
}

static NSArray<NSString*>* TBKnownImageTypeIdentifiers(void) {
  return @[
    @"public.jpeg", @"public.png", @"public.tiff", @"public.heic",
    @"com.compuserve.gif", @"com.microsoft.bmp"
  ];
}

static NSString* TBExtensionForUTI(NSString* uti) {
  if ([uti isEqualToString:@"public.jpeg"]) return @"jpg";
  if ([uti isEqualToString:@"public.png"]) return @"png";
  if ([uti isEqualToString:@"public.tiff"]) return @"tiff";
  if ([uti isEqualToString:@"public.heic"]) return @"heic";
  if ([uti isEqualToString:@"com.compuserve.gif"]) return @"gif";
  if ([uti isEqualToString:@"com.adobe.pdf"]) return @"pdf";
  if ([uti isEqualToString:@"com.microsoft.bmp"]) return @"bmp";
  if ([uti isEqualToString:@"public.mpeg-4"]) return @"mp4";
  if ([TBTextTypeIdentifiers() containsObject:uti]) return @"txt";
  return @"dat";
}

static BOOL TBExtensionsEquivalent(NSString* a, NSString* b) {
  if (a.length == 0 || b.length == 0) {
    return NO;
  }
  if ([a caseInsensitiveCompare:b] == NSOrderedSame) {
    return YES;
  }
  static NSDictionary<NSString*, NSSet<NSString*>*>* kAliasGroups = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSSet* jpgJpeg = [NSSet setWithObjects:@"jpg", @"jpeg", nil];
    NSSet* tifTiff = [NSSet setWithObjects:@"tif", @"tiff", nil];
    kAliasGroups = @{
      @"jpg" : jpgJpeg,
      @"jpeg" : jpgJpeg,
      @"tif" : tifTiff,
      @"tiff" : tifTiff
    };
  });
  NSSet* group = kAliasGroups[a.lowercaseString];
  return group != nil && [group containsObject:b.lowercaseString];
}

static NSString* TBCorrectedDisplayName(NSString* suggestedName,
                                        NSString* uti) {
  if (suggestedName.length == 0 ||
      [TBExtensionForUTI(uti) isEqualToString:@"dat"]) {
    return suggestedName;
  }
  NSString* correctExtension = TBExtensionForUTI(uti);
  NSString* currentExtension = suggestedName.pathExtension;
  if (currentExtension.length == 0 ||
      TBExtensionsEquivalent(currentExtension, correctExtension)) {
    return suggestedName;
  }
  NSString* stem = [suggestedName
      substringToIndex:suggestedName.length - currentExtension.length - 1];
  return [stem stringByAppendingFormat:@".%@", correctExtension];
}

typedef NS_ENUM(NSInteger, TBLoadOutcome) {
  TBLoadOutcomeStored,
  TBLoadOutcomeFailed,
  TBLoadOutcomeOverBudget,
  TBLoadOutcomeDeduplicated,
};

typedef NS_ENUM(NSInteger, TBWorkUnitKind) {
  TBWorkUnitContentText,
  TBWorkUnitProvider,
};

@interface TBWorkUnit : NSObject
@property(nonatomic) NSUInteger index;
@property(nonatomic) TBWorkUnitKind kind;
@property(nonatomic, copy, nullable) NSString* contentText;
@property(nonatomic, strong, nullable) NSItemProvider* provider;
@end

@implementation TBWorkUnit
@end

typedef NS_ENUM(NSInteger, TBCandidateKind) {
  TBCandidateFileURL,
  TBCandidateImageData,
  TBCandidateText,
  TBCandidateWebURL,
  TBCandidateGenericFile,
};

@interface TBCandidate : NSObject
@property(nonatomic) TBCandidateKind kind;
@property(nonatomic, copy, nullable) NSString* uti;
@end

@implementation TBCandidate
@end

@interface TBShareItemCollector ()
@property(nonatomic, readwrite, nullable) NSString* ownedFilesDirectory;
@end

@implementation TBShareItemCollector {
  NSLock* _lock;
  BOOL _finished;
  BOOL _cancelled;
  NSUInteger _acceptedBytes;
  NSUInteger _reservedBytes;
  NSMutableDictionary<NSNumber*, TBShareItem*>* _results;
  NSOperationQueue* _operationQueue;
  TBShareItemCollectionCompletion _completion;
  dispatch_time_t _deadlineTime;
  NSMutableArray<NSProgress*>* _progresses;
}

- (instancetype)init {
  if ((self = [super init])) {
    _maxAggregateBytes = 256 * 1024 * 1024;
    _collectionDeadlineSeconds = 60;
    _maxConcurrentLoads = 3;
    _lock = [[NSLock alloc] init];
    _progresses = [[NSMutableArray alloc] init];
  }
  return self;
}

#pragma mark - Public API

- (void)collectFromExtensionItems:(NSArray<NSExtensionItem*>*)extensionItems
                       completion:(TBShareItemCollectionCompletion)completion {
  [_lock lock];
  _finished = NO;
  _cancelled = NO;
  _acceptedBytes = 0;
  _reservedBytes = 0;
  _results = [NSMutableDictionary dictionary];
  _progresses = [NSMutableArray array];
  _completion = [completion copy];
  [_lock unlock];

  NSMutableArray<TBWorkUnit*>* units = [NSMutableArray array];
  NSUInteger index = 0;
  for (NSExtensionItem* item in extensionItems) {
    NSString* contentText = item.attributedContentText.string;
    if (contentText.length > 0) {
      TBWorkUnit* unit = [TBWorkUnit new];
      unit.index = index++;
      unit.kind = TBWorkUnitContentText;
      unit.contentText = contentText;
      [units addObject:unit];
    }
    for (NSItemProvider* provider in item.attachments) {
      TBWorkUnit* unit = [TBWorkUnit new];
      unit.index = index++;
      unit.kind = TBWorkUnitProvider;
      unit.provider = provider;
      unit.contentText = contentText;
      [units addObject:unit];
    }
  }

  NSString* dir = [NSTemporaryDirectory()
      stringByAppendingPathComponent:
          [NSString stringWithFormat:@"ThunderbirdShare-%@",
                                     [[NSUUID UUID] UUIDString]]];
  [[NSFileManager defaultManager] createDirectoryAtPath:dir
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  self.ownedFilesDirectory = dir;

  NSOperationQueue* queue = [[NSOperationQueue alloc] init];
  _operationQueue = queue;
  queue.maxConcurrentOperationCount = MAX((NSUInteger)1, _maxConcurrentLoads);

  _deadlineTime = dispatch_time(
      DISPATCH_TIME_NOW, (int64_t)(_collectionDeadlineSeconds * NSEC_PER_SEC));
  // Weak: the timer must not keep the collector alive past collection.
  __weak typeof(self) weakSelf = self;
  dispatch_after(
      _deadlineTime, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [weakSelf
            failWithError:[NSError errorWithDomain:kTBErrorDomain
                                              code:2
                                          userInfo:@{
                                            NSLocalizedDescriptionKey :
                                                @"collection deadline exceeded"
                                          }]];
      });

  dispatch_group_t group = dispatch_group_create();
  for (TBWorkUnit* unit in units) {
    dispatch_group_enter(group);
    [queue addOperationWithBlock:^{
      [self processUnit:unit];
      dispatch_group_leave(group);
    }];
  }
  dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0),
                        ^{
                          [self finishWithCollectedItems];
                        });
}

- (void)cleanupOwnedFiles {
  [_lock lock];
  _cancelled = YES;
  NSString* dir = self.ownedFilesDirectory;
  [_lock unlock];
  [self cancelOutstandingProgress];
  if (dir) {
    [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
  }
}

#pragma mark - Completion (exactly once)

- (void)finishWithCollectedItems {
  [_lock lock];
  if (_finished) {
    [_lock unlock];
    return;
  }
  _finished = YES;
  NSArray<NSNumber*>* sortedKeys =
      [[_results allKeys] sortedArrayUsingSelector:@selector(compare:)];
  NSMutableArray<TBShareItem*>* items = [NSMutableArray array];
  for (NSNumber* key in sortedKeys) {
    [items addObject:_results[key]];
  }
  TBShareItemCollectionCompletion completion = _completion;
  // The caller's completion block captures this collector; keeping the
  // stored completion or results alive is a retain cycle.
  _completion = nil;
  _results = nil;
  [_lock unlock];
  [self cancelOutstandingProgress];

  // Past the deadline, report the timeout even if items were collected.
  dispatch_time_t now = dispatch_time(DISPATCH_TIME_NOW, 0);
  if (now >= _deadlineTime) {
    completion(@[], [NSError errorWithDomain:kTBErrorDomain
                                        code:2
                                    userInfo:@{
                                      NSLocalizedDescriptionKey :
                                          @"collection deadline exceeded"
                                    }]);
  } else if (items.count == 0) {
    completion(@[], [NSError errorWithDomain:kTBErrorDomain
                                        code:3
                                    userInfo:@{
                                      NSLocalizedDescriptionKey :
                                          @"no shareable items collected"
                                    }]);
  } else {
    completion(items, nil);
  }
}

- (void)failWithError:(NSError*)error {
  [_lock lock];
  if (_finished) {
    [_lock unlock];
    return;
  }
  _finished = YES;
  TBShareItemCollectionCompletion completion = _completion;
  _completion = nil;
  _results = nil;
  [_lock unlock];
  [self cancelOutstandingProgress];
  completion(@[], error);
}

#pragma mark - Progress tracking (best-effort cancellation)

- (void)trackProgress:(NSProgress*)progress {
  if (!progress) {
    return;
  }
  BOOL terminal = NO;
  [_lock lock];
  if (_finished || _cancelled) {
    terminal = YES;
  } else {
    [_progresses addObject:progress];
  }
  [_lock unlock];
  if (terminal) {
    // Registered after a terminal state: cancel right away (outside the
    // lock) - a tracked late progress would retain the collector.
    progress.cancellable = YES;
    [progress cancel];
  }
}

- (void)untrackProgress:(NSProgress*)progress {
  if (!progress) {
    return;
  }
  [_lock lock];
  [_progresses removeObject:progress];
  [_lock unlock];
}

- (void)cancelOutstandingProgress {
  [_lock lock];
  NSArray<NSProgress*>* progresses = [_progresses copy];
  [_progresses removeAllObjects];
  [_lock unlock];
  for (NSProgress* progress in progresses) {
    // Best effort: cancellation does not reliably stop the load; late
    // callbacks are discarded via the aborted-state checks.
    progress.cancellable = YES;
    [progress cancel];
  }
}

#pragma mark - Budget accounting

- (BOOL)tryReserve:(NSUInteger)bytes {
  [_lock lock];
  BOOL ok = NO;
  if (!_finished && !_cancelled &&
      bytes <= _maxAggregateBytes - _acceptedBytes - _reservedBytes) {
    _reservedBytes += bytes;
    ok = YES;
  }
  [_lock unlock];
  return ok;
}

- (void)commitReservation:(NSUInteger)bytes {
  [_lock lock];
  _reservedBytes -= bytes;
  _acceptedBytes += bytes;
  [_lock unlock];
}

- (void)releaseReservation:(NSUInteger)bytes {
  [_lock lock];
  _reservedBytes -= bytes;
  [_lock unlock];
}

/* Atomically adjusts an outstanding reservation of `from` bytes to `to`
 * bytes; returns NO (leaving the accounting untouched) if growing the
 * reservation would exceed the aggregate cap. */
- (BOOL)reconcileReservation:(NSUInteger)from to:(NSUInteger)to {
  [_lock lock];
  BOOL ok = NO;
  if (to >= from) {
    NSUInteger delta = to - from;
    if (delta <= _maxAggregateBytes - _acceptedBytes - _reservedBytes) {
      _reservedBytes += delta;
      ok = YES;
    }
  } else {
    _reservedBytes -= (from - to);
    ok = YES;
  }
  [_lock unlock];
  return ok;
}

- (void)addResult:(NSUInteger)index item:(TBShareItem*)item {
  [_lock lock];
  if (!_finished && !_cancelled && _results) {
    _results[@(index)] = item;
  }
  [_lock unlock];
}

- (BOOL)stateAborted {
  [_lock lock];
  BOOL aborted = _finished || _cancelled;
  [_lock unlock];
  return aborted;
}

/* NOTE: dispatch_semaphore_wait takes an ABSOLUTE dispatch_time_t,
 * not a relative delta. */
- (BOOL)waitForLoad:(dispatch_semaphore_t)semaphore {
  dispatch_time_t now = dispatch_time(DISPATCH_TIME_NOW, 0);
  if (_deadlineTime <= now) {
    return NO;
  }
  return dispatch_semaphore_wait(semaphore, _deadlineTime) == 0;
}

#pragma mark - Unit processing

- (void)processUnit:(TBWorkUnit*)unit {
  if ([self stateAborted]) {
    return;
  }
  if (unit.kind == TBWorkUnitContentText) {
    NSUInteger bytes =
        [unit.contentText lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (![self tryReserve:bytes]) {
      os_log(TBShareCollectorLog(), "skipped content text: over budget");
      return;
    }
    [self addResult:unit.index
               item:[TBShareItem itemWithText:unit.contentText]];
    [self commitReservation:bytes];
    return;
  }
  [self processProvider:unit.provider
        itemContentText:unit.contentText
                atIndex:unit.index];
}

- (void)processProvider:(NSItemProvider*)provider
        itemContentText:(NSString*)itemContentText
                atIndex:(NSUInteger)index {
  if ([self stateAborted]) {
    return;
  }

  NSMutableArray<TBCandidate*>* candidates = [NSMutableArray array];
  NSMutableSet<NSString*>* claimedUTIs = [NSMutableSet set];

  if ([provider hasItemConformingToTypeIdentifier:kTBTypeFileURL]) {
    [candidates addObject:[self candidateWithKind:TBCandidateFileURL uti:nil]];
    [claimedUTIs addObject:kTBTypeFileURL];
  }
  NSMutableSet<NSString*>* offeredImageUTIs = [NSMutableSet set];
  for (NSString* uti in TBKnownImageTypeIdentifiers()) {
    if (([provider.registeredTypeIdentifiers containsObject:uti] ||
         [provider hasItemConformingToTypeIdentifier:uti]) &&
        ![offeredImageUTIs containsObject:uti]) {
      [offeredImageUTIs addObject:uti];
      [candidates addObject:[self candidateWithKind:TBCandidateImageData
                                                uti:uti]];
      [claimedUTIs addObject:uti];
    }
  }
  if ([provider hasItemConformingToTypeIdentifier:@"public.image"]) {
    [offeredImageUTIs addObject:@"public.image"];
    [candidates addObject:[self candidateWithKind:TBCandidateImageData
                                              uti:@"public.image"]];
    [claimedUTIs addObject:@"public.image"];
  }
  for (NSString* uti in TBTextTypeIdentifiers()) {
    if ([provider hasItemConformingToTypeIdentifier:uti]) {
      [candidates addObject:[self candidateWithKind:TBCandidateText uti:uti]];
      [claimedUTIs addObject:uti];
    }
  }
  if ([provider hasItemConformingToTypeIdentifier:kTBTypeURL]) {
    [candidates addObject:[self candidateWithKind:TBCandidateWebURL uti:nil]];
    [claimedUTIs addObject:kTBTypeURL];
  }
  for (NSString* uti in provider.registeredTypeIdentifiers) {
    if (![claimedUTIs containsObject:uti]) {
      [candidates addObject:[self candidateWithKind:TBCandidateGenericFile
                                                uti:uti]];
    }
  }

  for (TBCandidate* candidate in candidates) {
    if ([self stateAborted]) {
      return;
    }
    TBLoadOutcome outcome = [self runCandidate:candidate
                                      provider:provider
                               itemContentText:itemContentText
                                       atIndex:index];
    switch (outcome) {
      case TBLoadOutcomeStored:
        return;
      case TBLoadOutcomeOverBudget:
        os_log(TBShareCollectorLog(), "skipped provider: over budget");
        return;
      case TBLoadOutcomeDeduplicated:
        os_log(TBShareCollectorLog(),
               "skipped provider: content already present");
        return;
      case TBLoadOutcomeFailed:
        break;
    }
  }
  os_log(TBShareCollectorLog(), "skipped provider: no loadable representation");
}

- (TBCandidate*)candidateWithKind:(TBCandidateKind)kind uti:(NSString*)uti {
  TBCandidate* candidate = [TBCandidate new];
  candidate.kind = kind;
  candidate.uti = uti;
  return candidate;
}

- (TBLoadOutcome)runCandidate:(TBCandidate*)candidate
                     provider:(NSItemProvider*)provider
              itemContentText:(NSString*)itemContentText
                      atIndex:(NSUInteger)index {
  switch (candidate.kind) {
    case TBCandidateFileURL:
      return [self loadFileURL:provider index:index];
    case TBCandidateImageData:
      return [self loadImage:provider uti:candidate.uti index:index];
    case TBCandidateText:
      return [self loadText:provider
            itemContentText:itemContentText
                    atIndex:index];
    case TBCandidateWebURL:
      return [self loadWebURL:provider index:index];
    case TBCandidateGenericFile:
      return [self loadFileRepresentation:provider
                                      uti:candidate.uti
                                    index:index];
  }
  return TBLoadOutcomeFailed;
}

#pragma mark - Load helpers (block the calling operation until the deadline)

- (TBLoadOutcome)loadFileURL:(NSItemProvider*)provider index:(NSUInteger)index {
  // Attempt 1: class-based load - the security-scoped fast path for
  // file-backed providers.
  TBLoadOutcome outcome = [self attemptFileURLClassLoad:provider index:index];
  if (outcome != TBLoadOutcomeFailed || [self stateAborted]) {
    return outcome;
  }
  // Attempt 2: class-based loading is not representation-specific (on a
  // mixed provider Foundation may return the web URL); select the
  // public.file-url representation explicitly.
  return [self attemptFileURLRepresentationLoad:provider index:index];
}

- (TBLoadOutcome)attemptFileURLClassLoad:(NSItemProvider*)provider
                                   index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  __block TBLoadOutcome outcome = TBLoadOutcomeFailed;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSProgress* progress = [provider
      loadObjectOfClass:[NSURL class]
      completionHandler:^(id<NSSecureCoding> object, NSError* error) {
        if (error || ![(id)object isKindOfClass:[NSURL class]]) {
          os_log(TBShareCollectorLog(), "file-url load failed: %{public}@",
                 error.localizedDescription ?: @"?");
          outcome = TBLoadOutcomeFailed;
        } else {
          outcome = [self handleFileURL:object index:index];
        }
        dispatch_semaphore_signal(semaphore);
      }];
  [self trackProgress:progress];
  BOOL completed = [self waitForLoad:semaphore];
  if (completed) {
    [self untrackProgress:progress];
  }
  return completed ? outcome : TBLoadOutcomeFailed;
}

/* The constructed URL carries no security scope, so materialization
 * only succeeds when the file is accessible. */
- (TBLoadOutcome)attemptFileURLRepresentationLoad:(NSItemProvider*)provider
                                            index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  __block TBLoadOutcome outcome = TBLoadOutcomeFailed;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSProgress* progress = [provider
      loadDataRepresentationForTypeIdentifier:kTBTypeFileURL
                            completionHandler:^(NSData* data, NSError* error) {
                              if (error || !data) {
                                os_log(TBShareCollectorLog(),
                                       "file-url representation failed: "
                                       "%{public}@",
                                       error.localizedDescription ?: @"?");
                                outcome = TBLoadOutcomeFailed;
                              } else {
                                outcome = [self
                                    handleFileURLRepresentationData:data
                                                              index:index];
                              }
                              dispatch_semaphore_signal(semaphore);
                            }];
  [self trackProgress:progress];
  BOOL completed = [self waitForLoad:semaphore];
  if (completed) {
    [self untrackProgress:progress];
  }
  return completed ? outcome : TBLoadOutcomeFailed;
}

- (TBLoadOutcome)handleFileURLRepresentationData:(NSData*)data
                                           index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  NSString* urlString = [[NSString alloc] initWithData:data
                                              encoding:NSUTF8StringEncoding];
  NSURL* url = urlString.length > 0 ? [NSURL URLWithString:urlString] : nil;
  if (!url || ![url.scheme isEqualToString:@"file"]) {
    os_log(TBShareCollectorLog(),
           "skipped: file-url representation had no file scheme");
    return TBLoadOutcomeFailed;
  }
  return [self materializeFileURL:url
                      displayName:url.lastPathComponent
                            index:index];
}

- (TBLoadOutcome)handleFileURL:(id)result index:(NSUInteger)index {
  NSURL* url = [result isKindOfClass:[NSURL class]] ? result : nil;
  if (!url || ![url.scheme isEqualToString:@"file"]) {
    os_log(TBShareCollectorLog(), "skipped: file-url had no file scheme");
    return TBLoadOutcomeFailed;
  }
  return [self materializeFileURL:url
                      displayName:url.lastPathComponent
                            index:index];
}

- (TBLoadOutcome)loadWebURL:(NSItemProvider*)provider index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  __block TBLoadOutcome outcome = TBLoadOutcomeFailed;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSProgress* progress =
      [provider loadObjectOfClass:[NSURL class]
                completionHandler:^(id<NSSecureCoding> object, NSError* error) {
                  if (error || ![(id)object isKindOfClass:[NSURL class]]) {
                    os_log(TBShareCollectorLog(), "url load failed: %{public}@",
                           error.localizedDescription ?: @"?");
                    outcome = TBLoadOutcomeFailed;
                  } else {
                    outcome = [self handleWebURL:object index:index];
                  }
                  dispatch_semaphore_signal(semaphore);
                }];
  [self trackProgress:progress];
  BOOL completed = [self waitForLoad:semaphore];
  if (completed) {
    [self untrackProgress:progress];
  }
  return completed ? outcome : TBLoadOutcomeFailed;
}

- (TBLoadOutcome)handleWebURL:(id)result index:(NSUInteger)index {
  NSURL* url = [result isKindOfClass:[NSURL class]] ? result : nil;
  if (!url || [url.scheme isEqualToString:@"file"]) {
    os_log(TBShareCollectorLog(), "skipped: url had no web scheme");
    return TBLoadOutcomeFailed;
  }
  NSString* absolute = url.absoluteString;
  NSUInteger bytes = [absolute lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
  if (![self tryReserve:bytes]) {
    os_log(TBShareCollectorLog(), "skipped url: over budget");
    return TBLoadOutcomeOverBudget;
  }
  [self addResult:index item:[TBShareItem itemWithURL:url]];
  [self commitReservation:bytes];
  return TBLoadOutcomeStored;
}

- (TBLoadOutcome)loadImage:(NSItemProvider*)provider
                       uti:(NSString*)uti
                     index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  __block TBLoadOutcome outcome = TBLoadOutcomeFailed;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSProgress* progress = [provider
      loadDataRepresentationForTypeIdentifier:uti
                            completionHandler:^(NSData* data, NSError* error) {
                              if (error || !data) {
                                os_log(TBShareCollectorLog(),
                                       "image load failed (%{public}@): "
                                       "%{public}@",
                                       uti, error.localizedDescription ?: @"?");
                                outcome = TBLoadOutcomeFailed;
                              } else {
                                outcome =
                                    [self handleImageData:data
                                                      uti:uti
                                            suggestedName:provider.suggestedName
                                                    index:index];
                              }
                              dispatch_semaphore_signal(semaphore);
                            }];
  [self trackProgress:progress];
  BOOL completed = [self waitForLoad:semaphore];
  if (completed) {
    [self untrackProgress:progress];
  }
  return completed ? outcome : TBLoadOutcomeFailed;
}

- (TBLoadOutcome)handleImageData:(NSData*)data
                             uti:(NSString*)uti
                   suggestedName:(NSString*)suggestedName
                           index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  NSUInteger bytes = data.length;
  if (![self tryReserve:bytes]) {
    os_log(TBShareCollectorLog(), "skipped image data: over budget");
    return TBLoadOutcomeOverBudget;
  }
  NSString* displayName = TBCorrectedDisplayName(suggestedName, uti);
  if (displayName.length == 0) {
    displayName =
        [NSString stringWithFormat:@"shared-image.%@", TBExtensionForUTI(uti)];
  }
  [self addResult:index
             item:[TBShareItem itemWithData:data
                          suggestedFilename:displayName]];
  [self commitReservation:bytes];
  return TBLoadOutcomeStored;
}

- (TBLoadOutcome)loadText:(NSItemProvider*)provider
          itemContentText:(NSString*)itemContentText
                  atIndex:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  __block TBLoadOutcome outcome = TBLoadOutcomeFailed;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSProgress* progress = [provider
      loadObjectOfClass:[NSString class]
      completionHandler:^(id<NSSecureCoding> object, NSError* error) {
        if (error || ![(id)object isKindOfClass:[NSString class]]) {
          os_log(TBShareCollectorLog(), "text load failed: %{public}@",
                 error.localizedDescription ?: @"?");
          outcome = TBLoadOutcomeFailed;
        } else {
          outcome = [self handleText:(NSString*)object
                     itemContentText:itemContentText
                             atIndex:index];
        }
        dispatch_semaphore_signal(semaphore);
      }];
  [self trackProgress:progress];
  BOOL completed = [self waitForLoad:semaphore];
  if (completed) {
    [self untrackProgress:progress];
  }
  return completed ? outcome : TBLoadOutcomeFailed;
}

- (TBLoadOutcome)handleText:(NSString*)text
            itemContentText:(NSString*)itemContentText
                    atIndex:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  if (text.length == 0) {
    // An empty string carries nothing: fall through instead of opening a
    // blank draft.
    os_log(TBShareCollectorLog(), "skipped empty text representation");
    return TBLoadOutcomeFailed;
  }
  if (itemContentText.length > 0 && [text isEqualToString:itemContentText]) {
    os_log(TBShareCollectorLog(),
           "deduplicated provider text equal to content text");
    return TBLoadOutcomeDeduplicated;
  }
  NSUInteger bytes = [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
  if (![self tryReserve:bytes]) {
    os_log(TBShareCollectorLog(), "skipped text: over budget");
    return TBLoadOutcomeOverBudget;
  }
  [self addResult:index item:[TBShareItem itemWithText:text]];
  [self commitReservation:bytes];
  return TBLoadOutcomeStored;
}

/* The system deletes the transient file when the handler returns, so the
 * copy happens inside it. */
- (TBLoadOutcome)loadFileRepresentation:(NSItemProvider*)provider
                                    uti:(NSString*)uti
                                  index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  __block TBLoadOutcome outcome = TBLoadOutcomeFailed;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  NSProgress* progress = [provider
      loadFileRepresentationForTypeIdentifier:uti
                            completionHandler:^(NSURL* tempURL,
                                                NSError* error) {
                              if (error || !tempURL) {
                                os_log(TBShareCollectorLog(),
                                       "file representation failed "
                                       "(%{public}@): %{public}@",
                                       uti, error.localizedDescription ?: @"?");
                                outcome = TBLoadOutcomeFailed;
                              } else {
                                NSString* displayName = TBCorrectedDisplayName(
                                    provider.suggestedName, uti);
                                if (displayName.length == 0) {
                                  displayName = [NSString
                                      stringWithFormat:@"shared-file.%@",
                                                       TBExtensionForUTI(uti)];
                                }
                                outcome = [self materializeFileURL:tempURL
                                                       displayName:displayName
                                                             index:index];
                              }
                              dispatch_semaphore_signal(semaphore);
                            }];
  [self trackProgress:progress];
  BOOL completed = [self waitForLoad:semaphore];
  if (completed) {
    [self untrackProgress:progress];
  }
  return completed ? outcome : TBLoadOutcomeFailed;
}

#pragma mark - File materialization

- (TBLoadOutcome)materializeFileURL:(NSURL*)url
                        displayName:(NSString*)displayName
                              index:(NSUInteger)index {
  if ([self stateAborted]) {
    return TBLoadOutcomeFailed;
  }
  // Security-scoped access BEFORE inspecting the source.
  BOOL scoped = [url startAccessingSecurityScopedResource];
  TBLoadOutcome outcome = [self materializeFileURLInsideAccess:url
                                                   displayName:displayName
                                                         index:index];
  if (scoped) {
    [url stopAccessingSecurityScopedResource];
  }
  return outcome;
}

- (TBLoadOutcome)materializeFileURLInsideAccess:(NSURL*)url
                                    displayName:(NSString*)displayName
                                          index:(NSUInteger)index {
  NSString* sourcePath = url.path;
  if (sourcePath.length == 0) {
    return TBLoadOutcomeFailed;
  }

  // Resolve symlinks so the type and size checks see the real target.
  NSURL* resolvedURL = [url URLByResolvingSymlinksInPath] ?: url;
  NSString* resolvedPath = resolvedURL.path ?: sourcePath;

  NSDictionary<NSFileAttributeKey, id>* attrs =
      [[NSFileManager defaultManager] attributesOfItemAtPath:resolvedPath
                                                       error:nil];
  if (!attrs) {
    // Unknown size: refuse rather than risk bypassing the cap.
    os_log(TBShareCollectorLog(), "skipped file: cannot stat source");
    return TBLoadOutcomeFailed;
  }
  if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
    os_log(TBShareCollectorLog(),
           "skipped non-regular file (directory or special file)");
    return TBLoadOutcomeFailed;
  }
  NSUInteger size = [attrs[NSFileSize] unsignedLongLongValue];
  if (![self tryReserve:size]) {
    os_log(TBShareCollectorLog(), "skipped file (size %llu): over budget",
           (unsigned long long)size);
    return TBLoadOutcomeOverBudget;
  }

  // The owned name is opaque: long display names would overflow NAME_MAX;
  // the display name lives only in MIME metadata.
  NSString* ownedPath = [self.ownedFilesDirectory
      stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
  NSError* copyError = nil;
  BOOL copied = [[NSFileManager defaultManager] copyItemAtPath:resolvedPath
                                                        toPath:ownedPath
                                                         error:&copyError];
  if (!copied || [self stateAborted]) {
    [self releaseReservation:size];
    if (copied) {
      [[NSFileManager defaultManager] removeItemAtPath:ownedPath error:nil];
    }
    os_log(TBShareCollectorLog(), "file copy failed: %{public}@",
           copyError.localizedDescription ?: @"aborted");
    return TBLoadOutcomeFailed;
  }

  // Trust the owned snapshot's attributes, not the source's (it can change
  // under us). Never re-copy: a second copy could grow past the cap again -
  // reconcile the reservation to the snapshot's real size.
  NSDictionary<NSFileAttributeKey, id>* copyAttrs =
      [[NSFileManager defaultManager] attributesOfItemAtPath:ownedPath
                                                       error:nil];
  NSUInteger actual =
      copyAttrs ? [copyAttrs[NSFileSize] unsignedLongLongValue] : 0;
  if (!copyAttrs ||
      ![copyAttrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
    [[NSFileManager defaultManager] removeItemAtPath:ownedPath error:nil];
    [self releaseReservation:size];
    os_log(TBShareCollectorLog(), "owned snapshot is not a regular file");
    return TBLoadOutcomeFailed;
  }
  if (![self reconcileReservation:size to:actual]) {
    [[NSFileManager defaultManager] removeItemAtPath:ownedPath error:nil];
    [self releaseReservation:size];
    os_log(TBShareCollectorLog(),
           "skipped file (snapshot size %llu): over budget",
           (unsigned long long)actual);
    return TBLoadOutcomeOverBudget;
  }

  [self addResult:index
             item:[TBShareItem itemWithFileAtPath:ownedPath
                                      displayName:displayName]];
  [self commitReservation:actual];
  return TBLoadOutcomeStored;
}

@end