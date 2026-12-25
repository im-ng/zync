#import <Foundation/Foundation.h>
#import <OpenDirectory/OpenDirectory.h>

#include <stdio.h>
#include <string.h>

#include "zync_macos.h"

static void set_error(char *err, size_t errcap, NSError *error,
    const char *fallback) {
    if (err == NULL || errcap == 0) return;
    const char *message = fallback;
    if (error != nil && error.localizedDescription != nil) {
        message = error.localizedDescription.UTF8String;
    }
    snprintf(err, errcap, "%s", message != NULL ? message : "unknown error");
}

int zync_macos_verify_password(const char *user, const char *password,
    char *err, size_t errcap) {
    if (user == NULL || password == NULL) {
        if (err != NULL && errcap > 0) {
            snprintf(err, errcap, "user and password are required");
        }
        return -1;
    }

    @autoreleasepool {
        NSError *error = nil;
        ODNode *node = [ODNode nodeWithSession:[ODSession defaultSession]
                                          type:kODNodeTypeLocalNodes
                                         error:&error];
        if (node == nil) {
            set_error(err, errcap, error, "could not open local directory node");
            return -1;
        }

        NSString *name = [NSString stringWithUTF8String:user];
        if (name == nil) {
            if (err != NULL && errcap > 0) {
                snprintf(err, errcap, "user name is not valid UTF-8");
            }
            return -1;
        }
        ODRecord *record = [node recordWithRecordType:kODRecordTypeUsers
                                                name:name
                                          attributes:nil
                                               error:&error];
        if (record == nil) {
            set_error(err, errcap, error, "account not found");
            return -1;
        }

        NSString *secret = [NSString stringWithUTF8String:password];
        if (secret == nil) {
            if (err != NULL && errcap > 0) {
                snprintf(err, errcap, "password is not valid UTF-8");
            }
            return -1;
        }
        error = nil;
        BOOL ok = [record verifyPassword:secret error:&error];
        if (ok) return 0;
        set_error(err, errcap, error, "password rejected");
        return 1;
    }
}
