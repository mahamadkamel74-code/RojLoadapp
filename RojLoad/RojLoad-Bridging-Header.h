#ifndef RojLoad_Bridging_Header_h
#define RojLoad_Bridging_Header_h

#include <stddef.h>

int rj_zsign(int argc, char **argv);

// Device functions (Rust library in rojinstall/). All return 0 on success.
int rj_install(const char *pairing_path,
               const char *ipa_path,
               const char *host,
               char *err_buf,
               size_t err_len);

int rj_list_apps(const char *pairing_path,
                 const char *host,
                 char *out_buf,
                 size_t out_len,
                 char *err_buf,
                 size_t err_len);

int rj_uninstall(const char *pairing_path,
                 const char *host,
                 const char *bundle_id,
                 char *err_buf,
                 size_t err_len);

#endif
