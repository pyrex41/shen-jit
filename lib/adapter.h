/* What the fs and process adapters share: an error as their replies give it to Shen, its text, and on
   Windows the conversions between UTF-8 and UTF-16. Include it after the system's headers. */
#ifndef SHEN_ADAPTER_H
#define SHEN_ADAPTER_H
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* domain: 1 a POSIX errno, 2 a Win32 error, 3 the adapter's own message, 4 a limit. */
typedef struct {
    int domain;
    int64_t code;
    const char *message;
} Error;

static inline Error native_error(int64_t code)
{
#ifdef _WIN32
    return (Error){2, code, NULL};
#else
    return (Error){1, code, NULL};
#endif
}

/* The error's text, in UTF-8, in Text of Size bytes; Windows' own, or one that names What. */
static inline void error_text(Error e, char *text, size_t size, const char *what)
{
    text[0] = 0;
    if (e.message)
        snprintf(text, size, "%s", e.message);
    else if (e.domain == 1)
        snprintf(text, size, "%s", strerror((int)e.code));
#ifdef _WIN32
    else if (e.domain == 2) {
        wchar_t wide[512];
        DWORD n = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM | FORMAT_MESSAGE_IGNORE_INSERTS, NULL,
                                 (DWORD)e.code, 0, wide, 512, NULL);
        int bytes = n ? WideCharToMultiByte(CP_UTF8, 0, wide, (int)n, text, (int)size - 1, NULL, NULL) : 0;
        if (bytes)
            text[bytes] = 0;
        else
            snprintf(text, size, "Windows %s error %lld", what, (long long)e.code);
    }
#else
    (void)what;
#endif
}

#ifdef _WIN32
/* A new UTF-16 copy of UTF-8 text, or NULL with the error. */
static inline wchar_t *wide_text(const char *text, Error *e)
{
    int n = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    wchar_t *out = n ? malloc((size_t)n * sizeof *out) : NULL;
    if (!n)
        *e = native_error(GetLastError());
    else if (!out)
        *e = (Error){3, 0, "cannot allocate UTF-16 text"};
    else if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, out, n)) {
        *e = native_error(GetLastError());
        free(out);
        out = NULL;
    }
    return out;
}

/* A new UTF-8 copy of UTF-16 text, or NULL with the error. */
static inline char *utf8_text(const wchar_t *text, Error *e)
{
    int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1, NULL, 0, NULL, NULL);
    char *out = n ? malloc((size_t)n) : NULL;
    if (!n)
        *e = native_error(GetLastError());
    else if (!out)
        *e = (Error){3, 0, "cannot allocate UTF-8 text"};
    else if (!WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text, -1, out, n, NULL, NULL)) {
        *e = native_error(GetLastError());
        free(out);
        out = NULL;
    }
    return out;
}
#endif
#endif
