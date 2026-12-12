#include "kokob.h"
#include <assert.h>
#include <string.h>
int main(void) {
    uint8_t digest[32], expected[32], ns[16], obj[16];
    const char *hex="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    assert(kokob_abi_version()==KOKOB_ABI_VERSION);
    assert(kokob_sha256((const uint8_t *)"abc",3,digest)==KOKOB_OK);
    assert(kokob_blob_id_parse((const uint8_t *)hex,strlen(hex),expected)==KOKOB_OK);
    assert(memcmp(digest,expected,32)==0);
    assert(kokob_namespace_id((const uint8_t *)"demo",4,ns)==KOKOB_OK);
    assert(kokob_object_id(ns,(const uint8_t *)"item",4,obj)==KOKOB_OK);
    return 0;
}
