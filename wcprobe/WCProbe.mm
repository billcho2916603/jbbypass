#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdarg.h>

// 通过 Objective-C runtime 直接替换方法实现，仅用于观察微信推送注册调用。
// 不引入第三方类符号，不修改业务返回值，不发送网络请求，不打印完整 token。

static void WCProbeLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSLog(@"[WCProbe] %@", msg);
}

static void WCProbeLogObject(NSString *label, id obj) {
    if (obj == nil) {
        WCProbeLog(@"%@ = nil", label);
        return;
    }
    NSString *cls = NSStringFromClass([obj class]);
    NSUInteger length = 0;
    if ([obj respondsToSelector:@selector(length)]) {
        length = (NSUInteger)[obj length];
    }
    WCProbeLog(@"%@ class=%@ length=%lu", label, cls, (unsigned long)length);
}

static IMP WCProbeHookInstance(const char *className, const char *selName, IMP replacement, IMP *original) {
    Class cls = objc_getClass(className);
    if (cls == NULL) {
        WCProbeLog(@"hook failed: class %s missing", className);
        return NULL;
    }
    Method method = class_getInstanceMethod(cls, sel_registerName(selName));
    if (method == NULL) {
        WCProbeLog(@"hook failed: -[%s %s] missing", className, selName);
        return NULL;
    }
    if (original != NULL) {
        *original = method_getImplementation(method);
    }
    method_setImplementation(method, replacement);
    WCProbeLog(@"hooked: -[%s %s]", className, selName);
    return replacement;
}

static IMP WCProbeHookClass(const char *className, const char *selName, IMP replacement, IMP *original) {
    Class cls = objc_getClass(className);
    if (cls == NULL) {
        WCProbeLog(@"hook failed: class %s missing", className);
        return NULL;
    }
    Method method = class_getClassMethod(cls, sel_registerName(selName));
    if (method == NULL) {
        WCProbeLog(@"hook failed: +[%s %s] missing", className, selName);
        return NULL;
    }
    if (original != NULL) {
        *original = method_getImplementation(method);
    }
    method_setImplementation(method, replacement);
    WCProbeLog(@"hooked: +[%s %s]", className, selName);
    return replacement;
}

#pragma mark - TokenRegisterService

typedef void (*WCPVoidNoArg)(id, SEL);
typedef void (*WCPVoidOneObj)(id, SEL, id);
typedef id (*WCPIdOneObj)(id, SEL, id);

static WCPVoidNoArg wcpOrig_onAuthOK;
static void wcp_onAuthOK(id self, SEL _cmd) {
    WCProbeLog(@"TokenRegisterService onAuthOK");
    if (wcpOrig_onAuthOK) wcpOrig_onAuthOK(self, _cmd);
}

static WCPVoidOneObj wcpOrig_onApnsTokenUpdate;
static void wcp_onApnsTokenUpdate(id self, SEL _cmd, id token) {
    WCProbeLogObject(@"TokenRegisterService onApnsTokenUpdate", token);
    if (wcpOrig_onApnsTokenUpdate) wcpOrig_onApnsTokenUpdate(self, _cmd, token);
}

static WCPVoidOneObj wcpOrig_onVoIPTokenUpdate;
static void wcp_onVoIPTokenUpdate(id self, SEL _cmd, id token) {
    WCProbeLogObject(@"TokenRegisterService onVoIPTokenUpdate", token);
    if (wcpOrig_onVoIPTokenUpdate) wcpOrig_onVoIPTokenUpdate(self, _cmd, token);
}

static WCPIdOneObj wcpOrig_createSendApnsTokenEvent;
static id wcp_createSendApnsTokenEvent(id self, SEL _cmd, id arg) {
    WCProbeLogObject(@"TokenRegisterService createSendApnsTokenEvent arg", arg);
    id result = wcpOrig_createSendApnsTokenEvent ? wcpOrig_createSendApnsTokenEvent(self, _cmd, arg) : nil;
    WCProbeLogObject(@"TokenRegisterService createSendApnsTokenEvent result", result);
    return result;
}

static WCPIdOneObj wcpOrig_createSendVoIPTokenEvent;
static id wcp_createSendVoIPTokenEvent(id self, SEL _cmd, id arg) {
    WCProbeLogObject(@"TokenRegisterService createSendVoIPTokenEvent arg", arg);
    id result = wcpOrig_createSendVoIPTokenEvent ? wcpOrig_createSendVoIPTokenEvent(self, _cmd, arg) : nil;
    WCProbeLogObject(@"TokenRegisterService createSendVoIPTokenEvent result", result);
    return result;
}

static WCPVoidOneObj wcpOrig_handleRespForSendToken;
static void wcp_handleRespForSendToken(id self, SEL _cmd, id resp) {
    WCProbeLogObject(@"TokenRegisterService handleRespForSendToken", resp);
    if (wcpOrig_handleRespForSendToken) wcpOrig_handleRespForSendToken(self, _cmd, resp);
}

static WCPVoidNoArg wcpOrig_onVoIPTokenRegisterObjectOk;
static void wcp_onVoIPTokenRegisterObjectOk(id self, SEL _cmd) {
    WCProbeLog(@"TokenRegisterService onVoIPTokenRegisterObjectOk");
    if (wcpOrig_onVoIPTokenRegisterObjectOk) wcpOrig_onVoIPTokenRegisterObjectOk(self, _cmd);
}

static WCPVoidNoArg wcpOrig_onVoIPTokenRegisterObjectError;
static void wcp_onVoIPTokenRegisterObjectError(id self, SEL _cmd) {
    WCProbeLog(@"TokenRegisterService onVoIPTokenRegisterObjectError");
    if (wcpOrig_onVoIPTokenRegisterObjectError) wcpOrig_onVoIPTokenRegisterObjectError(self, _cmd);
}

#pragma mark - VoIPPushService

static WCPVoidNoArg wcpOrig_registerVoIP;
static void wcp_registerVoIP(id self, SEL _cmd) {
    WCProbeLog(@"VoIPPushService registerVoIP");
    if (wcpOrig_registerVoIP) wcpOrig_registerVoIP(self, _cmd);
}

typedef id (*WCPIdNoArg)(id, SEL);
static WCPIdNoArg wcpOrig_voipToken;
static id wcp_voipToken(id self, SEL _cmd) {
    id token = wcpOrig_voipToken ? wcpOrig_voipToken(self, _cmd) : nil;
    WCProbeLogObject(@"VoIPPushService voipToken", token);
    return token;
}

typedef void (*WCPVoidThreeObj)(id, SEL, id, id, id);
static WCPVoidThreeObj wcpOrig_didUpdatePushCredentials;
static void wcp_pushRegistry_didUpdatePushCredentials_forType(id self, SEL _cmd, id registry, id credentials, id type) {
    WCProbeLogObject(@"VoIPPushService didUpdatePushCredentials credentials", credentials);
    WCProbeLogObject(@"VoIPPushService didUpdatePushCredentials type", type);
    if (wcpOrig_didUpdatePushCredentials) {
        wcpOrig_didUpdatePushCredentials(self, _cmd, registry, credentials, type);
    }
}

#pragma mark - WCNotificationEncryptionUtils

typedef id (*WCPIdObjBool)(id, SEL, id, BOOL);
static WCPIdObjBool wcpOrig_decryptPayload;
static id wcp_decryptPayload(id self, SEL _cmd, id payload, BOOL isFromAPNS) {
    WCProbeLogObject(@"WCNotificationEncryptionUtils decryptPayload input", payload);
    id result = wcpOrig_decryptPayload ? wcpOrig_decryptPayload(self, _cmd, payload, isFromAPNS) : nil;
    WCProbeLogObject(@"WCNotificationEncryptionUtils decryptPayload result", result);
    return result;
}

#pragma mark - Init

__attribute__((constructor))
static void WCProbeInit(void) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        WCProbeLog(@"loaded path=%@ bundleID=%@", [bundle bundlePath], [bundle bundleIdentifier]);

        WCProbeHookInstance("TokenRegisterService", "onAuthOK", (IMP)wcp_onAuthOK, (IMP *)&wcpOrig_onAuthOK);
        WCProbeHookInstance("TokenRegisterService", "onApnsTokenUpdate:", (IMP)wcp_onApnsTokenUpdate, (IMP *)&wcpOrig_onApnsTokenUpdate);
        WCProbeHookInstance("TokenRegisterService", "onVoIPTokenUpdate:", (IMP)wcp_onVoIPTokenUpdate, (IMP *)&wcpOrig_onVoIPTokenUpdate);
        WCProbeHookInstance("TokenRegisterService", "createSendApnsTokenEvent:", (IMP)wcp_createSendApnsTokenEvent, (IMP *)&wcpOrig_createSendApnsTokenEvent);
        WCProbeHookInstance("TokenRegisterService", "createSendVoIPTokenEvent:", (IMP)wcp_createSendVoIPTokenEvent, (IMP *)&wcpOrig_createSendVoIPTokenEvent);
        WCProbeHookInstance("TokenRegisterService", "handleRespForSendToken:", (IMP)wcp_handleRespForSendToken, (IMP *)&wcpOrig_handleRespForSendToken);
        WCProbeHookInstance("TokenRegisterService", "onVoIPTokenRegisterObjectOk", (IMP)wcp_onVoIPTokenRegisterObjectOk, (IMP *)&wcpOrig_onVoIPTokenRegisterObjectOk);
        WCProbeHookInstance("TokenRegisterService", "onVoIPTokenRegisterObjectError", (IMP)wcp_onVoIPTokenRegisterObjectError, (IMP *)&wcpOrig_onVoIPTokenRegisterObjectError);

        WCProbeHookInstance("VoIPPushService", "registerVoIP", (IMP)wcp_registerVoIP, (IMP *)&wcpOrig_registerVoIP);
        WCProbeHookInstance("VoIPPushService", "voipToken", (IMP)wcp_voipToken, (IMP *)&wcpOrig_voipToken);
        WCProbeHookInstance("VoIPPushService", "pushRegistry:didUpdatePushCredentials:forType:", (IMP)wcp_pushRegistry_didUpdatePushCredentials_forType, (IMP *)&wcpOrig_didUpdatePushCredentials);

        WCProbeHookClass("WCNotificationEncryptionUtils", "decryptPayload:isFromAPNS:", (IMP)wcp_decryptPayload, (IMP *)&wcpOrig_decryptPayload);
    }
}
