#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#include <stdio.h>

#include "zync_macos.h"

@interface ZyncTrayController : NSObject
@property (nonatomic, strong) NSStatusItem *statusItem;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, assign) zync_tray_quit_cb quitCallback;
@property (nonatomic, assign) void *quitContext;
@end

@implementation ZyncTrayController

- (void)openZync:(id)sender {
    (void)sender;
    if (self.url.length == 0) return;
    NSURL *target = [NSURL URLWithString:self.url];
    if (target != nil) {
        [[NSWorkspace sharedWorkspace] openURL:target];
    }
}

- (void)copyURL:(id)sender {
    (void)sender;
    if (self.url.length == 0) return;
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard clearContents];
    [pasteboard setString:self.url forType:NSPasteboardTypeString];
}

- (void)quitZync:(id)sender {
    (void)sender;
    if (self.quitCallback != NULL) {
        self.quitCallback(self.quitContext);
    }
    [NSApp stop:nil];
    NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                       location:NSZeroPoint
                                  modifierFlags:0
                                      timestamp:0
                                   windowNumber:0
                                        context:nil
                                        subtype:0
                                          data1:0
                                          data2:0];
    [NSApp postEvent:wake atStart:YES];
}

@end

int zync_macos_tray_run(const char *url, zync_tray_quit_cb on_quit, void *ctx) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];

        ZyncTrayController *controller = [[ZyncTrayController alloc] init];
        controller.url = url != NULL ? [NSString stringWithUTF8String:url] : @"";
        controller.quitCallback = on_quit;
        controller.quitContext = ctx;

        NSStatusItem *statusItem =
            [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
        controller.statusItem = statusItem;
        NSStatusBarButton *button = statusItem.button;
        if (button != nil) {
            NSString *icon_path = [[NSBundle mainBundle] pathForResource:@"zync" ofType:@"png"];
            NSImage *image = icon_path != nil
                ? [[NSImage alloc] initWithContentsOfFile:icon_path]
                : nil;
            if (image == nil) {
                image = [NSImage imageNamed:NSImageNameApplicationIcon];
            }
            if (image != nil) {
                image.size = NSMakeSize(18.0, 18.0);
                button.image = image;
            }
            button.toolTip = @"Zync";
        }

        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Zync"];
        NSMenuItem *openItem = [[NSMenuItem alloc] initWithTitle:@"Open Zync"
                                                          action:@selector(openZync:)
                                                   keyEquivalent:@""];
        openItem.target = controller;
        [menu addItem:openItem];

        NSMenuItem *copyItem = [[NSMenuItem alloc] initWithTitle:@"Copy URL"
                                                          action:@selector(copyURL:)
                                                   keyEquivalent:@""];
        copyItem.target = controller;
        [menu addItem:copyItem];

        [menu addItem:[NSMenuItem separatorItem]];

        NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Quit Zync"
                                                          action:@selector(quitZync:)
                                                   keyEquivalent:@""];
        quitItem.target = controller;
        [menu addItem:quitItem];

        statusItem.menu = menu;
        [app run];
        return 0;
    }
}

void zync_macos_tray_stop(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp stop:nil];
        NSEvent *wake = [NSEvent otherEventWithType:NSEventTypeApplicationDefined
                                           location:NSZeroPoint
                                      modifierFlags:0
                                          timestamp:0
                                       windowNumber:0
                                            context:nil
                                            subtype:0
                                              data1:0
                                              data2:0];
        [NSApp postEvent:wake atStart:YES];
    });
}
