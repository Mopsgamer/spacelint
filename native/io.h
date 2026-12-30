/* Native directory listing and file reading for spacelint.
   Included in the generated C by spacelint.build; all buffers are per call. */
#ifndef SPACELINT_NATIVE_IO_H
#define SPACELINT_NATIVE_IO_H

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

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

/* Emits sorted entries as: kind byte, full path bytes, NUL for files and dirs.
   Empty files use kind byte 2 with no path. */
static void spacelint_emit_entries(gs_rref out, spacelint_entry *entries, size_t count) {
    qsort(entries, count, sizeof *entries, spacelint_entry_cmp);
    for (size_t i = 0; i < count; i++) {
        gs_bld_append(out, &entries[i].kind, 1);
        gs_bld_append(out, entries[i].path, (int64_t)strlen(entries[i].path));
        gs_bld_append(out, "", 1);
    }
}

#ifdef _WIN32

#ifndef FILE_LIST_DIRECTORY
#define FILE_LIST_DIRECTORY 0x00000001
#endif

typedef LONG spacelint_ntstatus;
typedef struct {
    USHORT Length;
    USHORT MaximumLength;
    PWSTR Buffer;
} spacelint_ustr;
typedef struct {
    ULONG Length;
    HANDLE RootDirectory;
    spacelint_ustr *ObjectName;
    ULONG Attributes;
    PVOID SecurityDescriptor;
    PVOID SecurityQualityOfService;
} spacelint_oa;
typedef struct {
    union { spacelint_ntstatus Status; PVOID Pointer; };
    ULONG_PTR Information;
} spacelint_iosb;
typedef struct {
    uint32_t next;
    uint32_t file_index;
    int64_t creation_time;
    int64_t access_time;
    int64_t write_time;
    int64_t change_time;
    int64_t eof;
    int64_t allocation_size;
    uint32_t attrs;
    uint32_t name_len;
    uint32_t ea_size;
    wchar_t name[1];
} spacelint_ffdi;
typedef spacelint_ntstatus (WINAPI *spacelint_nt_create_fn)(PHANDLE, ACCESS_MASK, spacelint_oa*, spacelint_iosb*, PLARGE_INTEGER, ULONG, ULONG, ULONG, ULONG, PVOID, ULONG);
typedef spacelint_ntstatus (WINAPI *spacelint_nt_query_dir_fn)(HANDLE, HANDLE, PVOID, PVOID, spacelint_iosb*, PVOID, ULONG, ULONG, BOOLEAN, spacelint_ustr*, BOOLEAN);
typedef spacelint_ntstatus (WINAPI *spacelint_nt_close_fn)(HANDLE);

#define SPACELINT_NT_SUCCESS ((spacelint_ntstatus)0)
#define SPACELINT_STATUS_NO_MORE_FILES ((spacelint_ntstatus)0x80000006L)
#define SPACELINT_STATUS_NO_SUCH_FILE ((spacelint_ntstatus)0xC000000FL)

static spacelint_nt_create_fn spacelint_nt_create;
static spacelint_nt_query_dir_fn spacelint_nt_query_dir;
static spacelint_nt_close_fn spacelint_nt_close;
static volatile LONG spacelint_nt_state = 0;

static void spacelint_load_nt(void) {
    if (spacelint_nt_state == 2) return;
    if (InterlockedCompareExchange(&spacelint_nt_state, 1, 0) == 0) {
        HMODULE nt = GetModuleHandleW(L"ntdll.dll");
        if (nt) {
            spacelint_nt_create = (spacelint_nt_create_fn)GetProcAddress(nt, "NtCreateFile");
            spacelint_nt_query_dir = (spacelint_nt_query_dir_fn)GetProcAddress(nt, "NtQueryDirectoryFile");
            spacelint_nt_close = (spacelint_nt_close_fn)GetProcAddress(nt, "NtClose");
        }
        InterlockedExchange(&spacelint_nt_state, 2);
    } else {
        while (spacelint_nt_state != 2) SwitchToThread();
    }
}

static HANDLE spacelint_scan_root_handle = INVALID_HANDLE_VALUE;
static char spacelint_scan_root_bytes[SPACELINT_PATH_MAX];
static int64_t spacelint_scan_root_len = 0;

static int spacelint_path_to_wide(sl_u8 path, wchar_t *out, int cap) {
    if (path.len <= 0 || path.len >= cap || memchr(path.data, 0, (size_t)path.len)) return 0;
    int ascii = 1;
    for (int64_t i = 0; i < path.len; i++) {
        if ((unsigned char)path.data[i] >= 0x80) { ascii = 0; break; }
    }
    if (ascii) {
        for (int64_t i = 0; i < path.len; i++) out[i] = (wchar_t)(unsigned char)path.data[i];
        out[path.len] = 0;
        return (int)path.len;
    }
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)path.data, (int)path.len,
                                out, cap - 1);
    if (n <= 0) return 0;
    out[n] = 0;
    return n;
}

GS_API uint8_t spacelint_set_scan_root(sl_u8 path) {
    if (spacelint_scan_root_handle != INVALID_HANDLE_VALUE) {
        CloseHandle(spacelint_scan_root_handle);
        spacelint_scan_root_handle = INVALID_HANDLE_VALUE;
    }
    spacelint_scan_root_len = 0;
    if (path.len <= 0 || path.len >= SPACELINT_PATH_MAX) return 0;
    wchar_t wroot[SPACELINT_PATH_MAX];
    if (spacelint_path_to_wide(path, wroot, SPACELINT_PATH_MAX) <= 0) return 0;
    DWORD attrs = GetFileAttributesW(wroot);
    if (attrs == INVALID_FILE_ATTRIBUTES || !(attrs & FILE_ATTRIBUTE_DIRECTORY)) return 0;
    HANDLE h = CreateFileW(wroot, FILE_LIST_DIRECTORY,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (h == INVALID_HANDLE_VALUE) return 0;
    spacelint_scan_root_handle = h;
    memcpy(spacelint_scan_root_bytes, path.data, (size_t)path.len);
    spacelint_scan_root_len = path.len;
    return 1;
}

GS_API uint8_t spacelint_clear_scan_root(void) {
    if (spacelint_scan_root_handle != INVALID_HANDLE_VALUE) {
        CloseHandle(spacelint_scan_root_handle);
        spacelint_scan_root_handle = INVALID_HANDLE_VALUE;
    }
    spacelint_scan_root_len = 0;
    return 1;
}

GS_API uint8_t spacelint_read_file(sl_u8 path, gs_rref out) {
    spacelint_load_nt();
    HANDLE h = INVALID_HANDLE_VALUE;
    int close_with_nt = 0;
    if (spacelint_nt_create && spacelint_nt_close &&
        spacelint_scan_root_handle != INVALID_HANDLE_VALUE &&
        path.len > spacelint_scan_root_len &&
        memcmp(path.data, spacelint_scan_root_bytes, (size_t)spacelint_scan_root_len) == 0) {
        int64_t off = spacelint_scan_root_len;
        if (spacelint_scan_root_bytes[off - 1] != '/' && spacelint_scan_root_bytes[off - 1] != '\\') {
            if (path.data[off] == '/' || path.data[off] == '\\') off++;
            else off = -1;
        }
        if (off >= 0 && off < path.len) {
            sl_u8 rel;
            rel.data = path.data + off;
            rel.len = path.len - off;
            wchar_t suffix[SPACELINT_PATH_MAX];
            int n = spacelint_path_to_wide(rel, suffix, SPACELINT_PATH_MAX);
            if (n > 0) {
                for (int i = 0; i < n; i++) {
                    if (suffix[i] == L'/') suffix[i] = L'\\';
                }
                spacelint_ustr us;
                us.Buffer = suffix;
                us.Length = (USHORT)(n * (int)sizeof(wchar_t));
                us.MaximumLength = (USHORT)((n + 1) * (int)sizeof(wchar_t));
                spacelint_oa oa;
                memset(&oa, 0, sizeof oa);
                oa.Length = (ULONG)sizeof oa;
                oa.RootDirectory = spacelint_scan_root_handle;
                oa.ObjectName = &us;
                oa.Attributes = 0x40;
                spacelint_iosb iosb;
                spacelint_ntstatus status = spacelint_nt_create(
                    &h, (ACCESS_MASK)(0x1u | 0x100000u), &oa, &iosb, NULL, 0,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    1, 0x20 | 0x40 | 0x04, NULL, 0);
                if (status == SPACELINT_NT_SUCCESS) close_with_nt = 1;
                else h = INVALID_HANDLE_VALUE;
            }
        }
    }
    if (h == INVALID_HANDLE_VALUE) {
        wchar_t wpath[SPACELINT_PATH_MAX];
        if (spacelint_path_to_wide(path, wpath, SPACELINT_PATH_MAX) <= 0) return 0;
        h = CreateFileW(wpath, GENERIC_READ,
                        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                        NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
        if (h == INVALID_HANDLE_VALUE) return 0;
    }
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
    if (close_with_nt) spacelint_nt_close(h);
    else CloseHandle(h);
    if (!ok) {
        out.hdr->len = old_len;
        out.stk->top = top;
    }
    return (uint8_t)ok;
}

typedef struct {
    size_t off;
    uint32_t len;
    uint8_t kind;
} spacelint_wentry;

typedef struct {
    const char *path;
    uint32_t len;
    uint8_t kind;
} spacelint_wsorted;

static int spacelint_wsorted_cmp(const void *a, const void *b) {
    return strcmp(((const spacelint_wsorted *)a)->path, ((const spacelint_wsorted *)b)->path);
}

static int spacelint_data_append(char **data, size_t *len, size_t *cap, const char *src, size_t n) {
    if (*len + n > *cap) {
        size_t next = *cap ? *cap * 2 : 256;
        while (next < *len + n) next *= 2;
        char *grown = (char *)realloc(*data, next);
        if (!grown) return 0;
        *data = grown;
        *cap = next;
    }
    memcpy(*data + *len, src, n);
    *len += n;
    return 1;
}

typedef struct {
    spacelint_wentry *entries;
    size_t count;
    size_t cap;
    size_t empty_count;
    char *arena;
    size_t arena_len;
    size_t arena_cap;
    int ok;
} spacelint_list_state;

static void spacelint_list_add(spacelint_list_state *st,
                               const uint8_t *path_data, size_t plen, size_t sep,
                               const wchar_t *w, size_t wlen,
                               uint32_t attrs, int64_t eof) {
    if (wlen == 1 && w[0] == L'.') return;
    if (wlen == 2 && w[0] == L'.' && w[1] == L'.') return;
    uint8_t kind = 0;
    if (attrs & FILE_ATTRIBUTE_DIRECTORY) {
        kind = 1;
    } else if (eof == 0 && !(attrs & FILE_ATTRIBUTE_REPARSE_POINT)) {
        kind = 2;
    }
    if (kind == 2) {
        int has_nl = 0;
        for (size_t i = 0; i < wlen; i++) {
            if (w[i] == L'\n') { has_nl = 1; break; }
        }
        if (!has_nl) st->empty_count++;
        return;
    }
    char name[2048];
    size_t name_len = 0;
    int ascii = 1;
    for (size_t i = 0; i < wlen; i++) {
        if (w[i] >= 0x80 || name_len + 1 >= sizeof name) { ascii = 0; break; }
        name[name_len++] = (char)w[i];
    }
    if (ascii) {
        name[name_len] = 0;
    } else {
        int k = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, w, (int)wlen,
                                    name, (int)sizeof name, NULL, NULL);
        if (k <= 0) return;
        name_len = (size_t)k;
    }
    if (memchr(name, '\n', name_len)) return;
    size_t off = st->arena_len;
    if (!spacelint_data_append(&st->arena, &st->arena_len, &st->arena_cap, (const char *)path_data, plen) ||
        (sep && !spacelint_data_append(&st->arena, &st->arena_len, &st->arena_cap, "/", 1)) ||
        !spacelint_data_append(&st->arena, &st->arena_len, &st->arena_cap, name, name_len) ||
        !spacelint_data_append(&st->arena, &st->arena_len, &st->arena_cap, "", 1)) {
        st->ok = 0;
        return;
    }
    if (st->count == st->cap) {
        size_t next = st->cap ? st->cap * 2 : 32;
        spacelint_wentry *grown = (spacelint_wentry *)realloc(st->entries, next * sizeof *grown);
        if (!grown) {
            st->ok = 0;
            return;
        }
        st->entries = grown;
        st->cap = next;
    }
    st->entries[st->count].off = off;
    st->entries[st->count].len = (uint32_t)(plen + sep + name_len);
    st->entries[st->count].kind = kind;
    st->count++;
}

GS_API uint8_t spacelint_list_dir(sl_u8 path, gs_rref out) {
    wchar_t wdir[SPACELINT_PATH_MAX];
    int n = spacelint_path_to_wide(path, wdir, SPACELINT_PATH_MAX);
    if (n <= 0) return 0;
    size_t sep = (path.len > 0 && path.data[path.len - 1] != '/' && path.data[path.len - 1] != '\\') ? 1 : 0;
    size_t plen = (size_t)path.len;
    spacelint_list_state st;
    memset(&st, 0, sizeof st);
    st.ok = 1;
    int used_nt = 0;

    spacelint_load_nt();
    if (spacelint_nt_query_dir) {
        HANDLE dh = CreateFileW(wdir, FILE_LIST_DIRECTORY,
                                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                                NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
        if (dh != INVALID_HANDLE_VALUE) {
            uint64_t dirbuf[8192];
            BOOLEAN first = TRUE;
            int ok = 1;
            for (;;) {
                spacelint_iosb iosb;
                spacelint_ntstatus status = spacelint_nt_query_dir(
                    dh, NULL, NULL, NULL, &iosb, dirbuf, (ULONG)sizeof dirbuf,
                    2, FALSE, NULL, first);
                first = FALSE;
                if (status == SPACELINT_NT_SUCCESS) {
                    const uint8_t *base = (const uint8_t *)dirbuf;
                    size_t avail = (size_t)iosb.Information;
                    const uint8_t *p = base;
                    const uint8_t *end = base + avail;
                    if (avail == 0) { ok = 0; break; }
                    while (p + 68 <= end) {
                        spacelint_ffdi *e = (spacelint_ffdi *)p;
                        if (p + 68 + (size_t)e->name_len > end) { ok = 0; break; }
                        spacelint_list_add(&st, (const uint8_t *)path.data, plen, sep,
                                           e->name, (size_t)e->name_len / sizeof(wchar_t),
                                           e->attrs, e->eof);
                        if (!st.ok) { ok = 0; break; }
                        if (e->next == 0) break;
                        if (e->next < 8 || p + e->next > end) { ok = 0; break; }
                        p += e->next;
                    }
                    if (!ok) break;
                    continue;
                }
                if (status == SPACELINT_STATUS_NO_MORE_FILES ||
                    status == SPACELINT_STATUS_NO_SUCH_FILE) break;
                ok = 0;
                break;
            }
            CloseHandle(dh);
            if (ok) {
                used_nt = 1;
            } else {
                st.count = 0;
                st.empty_count = 0;
                st.arena_len = 0;
                st.ok = 1;
            }
        }
    }

    if (!used_nt) {
        wchar_t pattern[SPACELINT_PATH_MAX + 2];
        memcpy(pattern, wdir, (size_t)(n + 1) * sizeof(wchar_t));
        int dirlen = n;
        if (pattern[n - 1] != L'/' && pattern[n - 1] != L'\\' && pattern[n - 1] != L':') pattern[n++] = L'\\';
        pattern[n++] = L'*';
        pattern[n] = 0;

        WIN32_FIND_DATAW data;
        HANDLE h = FindFirstFileExW(pattern, FindExInfoBasic, &data, FindExSearchNameMatch, NULL, 0);
        if (h == INVALID_HANDLE_VALUE) {
            DWORD err = GetLastError();
            if (err == ERROR_INVALID_PARAMETER) {
                h = FindFirstFileW(pattern, &data);
                if (h == INVALID_HANDLE_VALUE) err = GetLastError();
            }
            if (h == INVALID_HANDLE_VALUE) {
                free(st.entries);
                free(st.arena);
                if (err == ERROR_FILE_NOT_FOUND) {
                    pattern[dirlen] = 0;
                    DWORD attrs = GetFileAttributesW(pattern);
                    return (uint8_t)(attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0);
                }
                return 0;
            }
        }
        do {
            spacelint_list_add(&st, (const uint8_t *)path.data, plen, sep,
                               data.cFileName, wcslen(data.cFileName),
                               data.dwFileAttributes,
                               ((int64_t)data.nFileSizeHigh << 32) | (int64_t)data.nFileSizeLow);
            if (!st.ok) break;
        } while (FindNextFileW(h, &data));
        DWORD end_err = GetLastError();
        FindClose(h);
        if (st.ok && end_err != ERROR_NO_MORE_FILES) st.ok = 0;
    }

    int ok = st.ok;
    if (ok) {
        spacelint_wsorted *sorted = NULL;
        size_t total = st.empty_count;
        if (st.count > 0) {
            sorted = (spacelint_wsorted *)malloc(st.count * sizeof *sorted);
            if (!sorted) {
                ok = 0;
            } else {
                for (size_t i = 0; i < st.count; i++) {
                    sorted[i].path = st.arena + st.entries[i].off;
                    sorted[i].len = st.entries[i].len;
                    sorted[i].kind = st.entries[i].kind;
                    total += 2 + (size_t)st.entries[i].len;
                }
                qsort(sorted, st.count, sizeof *sorted, spacelint_wsorted_cmp);
            }
        }
        if (ok && total > 0) {
            char *emit = (char *)malloc(total);
            if (!emit) {
                ok = 0;
            } else {
                size_t at = 0;
                for (size_t i = 0; i < st.empty_count; i++) emit[at++] = 2;
                for (size_t i = 0; i < st.count && sorted; i++) {
                    emit[at++] = (char)sorted[i].kind;
                    memcpy(emit + at, sorted[i].path, sorted[i].len);
                    at += sorted[i].len;
                    emit[at++] = 0;
                }
                gs_bld_append(out, emit, (int64_t)at);
                free(emit);
            }
        }
        free(sorted);
    }
    free(st.entries);
    free(st.arena);
    return (uint8_t)ok;
}

#else

GS_API uint8_t spacelint_set_scan_root(sl_u8 path) {
    (void)path;
    return 0;
}

GS_API uint8_t spacelint_clear_scan_root(void) {
    return 1;
}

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
