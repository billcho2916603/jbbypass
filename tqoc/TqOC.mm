// TqOC.mm —— 不改代码页，只 swizzle TqDna 的 ObjC 类
// 原因：TrollStore（未真越狱）下改 __TEXT 会触发内核 code signing 校验
//       (SIGBUS UNKNOWN_0x32)，inline hook 走不通。ObjC 方法表在 __DATA，可安全改。
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static IMP g_orig_model = NULL;
static IMP g_orig_sysver = NULL;
static IMP g_orig_sysname = NULL;
static IMP g_orig_localize = NULL;
static IMP g_orig_ident = NULL;
static IMP g_orig_screen = NULL;
static IMP g_orig_uuid = NULL;
static IMP g_orig_name = NULL;

static NSString *call_str(id self, SEL _cmd, IMP imp) {
    return imp ? ((NSString *(*)(id, SEL))imp)(self, _cmd) : nil;
}

static NSString *h_model(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_model);
    NSLog(@"[TQOC] FingerData.model = %@", v);
    return v;
}
static NSString *h_sysver(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_sysver);
    NSLog(@"[TQOC] FingerData.systemVersion = %@", v);
    return v;
}
static NSString *h_sysname(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_sysname);
    NSLog(@"[TQOC] FingerData.systemName = %@", v);
    return v;
}
static NSString *h_localize(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_localize);
    NSLog(@"[TQOC] FingerData.localizeModel = %@", v);
    return v;
}
static NSString *h_ident(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_ident);
    NSLog(@"[TQOC] FingerData.identifierVendor = %@", v);
    return v;
}
static NSString *h_screen(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_screen);
    NSLog(@"[TQOC] FingerData.screenResolution = %@", v);
    return v;
}
static NSString *h_uuid(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_uuid);
    NSLog(@"[TQOC] FingerData.uuid = %@", v);
    return v;
}
static NSString *h_name(id self, SEL _cmd) {
    NSString *v = call_str(self, _cmd, g_orig_name);
    NSLog(@"[TQOC] FingerData.name = %@", v);
    return v;
}

static void swiz(Class cls, SEL sel, IMP repl, IMP *outOrig, BOOL isClass) {
    if (!cls) return;
    Method m = isClass ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (!m) { NSLog(@"[TQOC] %s %s NOT FOUND", class_getName(cls), sel_getName(sel)); return; }
    *outOrig = method_getImplementation(m);
    method_setImplementation(m, repl);
    NSLog(@"[TQOC] hooked %s %s", class_getName(cls), sel_getName(sel));
}

/* +fetchFingerData / +privateFetchFingerData / +getHostWithEnv: */
static IMP g_orig_fetch = NULL;
static IMP g_orig_pfetch = NULL;
static IMP g_orig_host = NULL;

static id h_fetch(id self, SEL _cmd) {
    id r = g_orig_fetch ? ((id (*)(id, SEL))g_orig_fetch)(self, _cmd) : nil;
    NSLog(@"[TQOC] fetchFingerData -> %@", r);
    return r;
}
static id h_pfetch(id self, SEL _cmd) {
    id r = g_orig_pfetch ? ((id (*)(id, SEL))g_orig_pfetch)(self, _cmd) : nil;
    NSLog(@"[TQOC] privateFetchFingerData -> %@", r);
    return r;
}
static id h_host(id self, SEL _cmd, id env) {
    id r = g_orig_host ? ((id (*)(id, SEL, id))g_orig_host)(self, _cmd, env) : nil;
    NSLog(@"[TQOC] getHostWithEnv:(%@) -> %@", env, r);
    return r;
}

__attribute__((constructor))
static void tqoc_init(void) {
    Class fd = objc_getClass("FingerData");
    if (fd) {
        swiz(fd, sel_registerName("model"), (IMP)h_model, &g_orig_model, NO);
        swiz(fd, sel_registerName("systemVersion"), (IMP)h_sysver, &g_orig_sysver, NO);
        swiz(fd, sel_registerName("systemName"), (IMP)h_sysname, &g_orig_sysname, NO);
        swiz(fd, sel_registerName("localizeModel"), (IMP)h_localize, &g_orig_localize, NO);
        swiz(fd, sel_registerName("identifierVendor"), (IMP)h_ident, &g_orig_ident, NO);
        swiz(fd, sel_registerName("screenResolution"), (IMP)h_screen, &g_orig_screen, NO);
        swiz(fd, sel_registerName("uuid"), (IMP)h_uuid, &g_orig_uuid, NO);
        swiz(fd, sel_registerName("name"), (IMP)h_name, &g_orig_name, NO);
    } else {
        NSLog(@"[TQOC] class FingerData 不存在");
    }

    Class nh = objc_getClass("FingerNativeHelper");
    if (nh) {
        swiz(nh, sel_registerName("getHostWithEnv:"), (IMP)h_host, &g_orig_host, YES);
        swiz(nh, sel_registerName("fetchFingerData"), (IMP)h_fetch, &g_orig_fetch, YES);
        swiz(nh, sel_registerName("privateFetchFingerData"), (IMP)h_pfetch, &g_orig_pfetch, YES);
    } else {
        NSLog(@"[TQOC] class FingerNativeHelper 不存在");
    }

    Class fu = objc_getClass("FingerUtil");
    if (fu) {
        NSLog(@"[TQOC] FingerUtil 存在");
    }
    NSLog(@"[TQOC] init done");
}
