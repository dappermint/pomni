// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

#import "PomniLayerCorners.h"
#import <objc/runtime.h>
#import <stdatomic.h>
#import <string.h>

@protocol PomniLayerContext <NSObject>
@property(nullable, retain) CALayer *layer;
@property(nullable) CGColorSpaceRef colorSpace;
+ (nullable instancetype)contextWithCGSConnection:(uint32_t)connection
                                          options:(nullable NSDictionary *)options;
- (void)invalidate;
@end

@protocol PomniWindowManagerCoordinator <NSObject>
- (void)performTransactionUsingBlock:(void (^)(id))block;
@end

@protocol PomniWindowManagerTransaction <NSObject>
- (void)addAction:(id)action;
@end

@protocol PomniWindowOrderingInfo <NSObject>
+ (id)infoWithWindow:(NSString *)window positioned:(NSUInteger)position relativeTo:(nullable NSString *)other;
- (void)setCGOtherWindowID:(uint32_t)windowID;
@end

@protocol PomniWindowTransactionAction <NSObject>
+ (id)actionForOrderingWindowWithInfo:(id)info fences:(nullable NSSet *)fences;
@end

@protocol PomniWindowRecord <NSObject>
- (NSString *)windowIdentifier;
@end

static _Atomic(void *) PomniCapturedWindowCoordinator;
static Method PomniCoordinatorCaptureMethod;
static IMP PomniCoordinatorOriginalImplementation;

static BOOL PomniLayerMethodMatches(Method method, const char *returnType,
                                    const char *argumentType) {
    if (method == NULL || method_getNumberOfArguments(method) != (argumentType ? 3 : 2)) {
        return NO;
    }
    NSMethodSignature *signature =
        [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    return strcmp(signature.methodReturnType, returnType) == 0 &&
           (argumentType == NULL ||
            strcmp([signature getArgumentTypeAtIndex:2], argumentType) == 0);
}

BOOL pomni_layer_border_available(void) {
    static dispatch_once_t onceToken;
    static BOOL available;
    dispatch_once(&onceToken, ^{
        const struct {
            SEL getter;
            SEL setter;
            const char *type;
        } properties[] = {
            {@selector(cornerRadii), @selector(setCornerRadii:), @encode(CACornerRadii)},
            {@selector(rimColor), @selector(setRimColor:), @encode(CGColorRef)},
            {@selector(rimWidth), @selector(setRimWidth:), @encode(double)},
            {@selector(rimOpacity), @selector(setRimOpacity:), @encode(float)},
        };
        available = YES;
        for (size_t i = 0; i < sizeof(properties) / sizeof(properties[0]); i++) {
            if (!PomniLayerMethodMatches(
                    class_getInstanceMethod(CALayer.class, properties[i].getter),
                    properties[i].type, NULL) ||
                !PomniLayerMethodMatches(
                    class_getInstanceMethod(CALayer.class, properties[i].setter),
                    @encode(void), properties[i].type)) {
                available = NO;
                break;
            }
        }
        if (!available) {
            NSLog(@"[PomniLayerCorners] Native border layer API is unavailable or incompatible");
        }
    });
    return available;
}

NSObject *pomni_layer_context_create(uint32_t connection, CALayer *layer) {
    Class contextClass = NSClassFromString(@"CAContext");
    if (![contextClass respondsToSelector:@selector(contextWithCGSConnection:options:)] ||
        ![contextClass instancesRespondToSelector:@selector(setLayer:)] ||
        ![contextClass instancesRespondToSelector:@selector(setColorSpace:)] ||
        ![contextClass instancesRespondToSelector:@selector(invalidate)]) {
        return nil;
    }
    id<PomniLayerContext> context =
        [(Class<PomniLayerContext>)contextClass contextWithCGSConnection:connection options:nil];
    context.layer = layer;
    return (NSObject *)context;
}

void pomni_layer_context_set_color_space(NSObject *context, CGColorSpaceRef colorSpace) {
    ((id<PomniLayerContext>)context).colorSpace = colorSpace;
}

void pomni_layer_context_invalidate(NSObject *context) {
    [(id<PomniLayerContext>)context invalidate];
}

void pomni_window_manager_begin_coordinator_capture(void) {
    SEL selector = @selector(performTransactionUsingBlock:);
    Method method = class_getInstanceMethod(NSClassFromString(@"NSWMWindowCoordinator"), selector);
    if (method == NULL || PomniCoordinatorCaptureMethod != NULL ||
        atomic_load_explicit(&PomniCapturedWindowCoordinator, memory_order_acquire) != NULL) {
        return;
    }
    IMP original = method_getImplementation(method);
    PomniCoordinatorCaptureMethod = method;
    PomniCoordinatorOriginalImplementation = original;
    method_setImplementation(method, imp_implementationWithBlock(^(id coordinator, void (^body)(id)) {
        void *expected = NULL;
        void *retained = (__bridge_retained void *)coordinator;
        if (!atomic_compare_exchange_strong_explicit(
                &PomniCapturedWindowCoordinator, &expected, retained,
                memory_order_acq_rel, memory_order_acquire)) {
            CFRelease(retained);
        }
        ((void (*)(id, SEL, void (^)(id)))original)(coordinator, selector, body);
    }));
}

void pomni_window_manager_end_coordinator_capture(void) {
    if (PomniCoordinatorCaptureMethod == NULL) {
        return;
    }
    method_setImplementation(PomniCoordinatorCaptureMethod, PomniCoordinatorOriginalImplementation);
    PomniCoordinatorCaptureMethod = NULL;
    PomniCoordinatorOriginalImplementation = NULL;
}

static id PomniIvarValue(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar == NULL ? nil : object_getIvar(object, ivar);
}

static NSString *PomniWindowManagerIdentifier(NSWindow *window) {
    id storage = PomniIvarValue(window, "_auxiliaryStorage");
    id record = storage == nil ? nil : PomniIvarValue(storage, "_wmWindow");
    return [record respondsToSelector:@selector(windowIdentifier)]
        ? [(id<PomniWindowRecord>)record windowIdentifier]
        : nil;
}

BOOL pomni_window_manager_order(NSWindow *window, NSWindowOrderingMode place, uint32_t otherWindowID) {
    Class infoClass = NSClassFromString(@"WMWindowOrderingInfo");
    Class actionClass = NSClassFromString(@"WMWindowTransactionAction");
    void *coordinator = atomic_load_explicit(&PomniCapturedWindowCoordinator, memory_order_acquire);
    NSString *identifier = PomniWindowManagerIdentifier(window);
    if (coordinator == NULL || identifier == nil ||
        ![infoClass respondsToSelector:@selector(infoWithWindow:positioned:relativeTo:)] ||
        ![infoClass instancesRespondToSelector:@selector(setCGOtherWindowID:)] ||
        ![actionClass respondsToSelector:@selector(actionForOrderingWindowWithInfo:fences:)]) {
        return NO;
    }
    const NSUInteger position = place == NSWindowAbove ? 1 : 2;
    id<PomniWindowOrderingInfo> info =
        [(Class<PomniWindowOrderingInfo>)infoClass infoWithWindow:identifier positioned:position relativeTo:nil];
    [info setCGOtherWindowID:otherWindowID];
    id action = [(Class<PomniWindowTransactionAction>)actionClass actionForOrderingWindowWithInfo:info fences:nil];
    [(__bridge id<PomniWindowManagerCoordinator>)coordinator performTransactionUsingBlock:^(id transaction) {
        [(id<PomniWindowManagerTransaction>)transaction addAction:action];
    }];
    return YES;
}
