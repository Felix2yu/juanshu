#include "CAcl.h"
#include <errno.h>
#include <sys/acl.h>

int juanshu_remove_acl(const char *path, int is_directory) {
    acl_t access_acl = acl_init(0);
    if (access_acl == NULL) return errno;

    int result = acl_set_file(path, ACL_TYPE_ACCESS, access_acl);
    acl_free(access_acl);
    if (result != 0) return errno;

    if (is_directory) {
        acl_t default_acl = acl_init(0);
        if (default_acl == NULL) return errno;
        result = acl_set_file(path, ACL_TYPE_DEFAULT, default_acl);
        acl_free(default_acl);
        if (result != 0) return errno;
    }
    return 0;
}
