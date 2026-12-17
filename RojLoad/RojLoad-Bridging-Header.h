#ifndef RojLoad_Bridging_Header_h
#define RojLoad_Bridging_Header_h

#include <stddef.h>

int rj_zsign(int argc, char **argv);

// Installs an IPA on this device (Rust library in rojinstall/). Returns 0 on success.
int rj_install(const char *pairing_path,
               const char *ipa_path,
               const char *host,
               char *err_buf,
               size_t err_len);

#endif
