#import "PanelHold.h"
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>

// QuartzCore exposes this optional, per-panel assertion separately from
// IOKit's idle-sleep assertions. Only ask for an unblanked built-in display.
// Resolve dynamically and reject an unknown signature, reason or OS. Running
// without this private API must leave the normal display recovery path intact.
@protocol KWPanelAssertion <NSObject>
- (instancetype)_initWithDisplayId:(uint32_t)display reason:(NSInteger)reason
                        identifier:(NSString *)identifier __attribute__((objc_method_family(init)));
- (void)acquire;
- (BOOL)isActive;
- (void)invalidate;
@end

static BOOL KWMatches(Class cls, SEL name, const char *encoding) {
    Method m = class_getInstanceMethod(cls, name);
    return m && method_getTypeEncoding(m) && !strcmp(method_getTypeEncoding(m), encoding);
}

static Class KWPanelClass(void) {
    static Class result;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        @try {
            NSInteger os = NSProcessInfo.processInfo.operatingSystemVersion.majorVersion;
            if (os < 26 || os > 27) return;
            Class cls = NSClassFromString(@"CADisplayPowerAssertion");
            if (!cls || !KWMatches(cls, @selector(_initWithDisplayId:reason:identifier:), "@36@0:8I16q20@28")
                || !KWMatches(cls, @selector(acquire), "v16@0:8")
                || !KWMatches(cls, @selector(invalidate), "v16@0:8")
                || !KWMatches(cls, @selector(isActive), "B16@0:8")) return;
            NSString *(*reasonName)(NSInteger) = dlsym(RTLD_DEFAULT, "NSStringFromCADisplayPowerAssertionReason");
            if (reasonName && [reasonName(1) isEqualToString:@"unblank"]) result = cls;
        } @catch (NSException *exception) { result = Nil; }
    });
    return result;
}

bool KWPanelHoldSupported(void) { return KWPanelClass() != Nil; }

void *KWAcquirePanelHold(uint32_t panel) {
    if (![NSThread isMainThread] || panel == kCGNullDirectDisplay || !KWPanelHoldSupported() ||
        !CGDisplayIsBuiltin(panel) || !CGDisplayIsOnline(panel) ||
        !CGDisplayIsActive(panel) || CGDisplayIsAsleep(panel)) return NULL;
    id<KWPanelAssertion> hold = nil;
    @try {
        id<KWPanelAssertion> object = [KWPanelClass() alloc];
        hold = [object _initWithDisplayId:panel reason:1 identifier:@"local.ari.LidStay.BuiltIn"];
        [hold acquire];
        if ([hold isActive]) return (__bridge_retained void *)hold;
    } @catch (NSException *exception) {}
    @try { [hold invalidate]; } @catch (NSException *exception) {}
    return NULL;
}

bool KWPanelHoldActive(void *handle) {
    if (!handle) return false;
    @try { return [(__bridge id<KWPanelAssertion>)handle isActive]; }
    @catch (NSException *exception) { return false; }
}

void KWReleasePanelHold(void *handle) {
    if (!handle) return;
    id<KWPanelAssertion> hold = (__bridge_transfer id<KWPanelAssertion>)handle;
    @try { [hold invalidate]; } @catch (NSException *exception) {}
}
