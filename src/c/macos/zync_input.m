#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "zync_macos.h"

static CGEventFlags event_flags(uint32_t modifiers) {
    CGEventFlags flags = 0;
    if (modifiers & 1u) flags |= kCGEventFlagMaskShift;
    if (modifiers & 2u) flags |= kCGEventFlagMaskControl;
    if (modifiers & 4u) flags |= kCGEventFlagMaskAlternate;
    if (modifiers & 8u) flags |= kCGEventFlagMaskCommand;
    return flags;
}

int zync_macos_accessibility_trusted(int prompt) {
    if (!prompt) {
        return AXIsProcessTrusted() ? 1 : 0;
    }
    NSDictionary *options = @{
        (__bridge NSString *)kAXTrustedCheckOptionPrompt : @YES,
    };
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options)
        ? 1 : 0;
}

void zync_macos_display_info(
    double *width_pts,
    double *height_pts,
    double *origin_x,
    double *origin_y,
    uint32_t *width_px,
    uint32_t *height_px) {
    CGDirectDisplayID display = CGMainDisplayID();
    CGRect bounds = CGDisplayBounds(display);
    if (width_pts != NULL) *width_pts = bounds.size.width;
    if (height_pts != NULL) *height_pts = bounds.size.height;
    if (origin_x != NULL) *origin_x = bounds.origin.x;
    if (origin_y != NULL) *origin_y = bounds.origin.y;
    if (width_px != NULL) *width_px = (uint32_t)CGDisplayPixelsWide(display);
    if (height_px != NULL) *height_px = (uint32_t)CGDisplayPixelsHigh(display);
}

static CGPoint pointer_position(void) {
    CGEventRef event = CGEventCreate(NULL);
    if (event == NULL) return CGPointZero;
    CGPoint point = CGEventGetLocation(event);
    CFRelease(event);
    return point;
}

int zync_macos_pointer_move_norm(double nx, double ny) {
    double width, height, origin_x, origin_y;
    zync_macos_display_info(&width, &height, &origin_x, &origin_y, NULL, NULL);
    if (width <= 0.0 || height <= 0.0) return -1;
    if (nx < 0.0) nx = 0.0;
    if (nx > 1.0) nx = 1.0;
    if (ny < 0.0) ny = 0.0;
    if (ny > 1.0) ny = 1.0;
    CGPoint point = CGPointMake(
        origin_x + nx * width,
        origin_y + ny * height);
    CGEventRef event = CGEventCreateMouseEvent(
        NULL,
        kCGEventMouseMoved,
        point,
        kCGMouseButtonLeft);
    if (event == NULL) return -1;
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return 0;
}

int zync_macos_pointer_button(int button, int down) {
    CGPoint point = pointer_position();
    CGMouseButton cg_button = kCGMouseButtonLeft;
    CGEventType type = down ? kCGEventLeftMouseDown : kCGEventLeftMouseUp;
    if (button == 1) {
        cg_button = kCGMouseButtonCenter;
        type = down ? kCGEventOtherMouseDown : kCGEventOtherMouseUp;
    } else if (button == 2) {
        cg_button = kCGMouseButtonRight;
        type = down ? kCGEventRightMouseDown : kCGEventRightMouseUp;
    } else if (button >= 3) {
        cg_button = (CGMouseButton)button;
        type = down ? kCGEventOtherMouseDown : kCGEventOtherMouseUp;
    }
    CGEventRef event = CGEventCreateMouseEvent(NULL, type, point, cg_button);
    if (event == NULL) return -1;
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return 0;
}

int zync_macos_pointer_scroll(int axis, int steps) {
    int32_t wheel1 = axis == 0 ? steps : 0;
    int32_t wheel2 = axis == 1 ? steps : 0;
    CGEventRef event = CGEventCreateScrollWheelEvent(
        NULL,
        kCGScrollEventUnitLine,
        2,
        wheel1,
        wheel2);
    if (event == NULL) return -1;
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return 0;
}

int zync_macos_key_event(uint16_t keycode, int down, uint32_t modifiers) {
    CGEventRef event = CGEventCreateKeyboardEvent(
        NULL,
        (CGKeyCode)keycode,
        down ? true : false);
    if (event == NULL) return -1;
    CGEventSetFlags(event, event_flags(modifiers));
    CGEventPost(kCGHIDEventTap, event);
    CFRelease(event);
    return 0;
}

void zync_macos_pointer_location(double *x, double *y) {
    CGPoint point = pointer_position();
    if (x != NULL) *x = point.x;
    if (y != NULL) *y = point.y;
}
