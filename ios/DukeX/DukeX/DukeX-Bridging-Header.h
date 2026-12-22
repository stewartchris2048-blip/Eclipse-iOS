#import "Services/CloudSaves/DukeXZipArchive.h"

#import <Foundation/Foundation.h>
BOOL EclipseCanDebug(void);
BOOL EclipseAttached(void);
void EclipseRunHelper(NSData * _Nonnull pairing, NSString * _Nonnull operation,
                      void (^ _Nonnull result)(NSString * _Nullable));
void EclipseCancelHelper(void);
