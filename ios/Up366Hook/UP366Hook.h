// SPDX-License-Identifier: GPL-3.0-or-later
//
// up366-hook iOS entry point.  The dylib is injected into the decrypted
// Tianxuewang IPA (see ios/ipapatch/patch_ipa.sh).  Calling UP366Install()
// more than once is safe; the constructor does it automatically.

#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

void UP366Install(void);

#ifdef __cplusplus
}
#endif
