/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>

/* Minimal gtest-style harness for the ThunderbirdShare extension tests.
 * Test-only: never linked into the extension. Macro names mirror gtest so
 * the suite can migrate to real gtest if TB's harness situation changes. */

#define TB_MAX_TESTS 128

typedef void (*TBTestFn)(void);

typedef struct {
  const char* name;
  TBTestFn fn;
} TBTestCase;

extern TBTestCase TBTestRegistry[TB_MAX_TESTS];
extern int TBTestRegistryCount;
extern int TBCurrentTestFailed;

void TBRegisterTest(const char* name, TBTestFn fn);
void TBFail(const char* file, int line, const char* fmt, ...);

#define TB_TEST(fn_name)                                            \
  static void fn_name(void);                                        \
  static __attribute__((constructor)) void TB_reg_##fn_name(void) { \
    TBRegisterTest(#fn_name, fn_name);                              \
  }                                                                 \
  static void fn_name(void)

#define TB_CHECK_TRUE(cond)                                              \
  do {                                                                   \
    if (!(cond)) TBFail(__FILE__, __LINE__, "expected true: %s", #cond); \
  } while (0)

#define TB_CHECK_FALSE(cond)                                             \
  do {                                                                   \
    if ((cond)) TBFail(__FILE__, __LINE__, "expected false: %s", #cond); \
  } while (0)

#define TB_CHECK_EQ(actual, expected)                                        \
  do {                                                                       \
    long long tbActual = (long long)(actual);                                \
    long long tbExpected = (long long)(expected);                            \
    if (tbActual != tbExpected) {                                            \
      TBFail(__FILE__, __LINE__, "%s == %s expected %lld got %lld", #actual, \
             #expected, tbExpected, tbActual);                               \
    }                                                                        \
  } while (0)

#define TB_CHECK_STREQ(actual, expected)                   \
  do {                                                     \
    NSString* tbActual = (actual);                         \
    NSString* tbExpected = (expected);                     \
    if (![tbActual isEqual:tbExpected]) {                  \
      TBFail(__FILE__, __LINE__, "expected [%s] got [%s]", \
             tbExpected.UTF8String ?: "(nil)",             \
             tbActual.UTF8String ?: "(nil)");              \
    }                                                      \
  } while (0)

#define TB_CHECK_BYTES_EQ(actual, expected)                    \
  do {                                                         \
    NSData* tbActual = (actual);                               \
    NSData* tbExpected = (expected);                           \
    if (![tbActual isEqual:tbExpected]) {                      \
      TBFail(__FILE__, __LINE__,                               \
             "bytes differ: expected %lu bytes got %lu bytes", \
             (unsigned long)tbExpected.length,                 \
             (unsigned long)tbActual.length);                  \
    }                                                          \
  } while (0)

NSString* TBCreateTempFileWithContents(NSString* contents);

NSString* TBHeaderBlockOf(NSString* eml);
NSString* TBExtractQuoted(NSString* text, NSString* marker);
NSString* TBExtractBoundary(NSString* eml);
NSArray<NSString*>* TBExtractParts(NSString* eml, NSString* boundary);
NSString* TBPartHeaders(NSString* part);
NSString* TBPartPayload(NSString* part);
NSData* TBPartDecodedData(NSString* part);
