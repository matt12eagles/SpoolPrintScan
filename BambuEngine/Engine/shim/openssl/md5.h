// MD5 for iOS without OpenSSL: maps the calls libslic3r makes onto Apple's CommonCrypto.
// Same idea as OrcaCore's compat/ios/openssl/md5.h. Used as a file checksum only.
#pragma once
#include <CommonCrypto/CommonDigest.h>
#include <stddef.h>
#define MD5_DIGEST_LENGTH CC_MD5_DIGEST_LENGTH
typedef CC_MD5_CTX MD5_CTX;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static inline int MD5_Init(MD5_CTX *c) { return CC_MD5_Init(c); }
static inline int MD5_Update(MD5_CTX *c, const void *d, size_t n) { return CC_MD5_Update(c, d, (CC_LONG) n); }
static inline int MD5_Final(unsigned char *md, MD5_CTX *c) { return CC_MD5_Final(md, c); }
#pragma clang diagnostic pop
