/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import "TBShareItemCollector.h"

#import "TBShareTestMain.h"

#import <atomic>
#import <objc/runtime.h>

#pragma mark - Stub NSItemProviderWriting classes (test-only)

/* One concrete class per advertised UTI set: initWithObject: reads the
 * CLASS-level writableTypeIdentifiersForItemProvider, so per-instance UTI
 * variation needs one class per scenario. */

@interface TBTestStubWriter : NSObject <NSItemProviderWriting> {
 @protected
  NSData* _data;
  BOOL _fail;
  BOOL _stall;
}
- (instancetype)initWithData:(nullable NSData*)data
                        fail:(BOOL)fail
                       stall:(BOOL)stall;
@end

@implementation TBTestStubWriter

- (instancetype)initWithData:(NSData*)data fail:(BOOL)fail stall:(BOOL)stall {
  if ((self = [super init])) {
    _data = data;
    _fail = fail;
    _stall = stall;
  }
  return self;
}

+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[];
}

- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  if (_stall) {
    return nil;  // never call back (deadline test)
  }
  if (_fail) {
    completionHandler(nil, [NSError errorWithDomain:@"TBTestStubWriter"
                                               code:1
                                           userInfo:nil]);
    return nil;
  }
  completionHandler(_data ?: [NSData data], nil);
  return nil;
}

@end

@interface TBTestJPEGWriter : TBTestStubWriter
@end
@implementation TBTestJPEGWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.jpeg" ];
}
@end

@interface TBTestDataWriter : TBTestStubWriter
@end
@implementation TBTestDataWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.data" ];
}
@end

@interface TBTestFailWriter : TBTestStubWriter
@end
@implementation TBTestFailWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"com.tbtest.fail" ];
}
@end

/* Advertises jpeg AND png; a missing data entry fails that representation. */
@interface TBTestJpegPngWriter : NSObject <NSItemProviderWriting> {
 @protected
  NSDictionary<NSString*, NSData*>* _dataByType;
}
- (instancetype)initWithDataByType:
    (NSDictionary<NSString*, NSData*>*)dataByType;
@end

@implementation TBTestJpegPngWriter
- (instancetype)initWithDataByType:
    (NSDictionary<NSString*, NSData*>*)dataByType {
  if ((self = [super init])) {
    _dataByType = dataByType;
  }
  return self;
}
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.jpeg", @"public.png" ];
}
- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  NSData* data = _dataByType[typeIdentifier];
  if (!data) {
    completionHandler(nil, [NSError errorWithDomain:@"TBTestStub"
                                               code:1
                                           userInfo:nil]);
  } else {
    completionHandler(data, nil);
  }
  return nil;
}
@end

@interface TBTestGifWriter : TBTestStubWriter
@end
@implementation TBTestGifWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"com.compuserve.gif" ];
}
@end

@interface TBTestPdfWriter : TBTestStubWriter
@end
@implementation TBTestPdfWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"com.adobe.pdf" ];
}
@end

@interface TBTestBmpWriter : TBTestStubWriter
@end
@implementation TBTestBmpWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"com.microsoft.bmp" ];
}
@end

@interface TBTestMp4Writer : TBTestStubWriter
@end
@implementation TBTestMp4Writer
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.mpeg-4" ];
}
@end

@interface TBTestEmptyTextWriter : TBTestStubWriter
@end
@implementation TBTestEmptyTextWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.text" ];
}
- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  completionHandler([NSData data], nil);
  return nil;
}
@end

/* Calls back only after `delay` seconds; optionally signals a semaphore
 * once that callback has been invoked. */
@interface TBTestDelayedWriter : TBTestStubWriter {
  NSTimeInterval _delay;
  dispatch_semaphore_t _callbackSignal;
}
- (instancetype)initWithDelay:(NSTimeInterval)delay data:(NSData*)data;
- (void)notifyAfterCallback:(dispatch_semaphore_t)signal;
@end

@implementation TBTestDelayedWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.data" ];
}
- (instancetype)initWithDelay:(NSTimeInterval)delay data:(NSData*)data {
  if ((self = [super initWithData:data fail:NO stall:NO])) {
    _delay = delay;
  }
  return self;
}
- (void)notifyAfterCallback:(dispatch_semaphore_t)signal {
  _callbackSignal = signal;
}
- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(_delay * NSEC_PER_SEC)),
      dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        completionHandler([@"late" dataUsingEncoding:NSUTF8StringEncoding],
                          nil);
        if (_callbackSignal) {
          dispatch_semaphore_signal(_callbackSignal);
        }
      });
  return nil;
}
@end

/* Hands back an NSProgress only after `delay` seconds, then fails the
 * load. */
@interface TBTestLateProgressWriter : TBTestStubWriter {
  NSTimeInterval _delay;
  NSMutableArray<NSProgress*>* _returnedProgress;
  dispatch_semaphore_t _progressSignal;
}
- (instancetype)initWithDelay:(NSTimeInterval)delay;
- (NSArray<NSProgress*>*)returnedProgress;
- (dispatch_semaphore_t)progressSignal;
@end

@implementation TBTestLateProgressWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.png" ];
}
- (instancetype)initWithDelay:(NSTimeInterval)delay {
  if ((self = [super initWithData:nil fail:NO stall:NO])) {
    _delay = delay;
    _returnedProgress = [NSMutableArray array];
    _progressSignal = dispatch_semaphore_create(0);
  }
  return self;
}
- (NSArray<NSProgress*>*)returnedProgress {
  @synchronized(_returnedProgress) {
    return [_returnedProgress copy];
  }
}
- (dispatch_semaphore_t)progressSignal {
  return _progressSignal;
}
- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  [NSThread sleepForTimeInterval:_delay];
  NSProgress* progress = [[NSProgress alloc] init];
  @synchronized(_returnedProgress) {
    [_returnedProgress addObject:progress];
  }
  dispatch_semaphore_signal(_progressSignal);
  dispatch_after(
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
      dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        completionHandler(nil, [NSError errorWithDomain:@"TBTestLateProgress"
                                                   code:1
                                               userInfo:nil]);
      });
  return progress;
}
@end

@interface TBTestMixedURLWriter : NSObject <NSItemProviderWriting> {
  NSString* _fileURLString;
  NSString* _webURLString;
}
- (instancetype)initWithFileURLString:(NSString*)fileURLString
                         webURLString:(NSString*)webURLString;
@end

@implementation TBTestMixedURLWriter
- (instancetype)initWithFileURLString:(NSString*)fileURLString
                         webURLString:(NSString*)webURLString {
  if ((self = [super init])) {
    _fileURLString = [fileURLString copy];
    _webURLString = [webURLString copy];
  }
  return self;
}
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.file-url", @"public.url" ];
}
- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  NSString* payload = nil;
  if ([typeIdentifier isEqualToString:@"public.file-url"]) {
    payload = _fileURLString;
  } else if ([typeIdentifier isEqualToString:@"public.url"]) {
    payload = _webURLString;
  }
  if (payload.length > 0) {
    completionHandler([payload dataUsingEncoding:NSUTF8StringEncoding], nil);
  } else {
    completionHandler(nil, [NSError errorWithDomain:@"TBTestMixedURL"
                                               code:1
                                           userInfo:nil]);
  }
  return nil;
}
@end

/* Base for per-UTI data stubs: a missing dictionary entry fails that type's
 * load. */
@interface TBTestMultiTypeWriterBase : NSObject <NSItemProviderWriting> {
 @protected
  NSDictionary<NSString*, NSData*>* _dataByType;
}
- (instancetype)initWithDataByType:
    (NSDictionary<NSString*, NSData*>*)dataByType;
@end

@implementation TBTestMultiTypeWriterBase
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[];  // Subclasses override; keeps the protocol satisfied here.
}
- (instancetype)initWithDataByType:
    (NSDictionary<NSString*, NSData*>*)dataByType {
  if ((self = [super init])) {
    _dataByType = [dataByType copy];
  }
  return self;
}
- (NSProgress*)loadDataWithTypeIdentifier:(NSString*)typeIdentifier
         forItemProviderCompletionHandler:
             (void (^)(NSData* _Nullable data,
                       NSError* _Nullable error))completionHandler {
  NSData* data = _dataByType[typeIdentifier];
  if (!data) {
    completionHandler(nil, [NSError errorWithDomain:@"TBTestMultiType"
                                               code:1
                                           userInfo:nil]);
  } else {
    completionHandler(data, nil);
  }
  return nil;
}
@end

@interface TBTestPdfBmpWriter : TBTestMultiTypeWriterBase
@end
@implementation TBTestPdfBmpWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"com.adobe.pdf", @"com.microsoft.bmp" ];
}
@end

/* The utf8-plain-text type is what the class-based NSString load can
 * coerce. */
@interface TBTestJpegBmpTextWriter : TBTestMultiTypeWriterBase
@end
@implementation TBTestJpegBmpTextWriter
+ (NSArray<NSString*>*)writableTypeIdentifiersForItemProvider {
  return @[ @"public.jpeg", @"com.microsoft.bmp", @"public.utf8-plain-text" ];
}
@end

#pragma mark - Helpers

static NSExtensionItem* TBMakeItem(NSString* contentText,
                                   NSArray<NSItemProvider*>* attachments) {
  NSExtensionItem* item = [[NSExtensionItem alloc] init];
  if (contentText) {
    item.attributedContentText =
        [[NSAttributedString alloc] initWithString:contentText];
  }
  if (attachments) {
    item.attachments = attachments;
  }
  return item;
}

/* Drives collection synchronously; fails if completion never fires (15 s)
 * or fires more than once. */
static NSArray<TBShareItem*>* TBCollectSync(NSArray<NSExtensionItem*>* items,
                                            TBShareItemCollector* collector,
                                            NSError** outError) {
  __block NSArray<TBShareItem*>* resultItems = nil;
  __block NSError* resultError = nil;
  __block NSInteger completionCount = 0;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  [collector collectFromExtensionItems:items
                            completion:^(NSArray<TBShareItem*>* collected,
                                         NSError* error) {
                              resultItems = collected;
                              resultError = error;
                              completionCount++;
                              dispatch_semaphore_signal(semaphore);
                            }];
  long waited = dispatch_semaphore_wait(
      semaphore,
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)));
  TB_CHECK_TRUE(waited == 0);
  TB_CHECK_EQ(completionCount, 1);
  if (outError) {
    *outError = resultError;
  }
  return resultItems ?: @[];
}

static NSData* TBReadFile(NSString* path) {
  return [NSData dataWithContentsOfFile:path];
}

static NSString* TBStr(NSData* data) {
  return data ? [[NSString alloc] initWithData:data
                                      encoding:NSUTF8StringEncoding]
              : nil;
}

#pragma mark - Tests

TB_TEST(testContentTextOnly) {
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(@"Hello text", nil) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeText);
    TB_CHECK_STREQ(items[0].string, @"Hello text");
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testFileUrlMaterialized) {
  NSString* sourcePath = TBCreateTempFileWithContents(@"file bytes here");
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:sourcePath]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeFile);
    TB_CHECK_TRUE(items[0].path != nil);
    TB_CHECK_FALSE([items[0].path isEqualToString:sourcePath]);
    TB_CHECK_TRUE(
        [[NSFileManager defaultManager] fileExistsAtPath:items[0].path]);
    TB_CHECK_STREQ(TBStr(TBReadFile(items[0].path)), @"file bytes here");
    TB_CHECK_STREQ(items[0].displayName, sourcePath.lastPathComponent);
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testOwnedCopiesIndependentOfSource) {
  NSString* sourcePath = TBCreateTempFileWithContents(@"independent bytes");
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:sourcePath]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    [[NSFileManager defaultManager] removeItemAtPath:sourcePath error:nil];
    NSError* error = nil;
    NSData* eml = [TBShareEmlBuilder emlDataWithItems:items error:&error];
    TB_CHECK_TRUE(eml != nil);
    TB_CHECK_STREQ([[NSString alloc] initWithData:TBReadFile(items[0].path)
                                         encoding:NSUTF8StringEncoding],
                   @"independent bytes");
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testDataImageNaming) {
  NSData* jpegBytes = [@"fakejpeg" dataUsingEncoding:NSUTF8StringEncoding];
  NSItemProvider* p1 = [[NSItemProvider alloc]
      initWithObject:[[TBTestJPEGWriter alloc] initWithData:jpegBytes
                                                       fail:NO
                                                      stall:NO]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ p1 ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_TRUE([items[0].displayName hasSuffix:@".jpg"]);
  }

  NSItemProvider* p2 = [[NSItemProvider alloc]
      initWithObject:[[TBTestJPEGWriter alloc] initWithData:jpegBytes
                                                       fail:NO
                                                      stall:NO]];
  p2.suggestedName = @"my photo";
  NSArray<TBShareItem*>* items2 = TBCollectSync(
      @[ TBMakeItem(nil, @[ p2 ]) ], [[TBShareItemCollector alloc] init], NULL);
  TB_CHECK_EQ(items2.count, 1);
  if (items2.count == 1) {
    TB_CHECK_STREQ(items2[0].displayName, @"my photo");
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testDistinctContentTextPlusProviderText) {
  NSItemProvider* providerB = [[NSItemProvider alloc] initWithObject:@"B"];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(@"A", @[ providerB ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 2);

  NSItemProvider* providerSame = [[NSItemProvider alloc] initWithObject:@"A"];
  NSArray<TBShareItem*>* items2 =
      TBCollectSync(@[ TBMakeItem(@"A", @[ providerSame ]) ],
                    [[TBShareItemCollector alloc] init], NULL);
  TB_CHECK_EQ(items2.count, 1);
  [collector cleanupOwnedFiles];
}

TB_TEST(testContentTextPlusFileAttachment) {
  NSString* sourcePath = TBCreateTempFileWithContents(@"ABC");
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:sourcePath]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(@"A", @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 2);
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:items error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (eml) {
    NSString* text = [[NSString alloc] initWithData:eml
                                           encoding:NSUTF8StringEncoding];
    TB_CHECK_TRUE([text containsString:@"Content-Disposition: attachment"]);
    // The body is base64-encoded: decode the body part before asserting.
    NSArray<NSString*>* parts = TBExtractParts(text, TBExtractBoundary(text));
    for (NSString* part in parts) {
      if (![TBPartHeaders(part)
              containsString:@"Content-Disposition: attachment"]) {
        TB_CHECK_TRUE([TBStr(TBPartDecodedData(part)) containsString:@"A"]);
      }
    }
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testURLOnlyProvider) {
  NSURL* pageURL = [NSURL URLWithString:@"https://example.com/page"];
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:pageURL];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeURL);
    TB_CHECK_STREQ(items[0].url.absoluteString, @"https://example.com/page");
  }
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:items error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (eml) {
    // The body is base64-encoded: decode the body part before asserting.
    NSString* text = TBStr(eml);
    NSArray<NSString*>* parts = TBExtractParts(text, TBExtractBoundary(text));
    TB_CHECK_EQ(parts.count, 1);
    if (parts.count == 1) {
      TB_CHECK_TRUE([TBStr(TBPartDecodedData(parts[0]))
          containsString:@"https://example.com/page"]);
    }
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testGenericFileBackedProvider) {
  NSData* bytes = [@"generic payload" dataUsingEncoding:NSUTF8StringEncoding];
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithObject:[[TBTestDataWriter alloc] initWithData:bytes
                                                       fail:NO
                                                      stall:NO]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeFile);
    TB_CHECK_TRUE(items[0].path != nil);
    TB_CHECK_STREQ(TBStr(TBReadFile(items[0].path)), @"generic payload");
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testIdenticalBasenames) {
  NSString* dirA = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"tb-a-%@",
                                                          [[NSUUID UUID]
                                                              UUIDString]]];
  NSString* dirB = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"tb-b-%@",
                                                          [[NSUUID UUID]
                                                              UUIDString]]];
  [[NSFileManager defaultManager] createDirectoryAtPath:dirA
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  [[NSFileManager defaultManager] createDirectoryAtPath:dirB
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  NSString* pathA = [dirA stringByAppendingPathComponent:@"report.pdf"];
  NSString* pathB = [dirB stringByAppendingPathComponent:@"report.pdf"];
  [@"AAA" writeToFile:pathA
           atomically:YES
             encoding:NSUTF8StringEncoding
                error:nil];
  [@"BBB" writeToFile:pathB
           atomically:YES
             encoding:NSUTF8StringEncoding
                error:nil];

  NSItemProvider* pA = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:pathA]];
  NSItemProvider* pB = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:pathB]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ pA, pB ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 2);
  if (items.count == 2) {
    TB_CHECK_FALSE([items[0].path isEqualToString:items[1].path]);
    TB_CHECK_STREQ(items[0].displayName, @"report.pdf");
    TB_CHECK_STREQ(items[1].displayName, @"report.pdf");
    NSString* content0 =
        [[NSString alloc] initWithData:TBReadFile(items[0].path)
                              encoding:NSUTF8StringEncoding];
    TB_CHECK_TRUE([content0 isEqualToString:@"AAA"] ||
                  [content0 isEqualToString:@"BBB"]);
  }
  [[NSFileManager defaultManager] removeItemAtPath:dirA error:nil];
  [[NSFileManager defaultManager] removeItemAtPath:dirB error:nil];
  [collector cleanupOwnedFiles];
}

TB_TEST(testFailingProviderSkipped) {
  NSItemProvider* failing = [[NSItemProvider alloc]
      initWithObject:[[TBTestFailWriter alloc] initWithData:nil
                                                       fail:YES
                                                      stall:NO]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSError* error = nil;
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(@"ok", @[ failing ]) ], collector, &error);
  TB_CHECK_EQ(items.count, 1);
  TB_CHECK_TRUE(error == nil);
  [collector cleanupOwnedFiles];
}

TB_TEST(testAllFailReturnsError) {
  NSItemProvider* failing = [[NSItemProvider alloc]
      initWithObject:[[TBTestFailWriter alloc] initWithData:nil
                                                       fail:YES
                                                      stall:NO]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSError* error = nil;
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ failing ]) ], collector, &error);
  TB_CHECK_EQ(items.count, 0);
  TB_CHECK_TRUE(error != nil);
  [collector cleanupOwnedFiles];
  TB_CHECK_TRUE(collector.ownedFilesDirectory == nil ||
                ![[NSFileManager defaultManager]
                    fileExistsAtPath:collector.ownedFilesDirectory]);
}

TB_TEST(testOrderPreserved) {
  NSString* sourcePath = TBCreateTempFileWithContents(@"ordered");
  NSItemProvider* textProvider = [[NSItemProvider alloc] initWithObject:@"T"];
  NSItemProvider* fileProvider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:sourcePath]];
  NSItemProvider* imageProvider = [[NSItemProvider alloc]
      initWithObject:
          [[TBTestJPEGWriter alloc]
              initWithData:[@"img" dataUsingEncoding:NSUTF8StringEncoding]
                      fail:NO
                     stall:NO]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items = TBCollectSync(
      @[ TBMakeItem(nil, @[ textProvider, fileProvider, imageProvider ]) ],
      collector, NULL);
  TB_CHECK_EQ(items.count, 3);
  if (items.count == 3) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeText);
    TB_CHECK_EQ((NSInteger)items[1].type, (NSInteger)TBShareItemTypeFile);
    TB_CHECK_EQ((NSInteger)items[2].type, (NSInteger)TBShareItemTypeData);
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testCapBoundary) {
  NSString* smallPath = TBCreateTempFileWithContents(@"s");  // 1 byte
  NSString* largePath =
      TBCreateTempFileWithContents(@"large-file-content-over-cap");
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  collector.maxAggregateBytes = 10;

  NSItemProvider* pSmall = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:smallPath]];
  NSItemProvider* pLarge = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:largePath]];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ pSmall, pLarge ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_STREQ(TBStr(TBReadFile(items[0].path)), @"s");
  }
  [collector cleanupOwnedFiles];

  TBShareItemCollector* collector2 = [[TBShareItemCollector alloc] init];
  collector2.maxAggregateBytes = 3;
  NSItemProvider* pOnly = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:largePath]];
  NSError* error = nil;
  NSArray<TBShareItem*>* items2 =
      TBCollectSync(@[ TBMakeItem(nil, @[ pOnly ]) ], collector2, &error);
  TB_CHECK_EQ(items2.count, 0);
  TB_CHECK_TRUE(error != nil);
  [collector2 cleanupOwnedFiles];
}

TB_TEST(testAggregateReservationConcurrent) {
  NSMutableString* s100 = [NSMutableString string];
  for (int i = 0; i < 100; i++) {
    [s100 appendString:@"x"];
  }
  NSString* path1 = TBCreateTempFileWithContents(s100);
  NSString* path2 = TBCreateTempFileWithContents(s100);
  NSItemProvider* p1 = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:path1]];
  NSItemProvider* p2 = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:path2]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  collector.maxAggregateBytes = 150;
  collector.maxConcurrentLoads = 3;
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ p1, p2 ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  NSUInteger accepted = 0;
  for (TBShareItem* item in items) {
    accepted += TBReadFile(item.path).length;
  }
  TB_CHECK_EQ(accepted, 100);
  [collector cleanupOwnedFiles];
}

TB_TEST(testDeadlineExpiry) {
  NSItemProvider* stalling = [[NSItemProvider alloc]
      initWithObject:[[TBTestDataWriter alloc] initWithData:nil
                                                       fail:NO
                                                      stall:YES]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  collector.collectionDeadlineSeconds = 1;
  __block NSArray<TBShareItem*>* resultItems = nil;
  __block NSError* resultError = nil;
  __block NSInteger completionCount = 0;
  __block NSTimeInterval elapsed = -1;
  NSDate* start = [NSDate date];
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  [collector collectFromExtensionItems:@[ TBMakeItem(nil, @[ stalling ]) ]
                            completion:^(NSArray<TBShareItem*>* items,
                                         NSError* error) {
                              resultItems = items;
                              resultError = error;
                              elapsed =
                                  [[NSDate date] timeIntervalSinceDate:start];
                              completionCount++;
                              dispatch_semaphore_signal(semaphore);
                            }];
  long waited = dispatch_semaphore_wait(
      semaphore,
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)));
  TB_CHECK_TRUE(waited == 0);
  TB_CHECK_EQ(completionCount, 1);
  // The deadline (1 s) must be respected: an immediate error means the
  // completion did not wait for the stalled load.
  TB_CHECK_TRUE(elapsed >= 0.9);
  TB_CHECK_EQ((resultItems ?: @[]).count, 0);
  TB_CHECK_TRUE(resultError != nil);
  TB_CHECK_STREQ(resultError.domain, @"TBShareItemCollector");
  TB_CHECK_EQ((NSInteger)resultError.code, 2);
  [collector cleanupOwnedFiles];
  // The stalling load never calls back, so no late write can follow; the
  // owned directory must stay gone.
  NSString* dir = collector.ownedFilesDirectory;
  TB_CHECK_TRUE(dir == nil ||
                ![[NSFileManager defaultManager] fileExistsAtPath:dir]);
}

#pragma mark - Final-review regression tests (fix pass)

TB_TEST(testFailingImageRepresentationFallsThrough) {
  NSData* pngBytes = [@"pngdata" dataUsingEncoding:NSUTF8StringEncoding];
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithObject:[[TBTestJpegPngWriter alloc]
                         initWithDataByType:@{@"public.png" : pngBytes}]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_TRUE([items[0].displayName hasSuffix:@".png"]);
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testDirectorySkippedOtherItemsSurvive) {
  NSString* dirPath = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"tb-dir-%@",
                                                          [[NSUUID UUID]
                                                              UUIDString]]];
  [[NSFileManager defaultManager] createDirectoryAtPath:dirPath
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:nil];
  NSItemProvider* dirProvider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:dirPath]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items = TBCollectSync(
      @[ TBMakeItem(@"keep me", @[ dirProvider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeText);
    TB_CHECK_STREQ(items[0].string, @"keep me");
  }
  [[NSFileManager defaultManager] removeItemAtPath:dirPath error:nil];
  [collector cleanupOwnedFiles];
}

TB_TEST(testSymlinkRespectedCap) {
  NSMutableString* big = [NSMutableString string];
  for (int i = 0; i < 2000; i++) {
    [big appendString:@"x"];
  }
  NSString* target = TBCreateTempFileWithContents(big);
  NSString* link = [target
      stringByReplacingOccurrencesOfString:target.lastPathComponent
                                withString:[NSString
                                               stringWithFormat:
                                                   @"link-%@",
                                                   [[NSUUID UUID] UUIDString]]];
  [[NSFileManager defaultManager] createSymbolicLinkAtPath:link
                                       withDestinationPath:target
                                                     error:nil];
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:link]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  collector.maxAggregateBytes = 1000;
  NSError* error = nil;
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, &error);
  TB_CHECK_EQ(items.count, 0);
  TB_CHECK_TRUE(error != nil);
  [[NSFileManager defaultManager] removeItemAtPath:target error:nil];
  [[NSFileManager defaultManager] removeItemAtPath:link error:nil];
  [collector cleanupOwnedFiles];
}

TB_TEST(testLateCallbackAfterDeadline) {
  TBTestDelayedWriter* writer = [[TBTestDelayedWriter alloc]
      initWithDelay:1.5
               data:[@"late" dataUsingEncoding:NSUTF8StringEncoding]];
  dispatch_semaphore_t callbackArrived = dispatch_semaphore_create(0);
  [writer notifyAfterCallback:callbackArrived];
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  collector.collectionDeadlineSeconds = 0.5;
  __block NSInteger completionCount = 0;
  __block NSError* resultError = nil;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  [collector collectFromExtensionItems:@[ TBMakeItem(nil, @[ provider ]) ]
                            completion:^(NSArray<TBShareItem*>* items,
                                         NSError* error) {
                              completionCount++;
                              resultError = error;
                              dispatch_semaphore_signal(semaphore);
                            }];
  long waited = dispatch_semaphore_wait(
      semaphore,
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)));
  TB_CHECK_TRUE(waited == 0);
  TB_CHECK_TRUE(resultError != nil);
  TB_CHECK_STREQ(resultError.domain, @"TBShareItemCollector");
  TB_CHECK_EQ((NSInteger)resultError.code, 2);
  [collector cleanupOwnedFiles];
  // Prove the late callback actually reached the provider layer (not a
  // blind sleep), then give the collector's handler a short grace period
  // to discard it: exactly one completion, no writes.
  long arrived = dispatch_semaphore_wait(
      callbackArrived,
      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)));
  TB_CHECK_TRUE(arrived == 0);
  [NSThread sleepForTimeInterval:0.5];
  TB_CHECK_EQ(completionCount, 1);
  NSString* dir = collector.ownedFilesDirectory;
  if (dir && [[NSFileManager defaultManager] fileExistsAtPath:dir]) {
    NSEnumerator* entries =
        [[NSFileManager defaultManager] enumeratorAtPath:dir];
    NSUInteger entryCount = 0;
    while ([entries nextObject]) {
      entryCount++;
    }
    TB_CHECK_EQ(entryCount, 0);
  }
}

/* The production completion block captures the collector; a stored
 * completion that is never cleared is a retain cycle. */
TB_TEST(testCollectorDeallocatedAfterCompletion) {
  __weak TBShareItemCollector* weakCollector = nil;
  @autoreleasepool {
    TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
    weakCollector = collector;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    [collector collectFromExtensionItems:@[ TBMakeItem(@"bye", nil) ]
                              completion:^(NSArray<TBShareItem*>* items,
                                           NSError* error) {
                                // Mimics the production controller: the
                                // completion block captures the collector.
                                [collector cleanupOwnedFiles];
                                dispatch_semaphore_signal(semaphore);
                              }];
    dispatch_semaphore_wait(
        semaphore,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)));
  }
  // Let the completion queue finish before checking.
  [NSThread sleepForTimeInterval:0.5];
  TB_CHECK_TRUE(weakCollector == nil);
}

TB_TEST(testLongBasenameOwned) {
  NSMutableString* stem = [NSMutableString stringWithString:@"long"];
  while (stem.length < 226) {
    [stem appendString:@"x"];
  }
  NSString* basename =
      [NSString stringWithFormat:@"%@.txt", [stem substringToIndex:226]];
  TB_CHECK_EQ(basename.length, 230);
  NSString* path =
      [NSTemporaryDirectory() stringByAppendingPathComponent:basename];
  [@"payload" writeToFile:path
               atomically:YES
                 encoding:NSUTF8StringEncoding
                    error:nil];
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:path]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_TRUE(
        [[NSFileManager defaultManager] fileExistsAtPath:items[0].path]);
    TB_CHECK_STREQ(items[0].displayName, basename);
    TB_CHECK_STREQ(TBStr(TBReadFile(items[0].path)), @"payload");
  }
  [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
  [collector cleanupOwnedFiles];
}

TB_TEST(testDataExtensionMapping) {
  NSArray<NSArray*>* cases = @[
    @[ @"com.compuserve.gif", @"gif" ],
    @[ @"com.adobe.pdf", @"pdf" ],
    @[ @"com.microsoft.bmp", @"bmp" ],
    @[ @"public.mpeg-4", @"mp4" ],
  ];
  for (NSArray* testCase in cases) {
    NSString* uti = testCase[0];
    NSString* expectedExtension = testCase[1];
    NSData* bytes = [@"x" dataUsingEncoding:NSUTF8StringEncoding];
    TBTestStubWriter* writer = nil;
    if ([uti isEqualToString:@"com.compuserve.gif"]) {
      writer = [[TBTestGifWriter alloc] initWithData:bytes fail:NO stall:NO];
    } else if ([uti isEqualToString:@"com.adobe.pdf"]) {
      writer = [[TBTestPdfWriter alloc] initWithData:bytes fail:NO stall:NO];
    } else if ([uti isEqualToString:@"com.microsoft.bmp"]) {
      writer = [[TBTestBmpWriter alloc] initWithData:bytes fail:NO stall:NO];
    } else {
      writer = [[TBTestMp4Writer alloc] initWithData:bytes fail:NO stall:NO];
    }
    NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
    TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
    NSArray<TBShareItem*>* items =
        TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
    TB_CHECK_EQ(items.count, 1);
    if (items.count == 1) {
      NSString* actualLabel =
          [NSString stringWithFormat:@"%@ -> %@", uti,
                                     items[0].displayName.pathExtension];
      NSString* expectedLabel =
          [NSString stringWithFormat:@"%@ -> %@", uti, expectedExtension];
      TB_CHECK_STREQ(actualLabel, expectedLabel);
    }
    [collector cleanupOwnedFiles];
  }
}

TB_TEST(testSuggestedNameExtensionConflict) {
  NSData* pngBytes = [@"pngdata" dataUsingEncoding:NSUTF8StringEncoding];
  TBTestJpegPngWriter* writer = [[TBTestJpegPngWriter alloc]
      initWithDataByType:@{@"public.png" : pngBytes}];
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
  provider.suggestedName = @"sample.jpg";
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_STREQ(items[0].displayName, @"sample.png");
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testEmptyTextProviderCancelled) {
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithObject:[[TBTestEmptyTextWriter alloc] init]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSError* error = nil;
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, &error);
  TB_CHECK_EQ(items.count, 0);
  TB_CHECK_TRUE(error != nil);
  [collector cleanupOwnedFiles];
}

/* A tracked late progress would retain the collector via the load-handler
 * block. */
TB_TEST(testLateProgressCancelledAfterDeadline) {
  TBTestLateProgressWriter* writer =
      [[TBTestLateProgressWriter alloc] initWithDelay:1.5];
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
  __weak TBShareItemCollector* weakCollector = nil;
  __block NSInteger completionCount = 0;
  dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
  @autoreleasepool {
    TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
    weakCollector = collector;
    collector.collectionDeadlineSeconds = 0.5;
    [collector collectFromExtensionItems:@[ TBMakeItem(nil, @[ provider ]) ]
                              completion:^(NSArray<TBShareItem*>* items,
                                           NSError* error) {
                                completionCount++;
                                dispatch_semaphore_signal(semaphore);
                              }];
    long waited = dispatch_semaphore_wait(
        semaphore,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)));
    TB_CHECK_TRUE(waited == 0);
    TB_CHECK_EQ(completionCount, 1);
    long arrived = dispatch_semaphore_wait(
        writer.progressSignal,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)));
    TB_CHECK_TRUE(arrived == 0);
    // Grace for the collector's trackProgress to run on the load's thread.
    [NSThread sleepForTimeInterval:0.5];
    for (NSProgress* progress in [writer returnedProgress]) {
      TB_CHECK_TRUE(progress.isCancelled);
    }
    [collector cleanupOwnedFiles];
  }
  // Let the late error callback finish before checking deallocation.
  [NSThread sleepForTimeInterval:0.5];
  TB_CHECK_TRUE(weakCollector == nil);
}

/* Foundation's class-based NSURL load returns the web URL on a mixed
 * provider; the file must still win. */
TB_TEST(testMixedURLProviderPrefersFile) {
  NSString* target = TBCreateTempFileWithContents(@"mixed provider bytes");
  TBTestMixedURLWriter* writer = [[TBTestMixedURLWriter alloc]
      initWithFileURLString:[NSURL fileURLWithPath:target].absoluteString
               webURLString:@"https://example.com/mixed"];
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_EQ((NSInteger)items[0].type, (NSInteger)TBShareItemTypeFile);
    TB_CHECK_STREQ(TBStr(TBReadFile(items[0].path)), @"mixed provider bytes");
    TB_CHECK_STREQ(items[0].displayName, target.lastPathComponent);
  }
  [[NSFileManager defaultManager] removeItemAtPath:target error:nil];
  [collector cleanupOwnedFiles];
}

#pragma mark - Test-only NSFileManager hook (deterministic grow-during-copy)

/* The stat->copy window inside materialization is sub-millisecond, so a
 * source that grows during copying cannot be produced reliably by a
 * concurrent appender. This hook grows the source DURING
 * copyItemAtPath:toPath:error:, gated by a path prefix; the fired flag is
 * an atomic one-shot and the test asserts it fired. */
static std::atomic<bool> TBTestGrowSourceDuringCopyFired{false};
static IMP TBTestOriginalCopyItemIMP = NULL;

static BOOL TBTestSwizzledCopyItemAtPath(id self_, SEL _cmd, NSString* src,
                                         NSString* dst, NSError** error) {
  if ([src.lastPathComponent hasPrefix:@"tb-grow-"]) {
    // Path first, then the one-shot atomic flag: exactly one copy fires
    // per arming, regardless of thread.
    bool expected = false;
    if (TBTestGrowSourceDuringCopyFired.compare_exchange_strong(expected,
                                                                true)) {
      NSData* existing = [NSData dataWithContentsOfFile:src];
      if (existing) {
        NSMutableData* grown = [existing mutableCopy];
        NSData* filler = [@"x" dataUsingEncoding:NSUTF8StringEncoding];
        while (grown.length < 150) {
          [grown appendData:filler];
        }
        [grown writeToFile:src atomically:YES];
      }
    }
  }
  typedef BOOL (*OrigCopy)(id, SEL, NSString*, NSString*, NSError**);
  return ((OrigCopy)TBTestOriginalCopyItemIMP)(self_, _cmd, src, dst, error);
}

static void TBTestArmGrowDuringCopy(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Method m = class_getInstanceMethod([NSFileManager class],
                                       @selector(copyItemAtPath:toPath:error:));
    TBTestOriginalCopyItemIMP =
        method_setImplementation(m, (IMP)TBTestSwizzledCopyItemAtPath);
  });
  TBTestGrowSourceDuringCopyFired.store(false);
}

static BOOL TBTestGrowDuringCopyFired(void) {
  return TBTestGrowSourceDuringCopyFired.load();
}

TB_TEST(testOverBudgetSnapshotReleasesReservation) {
  NSString* pathA = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"tb-grow-%@",
                                                          [[NSUUID UUID]
                                                              UUIDString]]];
  NSMutableString* a60 = [NSMutableString stringWithString:@"A"];
  while (a60.length < 60) {
    [a60 appendString:@"a"];
  }
  [a60 writeToFile:pathA
        atomically:YES
          encoding:NSUTF8StringEncoding
             error:nil];
  NSMutableString* b50 = [NSMutableString stringWithString:@"B"];
  while (b50.length < 50) {
    [b50 appendString:@"b"];
  }
  NSString* pathB = TBCreateTempFileWithContents(b50);

  NSItemProvider* pA = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:pathA]];
  NSItemProvider* pB = [[NSItemProvider alloc]
      initWithContentsOfURL:[NSURL fileURLWithPath:pathB]];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  collector.maxAggregateBytes = 100;
  // Concurrency 1 processes units in add order (A first), so A's leaked
  // reservation is what rejects B.
  collector.maxConcurrentLoads = 1;
  TBTestArmGrowDuringCopy();
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ pA, pB ]) ], collector, NULL);
  TB_CHECK_TRUE(TBTestGrowDuringCopyFired());
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_STREQ(TBStr(TBReadFile(items[0].path)), b50);
  }
  [[NSFileManager defaultManager] removeItemAtPath:pathA error:nil];
  [[NSFileManager defaultManager] removeItemAtPath:pathB error:nil];
  [collector cleanupOwnedFiles];
}

TB_TEST(testImageRefinementPrefersConcreteImageType) {
  NSData* pdfBytes = [@"pdfdata" dataUsingEncoding:NSUTF8StringEncoding];
  NSData* bmpBytes = [@"bmpdata" dataUsingEncoding:NSUTF8StringEncoding];
  TBTestPdfBmpWriter* writer = [[TBTestPdfBmpWriter alloc] initWithDataByType:@{
    @"com.adobe.pdf" : pdfBytes,
    @"com.microsoft.bmp" : bmpBytes
  }];
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_TRUE([items[0].displayName hasSuffix:@".bmp"]);
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testFailingJpegWorkingBmpBeforeText) {
  NSData* bmpBytes = [@"bmpdata" dataUsingEncoding:NSUTF8StringEncoding];
  NSData* textBytes = [@"textdata" dataUsingEncoding:NSUTF8StringEncoding];
  TBTestJpegBmpTextWriter* writer =
      [[TBTestJpegBmpTextWriter alloc] initWithDataByType:@{
        @"com.microsoft.bmp" : bmpBytes,
        @"public.utf8-plain-text" : textBytes
      }];  // no jpeg entry -> the jpeg representation fails
  NSItemProvider* provider = [[NSItemProvider alloc] initWithObject:writer];
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_TRUE([items[0].displayName hasSuffix:@".bmp"]);
  }
  [collector cleanupOwnedFiles];
}

TB_TEST(testSuggestedNameAliasExtensionPreserved) {
  NSData* jpegBytes = [@"jpegdata" dataUsingEncoding:NSUTF8StringEncoding];
  NSItemProvider* provider = [[NSItemProvider alloc]
      initWithObject:[[TBTestJPEGWriter alloc] initWithData:jpegBytes
                                                       fail:NO
                                                      stall:NO]];
  provider.suggestedName = @"photo.jpeg";
  TBShareItemCollector* collector = [[TBShareItemCollector alloc] init];
  NSArray<TBShareItem*>* items =
      TBCollectSync(@[ TBMakeItem(nil, @[ provider ]) ], collector, NULL);
  TB_CHECK_EQ(items.count, 1);
  if (items.count == 1) {
    TB_CHECK_STREQ(items[0].displayName, @"photo.jpeg");
  }
  [collector cleanupOwnedFiles];
}