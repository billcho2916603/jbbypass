// TqOC.mm —— 不改代码页，只 swizzle TqDna 的 ObjC 类
// 原因：TrollStore（未真越狱）下改 __TEXT 会触发内核 code signing 校验
//       (SIGBUS UNKNOWN_0x32)，inline hook 走不通。ObjC 方法表在 __DATA，可安全改。
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <string>

static IMP g_orig_model = NULL;
static IMP g_orig_sysver = NULL;
static IMP g_orig_sysname = NULL;
static IMP g_orig_localize = NULL;
static IMP g_orig_ident = NULL;
static IMP g_orig_screen = NULL;
static IMP g_orig_uuid = NULL;
static IMP g_orig_name = NULL;

static void logLong(NSString *tag, NSString *s) {
    if (s == nil) { NSLog(@"[Q] %@ (nil)", tag); return; }
    NSUInteger len = s.length;
    NSLog(@"[Q] %@ len=%lu", tag, (unsigned long)len);
    for (NSUInteger i = 0; i < len; i += 20) {
        NSUInteger n = MIN((NSUInteger)20, len - i);
        NSLog(@"[Q] %@ %lu %@", tag, (unsigned long)i, [s substringWithRange:NSMakeRange(i, n)]);
    }
}


static void logObj(NSString *tag, id obj) {
    if (obj == nil) { NSLog(@"[Q] %@ (nil)", tag); return; }
    if ([obj isKindOfClass:[NSString class]]) { logLong(tag, obj); }
    else { logLong(tag, [obj description]); }
}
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
    if ([r isKindOfClass:[NSString class]]) logLong(@"fetchFingerData", r);
    else NSLog(@"[TQOC] fetchFingerData -> %@", r);
    return r;
}
static id h_pfetch(id self, SEL _cmd) {
    id r = g_orig_pfetch ? ((id (*)(id, SEL))g_orig_pfetch)(self, _cmd) : nil;
    if ([r isKindOfClass:[NSString class]]) logLong(@"privateFetchFingerData", r);
    else NSLog(@"[TQOC] privateFetchFingerData -> %@", r);
    return r;
}
/* 注意：getHostWithEnv: 的返回类型是 C++ std::string（sret via x8），不是 id */
static std::string h_host(id self, SEL _cmd, id env) {
    typedef std::string (*HostFn)(id, SEL, id);
    HostFn fn = (HostFn)g_orig_host;
    std::string r = fn ? fn(self, _cmd, env) : std::string();
    logLong(@"host", [NSString stringWithUTF8String:r.c_str()]);
    return r;
}

/* initDnaRequester... 签名：i64@0:8@16@24q32q40q48@?56 */
static IMP g_orig_init1 = NULL, g_orig_init2 = NULL;
static IMP g_orig_uniq = NULL;
static id h_uniq(id self, SEL _cmd) {
    id r = g_orig_uniq ? ((id (*)(id, SEL))g_orig_uniq)(self, _cmd) : nil;
    NSLog(@"[TQOC] fetchUniqueId -> %@", r);
    return r;
}
static long long h_init1(id self, SEL _cmd, id cb, id host, long thr, long cnt, long timeout, id cb2) {
    if ([host isKindOfClass:[NSString class]]) logLong(@"NHreqHost", host);
    NSLog(@"[TQOC] NH initDnaRequester thr=%ld cnt=%ld timeout=%ld", thr, cnt, timeout);
    return g_orig_init1 ? ((long long (*)(id, SEL, id, id, long, long, long, id))g_orig_init1)(self, _cmd, cb, host, thr, cnt, timeout, cb2) : 0;
}
static long long h_init2(id self, SEL _cmd, id env, id host, long thr, long cnt, long timeout, id cb2) {
    if ([host isKindOfClass:[NSString class]]) logLong(@"FUreqHost", host);
    NSLog(@"[TQOC] FU initDnaRequester env=%@ thr=%ld cnt=%ld timeout=%ld", env, thr, cnt, timeout);
    return g_orig_init2 ? ((long long (*)(id, SEL, id, id, long, long, long, id))g_orig_init2)(self, _cmd, env, host, thr, cnt, timeout, cb2) : 0;
}


/* ---- JSON 钩子：NSJSONSerialization + TqDna 的 JSON 工具方法 ---- */
static IMP g_orig_d2j = NULL, g_orig_j2s = NULL;
static id h_d2j(id self, SEL _cmd, id arg) {
    logObj(@"d2j.in", arg);
    id r = g_orig_d2j ? ((id (*)(id, SEL, id))g_orig_d2j)(self, _cmd, arg) : nil;
    logObj(@"d2j.out", r);
    return r;
}
static id h_j2s(id self, SEL _cmd, id arg) {
    logObj(@"j2s.in", arg);
    id r = g_orig_j2s ? ((id (*)(id, SEL, id))g_orig_j2s)(self, _cmd, arg) : nil;
    logObj(@"j2s.out", r);
    return r;
}
static IMP g_orig_jsonData = NULL;
static id h_jsonData(id self, SEL _cmd, id obj, NSUInteger opt, NSError **err) {
    logObj(@"JSON.dataIn", obj);
    id r = g_orig_jsonData ? ((id (*)(id, SEL, id, NSUInteger, NSError **))g_orig_jsonData)(self, _cmd, obj, opt, err) : nil;
    if ([r isKindOfClass:[NSData class]]) {
        NSString *s = [[NSString alloc] initWithData:r encoding:NSUTF8StringEncoding];
        if (s) logLong(@"JSON.dataOut", s);
    }
    return r;
}
static IMP g_orig_jsonObj = NULL;
static id h_jsonObj(id self, SEL _cmd, id data, NSUInteger opt, NSError **err) {
    id r = g_orig_jsonObj ? ((id (*)(id, SEL, id, NSUInteger, NSError **))g_orig_jsonObj)(self, _cmd, data, opt, err) : nil;
    logObj(@"JSON.objOut", r);
    return r;
}

__attribute__((constructor))
static void tqoc_init(void) {
    setenv("http_proxy",  "http://192.168.50.198:8080", 1);
    setenv("https_proxy", "http://192.168.50.198:8080", 1);
    setenv("all_proxy",   "http://192.168.50.198:8080", 1);
    setenv("HTTP_PROXY",  "http://192.168.50.198:8080", 1);
    setenv("HTTPS_PROXY", "http://192.168.50.198:8080", 1);
    NSLog(@"[TQOC] proxy env set: %s", getenv("https_proxy"));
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

    if (nh) {
        swiz(nh, sel_registerName("initDnaRequesterWithCallback:reqHost:refreshThreshold:expectedDnaCount:timeoutMs:callback:"), (IMP)h_init1, &g_orig_init1, YES);
        swiz(nh, sel_registerName("fetchUniqueId"), (IMP)h_uniq, &g_orig_uniq, YES);
        swiz(nh, sel_registerName("dictionaryWithJsonString:"), (IMP)h_d2j, &g_orig_d2j, YES);
        swiz(nh, sel_registerName("convertJsonToString:"), (IMP)h_j2s, &g_orig_j2s, YES);
    }
    Class js = objc_getClass("NSJSONSerialization");
    if (js) {
        swiz(js, sel_registerName("dataWithJSONObject:options:error:"), (IMP)h_jsonData, &g_orig_jsonData, YES);
        swiz(js, sel_registerName("JSONObjectWithData:options:error:"), (IMP)h_jsonObj, &g_orig_jsonObj, YES);
    }

    Class fu = objc_getClass("FingerUtil");
    if (fu) {
        swiz(fu, sel_registerName("initDnaRequesterWithEnv:reqHost:refreshThreshold:expectedDnaCount:timeoutMs:callback:"), (IMP)h_init2, &g_orig_init2, YES);
        NSLog(@"[TQOC] FingerUtil hooked");
    }
    NSLog(@"[TQOC] init done");
}
