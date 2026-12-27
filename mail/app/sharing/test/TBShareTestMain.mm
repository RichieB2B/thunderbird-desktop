/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import "TBShareTestMain.h"

#include <stdarg.h>
#include <stdio.h>

TBTestCase TBTestRegistry[TB_MAX_TESTS];
int TBTestRegistryCount = 0;
int TBCurrentTestFailed = 0;

void TBRegisterTest(const char* name, TBTestFn fn) {
  if (TBTestRegistryCount >= TB_MAX_TESTS) {
    fprintf(stderr, "test registry overflow (> %d tests)\n", TB_MAX_TESTS);
    exit(2);
  }
  TBTestRegistry[TBTestRegistryCount].name = name;
  TBTestRegistry[TBTestRegistryCount].fn = fn;
  TBTestRegistryCount++;
}

void TBFail(const char* file, int line, const char* fmt, ...) {
  TBCurrentTestFailed++;
  fprintf(stderr, "    FAIL %s:%d: ", file, line);
  va_list ap;
  va_start(ap, fmt);
  vfprintf(stderr, fmt, ap);
  va_end(ap);
  fputc('\n', stderr);
}

NSString* TBCreateTempFileWithContents(NSString* contents) {
  NSString* path = [NSTemporaryDirectory()
      stringByAppendingPathComponent:[NSString
                                         stringWithFormat:@"tb-share-test-%@",
                                                          [[NSUUID UUID]
                                                              UUIDString]]];
  [contents writeToFile:path
             atomically:YES
               encoding:NSUTF8StringEncoding
                  error:nil];
  return path;
}

NSString* TBHeaderBlockOf(NSString* text) {
  NSRange r = [text rangeOfString:@"\r\n\r\n"];
  return r.location == NSNotFound ? text : [text substringToIndex:r.location];
}

/* Extracts the raw content of a quoted string after `marker`, honoring
 * backslash quoted-pairs so escaped quotes inside the value do not end it. */
NSString* TBExtractQuoted(NSString* text, NSString* marker) {
  NSRange r = [text rangeOfString:marker];
  if (r.location == NSNotFound) {
    return nil;
  }
  NSUInteger start = r.location + r.length;
  NSUInteger i = start;
  while (i < text.length) {
    unichar c = [text characterAtIndex:i];
    if (c == '\\') {
      i += 2;
      continue;
    }
    if (c == '"') {
      return [text substringWithRange:NSMakeRange(start, i - start)];
    }
    i++;
  }
  return nil;
}

NSString* TBExtractBoundary(NSString* eml) {
  return TBExtractQuoted(eml, @"Content-Type: multipart/mixed; boundary=\"");
}

NSArray<NSString*>* TBExtractParts(NSString* eml, NSString* boundary) {
  NSString* dashBoundary = [@"--" stringByAppendingString:boundary];
  NSMutableArray<NSString*>* parts = [NSMutableArray array];
  NSMutableArray<NSString*>* current = nil;
  BOOL inPart = NO;
  for (NSString* line in [eml componentsSeparatedByString:@"\r\n"]) {
    if ([line hasPrefix:dashBoundary]) {
      if (current) {
        [parts addObject:[current componentsJoinedByString:@"\r\n"]];
        current = nil;
      }
      inPart = YES;
    } else if (inPart) {
      if (!current) {
        current = [NSMutableArray array];
      }
      [current addObject:line];
    }
  }
  return parts;
}

NSString* TBPartHeaders(NSString* part) {
  NSRange r = [part rangeOfString:@"\r\n\r\n"];
  return r.location == NSNotFound ? @"" : [part substringToIndex:r.location];
}

NSString* TBPartPayload(NSString* part) {
  NSRange r = [part rangeOfString:@"\r\n\r\n"];
  return r.location == NSNotFound ? @""
                                  : [part substringFromIndex:r.location + 4];
}

NSData* TBPartDecodedData(NSString* part) {
  NSArray<NSString*>* lines =
      [TBPartPayload(part) componentsSeparatedByString:@"\r\n"];
  NSMutableString* b64 = [NSMutableString string];
  for (NSString* line in lines) {
    [b64 appendString:line];
  }
  return [[NSData alloc] initWithBase64EncodedString:b64 options:0];
}

int main(int argc, const char** argv) {
  @autoreleasepool {
    NSString* filter = nil;
    if (argc > 1) {
      filter = [NSString stringWithUTF8String:argv[1]];
    }
    int ran = 0;
    int failed = 0;
    for (int i = 0; i < TBTestRegistryCount; i++) {
      const TBTestCase* tc = &TBTestRegistry[i];
      NSString* name = [NSString stringWithUTF8String:tc->name];
      if (filter && ![name containsString:filter]) {
        continue;
      }
      ran++;
      TBCurrentTestFailed = 0;
      printf("[ RUN      ] %s\n", tc->name);
      @autoreleasepool {
        tc->fn();
      }
      if (TBCurrentTestFailed > 0) {
        failed++;
        printf("[  FAILED  ] %s\n", tc->name);
      } else {
        printf("[       OK ] %s\n", tc->name);
      }
    }
    printf("Ran %d tests\n", ran);
    printf("[  PASSED  ] %d tests\n", ran - failed);
    if (failed > 0) {
      printf("[  FAILED  ] %d tests\n", failed);
      return 1;
    }
    return 0;
  }
}