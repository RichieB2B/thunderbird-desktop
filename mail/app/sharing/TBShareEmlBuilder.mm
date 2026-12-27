/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import "TBShareEmlBuilder.h"

static NSString* const kTBShareEmlBuilderErrorDomain = @"TBShareEmlBuilder";
static NSString* const kTBRfc2231SafeChars =
    @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.~_-";

@interface TBShareItem ()
@property(readwrite, nonatomic) TBShareItemType type;
@property(readwrite, nonatomic, copy) NSString* path;
@property(readwrite, nonatomic, copy) NSString* displayName;
@property(readwrite, nonatomic, copy) NSString* string;
@property(readwrite, nonatomic, copy) NSURL* url;
@property(readwrite, nonatomic, copy) NSData* data;
@end

@implementation TBShareItem

+ (instancetype)itemWithFileAtPath:(NSString*)path
                       displayName:(NSString*)displayName {
  TBShareItem* item = [[TBShareItem alloc] init];
  item.type = TBShareItemTypeFile;
  item.path = path;
  item.displayName = displayName;
  return item;
}

+ (instancetype)itemWithText:(NSString*)text {
  TBShareItem* item = [[TBShareItem alloc] init];
  item.type = TBShareItemTypeText;
  item.string = text;
  return item;
}

+ (instancetype)itemWithURL:(NSURL*)url {
  TBShareItem* item = [[TBShareItem alloc] init];
  item.type = TBShareItemTypeURL;
  item.url = url;
  return item;
}

+ (instancetype)itemWithData:(NSData*)data
           suggestedFilename:(NSString*)suggestedFilename {
  TBShareItem* item = [[TBShareItem alloc] init];
  item.type = TBShareItemTypeData;
  item.data = data;
  item.displayName = suggestedFilename;
  return item;
}

@end

@implementation TBShareEmlBuilder

#pragma mark - Filename canonicalization

/* Both MIME filename parameters derive from this single canonical value. */
+ (NSString*)canonicalDisplayName:(NSString*)displayName {
  NSMutableString* canonical = [NSMutableString string];
  for (NSUInteger i = 0; i < displayName.length; i++) {
    unichar c = [displayName characterAtIndex:i];
    if (c < 0x20 || c == 0x7F || c == '/') {
      continue;
    }
    [canonical appendFormat:@"%C", c];
  }
  return canonical;
}

/* Literal stripping, no transliteration. */
+ (NSString*)asciiFallbackFromCanonical:(NSString*)canonical {
  NSMutableString* fallback = [NSMutableString string];
  for (NSUInteger i = 0; i < canonical.length; i++) {
    unichar c = [canonical characterAtIndex:i];
    if (c >= 128) {
      continue;
    }
    if (c == '"' || c == '\\') {
      [fallback appendFormat:@"\\%C", c];
    } else {
      [fallback appendFormat:@"%C", c];
    }
  }
  return fallback.length > 0 ? fallback : @"attachment";
}

+ (NSString*)rfc2231ValueFromCanonical:(NSString*)canonical {
  NSData* utf8 = [canonical dataUsingEncoding:NSUTF8StringEncoding];
  if (!utf8) {
    return @"";
  }
  const unsigned char* bytes = static_cast<const unsigned char*>(utf8.bytes);
  const char* safe = [kTBRfc2231SafeChars UTF8String];
  NSMutableString* encoded = [NSMutableString string];
  for (NSUInteger i = 0; i < utf8.length; i++) {
    if (memchr(safe, bytes[i], strlen(safe)) != NULL) {
      [encoded appendFormat:@"%c", (char)bytes[i]];
    } else {
      [encoded appendFormat:@"%%%02X", (unsigned char)bytes[i]];
    }
  }
  return encoded;
}

#pragma mark - MIME assembly

+ (NSString*)base64Wrapped:(NSData*)data {
  NSString* b64 = [data base64EncodedStringWithOptions:0];
  NSMutableString* wrapped = [NSMutableString string];
  for (NSUInteger i = 0; i < b64.length; i += 76) {
    [wrapped appendFormat:@"%@\r\n",
                          [b64 substringWithRange:NSMakeRange(
                                                      i, MIN((NSUInteger)76,
                                                             b64.length - i))]];
  }
  return wrapped;
}

+ (NSString*)partWithBoundary:(NSString*)boundary
                  contentType:(NSString*)contentType
                  disposition:(NSString* _Nullable)disposition
                         data:(NSData*)data {
  NSMutableString* part = [NSMutableString string];
  [part appendFormat:@"--%@\r\n", boundary];
  [part appendFormat:@"Content-Type: %@\r\n", contentType];
  if (disposition) {
    [part appendFormat:@"Content-Disposition: %@\r\n", disposition];
  }
  [part appendString:@"Content-Transfer-Encoding: base64\r\n"];
  [part appendString:@"\r\n"];
  [part appendString:[self base64Wrapped:data]];
  return part;
}

+ (NSString*)attachmentDispositionForDisplayName:(NSString*)displayName {
  NSString* canonical = [self canonicalDisplayName:displayName ?: @""];
  NSString* fallback = [self asciiFallbackFromCanonical:canonical];
  NSString* encoded = [self rfc2231ValueFromCanonical:canonical];
  return [NSString
      stringWithFormat:@"attachment; filename=\"%@\"; filename*=UTF-8''%@",
                       fallback, encoded];
}

+ (NSError*)errorWithDescription:(NSString*)description {
  return [NSError errorWithDomain:kTBShareEmlBuilderErrorDomain
                             code:1
                         userInfo:@{NSLocalizedDescriptionKey : description}];
}

#pragma mark - Public API

+ (NSData*)emlDataWithItems:(NSArray<TBShareItem*>*)items
                      error:(NSError* _Nullable* _Nullable)error {
  if (error) {
    *error = nil;
  }
  if (items.count == 0) {
    if (error) {
      *error = [self errorWithDescription:@"no items to share"];
    }
    return nil;
  }

  NSMutableArray<NSString*>* bodySegments = [NSMutableArray array];
  NSMutableArray<NSString*>* attachmentParts = [NSMutableArray array];
  NSString* boundary = [[NSUUID UUID] UUIDString];

  for (TBShareItem* item in items) {
    switch (item.type) {
      case TBShareItemTypeText: {
        if (item.string.length > 0) {
          [bodySegments addObject:item.string];
        }
        break;
      }
      case TBShareItemTypeURL: {
        NSString* urlString = item.url.absoluteString ?: item.url.description;
        if (urlString.length > 0) {
          [bodySegments addObject:urlString];
        }
        break;
      }
      case TBShareItemTypeFile: {
        NSData* data =
            item.path ? [NSData dataWithContentsOfFile:item.path] : nil;
        if (!data) {
          if (error) {
            *error = [self
                errorWithDescription:
                    [NSString stringWithFormat:@"cannot read attached file: %@",
                                               item.path ?: @"(nil)"]];
          }
          return nil;
        }
        [attachmentParts
            addObject:[self partWithBoundary:boundary
                                 contentType:@"application/octet-stream"
                                 disposition:
                                     [self attachmentDispositionForDisplayName:
                                               item.displayName]
                                        data:data]];
        break;
      }
      case TBShareItemTypeData: {
        if (!item.data) {
          if (error) {
            *error = [self errorWithDescription:@"attachment data is nil"];
          }
          return nil;
        }
        [attachmentParts
            addObject:[self partWithBoundary:boundary
                                 contentType:@"application/octet-stream"
                                 disposition:
                                     [self attachmentDispositionForDisplayName:
                                               item.displayName]
                                        data:item.data]];
        break;
      }
    }
  }

  NSString* body = [bodySegments componentsJoinedByString:@"\n\n"];

  NSMutableString* eml = [NSMutableString string];
  [eml appendString:@"X-Unsent: 1\r\n"];
  [eml appendString:@"MIME-Version: 1.0\r\n"];
  [eml appendFormat:@"Content-Type: multipart/mixed; boundary=\"%@\"\r\n",
                    boundary];
  [eml appendString:@"\r\n"];
  [eml appendString:[self partWithBoundary:boundary
                               contentType:@"text/plain; charset=utf-8"
                               disposition:nil
                                      data:[body dataUsingEncoding:
                                                     NSUTF8StringEncoding]]];
  for (NSString* part in attachmentParts) {
    [eml appendString:part];
  }
  [eml appendFormat:@"--%@--\r\n", boundary];

  return [eml dataUsingEncoding:NSUTF8StringEncoding];
}

@end