#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "zync_macos.h"

static void set_clipboard_error(char *err, size_t errcap, const char *message) {
    if (err != NULL && errcap > 0) {
        snprintf(err, errcap, "%s", message != NULL ? message : "clipboard error");
    }
}

int zync_macos_clipboard_read(
    char **out,
    size_t *length,
    size_t max_bytes,
    char *err,
    size_t errcap) {
    if (out == NULL || length == NULL) {
        set_clipboard_error(err, errcap, "invalid clipboard read buffer");
        return -1;
    }
    *out = NULL;
    *length = 0;
    @autoreleasepool {
        NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
        NSString *text = [pasteboard stringForType:NSPasteboardTypeString];
        if (text == nil) {
            return 0;
        }
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        if (data == nil) {
            set_clipboard_error(err, errcap, "clipboard text is not UTF-8");
            return -1;
        }
        if (data.length > max_bytes) {
            set_clipboard_error(err, errcap, "clipboard text is too large");
            return 2;
        }
        char *copy = malloc((size_t)data.length + 1);
        if (copy == NULL) {
            set_clipboard_error(err, errcap, "out of memory");
            return -1;
        }
        if (data.length > 0) {
            memcpy(copy, data.bytes, (size_t)data.length);
        }
        copy[data.length] = '\0';
        *out = copy;
        *length = (size_t)data.length;
        return 0;
    }
}

int zync_macos_clipboard_write(
    const char *data,
    size_t length,
    char *err,
    size_t errcap) {
    if (data == NULL && length > 0) {
        set_clipboard_error(err, errcap, "invalid clipboard text");
        return -1;
    }
    @autoreleasepool {
        NSString *text = [[NSString alloc] initWithBytes:(data != NULL ? data : "")
                                                  length:length
                                                encoding:NSUTF8StringEncoding];
        if (text == nil) {
            set_clipboard_error(err, errcap, "clipboard text is not UTF-8");
            return -1;
        }
        NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
        [pasteboard clearContents];
        if (![pasteboard setString:text forType:NSPasteboardTypeString]) {
            set_clipboard_error(err, errcap, "could not write system clipboard");
            return -1;
        }
        return 0;
    }
}
