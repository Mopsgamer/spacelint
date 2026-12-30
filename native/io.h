/* Native directory listing and file reading for spacelint.
   Included in the generated C by spacelint.build; all buffers are per call. */
#ifndef SPACELINT_NATIVE_IO_H
#define SPACELINT_NATIVE_IO_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#ifndef WC_ERR_INVALID_CHARS
#define WC_ERR_INVALID_CHARS 0x80
#endif
#ifndef FIND_FIRST_EX_LARGE_FETCH
#define FIND_FIRST_EX_LARGE_FETCH 0x2
#endif
#else
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#define SPACELINT_PATH_MAX 4096

typedef struct {
    char *path;
    uint8_t kind; /* 0 file, 1 dir */
} spacelint_entry;

static int spacelint_entry_cmp(const void *a, const void *b) {
    return strcmp(((const spacelint_entry *)a)->path, ((const spacelint_entry *)b)->path);
}

static void spacelint_free_entries(spacelint_entry *entries, size_t count) {
    if (!entries) return;
    for (size_t i = 0; i < count; i++) free(entries[i].path);
    free(entries);
}

static int spacelint_push_entry(spacelint_entry **entries, size_t *count, size_t *cap,
                                char *path, uint8_t kind) {
    if (*count == *cap) {
        size_t next = *cap ? *cap * 2 : 32;
        spacelint_entry *grown = (spacelint_entry *)realloc(*entries, next * sizeof *grown);
        if (!grown) return 0;
        *entries = grown;
        *cap = next;
    }
    (*entries)[*count].path = path;
    (*entries)[*count].kind = kind;
    (*count)++;
    return 1;
}

/* Emits sorted entries as: kind byte, full path bytes, NUL. */
static void spacelint_emit_entries(gs_rref out, spacelint_entry *entries, size_t count) {
    qsort(entries, count, sizeof *entries, spacelint_entry_cmp);
    for (size_t i = 0; i < count; i++) {
        gs_bld_append(out, &entries[i].kind, 1);
        gs_bld_append(out, entries[i].path, (int64_t)strlen(entries[i].path));
        gs_bld_append(out, "", 1);
    }
}

#ifdef _WIN32

static int spacelint_path_to_wide(sl_u8 path, wchar_t *out, int cap) {
    if (path.len <= 0 || path.len >= cap || memchr(path.data, 0, (size_t)path.len)) return 0;
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path.data, (int)path.len,
                                out, cap - 1);
    if (n <= 0) return 0;
    out[n] = 0;
    return n;
}

GS_API uint8_t spacelint_read_file(sl_u8 path, gs_rref out) {
    wchar_t wpath[SPACELINT_PATH_MAX];
    if (spacelint_path_to_wide(path, wpath, SPACELINT_PATH_MAX) <= 0) return 0;
    HANDLE h = CreateFileW(wpath, GENERIC_READ,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    int64_t old_len = out.hdr->len;
    uint8_t *top = out.stk->top;
    uint8_t buf[65536];
    int ok = 1;
    for (;;) {
        DWORD got = 0;
        if (!ReadFile(h, buf, (DWORD)sizeof buf, &got, NULL)) {
            ok = 0;
            break;
        }
        if (got == 0) break;
        gs_bld_append(out, buf, (int64_t)got);
        if (got < sizeof buf) break;
    }
    CloseHandle(h);
    if (!ok) {
        out.hdr->len = old_len;
        out.stk->top = top;
    }
    return (uint8_t)ok;
}

GS_API uint8_t spacelint_list_dir(sl_u8 path, gs_rref out) {
    wchar_t wdir[SPACELINT_PATH_MAX];
    int n = spacelint_path_to_wide(path, wdir, SPACELINT_PATH_MAX);
    if (n <= 0) return 0;
    wchar_t pattern[SPACELINT_PATH_MAX + 2];
    memcpy(pattern, wdir, (size_t)(n + 1) * sizeof(wchar_t));
    int dirlen = n;
    if (pattern[n - 1] != L'/' && pattern[n - 1] != L'\\' && pattern[n - 1] != L':') pattern[n++] = L'\\';
    pattern[n++] = L'*';
    pattern[n] = 0;

    WIN32_FIND_DATAW data;
    HANDLE h = FindFirstFileExW(pattern, FindExInfoBasic, &data, FindExSearchNameMatch, NULL,
                                FIND_FIRST_EX_LARGE_FETCH);
    if (h == INVALID_HANDLE_VALUE) {
        DWORD err = GetLastError();
        if (err == ERROR_INVALID_PARAMETER) {
            h = FindFirstFileW(pattern, &data);
            if (h == INVALID_HANDLE_VALUE) err = GetLastError();
        }
        if (h == INVALID_HANDLE_VALUE) {
            if (err == ERROR_FILE_NOT_FOUND) {
                pattern[dirlen] = 0;
                DWORD attrs = GetFileAttributesW(pattern);
                return (uint8_t)(attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0);
            }
            return 0;
        }
    }

    spacelint_entry *entries = NULL;
    size_t count = 0;
    size_t cap = 0;
    int ok = 1;
    do {
        const wchar_t *w = data.cFileName;
        if (w[0] == L'.' && (!w[1] || (w[1] == L'.' && !w[2]))) continue;
        char name[2048];
        int k = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, w, -1, name, (int)sizeof name, NULL, NULL);
        if (k <= 1) continue;
        size_t name_len = (size_t)k - 1;
        if (memchr(name, '\n', name_len)) continue;
        size_t sep = (path.len > 0 && path.data[path.len - 1] != '/' && path.data[path.len - 1] != '\\') ? 1 : 0;
        size_t plen = (size_t)path.len;
        char *full = (char *)malloc(plen + sep + name_len + 1);
        if (!full) {
            ok = 0;
            break;
        }
        memcpy(full, path.data, plen);
        if (sep) full[plen] = '/';
        memcpy(full + plen + sep, name, name_len);
        full[plen + sep + name_len] = 0;
        uint8_t kind = (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 1 : 0;
        if (!spacelint_push_entry(&entries, &count, &cap, full, kind)) {
            free(full);
            ok = 0;
            break;
        }
    } while (FindNextFileW(h, &data));
    DWORD end_err = GetLastError();
    FindClose(h);
    if (ok && end_err != ERROR_NO_MORE_FILES) ok = 0;
    if (ok) spacelint_emit_entries(out, entries, count);
    spacelint_free_entries(entries, count);
    return (uint8_t)ok;
}

#else

static int spacelint_path_copy(sl_u8 path, char *out, int cap) {
    if (path.len <= 0 || path.len >= cap || memchr(path.data, 0, (size_t)path.len)) return 0;
    memcpy(out, path.data, (size_t)path.len);
    out[path.len] = 0;
    return 1;
}

GS_API uint8_t spacelint_read_file(sl_u8 path, gs_rref out) {
    char p[SPACELINT_PATH_MAX];
    if (!spacelint_path_copy(path, p, SPACELINT_PATH_MAX)) return 0;
    int fd = open(p, O_RDONLY);
    if (fd < 0) return 0;
    int64_t old_len = out.hdr->len;
    uint8_t *top = out.stk->top;
    uint8_t buf[65536];
    int ok = 1;
    for (;;) {
        ssize_t got = read(fd, buf, sizeof buf);
        if (got < 0) {
            if (errno == EINTR) continue;
            ok = 0;
            break;
        }
        if (got == 0) break;
        gs_bld_append(out, buf, (int64_t)got);
        if (got < (ssize_t)sizeof buf) break;
    }
    close(fd);
    if (!ok) {
        out.hdr->len = old_len;
        out.stk->top = top;
    }
    return (uint8_t)ok;
}

GS_API uint8_t spacelint_list_dir(sl_u8 path, gs_rref out) {
    char p[SPACELINT_PATH_MAX];
    if (!spacelint_path_copy(path, p, SPACELINT_PATH_MAX)) return 0;
    DIR *d = opendir(p);
    if (!d) return 0;
    spacelint_entry *entries = NULL;
    size_t count = 0;
    size_t cap = 0;
    int ok = 1;
    for (;;) {
        errno = 0;
        struct dirent *e = readdir(d);
        if (!e) {
            if (errno != 0) ok = 0;
            break;
        }
        const char *name = e->d_name;
        if (name[0] == '.' && (!name[1] || (name[1] == '.' && !name[2]))) continue;
        size_t name_len = strlen(name);
        if (memchr(name, '\n', name_len)) continue;
        size_t plen = (size_t)path.len;
        size_t sep = (plen > 0 && path.data[plen - 1] != '/' && path.data[plen - 1] != '\\') ? 1 : 0;
        char *full = (char *)malloc(plen + sep + name_len + 1);
        if (!full) {
            ok = 0;
            break;
        }
        memcpy(full, path.data, plen);
        if (sep) full[plen] = '/';
        memcpy(full + plen + sep, name, name_len);
        full[plen + sep + name_len] = 0;
        uint8_t kind = 0;
        if (e->d_type == DT_DIR) {
            kind = 1;
        } else if (e->d_type == DT_REG) {
            kind = 0;
        } else {
            struct stat st;
            kind = (stat(full, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
        }
        if (!spacelint_push_entry(&entries, &count, &cap, full, kind)) {
            free(full);
            ok = 0;
            break;
        }
    }
    closedir(d);
    if (ok) spacelint_emit_entries(out, entries, count);
    spacelint_free_entries(entries, count);
    return (uint8_t)ok;
}

#endif

#endif
