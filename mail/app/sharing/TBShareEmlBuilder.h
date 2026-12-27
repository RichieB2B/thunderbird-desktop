/* This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, TBShareItemType) {
  TBShareItemTypeFile,
  TBShareItemTypeText,
  TBShareItemTypeURL,
  TBShareItemTypeData,
};

@interface TBShareItem : NSObject
+ (instancetype)itemWithFileAtPath:(NSString*)path
                       displayName:(NSString*)displayName;
+ (instancetype)itemWithText:(NSString*)text;
+ (instancetype)itemWithURL:(NSURL*)url;
+ (instancetype)itemWithData:(NSData*)data
           suggestedFilename:(NSString*)suggestedFilename;
@property(readonly, nonatomic) TBShareItemType type;
@property(readonly, nonatomic, copy, nullable) NSString* path;
@property(readonly, nonatomic, copy, nullable) NSString* displayName;
@property(readonly, nonatomic, copy, nullable) NSString* string;
@property(readonly, nonatomic, copy, nullable) NSURL* url;
@property(readonly, nonatomic, copy, nullable) NSData* data;
@end

@interface TBShareEmlBuilder : NSObject
+ (nullable NSData*)emlDataWithItems:(NSArray<TBShareItem*>*)items
                               error:(NSError* _Nullable* _Nullable)error;
@end

NS_ASSUME_NONNULL_END
