// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366Fishhook.h"
#import <stdio.h>
#import <string.h>
#import <dlfcn.h>
#import <unistd.h>
#import <sys/mman.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>

// 诊断日志（临时）：用 write 输出到 stderr，避免依赖 ObjC runtime
static void up366_fh_log(const char *msg) {
    write(2, msg, strlen(msg));
}

static int up366_rebind_in_image(uint32_t idx, void *target, void *replacement,
                                 const char *sym) {
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(idx);
    if (header == NULL || target == NULL || replacement == NULL) return 0;

    intptr_t slide = _dyld_get_image_vmaddr_slide(idx);
    int matched = 0;

    char buf[512];

    uintptr_t cur = (uintptr_t)header + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        struct load_command *lc = (struct load_command *)cur;
        if (lc->cmd == LC_SEGMENT_64) {
            struct segment_command_64 *seg = (struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__DATA") == 0 ||
                strcmp(seg->segname, "__DATA_CONST") == 0) {
                uintptr_t start = (uintptr_t)(seg->vmaddr + slide);
                uintptr_t end = start + seg->vmsize;

                uintptr_t seg_page = start & ~(uintptr_t)0x3fff;
                size_t seg_len = (end - seg_page + 0x3fff) & ~(uintptr_t)0x3fff;
                mprotect((void *)seg_page, seg_len, PROT_READ | PROT_WRITE);

                for (uintptr_t p = start; p + sizeof(void *) <= end; p += sizeof(void *)) {
                    void *val = *(void **)p;
                    if (val == target) {
                        *(void **)p = replacement;
                        matched++;
                        void *readback = *(void **)p;
                        int bn = snprintf(buf, sizeof(buf),
                                      "[FH] MATCH %s img=%u slot=%p -> %p (%s)\n",
                                      sym, idx, (void *)p, replacement,
                                      readback == replacement ? "OK" : "MISMATCH");
                        if (bn > 0) write(2, buf, (size_t)bn);
                    }
                }
            }
        }
        cur += lc->cmdsize;
    }
    return matched;
}

void *UP366RebindSymbol(uint32_t image_index, const char *symbol, void *replacement,
                        int *rewritten) {
    void *target = dlsym(RTLD_DEFAULT, symbol);
    if (target == NULL) {
        if (rewritten) *rewritten = 0;
        return NULL;
    }
    int n = up366_rebind_in_image(image_index, target, replacement, symbol);
    if (rewritten) *rewritten = n;
    return n > 0 ? target : NULL;
}
