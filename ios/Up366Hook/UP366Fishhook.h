// SPDX-License-Identifier: GPL-3.0-or-later
//
// Chained-fixups-aware GOT rebinding for arm64 (non-arm64e).
//
// dyld does NOT apply __DATA,__interpose for dylibs injected via LC_LOAD_DYLIB
// (only DYLD_INSERT_LIBRARIES).  On iOS 15+ binaries use LC_DYLD_CHAINED_FIXUPS,
// so the classic fishhook (which walks LC_DYSYMTAB indirect symbol table) also
// fails.  This module rebinds a C symbol by scanning the image's __DATA_CONST /
// __DATA segments for 8-byte pointer slots equal to the symbol's runtime address
// (dlsym) and rewriting them.  Sufficient and reliable for arm64 non-arm64e.

#ifndef UP366_FISHHOOK_H
#define UP366_FISHHOOK_H

#include <stdint.h>
#include <stddef.h>

// Rebind `symbol` (dlsym lookup name, e.g. "exit", "_exit", "abort") inside the
// image `image_index` (0 = main executable).  Returns the original symbol address
// (for calling through), or NULL if the symbol could not be resolved or no slot
// was rewritten.  Rewritten slot count is written to *rewritten if non-NULL.
void *UP366RebindSymbol(uint32_t image_index, const char *symbol, void *replacement,
                        int *rewritten);

#endif // UP366_FISHHOOK_H
