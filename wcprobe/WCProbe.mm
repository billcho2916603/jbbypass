#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <stdio.h>
#include <stdarg.h>

// 仅用于观察微信自身的推送注册流程，不修改业务返回值，不发送额外网络请求。
// 日志只输出对象类名和 length，不输出完整 token。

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

@interface TokenRegisterService : NSObject
@end
@interface VoIPPushService : NSObject
@end
@interface WCNotificationEncryptionUtils : NSObject
@end

@interface TokenRegisterService (WCProbe)
- (void)wcp_onAuthOK;
- (void)wcp_onApnsTokenUpdate:(id)token;
- (void)wcp_onVoIPTokenUpdate:(id)token;
- (id)wcp_createSendApnsTokenEvent:(id)arg;
- (id)wcp_createSendVoIPTokenEvent:(id)arg;
- (void)wcp_handleRespForSendToken:(id)resp;
- (void)wcp_onVoIPTokenRegisterObjectOk;
- (void)wcp_onVoIPTokenRegisterObjectError;
@end

@interface VoIPPushService (WCProbe)
- (void)wcp_registerVoIP;
- (id)wcp_voipToken;
- (void)wcp_pushRegistry:(id)registry didUpdatePushCredentials:(id)credentials forType:(id)type;
@end

@interface WCNotificationEncryptionUtils (WCProbe)
+ (id)wcp_decryptPayload:(id)payload isFromAPNS:(BOOL)isFromAPNS;
@end

@implementation TokenRegisterService (WCProbe)

- (void)wcp_onAuthOK {
    WCProbeLog(@"TokenRegisterService onAuthOK");
    [self wcp_onAuthOK];
}

- (void)wcp_onApnsTokenUpdate:(id)token {
    WCProbeLogObject(@"TokenRegisterService onApnsTokenUpdate", token);
    [self wcp_onApnsTokenUpdate:token];
}

- (void)wcp_onVoIPTokenUpdate:(id)token {
    WCProbeLogObject(@"TokenRegisterService onVoIPTokenUpdate", token);
    [self wcp_onVoIPTokenUpdate:token];
}

- (id)wcp_createSendApnsTokenEvent:(id)arg {
    WCProbeLogObject(@"TokenRegisterService createSendApnsTokenEvent arg", arg);
    id result = [self wcp_createSendApnsTokenEvent:arg];
    WCProbeLogObject(@"TokenRegisterService createSendApnsTokenEvent result", result);
    return result;
}

- (id)wcp_createSendVoIPTokenEvent:(id)arg {
    WCProbeLogObject(@"TokenRegisterService createSendVoIPTokenEvent arg", arg);
    id result = [self wcp_createSendVoIPTokenEvent:arg];
    WCProbeLogObject(@"TokenRegisterService createSendVoIPTokenEvent result", result);
    return result;
}

- (void)wcp_handleRespForSendToken:(id)resp {
    WCProbeLogObject(@"TokenRegisterService handleRespForSendToken", resp);
    [self wcp_handleRespForSendToken:resp];
}

- (void)wcp_onVoIPTokenRegisterObjectOk {
    WCProbeLog(@"TokenRegisterService onVoIPTokenRegisterObjectOk");
    [self wcp_onVoIPTokenRegisterObjectOk];
}

- (void)wcp_onVoIPTokenRegisterObjectError {
    WCProbeLog(@"TokenRegisterService onVoIPTokenRegisterObjectError");
    [self wcp_onVoIPTokenRegisterObjectError];
}

@end

@implementation VoIPPushService (WCProbe)

- (void)wcp_registerVoIP {
    WCProbeLog(@"VoIPPushService registerVoIP");
    [self wcp_registerVoIP];
}

- (id)wcp_voipToken {
    id token = [self wcp_voipToken];
    WCProbeLogObject(@"VoIPPushService voipToken", token);
    return token;
}

- (void)wcp_pushRegistry:(id)registry didUpdatePushCredentials:(id)credentials forType:(id)type {
    WCProbeLogObject(@"VoIPPushService didUpdatePushCredentials credentials", credentials);
    WCProbeLogObject(@"VoIPPushService didUpdatePushCredentials type", type);
    [self wcp_pushRegistry:registry didUpdatePushCredentials:credentials forType:type];
}

@end

@implementation WCNotificationEncryptionUtils (WCProbe)

+ (id)wcp_decryptPayload:(id)payload isFromAPNS:(BOOL)isFromAPNS {
    WCProbeLogObject(@"WCNotificationEncryptionUtils decryptPayload input", payload);
    id result = [self wcp_decryptPayload:payload isFromAPNS:isFromAPNS];
    WCProbeLogObject(@"WCNotificationEncryptionUtils decryptPayload result", result);
    return result;
}

@end

static BOOL WCProbeExchangeInstanceMethod(Class cls, SEL original, SEL replacement) {
    Method m1 = class_getInstanceMethod(cls, original);
    Method m2 = class_getInstanceMethod(cls, replacement);
    if (m1 == NULL || m2 == NULL) {
        return NO;
    }
    method_exchangeImplementations(m1, m2);
    return YES;
}

static BOOL WCProbeExchangeClassMethod(Class cls, SEL original, SEL replacement) {
    Method m1 = class_getClassMethod(cls, original);
    Method m2 = class_getClassMethod(cls, replacement);
    if (m1 == NULL || m2 == NULL) {
        return NO;
    }
    method_exchangeImplementations(m1, m2);
    return YES;
}

#define WCP_HOOK_INSTANCE(CLASS_NAME, SEL_NAME, REPL)                                      \
    do {                                                                                   \
        Class cls = NSClassFromString(@#CLASS_NAME);                                       \
        if (cls == nil) {                                                                  \
            WCProbeLog(@"hook failed: class %@ missing", @#CLASS_NAME);                    \
        } else if (!WCProbeExchangeInstanceMethod(cls, sel_registerName(SEL_NAME),         \
                                                  @selector(REPL))) {                      \
            WCProbeLog(@"hook failed: -[%@ %s] missing", @#CLASS_NAME, SEL_NAME);           \
        } else {                                                                           \
            WCProbeLog(@"hooked: -[%@ %s]", @#CLASS_NAME, SEL_NAME);                        \
        }                                                                                  \
    } while (0)

__attribute__((constructor))
static void WCProbeInit(void) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        WCProbeLog(@"loaded path=%@ bundleID=%@", [bundle bundlePath], [bundle bundleIdentifier]);

        WCP_HOOK_INSTANCE(TokenRegisterService, "onAuthOK", wcp_onAuthOK);
        WCP_HOOK_INSTANCE(TokenRegisterService, "onApnsTokenUpdate:", wcp_onApnsTokenUpdate:);
        WCP_HOOK_INSTANCE(TokenRegisterService, "onVoIPTokenUpdate:", wcp_onVoIPTokenUpdate:);
        WCP_HOOK_INSTANCE(TokenRegisterService, "createSendApnsTokenEvent:", wcp_createSendApnsTokenEvent:);
        WCP_HOOK_INSTANCE(TokenRegisterService, "createSendVoIPTokenEvent:", wcp_createSendVoIPTokenEvent:);
        WCP_HOOK_INSTANCE(TokenRegisterService, "handleRespForSendToken:", wcp_handleRespForSendToken:);
        WCP_HOOK_INSTANCE(TokenRegisterService, "onVoIPTokenRegisterObjectOk", wcp_onVoIPTokenRegisterObjectOk);
        WCP_HOOK_INSTANCE(TokenRegisterService, "onVoIPTokenRegisterObjectError", wcp_onVoIPTokenRegisterObjectError);

        WCP_HOOK_INSTANCE(VoIPPushService, "registerVoIP", wcp_registerVoIP);
        WCP_HOOK_INSTANCE(VoIPPushService, "voipToken", wcp_voipToken);
        WCP_HOOK_INSTANCE(VoIPPushService, "pushRegistry:didUpdatePushCredentials:forType:", wcp_pushRegistry:didUpdatePushCredentials:forType:);

        Class notifClass = NSClassFromString(@"WCNotificationEncryptionUtils");
        if (notifClass == nil) {
            WCProbeLog(@"hook failed: class WCNotificationEncryptionUtils missing");
        } else if (!WCProbeExchangeClassMethod(notifClass, sel_registerName("decryptPayload:isFromAPNS:"), @selector(wcp_decryptPayload:isFromAPNS:))) {
            WCProbeLog(@"hook failed: +[WCNotificationEncryptionUtils decryptPayload:isFromAPNS:] missing");
        } else {
            WCProbeLog(@"hooked: +[WCNotificationEncryptionUtils decryptPayload:isFromAPNS:]");
        }
    }
}
