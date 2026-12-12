#ifndef KOKOB_H
#define KOKOB_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
#define KOKOB_ABI_VERSION 1u
#define KOKOB_OK 0
#define KOKOB_INVALID_ARGUMENT 1
#define KOKOB_INVALID_ID 2
#define KOKOB_UNSUPPORTED_ABI 3
#define KOKOB_FEATURE_IDENTITY UINT64_C(1)
#define KOKOB_FEATURE_EXTENDED_IDENTITY UINT64_C(2)
/* Caller owns every buffer; no allocation, I/O or hidden global state.
 * All pointers must refer to valid buffers of the specified size.
 * NULL data is accepted only for a zero-length SHA-256 input.
 * Output is unchanged on error. IDs are binary, not C strings. */
uint32_t kokob_abi_version(void);
uint64_t kokob_abi_features(void);
int kokob_abi_compatible(uint32_t major, uint64_t required_features);
/* Static immutable NUL-terminated name; do not free. */
const char *kokob_status_name(int status);
/* Writes exactly 2*len lowercase hex bytes, without NUL. len=16 or 32. */
int kokob_id_format(const uint8_t *data,size_t len,uint8_t *out,size_t capacity);
int kokob_snapshot_id(const uint8_t namespace_id[16],const uint8_t *name,size_t len,uint8_t out[16]);
int kokob_sha256(const uint8_t *data, size_t len, uint8_t out[32]);
int kokob_blob_id_parse(const uint8_t *hex, size_t len, uint8_t out[32]);
int kokob_namespace_id(const uint8_t *name, size_t len, uint8_t out[16]);
int kokob_object_id(const uint8_t namespace_id[16], const uint8_t *name, size_t len, uint8_t out[16]);
#ifdef __cplusplus
}
#endif
#endif
