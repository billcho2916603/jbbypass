// jbbypass.m v2 —— 全覆盖版
// 1) ObjC: NSFileManager.fileExistsAtPath: / isWritableFileAtPath: / createFileAtPath:
// 2) ObjC: NSString.writeToFile:atomically:encoding:error: / NSData.writeToFile:atomically:
// 3) C: stat / lstat / access / fopen  (dyld interpose)
// 4) C: fork  (dyld interpose)

#import <objc/runtime.h>
#import <objc/message.h>
#import <objc/objc.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <dlfcn.h>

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
        "/private/jailbreak.txt",
        NULL
    };
    for (int i = 0; prefixes[i]; i++) {
        size_t n = strlen(prefixes[i]);
        if (strncmp(p, prefixes[i], n) == 0) return 1;
    }
    if (strstr(p, "jailbreak") || strstr(p, "libhooker") ||
        strstr(p, "substrate")   || strstr(p, "injectme.plist") ||
        strstr(p, "CydiaSubstrate")) return 1;
    return 0;
}

static const char *path_cstr(id path) {
    if (!path) return NULL;
    return ((const char *(*)(id, SEL))objc_msgSend)(path, sel_registerName("UTF8String"));
}

/* ========== ObjC hooks ========== */
static BOOL (*orig_fileExists)(id, SEL, id);
static BOOL (*orig_isWritable)(id, SEL, id);
static BOOL (*orig_createFile)(id, SEL, id, id, id);
static BOOL (*orig_strWrite)(id, SEL, id, BOOL, unsigned long, id);
static BOOL (*orig_dataWrite)(id, SEL, id, BOOL);

static BOOL my_fileExists(id self, SEL _cmd, id path) {
    if (is_jb_path(path_cstr(path))) return NO;
    return orig_fileExists ? orig_fileExists(self, _cmd, path) : NO;
}
static BOOL my_isWritable(id self, SEL _cmd, id path) {
    const char *p = path_cstr(path);
    if (p && (strncmp(p, "/private/", 9) == 0 || strncmp(p, "/var/", 5) == 0 ||
              strncmp(p, "/etc/", 5) == 0   || strncmp(p, "/usr/", 5) == 0)) {
        return NO;
    }
    return orig_isWritable ? orig_isWritable(self, _cmd, path) : NO;
}
static BOOL my_createFile(id self, SEL _cmd, id path, id contents, id attrs) {
    const char *p = path_cstr(path);
    if (p && (strncmp(p, "/private/", 9) == 0 || strncmp(p, "/var/", 5) == 0)) return NO;
    return orig_createFile ? orig_createFile(self, _cmd, path, contents, attrs) : NO;
}
static BOOL my_strWrite(id self, SEL _cmd, id path, BOOL atomically, unsigned long enc, id err) {
    const char *p = path_cstr(path);
    if (p && (strncmp(p, "/private/", 9) == 0 || strncmp(p, "/var/", 5) == 0 ||
              strncmp(p, "/etc/", 5) == 0)) return NO;
    return orig_strWrite ? orig_strWrite(self, _cmd, path, atomically, enc, err) : NO;
}
static BOOL my_dataWrite(id self, SEL _cmd, id path, BOOL atomically) {
    const char *p = path_cstr(path);
    if (p && (strncmp(p, "/private/", 9) == 0 || strncmp(p, "/var/", 5) == 0 ||
              strncmp(p, "/etc/", 5) == 0)) return NO;
    return orig_dataWrite ? orig_dataWrite(self, _cmd, path, atomically) : NO;
}

/* ========== C hooks ========== */
typedef int (*stat_fn)(const char *, struct stat *);
typedef int (*access_fn)(const char *, int);
typedef FILE *(*fopen_fn)(const char *, const char *);

static stat_fn   real_stat;
static stat_fn   real_lstat;
static access_fn real_access;
static fopen_fn  real_fopen;

static int my_stat(const char *path, struct stat *buf) {
    if (is_jb_path(path)) return -1;
    if (!real_stat) real_stat = (stat_fn)dlsym(RTLD_NEXT, "stat");
    return real_stat ? real_stat(path, buf) : -1;
}
static int my_lstat(const char *path, struct stat *buf) {
    if (is_jb_path(path)) return -1;
    if (!real_lstat) real_lstat = (stat_fn)dlsym(RTLD_NEXT, "lstat");
    return real_lstat ? real_lstat(path, buf) : -1;
}
static int my_access(const char *path, int mode) {
    if (is_jb_path(path)) return -1;
    if (!real_access) real_access = (access_fn)dlsym(RTLD_NEXT, "access");
    return real_access ? real_access(path, mode) : -1;
}
static FILE *my_fopen(const char *path, const char *mode) {
    if (is_jb_path(path)) return NULL;
    if (!real_fopen) real_fopen = (fopen_fn)dlsym(RTLD_NEXT, "fopen");
    return real_fopen ? real_fopen(path, mode) : NULL;
}
static pid_t my_fork(void) { return (pid_t)-1; }

__attribute__((used)) static struct {
    const void *replacement;
    const void *replacee;
} _interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)my_stat,   (const void *)stat   },
    { (const void *)my_lstat,  (const void *)lstat  },
    { (const void *)my_access, (const void *)access },
    { (const void *)my_fopen,  (const void *)fopen  },
    { (const void *)my_fork,   (const void *)fork   },
};

/* ========== 安装 ========== */
__attribute__((constructor))
static void jbbypass_init(void) {
    Class fm = objc_getClass("NSFileManager");
    if (fm) {
        Method m1 = class_getInstanceMethod(fm, sel_registerName("fileExistsAtPath:"));
        if (m1) { orig_fileExists = (void*)method_getImplementation(m1); method_setImplementation(m1, (IMP)my_fileExists); }
        Method m2 = class_getInstanceMethod(fm, sel_registerName("isWritableFileAtPath:"));
        if (m2) { orig_isWritable = (void*)method_getImplementation(m2); method_setImplementation(m2, (IMP)my_isWritable); }
        Method m3 = class_getInstanceMethod(fm, sel_registerName("createFileAtPath:contents:attributes:"));
        if (m3) { orig_createFile = (void*)method_getImplementation(m3); method_setImplementation(m3, (IMP)my_createFile); }
    }
    Class str = objc_getClass("NSString");
    if (str) {
        Method m4 = class_getInstanceMethod(str, sel_registerName("writeToFile:atomically:encoding:error:"));
        if (m4) { orig_strWrite = (void*)method_getImplementation(m4); method_setImplementation(m4, (IMP)my_strWrite); }
    }
    Class data = objc_getClass("NSData");
    if (data) {
        Method m5 = class_getInstanceMethod(data, sel_registerName("writeToFile:atomically:"));
        if (m5) { orig_dataWrite = (void*)method_getImplementation(m5); method_setImplementation(m5, (IMP)my_dataWrite); }
    }
}
