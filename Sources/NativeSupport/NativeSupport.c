#include "NativeSupport.h"
#include <mach/mach.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <fcntl.h>
#include <unistd.h>
#include <limits.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <stdio.h>

// The macOS SDK ships libarchive's link stub, but no public C headers.
struct archive;
struct archive_entry;
extern struct archive *archive_read_new(void);
extern int archive_read_support_format_zip(struct archive *);
extern int archive_read_open_filename(struct archive *, const char *, size_t);
extern int archive_read_next_header(struct archive *, struct archive_entry **);
extern const char *archive_entry_pathname(struct archive_entry *);
extern const char *archive_entry_symlink(struct archive_entry *);
extern const char *archive_entry_hardlink(struct archive_entry *);
extern mode_t archive_entry_filetype(struct archive_entry *);
extern mode_t archive_entry_perm(struct archive_entry *);
extern ssize_t archive_read_data(struct archive *, void *, size_t);
extern int archive_read_data_skip(struct archive *);
extern int archive_read_free(struct archive *);

uint64_t physical_footprint(void) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

// destination is an empty, private, freshly created directory. Only materialize Payload/.
static int extract_ipa(const char *source, const char *destination, int metadataOnly) {
    int result = -1, fd = -1;
    struct archive *a = archive_read_new();
    if (!a) return -1;
    if (archive_read_support_format_zip(a) || archive_read_open_filename(a,source,65536)) goto cleanup;
    uint64_t total = 0;
    unsigned entries = 0;
    for (;;) {
        struct archive_entry *entry;
        int ret = archive_read_next_header(a,&entry);
        if (ret == 1) { result = 0; break; }
        if (ret != 0 || ++entries > 100000) goto cleanup;
        if (entries%128==0 && physical_footprint() > (72ULL<<20)) goto cleanup;
        const char *name = archive_entry_pathname(entry);
        if (!name || name[0]=='/' || strchr(name,'\\') || strncmp(name,"../",3)==0 ||
            strstr(name,"/../") || strstr(name,"//") || strstr(name,"/./") ||
            (strlen(name)>=3 && strcmp(name+strlen(name)-3,"/..")==0)) goto cleanup;
        if (strncmp(name,"Payload/",8)) {
            if (archive_read_data_skip(a) != 0) goto cleanup;
            continue;
        }
        if (metadataOnly) {
            const char *part=strchr(name+8,'/');
            if (!part || part-name < 13 || strncmp(part-4,".app",4) ||
                (strcmp(part,"/Info.plist") && strcmp(part,"/embedded.mobileprovision"))) {
                if (archive_read_data_skip(a) != 0) goto cleanup;
                continue;
            }
        }
        if (archive_entry_symlink(entry) || archive_entry_hardlink(entry)) goto cleanup;
        mode_t type = archive_entry_filetype(entry);
        if (type != S_IFREG && type != S_IFDIR) goto cleanup;
        char path[PATH_MAX];
        if (snprintf(path,sizeof(path),"%s/%s",destination,name) >= (int)sizeof(path)) goto cleanup;
        for (char *p=path+strlen(destination)+1; *p; ++p) {
            if (*p!='/') continue;
            *p=0;
            if (mkdir(path,0700) && errno!=EEXIST) goto cleanup;
            struct stat st;
            if (lstat(path,&st) || !S_ISDIR(st.st_mode)) goto cleanup;
            *p='/';
        }
        if (type==S_IFDIR) {
            if (mkdir(path,0700) && errno!=EEXIST) goto cleanup;
            continue;
        }
        fd=open(path,O_CREAT|O_EXCL|O_NOFOLLOW|O_WRONLY, archive_entry_perm(entry)&0111 ? 0700:0600);
        if (fd<0) goto cleanup;
        char chunk[65536];
        ssize_t len;
        while((len=archive_read_data(a,chunk,sizeof(chunk)))>0) {
            total+=len;
            if (total>(metadataOnly ? 5000000ULL : 4294967296ULL) || write(fd,chunk,len)!=len) goto cleanup;
        }
        if (len<0) goto cleanup;
        if (close(fd)) {fd=-1; goto cleanup;}
        fd=-1;
    }
cleanup:
    if (fd>=0) close(fd);
    archive_read_free(a);
    return result;
}
int unpack_ipa(const char *source,const char *destination) {
    return extract_ipa(source,destination,0);
}
int inspect_ipa(const char *source,const char *destination) {
    return extract_ipa(source,destination,1);
}
