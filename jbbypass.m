// jbbypass.m v6 —— v5 + 拦截"越狱提示"弹窗
#import <objc/runtime.h>
#import <objc/message.h>
#import <objc/objc.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/types.h>

static int is_jb_path(const char *p) {
    if (!p) return 0;
    static const char *prefixes[] = {
        "/Applications/Cydia", "/Library/MobileSubstrate", "/jb/",
        "/var/lib/cydia", "/var/lib/dpkg", "/private/var/lib/cydia",
        "/private/var/lib/apt", "/private/var/cache/apt", "/private/var/stash",
        "/private/var/Users", "/private/var/log/syslog", "/private/var/tmp/cydia",
        "/private/var/mobile/Library/SBSettings", "/etc/apt", "/var/log/apt",
        "/var/lib/undecimus", "/usr/lib/substrate", "/usr/lib/libjailbreak",
        "/usr/lib/libhooker", "/usr/libexec/cydia",
        "/System/Library/LaunchDaemons/com.saurik", "/usr/share/jailbreak",
        "/bin/bash", "/usr/sbin/sshd", "/usr/bin/sshd", "/usr/bin/ssh",
        "/usr/sbin/frida", "/Applications/Sileo.app", "/Applications/Zebra.app",
        "/private/jailbreak.txt", NULL
    };
    for (int i = 0; prefixes[i]; i++) {
        size_t n = strlen(prefixes[i]);
        if (strncmp(p, prefixes[i], n) == 0) return 1;
    }
    if (strstr(p,"jailbreak")||strstr(p,"libhooker")||strstr(p,"substrate")||strstr(p,"CydiaSubstrate")) return 1;
    return 0;
}
static const char *path_cstr(id path) {
    if (!path) return NULL;
    return ((const char *(*)(id, SEL))objc_msgSend)(path, sel_registerName("UTF8String"));
}

/* fork */
static pid_t my_fork(void) { return (pid_t)-1; }
__attribute__((used)) static struct { const void *replacement; const void *replacee; }
_interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)my_fork, (const void *)fork },
};

/* 文件 hooks */
static BOOL (*orig_fileExists)(id, SEL, id);
static BOOL (*orig_isWritable)(id, SEL, id);
static BOOL (*orig_createFile)(id, SEL, id, id, id);
static BOOL (*orig_strWrite)(id, SEL, id, BOOL, unsigned long, void *);
static BOOL (*orig_dataWrite)(id, SEL, id, BOOL);

static BOOL my_fileExists(id s, SEL c, id p) {
    if (is_jb_path(path_cstr(p))) return NO;
    return orig_fileExists ? orig_fileExists(s,c,p) : NO;
}
static BOOL my_isWritable(id s, SEL c, id p) {
    const char *q = path_cstr(p);
    if (q && (strncmp(q,"/private/",9)==0||strncmp(q,"/var/",5)==0||strncmp(q,"/etc/",5)==0||strncmp(q,"/usr/",5)==0)) return NO;
    return orig_isWritable ? orig_isWritable(s,c,p) : NO;
}
static BOOL my_createFile(id s, SEL c, id p, id d, id a) {
    const char *q = path_cstr(p);
    if (q && (strncmp(q,"/private/",9)==0||strncmp(q,"/var/",5)==0)) return NO;
    return orig_createFile ? orig_createFile(s,c,p,d,a) : NO;
}
static BOOL my_strWrite(id s, SEL c, id p, BOOL at, unsigned long e, void *err) {
    const char *q = path_cstr(p);
    if (q && (strncmp(q,"/private/",9)==0||strncmp(q,"/var/",5)==0||strncmp(q,"/etc/",5)==0)) return NO;
    return orig_strWrite ? orig_strWrite(s,c,p,at,e,err) : NO;
}
static BOOL my_dataWrite(id s, SEL c, id p, BOOL at) {
    const char *q = path_cstr(p);
    if (q && (strncmp(q,"/private/",9)==0||strncmp(q,"/var/",5)==0||strncmp(q,"/etc/",5)==0)) return NO;
    return orig_dataWrite ? orig_dataWrite(s,c,p,at) : NO;
}

/* 弹窗拦截 */
static void (*orig_present)(id, SEL, id, BOOL, id);
static void my_present(id self, SEL _cmd, id vc, BOOL animated, id completion) {
    if (vc) {
        Class ac = objc_getClass("UIAlertController");
        if (ac && ((BOOL(*)(id,SEL,Class))objc_msgSend)(vc, sel_registerName("isKindOfClass:"), ac)) {
            id msg = ((id(*)(id,SEL))objc_msgSend)(vc, sel_registerName("message"));
            const char *m = path_cstr(msg);
            if (m && (strstr(m,"越狱") || strstr(m,"jailbreak") || strstr(m,"Jailbreak") || strstr(m,"越獄"))) {
                return;   /* 直接吞掉，不弹 */
            }
        }
    }
    if (orig_present) orig_present(self, _cmd, vc, animated, completion);
}

__attribute__((constructor))
static void jbbypass_init(void) {
    Class fm = objc_getClass("NSFileManager");
    if (fm) {
        Method m1 = class_getInstanceMethod(fm, sel_registerName("fileExistsAtPath:"));
        if (m1) { orig_fileExists = (void*)method_getImplementation(m1); method_setImplementation(m1,(IMP)my_fileExists); }
        Method m2 = class_getInstanceMethod(fm, sel_registerName("isWritableFileAtPath:"));
        if (m2) { orig_isWritable = (void*)method_getImplementation(m2); method_setImplementation(m2,(IMP)my_isWritable); }
        Method m3 = class_getInstanceMethod(fm, sel_registerName("createFileAtPath:contents:attributes:"));
        if (m3) { orig_createFile = (void*)method_getImplementation(m3); method_setImplementation(m3,(IMP)my_createFile); }
    }
    Class str = objc_getClass("NSString");
    if (str) {
        Method m4 = class_getInstanceMethod(str, sel_registerName("writeToFile:atomically:encoding:error:"));
        if (m4) { orig_strWrite = (void*)method_getImplementation(m4); method_setImplementation(m4,(IMP)my_strWrite); }
    }
    Class data = objc_getClass("NSData");
    if (data) {
        Method m5 = class_getInstanceMethod(data, sel_registerName("writeToFile:atomically:"));
        if (m5) { orig_dataWrite = (void*)method_getImplementation(m5); method_setImplementation(m5,(IMP)my_dataWrite); }
    }
    Class vcc = objc_getClass("UIViewController");
    if (vcc) {
        Method m6 = class_getInstanceMethod(vcc, sel_registerName("presentViewController:animated:completion:"));
        if (m6) { orig_present = (void*)method_getImplementation(m6); method_setImplementation(m6,(IMP)my_present); }
    }
}
