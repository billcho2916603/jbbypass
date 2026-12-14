// jbbypass.m —— 99账号中心 越狱检测绕过 dylib
// 编译（需要 macOS + Xcode Command Line Tools）:
//   xcrun -sdk iphoneos clang -arch arm64e -arch arm64 -shared -fobjc-arc \
//        -miphoneos-version-min=15.0 -o jbbypass.dylib jbbypass.m -framework Foundation
//
// 用法: 把 jbbypass.dylib 传到手机 -> TrollFools -> 选「99账号中心」-> 注入 -> 选这个 dylib

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <unistd.h>
#import <sys/types.h>

// ---------- 1. 拦截文件存在性检查 ----------
static BOOL (*orig_fileExists)(id, SEL, NSString *);

static BOOL my_fileExists(id self, SEL _cmd, NSString *path) {
    if (path) {
        NSString *p = path;
        if ([p hasPrefix:@"/Applications/Cydia"] ||
            [p hasPrefix:@"/Library/MobileSubstrate"] ||
            [p hasPrefix:@"/jb/"] ||
            [p hasPrefix:@"/var/lib/cydia"] ||
            [p hasPrefix:@"/private/var/lib/cydia"] ||
            [p hasPrefix:@"/private/var/lib/apt"] ||
            [p hasPrefix:@"/private/var/stash"] ||
            [p hasPrefix:@"/private/var/Users"] ||
            [p hasPrefix:@"/private/var/log/syslog"] ||
            [p hasPrefix:@"/private/var/tmp/cydia"] ||
            [p hasPrefix:@"/etc/apt"] ||
            [p hasPrefix:@"/var/log/apt"] ||
            [p hasPrefix:@"/usr/lib/substrate"] ||
            [p hasPrefix:@"/bin/bash"] ||
            [p hasPrefix:@"/usr/sbin/sshd"] ||
            [p hasPrefix:@"/usr/bin/sshd"] ||
            [p hasPrefix:@"/usr/bin/ssh"] ||
            [p hasPrefix:@"/usr/sbin/frida"] ||
            [p containsString:@"jailbreak"] ||
            [p containsString:@"libhooker"] ||
            [p containsString:@"substrate"] ||
            [p containsString:@"injectme.plist"]) {
            return NO;   // 骗它：这些文件都不存在
        }
    }
    return orig_fileExists(self, _cmd, path);
}

// ---------- 2. 拦截可写性检查（IOSSecuritySuite 会试探写 /private/） ----------
static BOOL (*orig_isWritable)(id, SEL, NSString *);

static BOOL my_isWritable(id self, SEL _cmd, NSString *path) {
    if (path && ([path hasPrefix:@"/private/"] || [path hasPrefix:@"/var/"] ||
                 [path hasPrefix:@"/etc/"] || [path hasPrefix:@"/usr/"] ||
                 [path hasPrefix:@"/Applications"])) {
        return NO;
    }
    return orig_isWritable(self, _cmd, path);
}

// ---------- 3. 让 fork() 恒失败（沙盒外应返回 -1） ----------
static pid_t my_fork(void) { return (pid_t)-1; }

__attribute__((used)) static struct {
    const void *replacement;
    const void *replacee;
} _interposers[] __attribute__((section("__DATA,__interpose"))) = {
    { (const void *)my_fork, (const void *)fork },
};

// ---------- 4. 入口 ----------
__attribute__((constructor))
static void jbbypass_init(void) {
    Class fm = objc_getClass("NSFileManager");
    if (!fm) return;

    Method m1 = class_getInstanceMethod(fm, @selector(fileExistsAtPath:));
    if (m1) {
        orig_fileExists = (void *)method_getImplementation(m1);
        method_setImplementation(m1, (IMP)my_fileExists);
    }

    Method m2 = class_getInstanceMethod(fm, @selector(isWritableFileAtPath:));
    if (m2) {
        orig_isWritable = (void *)method_getImplementation(m2);
        method_setImplementation(m2, (IMP)my_isWritable);
    }
}
