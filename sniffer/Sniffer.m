// Sniffer.m —— 全量嗅探：谁在读设备信息、往哪上报
// 1) sysctlbyname  打印每次调用的 name
// 2) uname         打印 machine
// 3) MGGetStringAnswer / MGCopyAnswer  (MobileGestalt)
// 4) NSURLSession.dataTaskWithRequest: 打印 URL / method / headers / body
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <string.h>
#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
#include <unistd.h>
#include <dlfcn.h>
#include <sys/utsname.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/vm_map.h>

/* ============ rebind 框架（同 Spoof2，无 dlsym） ============ */
typedef int (*sysctlbyname_t)(const char *, void *, size_t *, void *, size_t);
typedef int (*uname_t)(struct utsname *);
static sysctlbyname_t orig_sysctlbyname = NULL;
static uname_t orig_uname = NULL;

#define T_MACHINE "iPhone19,3"

static int spoof_fill(void *oldp, size_t *oldlenp, const char *val) {
    size_t len = strlen(val) + 1;
    if (oldlenp == NULL) return -1;
    if (oldp == NULL) { *oldlenp = len; return 0; }
    if (*oldlenp < len) { *oldlenp = len; return -1; }
    memcpy(oldp, val, len);
    *oldlenp = len;
    return 0;
}

static int sniff_sysctlbyname(const char *name, void *oldp, size_t *oldlenp,
                              void *newp, size_t newlen) {
    NSLog(@"[SNIFF-sysctl] %s", name ? name : "(null)");
    if (name != NULL && strcmp(name, "hw.machine") == 0) {
        int rr = spoof_fill(oldp, oldlenp, T_MACHINE);
        NSLog(@"[SNIFF-SPOOF] hw.machine -> %s (ret=%d)", T_MACHINE, rr);
        return rr;
    }
    if (orig_sysctlbyname == NULL) return -1;
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

static int sniff_uname(struct utsname *u) {
    int r = orig_uname ? orig_uname(u) : -1;
    if (r == 0 && u) {
        NSLog(@"[SNIFF-uname] machine=%s -> iPhone19,3", u->machine);
        strlcpy(u->machine, "iPhone19,3", sizeof(u->machine));
    }
    return r;
}

static const char *g_names[2] = { "sysctlbyname", "uname" };
static void *g_repl[2] = { (void *)sniff_sysctlbyname, (void *)sniff_uname };

static void rebind_section(const struct section_64 *sec, intptr_t slide,
                           const struct nlist_64 *symtab, const char *strtab,
                           const uint32_t *indirect) {
    if (sec->size == 0) return;
    uint32_t *idx = (uint32_t *)((uintptr_t)indirect + sec->reserved1 * sizeof(uint32_t));
    void **bindings = (void **)((uintptr_t)slide + sec->addr);
    size_t count = sec->size / sizeof(void *);

    /* 找出所有匹配 */
    bool need_writable = false;
    for (size_t i = 0; i < count; i++) {
        uint32_t s = idx[i];
        if (s == INDIRECT_SYMBOL_ABS || s == INDIRECT_SYMBOL_LOCAL ||
            s == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) continue;
        const char *nm = strtab + symtab[s].n_un.n_strx;
        if (nm[0] == '_') nm++;
        for (int k = 0; k < 2; k++) {
            if (strcmp(nm, g_names[k]) == 0) { need_writable = true; break; }
        }
        if (need_writable) break;
    }
    if (!need_writable) return;

    uintptr_t start = (uintptr_t)bindings;
    uintptr_t end   = start + sec->size;
    vm_address_t page = (vm_address_t)(start & ~(vm_page_size - 1));
    vm_size_t len = (vm_size_t)(((end - page) + vm_page_size - 1) & ~(vm_page_size - 1));
    if (vm_protect(mach_task_self(), page, len, FALSE,
                   VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) != KERN_SUCCESS) return;

    for (size_t i = 0; i < count; i++) {
        uint32_t s = idx[i];
        if (s == INDIRECT_SYMBOL_ABS || s == INDIRECT_SYMBOL_LOCAL ||
            s == (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABS)) continue;
        const char *nm = strtab + symtab[s].n_un.n_strx;
        if (nm[0] == '_') nm++;
        for (int k = 0; k < 2; k++) {
            if (strcmp(nm, g_names[k]) == 0) {
                if (k == 0 && orig_sysctlbyname == NULL) orig_sysctlbyname = (sysctlbyname_t)bindings[i];
                if (k == 1 && orig_uname == NULL) orig_uname = (uname_t)bindings[i];
                bindings[i] = g_repl[k];
                break;
            }
        }
    }
}

static void rebind_image(const struct mach_header_64 *mh, intptr_t slide) {
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab_cmd = NULL;
    const struct dysymtab_command *dysymtab_cmd = NULL;
    uintptr_t cur = (uintptr_t)mh + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmdsize < sizeof(struct load_command)) return;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) linkedit = seg;
        } else if (lc->cmd == LC_SYMTAB) symtab_cmd = (const struct symtab_command *)lc;
        else if (lc->cmd == LC_DYSYMTAB) dysymtab_cmd = (const struct dysymtab_command *)lc;
        cur += lc->cmdsize;
    }
    if (!linkedit || !symtab_cmd || !dysymtab_cmd || dysymtab_cmd->nindirectsyms == 0) return;

    uintptr_t base = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symtab = (const struct nlist_64 *)(base + symtab_cmd->symoff);
    const char *strtab = (const char *)(base + symtab_cmd->stroff);
    const uint32_t *indirect = (const uint32_t *)(base + dysymtab_cmd->indirectsymoff);

    cur = (uintptr_t)mh + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cur;
        if (lc->cmdsize < sizeof(struct load_command)) return;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *secs = (const struct section_64 *)((uintptr_t)seg + sizeof(struct segment_command_64));
            for (uint32_t j = 0; j < seg->nsects; j++) {
                const struct section_64 *sec = &secs[j];
                if ((sec->flags & SECTION_TYPE) == S_LAZY_SYMBOL_POINTERS ||
                    (sec->flags & SECTION_TYPE) == S_NON_LAZY_SYMBOL_POINTERS) {
                    rebind_section(sec, slide, symtab, strtab, indirect);
                }
            }
        }
        cur += lc->cmdsize;
    }
}

/* ============ MobileGestalt ============ */
static CFStringRef g_mg_keys[8];
static int g_mg_count = 0;

static CFStringRef (*orig_MGGetStringAnswer)(CFStringRef);
static CFStringRef (*orig_MGCopyAnswer)(CFStringRef);

static CFStringRef sniff_MGGetStringAnswer(CFStringRef key) {
    CFStringRef r = orig_MGGetStringAnswer ? orig_MGGetStringAnswer(key) : NULL;
    if (key) {
        char buf[256] = {0};
        if (CFStringGetCString(key, buf, sizeof(buf), kCFStringEncodingUTF8)) {
            char val[512] = {0};
            if (r) CFStringGetCString(r, val, sizeof(val), kCFStringEncodingUTF8);
            NSLog(@"[SNIFF-MG] MGGetStringAnswer(%s) = %s", buf, val);
        }
    }
    return r;
}

static CFStringRef sniff_MGCopyAnswer(CFStringRef key) {
    CFStringRef r = orig_MGCopyAnswer ? orig_MGCopyAnswer(key) : NULL;
    if (key) {
        char buf[256] = {0};
        if (CFStringGetCString(key, buf, sizeof(buf), kCFStringEncodingUTF8)) {
            char val[512] = {0};
            if (r && CFGetTypeID(r) == CFStringGetTypeID())
                CFStringGetCString(r, val, sizeof(val), kCFStringEncodingUTF8);
            NSLog(@"[SNIFF-MG] MGCopyAnswer(%s) = %s", buf, val);
        }
    }
    return r;
}

/* ============ NSURLSession ============ */
static id (*orig_dataTask)(id, SEL, id, id);
static id (*orig_dataTaskURL)(id, SEL, id, id);
static id (*orig_uploadTask)(id, SEL, id, id);
static id (*orig_connAsync)(id, SEL, id, id, id);
static id (*orig_connInit)(id, SEL, id, id);

static void dump_req(NSURLRequest *req, const char *tag) {
    if (!req) return;
    NSLog(@"[SNIFF-NET] %s %@ %@", tag, req.HTTPMethod ?: @"GET", req.URL.absoluteString ?: @"(null)");
    NSDictionary *h = req.allHTTPHeaderFields;
    if (h.count) NSLog(@"[SNIFF-NET-H] %@", h);
    NSData *b = req.HTTPBody;
    if (b.length) {
        NSString *s = [[NSString alloc] initWithData:b encoding:NSUTF8StringEncoding];
        if (s) {
            NSUInteger len = s.length;
            if (len <= 400) {
                NSLog(@"[SNIFF-NET-B] %@", s);
            } else {
                for (NSUInteger i = 0; i < len; i += 400) {
                    NSUInteger n = MIN((NSUInteger)400, len - i);
                    NSString *chunk = [s substringWithRange:NSMakeRange(i, n)];
                    NSLog(@"[SNIFF-NET-B%04lu] %@", (unsigned long)i, chunk);
                }
                NSLog(@"[SNIFF-NET-BEND] total=%lu", (unsigned long)len);
            }
        } else {
            NSLog(@"[SNIFF-NET-B] <%lu bytes binary>", (unsigned long)b.length);
            NSString *b64 = [b base64EncodedStringWithOptions:0];
            for (NSUInteger i = 0; i < b64.length; i += 400) {
                NSUInteger n = MIN((NSUInteger)400, b64.length - i);
                NSLog(@"[SNIFF-NET-B64%04lu] %@", (unsigned long)i, [b64 substringWithRange:NSMakeRange(i, n)]);
            }
        }
    }
}

static id sniff_dataTask(id self, SEL _cmd, NSURLRequest *req, id handler) {
    dump_req(req, "dataTask");
    return orig_dataTask ? orig_dataTask(self, _cmd, req, handler) : nil;
}
static id sniff_dataTaskURL(id self, SEL _cmd, NSURL *url, id handler) {
    NSLog(@"[SNIFF-NET] dataTaskWithURL %@", url.absoluteString ?: @"(null)");
    return orig_dataTaskURL ? orig_dataTaskURL(self, _cmd, url, handler) : nil;
}
static id sniff_uploadTask(id self, SEL _cmd, NSURLRequest *req, id data) {
    dump_req(req, "uploadTask");
    return orig_uploadTask ? orig_uploadTask(self, _cmd, req, data) : nil;
}
static id sniff_connAsync(id self, SEL _cmd, id req, id queue, id handler) {
    dump_req(req, "connAsync");
    return orig_connAsync ? orig_connAsync(self, _cmd, req, queue, handler) : nil;
}
static id sniff_connInit(id self, SEL _cmd, id req, id delegate) {
    dump_req(req, "connInit");
    return orig_connInit ? orig_connInit(self, _cmd, req, delegate) : nil;
}

/* ============ init ============ */
__attribute__((constructor))
static void sniff_init(void) {
    /* 1. rebind sysctlbyname / uname */
    Dl_info info;
    const void *self = NULL;
    if (dladdr((const void *)&sniff_init, &info)) self = info.dli_fbase;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const struct mach_header *mh = _dyld_get_image_header(i);
        if (!mh) continue;
        if (self && (const void *)mh == self) continue;
        if (mh->magic != MH_MAGIC_64) continue;
        rebind_image((const struct mach_header_64 *)mh, _dyld_get_image_vmaddr_slide(i));
    }

    /* 2. MobileGestalt */
    void *mg = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_LAZY);
    if (mg) {
        orig_MGGetStringAnswer = (CFStringRef (*)(CFStringRef))dlsym(mg, "MGGetStringAnswer");
        orig_MGCopyAnswer      = (CFStringRef (*)(CFStringRef))dlsym(mg, "MGCopyAnswer");
        NSLog(@"[SNIFF-MG] libMobileGestalt loaded: GetString=%p Copy=%p",
              (void *)orig_MGGetStringAnswer, (void *)orig_MGCopyAnswer);
    } else {
        NSLog(@"[SNIFF-MG] dlopen libMobileGestalt failed");
    }

    /* 3. NSURLSession */
    Class cls = objc_getClass("NSURLSession");
    if (cls) {
        Method m1 = class_getInstanceMethod(cls, sel_registerName("dataTaskWithRequest:completionHandler:"));
        if (m1) { orig_dataTask = (void *)method_getImplementation(m1); method_setImplementation(m1, (IMP)sniff_dataTask); }
        Method m2 = class_getInstanceMethod(cls, sel_registerName("dataTaskWithURL:completionHandler:"));
        if (m2) { orig_dataTaskURL = (void *)method_getImplementation(m2); method_setImplementation(m2, (IMP)sniff_dataTaskURL); }
        Method m3 = class_getInstanceMethod(cls, sel_registerName("uploadTaskWithRequest:fromData:"));
        if (m3) { orig_uploadTask = (void *)method_getImplementation(m3); method_setImplementation(m3, (IMP)sniff_uploadTask); }
        Class conn = objc_getClass("NSURLConnection");
        if (conn) {
            Method mc1 = class_getClassMethod(conn, sel_registerName("sendAsynchronousRequest:queue:completionHandler:"));
            if (mc1) { orig_connAsync = (void *)method_getMethodImplementation(mc1); method_setImplementation(mc1, (IMP)sniff_connAsync); }
            Method mc2 = class_getClassMethod(conn, sel_registerName("connectionWithRequest:delegate:"));
            if (mc2) { orig_connInit = (void *)method_getMethodImplementation(mc2); method_setImplementation(mc2, (IMP)sniff_connInit); }
            NSLog(@"[SNIFF] NSURLConnection hooked");
        }
        NSLog(@"[SNIFF] NSURLSession hooked");
    }

    NSLog(@"[SNIFF] init done");
}
