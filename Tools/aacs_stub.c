/* A stand-in for libaacs, for testing DVD Ripper's Blu-ray decryption plumbing without a real disc or any keys.
 *
 * It is NOT AACS and contains no cryptography and no key material. "Encrypted" test discs (Tools/make_test_bd.py
 * --fake-aacs) have the encryption flag set on every aligned unit and bytes 16.. XOR-ed with a fixed pattern; this
 * library undoes that. It exports the functions DVD Ripper loads from the real libaacs (aacs_open2, aacs_close,
 * aacs_select_title, aacs_decrypt_unit, aacs_error_str) and can be told to fail in the ways the real one does.
 *
 *   clang -dynamiclib -o libaacs_stub.dylib Tools/aacs_stub.c
 *   DVDRIPPER_AACS_LIBRARY=$PWD/libaacs_stub.dylib DVDRIPPER_KEYDB=<a file containing STUB-KEYDB-OK> dvdtool ...
 *
 * AACS_STUB_MODE (environment) picks the behaviour:
 *   (unset)    opens when the key file exists and contains STUB-KEYDB-OK; decrypts
 *   title2     decrypts only after aacs_select_title(2), as a disc with several CPS units would
 *   wrongkey   opens, but "decrypts" with the wrong pattern (output is not transport stream data)
 *   mmc        fails to open with the error for "could not talk to the drive" (-7)
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct { uint32_t title; int mode; } AACS;

enum { MODE_NORMAL, MODE_TITLE2, MODE_WRONGKEY, MODE_MMC };

static int mode(void) {
    const char *m = getenv("AACS_STUB_MODE");
    if (!m) return MODE_NORMAL;
    if (!strcmp(m, "title2")) return MODE_TITLE2;
    if (!strcmp(m, "wrongkey")) return MODE_WRONGKEY;
    if (!strcmp(m, "mmc")) return MODE_MMC;
    return MODE_NORMAL;
}

static int has_key(const char *keyfile) {
    if (!keyfile) return -2;                                   /* no key file given or found */
    FILE *f = fopen(keyfile, "rb");
    if (!f) return -2;
    char buffer[256] = {0};
    size_t n = fread(buffer, 1, sizeof buffer - 1, f);
    fclose(f);
    buffer[n] = 0;
    return strstr(buffer, "STUB-KEYDB-OK") ? 0 : -8;           /* a key file without an entry for this disc */
}

AACS *aacs_open2(const char *path, const char *keyfile, int *error_code) {
    (void)path;
    int m = mode(), code = 0;
    if (m == MODE_MMC) code = -7;
    else code = has_key(keyfile);
    if (error_code) *error_code = code;
    if (code) return NULL;
    AACS *a = calloc(1, sizeof *a);
    a->mode = m;
    a->title = 0xFFFFFFFF;
    return a;
}

void aacs_close(AACS *a) { free(a); }

int aacs_select_title(AACS *a, uint32_t title) { a->title = title; return 1; }

const char *aacs_error_str(int code) {
    switch (code) {
    case -2: return "no configuration (KEYDB.cfg) found";
    case -7: return "MMC failure";
    case -8: return "no device key / no key for this disc";
    default: return "stub error";
    }
}

int aacs_decrypt_unit(AACS *a, uint8_t *buf) {
    if (!(buf[0] & 0xC0)) return 1;                            /* not flagged as encrypted */
    int right = a->mode != MODE_WRONGKEY && (a->mode != MODE_TITLE2 || a->title == 2);
    for (int i = 16; i < 6144; i++)
        buf[i] ^= right ? (uint8_t)((i * 37 + 11) & 0xFF) : (uint8_t)((i * 53 + 5) & 0xFF);
    buf[0] &= 0x3F;
    return 1;
}
