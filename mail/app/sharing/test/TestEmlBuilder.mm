/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import "TBShareEmlBuilder.h"

#import "TBShareTestMain.h"

#pragma mark - EML parsing helpers (test-local)

static NSString* TBStringFrom(NSData* data) {
  if (!data) {
    return nil;
  }
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSUInteger TBCountOccurrences(NSString* haystack, NSString* needle) {
  NSArray<NSString*>* parts = [haystack componentsSeparatedByString:needle];
  return parts.count > 0 ? parts.count - 1 : 0;
}

static NSString* TBFallbackFilename(NSString* headers) {
  return TBExtractQuoted(headers, @"filename=\"");
}

static NSString* TBExtendedFilename(NSString* headers) {
  static NSString* const marker = @"filename*=UTF-8''";
  NSRange r = [headers rangeOfString:marker];
  if (r.location == NSNotFound) {
    return nil;
  }
  NSUInteger start = r.location + r.length;
  NSRange end =
      [headers rangeOfString:@"\r\n"
                     options:0
                       range:NSMakeRange(start, headers.length - start)];
  if (end.location == NSNotFound) {
    return [headers substringFromIndex:start];
  }
  return [headers substringWithRange:NSMakeRange(start, end.location - start)];
}

static BOOL TBHasBareLF(NSString* s) {
  NSRegularExpression* re =
      [NSRegularExpression regularExpressionWithPattern:@"(?<!\\r)\n"
                                                options:0
                                                  error:nil];
  return [re firstMatchInString:s options:0
                          range:NSMakeRange(0, s.length)] != nil;
}

static BOOL TBHeaderLinesWellFormed(NSString* headers) {
  NSRegularExpression* re =
      [NSRegularExpression regularExpressionWithPattern:@"^[A-Za-z0-9-]+: "
                                                options:0
                                                  error:nil];
  for (NSString* line in [headers componentsSeparatedByString:@"\r\n"]) {
    if (line.length == 0) {
      continue;
    }
    if ([re firstMatchInString:line
                       options:0
                         range:NSMakeRange(0, line.length)] == nil) {
      return NO;
    }
  }
  return YES;
}

static NSString* TBFindAttachmentPart(NSArray<NSString*>* parts) {
  for (NSString* part in parts) {
    if ([TBPartHeaders(part)
            containsString:@"Content-Disposition: attachment"]) {
      return part;
    }
  }
  return nil;
}

#pragma mark - Tests

TB_TEST(testTextOnly) {
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder
      emlDataWithItems:@[ [TBShareItem itemWithText:@"Hello"] ]
                 error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  NSString* headers = TBHeaderBlockOf(text);
  TB_CHECK_TRUE([headers containsString:@"X-Unsent: 1"]);
  TB_CHECK_TRUE([headers containsString:@"MIME-Version: 1.0"]);
  TB_CHECK_TRUE(
      [headers containsString:@"Content-Type: multipart/mixed; boundary="]);
  TB_CHECK_EQ(TBCountOccurrences(headers, @"Content-Type:"), 1);
  TB_CHECK_TRUE(TBHeaderLinesWellFormed(headers));
  TB_CHECK_FALSE(TBHasBareLF(headers));
  TB_CHECK_EQ(TBCountOccurrences(text, @"Content-Disposition: attachment"), 0);

  NSString* boundary = TBExtractBoundary(text);
  TB_CHECK_TRUE(boundary != nil);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  TB_CHECK_EQ(parts.count, 1);
  if (parts.count == 1) {
    NSString* partHeaders = TBPartHeaders(parts[0]);
    TB_CHECK_TRUE([partHeaders containsString:@"text/plain; charset=utf-8"]);
    TB_CHECK_TRUE(
        [partHeaders containsString:@"Content-Transfer-Encoding: base64"]);
    TB_CHECK_EQ(TBCountOccurrences(partHeaders, @"Content-Type:"), 1);
    NSData* decoded = TBPartDecodedData(parts[0]);
    TB_CHECK_TRUE(decoded != nil);
    TB_CHECK_TRUE([TBStringFrom(decoded) containsString:@"Hello"]);
  }
}

TB_TEST(testFileAttachmentRoundTrip) {
  NSString* path = TBCreateTempFileWithContents(@"abc123");
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder
      emlDataWithItems:@[ [TBShareItem itemWithFileAtPath:path
                                              displayName:@"doc.txt"] ]
                 error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  TB_CHECK_EQ(TBCountOccurrences(text, @"Content-Disposition: attachment"), 1);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  TB_CHECK_EQ(parts.count, 2);
  NSString* attachment = TBFindAttachmentPart(parts);
  TB_CHECK_TRUE(attachment != nil);
  if (attachment) {
    NSString* headers = TBPartHeaders(attachment);
    TB_CHECK_STREQ(TBFallbackFilename(headers), @"doc.txt");
    TB_CHECK_STREQ(TBExtendedFilename(headers), @"doc.txt");
    TB_CHECK_TRUE(
        [headers containsString:@"Content-Transfer-Encoding: base64"]);
    TB_CHECK_TRUE([TBPartHeaders(attachment)
        containsString:@"Content-Type: application/octet-stream"]);
    TB_CHECK_STREQ(TBStringFrom(TBPartDecodedData(attachment)), @"abc123");
  }
}

TB_TEST(testURLInBody) {
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:@[
    [TBShareItem itemWithURL:[NSURL URLWithString:@"https://example.com"]]
  ]
                                              error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  TB_CHECK_EQ(TBCountOccurrences(text, @"Content-Disposition: attachment"), 0);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  TB_CHECK_EQ(parts.count, 1);
  if (parts.count == 1) {
    TB_CHECK_TRUE([TBStringFrom(TBPartDecodedData(parts[0]))
        containsString:@"https://example.com"]);
  }
}

TB_TEST(testDataAttachment) {
  NSData* data = [@"img" dataUsingEncoding:NSUTF8StringEncoding];
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder
      emlDataWithItems:@[ [TBShareItem itemWithData:data
                                  suggestedFilename:@"pic.txt"] ]
                 error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  TB_CHECK_EQ(TBCountOccurrences(text, @"Content-Disposition: attachment"), 1);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  NSString* attachment = TBFindAttachmentPart(parts);
  TB_CHECK_TRUE(attachment != nil);
  if (attachment) {
    TB_CHECK_STREQ(TBFallbackFilename(TBPartHeaders(attachment)), @"pic.txt");
    TB_CHECK_STREQ(TBStringFrom(TBPartDecodedData(attachment)), @"img");
  }
}

TB_TEST(testMixedItems) {
  NSString* pathA = TBCreateTempFileWithContents(@"AAA");
  NSString* pathB = TBCreateTempFileWithContents(@"BBB");
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:@[
    [TBShareItem itemWithText:@"Hi"],
    [TBShareItem itemWithFileAtPath:pathA displayName:@"a.txt"],
    [TBShareItem itemWithFileAtPath:pathB displayName:@"my file.txt"],
  ]
                                              error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  TB_CHECK_EQ(TBCountOccurrences(text, @"Content-Disposition: attachment"), 2);
  TB_CHECK_TRUE([text containsString:@"my%20file.txt"]);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  TB_CHECK_EQ(parts.count, 3);
  NSString* bodyPart = nil;
  for (NSString* part in parts) {
    if (![TBPartHeaders(part)
            containsString:@"Content-Disposition: attachment"]) {
      bodyPart = part;
    }
  }
  TB_CHECK_TRUE(bodyPart != nil);
  if (bodyPart) {
    TB_CHECK_TRUE(
        [TBStringFrom(TBPartDecodedData(bodyPart)) containsString:@"Hi"]);
  }
}

TB_TEST(testUnicodeBodyAndFilenames) {
  NSString* unicodeBody = @"héllo 🌍 世界";
  NSString* path = TBCreateTempFileWithContents(@"payload");
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:@[
    [TBShareItem itemWithText:unicodeBody],
    [TBShareItem itemWithFileAtPath:path displayName:@"réporté (final).txt"],
  ]
                                              error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  for (NSString* part in parts) {
    NSString* headers = TBPartHeaders(part);
    if ([headers containsString:@"Content-Disposition: attachment"]) {
      TB_CHECK_STREQ(TBFallbackFilename(headers), @"rport (final).txt");
      TB_CHECK_STREQ(TBExtendedFilename(headers),
                     @"r%C3%A9port%C3%A9%20%28final%29.txt");
      TB_CHECK_STREQ(TBStringFrom(TBPartDecodedData(part)), @"payload");
    } else {
      TB_CHECK_STREQ(TBStringFrom(TBPartDecodedData(part)), unicodeBody);
    }
  }
}

TB_TEST(testFilenameSanitization) {
  NSString* path = TBCreateTempFileWithContents(@"xyz");
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder
      emlDataWithItems:@[ [TBShareItem
                           itemWithFileAtPath:path
                                  displayName:@"a\"b\\c\r\nd/e.txt"] ]
                 error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  NSString* attachment = TBFindAttachmentPart(parts);
  TB_CHECK_TRUE(attachment != nil);
  if (attachment) {
    NSString* headers = TBPartHeaders(attachment);
    TB_CHECK_STREQ(TBFallbackFilename(headers), @"a\\\"b\\\\cde.txt");
    TB_CHECK_STREQ(TBExtendedFilename(headers), @"a%22b%5Ccde.txt");
    TB_CHECK_STREQ(TBStringFrom(TBPartDecodedData(attachment)), @"xyz");
  }
}

TB_TEST(testLongBodyWrapping) {
  NSMutableString* longText = [NSMutableString string];
  for (int i = 0; i < 500; i++) {
    [longText appendString:@"abcdefghij"];
  }
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder
      emlDataWithItems:@[ [TBShareItem itemWithText:longText] ]
                 error:&error];
  TB_CHECK_TRUE(eml != nil);
  if (!eml) {
    return;
  }
  NSString* text = TBStringFrom(eml);
  NSString* boundary = TBExtractBoundary(text);
  NSArray<NSString*>* parts = TBExtractParts(text, boundary);
  TB_CHECK_EQ(parts.count, 1);
  if (parts.count == 1) {
    NSArray<NSString*>* payloadLines =
        [TBPartPayload(parts[0]) componentsSeparatedByString:@"\r\n"];
    for (NSString* line in payloadLines) {
      TB_CHECK_TRUE(line.length <= 76);
    }
    TB_CHECK_STREQ(TBStringFrom(TBPartDecodedData(parts[0])), longText);
  }
}

TB_TEST(testEmptyItems) {
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:@[] error:&error];
  TB_CHECK_TRUE(eml == nil);
  TB_CHECK_TRUE(error != nil);
}

TB_TEST(testMissingOwnedFile) {
  NSError* error = nil;
  NSData* eml = [TBShareEmlBuilder emlDataWithItems:@[
    [TBShareItem
        itemWithFileAtPath:@"/nonexistent/tb-share-test-missing-file.txt"
               displayName:@"x.txt"]
  ]
                                              error:&error];
  TB_CHECK_TRUE(eml == nil);
  TB_CHECK_TRUE(error != nil);
}