/*
 * CallFromCalc: the LibreOffice Calc add-in that forwards worksheet function calls to Julia.
 *
 * Written in plain C against the binary-UNO ABI ("uno" environment), so it does not depend on
 * any C++ ABI and can be built with Zig/MinGW/BinaryBuilder for every platform (Phase 0,
 * experiment 003). No LibreOffice import libraries are linked: the few sal3/cppu3 functions
 * used are resolved at run time from the modules LibreOffice has already loaded.
 *
 * Every method of the add-in's interface (JLEVAL, JLCALL, JL, JLERROR and the generated
 * named functions) is forwarded generically: an HTTP/1.1 POST /invoke to Julia's
 * CallFromCalc.serve() with the method name and arguments, over a kept-alive loopback TCP
 * connection. The add-in knows nothing about what the functions do. Values use the binary
 * encoding specified in src/codec.jl; src/server.jl describes the port file and tokens.
 *
 * Provenance: the port file, the session and server tokens, the request hardening and the
 * kept-alive HTTP client follow CallFromExcel.jl's design
 * (https://github.com/PGS62/CallFromExcel.jl, MIT, (c) Philip Swannell): JuliaPort.cs and
 * JuliaHttpClient.cs of its Excel add-in. Those are C#, so they were rewritten here, not copied.
 *
 * Environment variables:
 *   CALLFROMCALC_COMMS_DIR           folder holding Port.txt (default: the settings' comms_dir,
 *                                   else <temp>/@CallFromCalc; ~/.cache/CallFromCalc on Linux)
 *   CALLFROMCALC_LAUNCH_TIMEOUT_MS   how long to wait for Julia that the add-in starts (120000)
 *   CALLFROMCALC_ASYNC_THREADS       worker threads for async functions (default 4)
 *   CALLFROMCALC_ASYNC_TIMEOUT_MS    how long a worker waits for Julia (default 3600000)
 *   CALLFROMCALC_TIMEOUT_MS          how long to wait for Julia's answer (default 60000)
 *   CALLFROMCALC_CONNECT_TIMEOUT_MS  how long to wait for a connection (default 500)
 *   CALLFROMCALC_LOG                 log file for connection events and errors (default: none)
 * For developers:
 *   CALLFROMCALC_TIMING              1: also log how long each call took to encode, answer and decode
 *   CALLFROMCALC_ANY_ARRAYS          if set, return arrays of numbers as [][]any, not [][]double
 *   CALLFROMCALC_NO_FORMATS          if set, give Calc no number formats, as before LibreOffice 27.2
 */
#if !defined(_WIN32) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE   /* dladdr */
#endif
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
typedef SOCKET sock_t;
#define BAD_SOCK INVALID_SOCKET
#define close_sock closesocket
#else
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <spawn.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
typedef int sock_t;
#define BAD_SOCK (-1)
#define close_sock close
extern char **environ;
#endif

/* The SDK's typelib/typedescription.h is no longer valid C (it has a C++-style
   "inline bool f(_typelib_TypeClass)"); these two lines make it compile as C. */
#include <stdbool.h>
#include <sal/types.h>
#include <typelib/typeclass.h>
typedef enum _typelib_TypeClass _typelib_TypeClass;
#include <rtl/ustring.h>
#include <typelib/typedescription.h>
#include <uno/any2.h>
#include <uno/dispatcher.h>
#include <uno/environment.h>
#include <uno/sequence2.h>

#ifdef _WIN32
#define CFO_EXPORT __declspec(dllexport)
#else
#define CFO_EXPORT __attribute__((visibility("default")))
#endif

/* Stored in every .ods that uses the functions, so never change them; must match src/extension.jl. */
#define IMPL_NAME "org.callfromcalc.CallFromCalc"
#define ADDIN_SERVICE "com.sun.star.sheet.AddIn"
#define MY_IFACE "org.callfromcalc.XCallFromCalc"

/* ------------------------------------------------- run-time function table */
#define FN(name) static __typeof__(&name) p_##name
FN(rtl_uString_new);
FN(rtl_uString_newFromAscii);
FN(rtl_uString_newFromStr_WithLength);
FN(rtl_uString_release);
FN(typelib_typedescriptionreference_newByAsciiName);
FN(typelib_typedescription_getByName);
FN(typelib_typedescription_release);
FN(uno_any_construct);
FN(uno_type_any_construct);
FN(uno_type_sequence_construct);
FN(uno_any_destruct);
FN(uno_type_destructData);
FN(typelib_typedescriptionreference_getDescription);

static typelib_TypeDescriptionReference *t_string, *t_double, *t_type_seq, *t_string_seq, *t_byte_seq;
static typelib_TypeDescriptionReference *t_any_seq, *t_any_seq_seq, *t_dbl_seq, *t_dbl_seq_seq;
static typelib_TypeDescription *td_getPropertyValue;   /* XPropertySet::getPropertyValue */
static typelib_TypeDescription *td_queryInterface;     /* XInterface::queryInterface */
static typelib_TypeDescription *td_modified;           /* XResultListener::modified */
static typelib_TypeDescription *td_calculateAll;       /* XCalculatable::calculateAll */
static typelib_TypeDescriptionReference *t_volres, *t_calculatable;
/* com.sun.star.sheet.FormattedResult, a result with number formats: NULL before LibreOffice 27.2. */
static typelib_CompoundTypeDescription *td_formatted;
static typelib_TypeDescriptionReference *t_formatted, *t_short_seq, *t_short_seq_seq, *t_string_seq_seq;
static typelib_TypeDescriptionReference *t_types[5];
static int g_resolved;

static void *lookup(const char *lib, const char *name)
{
#ifdef _WIN32
    HMODULE m = GetModuleHandleA(lib);
    return m ? (void *)GetProcAddress(m, name) : NULL;
#else
    /* The URE libraries are normally in the global namespace (soffice links them); if not,
       find the already-loaded copy by name without loading anything. */
    void *f = dlsym(RTLD_DEFAULT, name);
    if (!f && lib)
    {
        void *h = dlopen(lib, RTLD_LAZY | RTLD_NOLOAD);
        if (h)
        {
            f = dlsym(h, name);
            dlclose(h);
        }
    }
    return f;
#endif
}

#define LOAD(lib, name) \
    if (!(p_##name = (__typeof__(p_##name))lookup(lib, #name))) return 0

/* The type description of method `member` of interface `iface` (inherited ones included). */
static typelib_TypeDescription *member_td(const char *iface, const char *member)
{
    rtl_uString *nm = NULL;
    typelib_TypeDescription *td = NULL, *found = NULL;
    p_rtl_uString_newFromAscii(&nm, iface);
    p_typelib_typedescription_getByName(&td, nm);
    p_rtl_uString_release(nm);
    if (!td)
        return NULL;
    typelib_InterfaceTypeDescription *itd = (typelib_InterfaceTypeDescription *)td;
    size_t k = strlen(member);
    for (sal_Int32 i = 0; i < itd->nAllMembers && !found; ++i)
    {
        const rtl_uString *full = itd->ppAllMembers[i]->pTypeName;   /* "iface::member" */
        if ((size_t)full->length < k + 2 || full->buffer[full->length - k - 1] != ':')
            continue;
        int same = 1;
        for (size_t j = 0; j < k && same; ++j)
            same = full->buffer[full->length - k + j] == (sal_Unicode)member[j];
        if (same)
            p_typelib_typedescriptionreference_getDescription(&found, itd->ppAllMembers[i]);
    }
    p_typelib_typedescription_release(td);
    return found;
}

static int ustr_eq(const rtl_uString *s, const char *a);

/* Looks for FormattedResult, whose members are Value, NumberFormatTypes and NumberFormatCodes.
   Without it, or if it isn't as expected, results simply have no formats. */
static void resolve_formats(void)
{
    static const char *const name = "com.sun.star.sheet.FormattedResult";
    const char *off = getenv("CALLFROMCALC_NO_FORMATS");
    if (off && *off)
        return;
    rtl_uString *nm = NULL;
    typelib_TypeDescription *td = NULL;
    p_rtl_uString_newFromAscii(&nm, name);
    p_typelib_typedescription_getByName(&td, nm);
    p_rtl_uString_release(nm);
    if (!td)
        return;
    typelib_CompoundTypeDescription *c = (typelib_CompoundTypeDescription *)td;
    if (td->eTypeClass != typelib_TypeClass_STRUCT || c->nMembers != 3 || !c->pMemberOffsets
        || c->ppTypeRefs[0]->eTypeClass != typelib_TypeClass_ANY
        || !ustr_eq(c->ppTypeRefs[1]->pTypeName, "[][]short")
        || !ustr_eq(c->ppTypeRefs[2]->pTypeName, "[][]string"))
    {
        p_typelib_typedescription_release(td);
        return;
    }
    p_typelib_typedescriptionreference_newByAsciiName(&t_short_seq, typelib_TypeClass_SEQUENCE, "[]short");
    p_typelib_typedescriptionreference_newByAsciiName(&t_short_seq_seq, typelib_TypeClass_SEQUENCE, "[][]short");
    p_typelib_typedescriptionreference_newByAsciiName(&t_string_seq_seq, typelib_TypeClass_SEQUENCE, "[][]string");
    p_typelib_typedescriptionreference_newByAsciiName(&t_formatted, typelib_TypeClass_STRUCT, name);
    td_formatted = c;   /* kept for as long as the library is loaded, like the others */
}

static int resolve(void)
{
    if (g_resolved)
        return 1;
#ifdef _WIN32
    const char *sal = "sal3.dll", *cppu = "cppu3.dll";
#elif defined(__APPLE__)
    const char *sal = "libuno_sal.dylib.3", *cppu = "libuno_cppu.dylib.3";
#else
    const char *sal = "libuno_sal.so.3", *cppu = "libuno_cppu.so.3";
#endif
    LOAD(sal, rtl_uString_new);
    LOAD(sal, rtl_uString_newFromAscii);
    LOAD(sal, rtl_uString_newFromStr_WithLength);
    LOAD(sal, rtl_uString_release);
    LOAD(cppu, typelib_typedescriptionreference_newByAsciiName);
    LOAD(cppu, typelib_typedescription_getByName);
    LOAD(cppu, typelib_typedescription_release);
    LOAD(cppu, uno_any_construct);
    LOAD(cppu, uno_type_any_construct);
    LOAD(cppu, uno_type_sequence_construct);
    LOAD(cppu, uno_any_destruct);
    LOAD(cppu, uno_type_destructData);
    LOAD(cppu, typelib_typedescriptionreference_getDescription);

    p_typelib_typedescriptionreference_newByAsciiName(&t_string, typelib_TypeClass_STRING, "string");
    p_typelib_typedescriptionreference_newByAsciiName(&t_double, typelib_TypeClass_DOUBLE, "double");
    p_typelib_typedescriptionreference_newByAsciiName(&t_type_seq, typelib_TypeClass_SEQUENCE, "[]type");
    p_typelib_typedescriptionreference_newByAsciiName(&t_string_seq, typelib_TypeClass_SEQUENCE, "[]string");
    p_typelib_typedescriptionreference_newByAsciiName(&t_byte_seq, typelib_TypeClass_SEQUENCE, "[]byte");
    p_typelib_typedescriptionreference_newByAsciiName(&t_any_seq, typelib_TypeClass_SEQUENCE, "[]any");
    p_typelib_typedescriptionreference_newByAsciiName(&t_any_seq_seq, typelib_TypeClass_SEQUENCE, "[][]any");
    p_typelib_typedescriptionreference_newByAsciiName(&t_dbl_seq, typelib_TypeClass_SEQUENCE, "[]double");
    p_typelib_typedescriptionreference_newByAsciiName(&t_dbl_seq_seq, typelib_TypeClass_SEQUENCE, "[][]double");
    td_getPropertyValue = member_td("com.sun.star.beans.XPropertySet", "getPropertyValue");
    td_queryInterface = member_td("com.sun.star.uno.XInterface", "queryInterface");
    td_modified = member_td("com.sun.star.sheet.XResultListener", "modified");
    td_calculateAll = member_td("com.sun.star.sheet.XCalculatable", "calculateAll");
    p_typelib_typedescriptionreference_newByAsciiName(&t_volres, typelib_TypeClass_INTERFACE, "com.sun.star.sheet.XVolatileResult");
    p_typelib_typedescriptionreference_newByAsciiName(&t_calculatable, typelib_TypeClass_INTERFACE, "com.sun.star.sheet.XCalculatable");
    static const char *const typeNames[5] = {
        MY_IFACE, "com.sun.star.sheet.XAddIn", "com.sun.star.lang.XServiceName",
        "com.sun.star.lang.XServiceInfo", "com.sun.star.lang.XTypeProvider" };
    for (int i = 0; i < 5; ++i)
        p_typelib_typedescriptionreference_newByAsciiName(&t_types[i], typelib_TypeClass_INTERFACE, typeNames[i]);
    resolve_formats();
#ifdef _WIN32
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0)
        return 0;
#endif
    g_resolved = 1;
    return 1;
}

/* ------------------------------------------------------------------ logging */
static void logf_(const char *fmt, ...)
{
    const char *path = getenv("CALLFROMCALC_LOG");
    if (!path || !*path)
        return;
    FILE *f = fopen(path, "ab");
    if (!f)
        return;
    time_t now = time(NULL);
    char ts[32];
    strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", localtime(&now));
#ifdef _WIN32
    fprintf(f, "%s [tid=%lu] ", ts, (unsigned long)GetCurrentThreadId());
#else
    fprintf(f, "%s ", ts);
#endif
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static long env_long(const char *name, long dflt)
{
    const char *v = getenv(name);
    if (!v || !*v)
        return dflt;
    char *end;
    long r = strtol(v, &end, 10);
    return (*end || r <= 0) ? dflt : r;
}

/* Microseconds, for CALLFROMCALC_TIMING. */
static double now_us(void)
{
#ifdef _WIN32
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1e6 / (double)f.QuadPart;
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1e6 + ts.tv_nsec / 1e3;
#endif
}
static int timing_on(void) { const char *v = getenv("CALLFROMCALC_TIMING"); return v && *v == '1'; }

static unsigned long long now_ms(void)
{
#ifdef _WIN32
    return GetTickCount64();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (unsigned long long)ts.tv_sec * 1000u + (unsigned long long)ts.tv_nsec / 1000000u;
#endif
}

/* ------------------------------------------------------------------ buffers
   If memory runs out (a call can pass millions of cells), a buffer sets `failed` and ignores
   what is added from then on, rather than crash LibreOffice. Whoever sends or shows a buffer
   that may be large checks `failed`. */
typedef struct { sal_Unicode *p; sal_Int32 len, cap; int failed; } WBuf;   /* UTF-16 */
typedef struct { char *p; size_t len, cap; int failed; } BBuf;              /* bytes / UTF-8 */

/* Make room for `extra` more. Returns 0 if there is no memory. */
static int wb_reserve(WBuf *b, sal_Int32 extra)
{
    if (b->failed)
        return 0;
    if (extra <= b->cap - b->len)
        return 1;
    sal_Int64 need = (sal_Int64)b->len + extra, cap = b->cap ? (sal_Int64)b->cap * 2 : 128;
    while (cap < need)
        cap *= 2;
    if (cap > 0x7FFFFFFF)
        cap = 0x7FFFFFFF;
    sal_Unicode *p = need > cap ? NULL : (sal_Unicode *)realloc(b->p, (size_t)cap * sizeof(sal_Unicode));
    if (!p)
    {
        b->failed = 1;
        return 0;
    }
    b->p = p;
    b->cap = (sal_Int32)cap;
    return 1;
}
static void wb_put(WBuf *b, sal_Unicode c)
{
    if (wb_reserve(b, 1))
        b->p[b->len++] = c;
}
static void wb_ascii(WBuf *b, const char *s)
{
    for (; *s; ++s)
        wb_put(b, (sal_Unicode)(unsigned char)*s);
}

static int bb_reserve(BBuf *b, size_t extra)
{
    if (b->failed)
        return 0;
    if (extra <= b->cap - b->len)
        return 1;
    size_t cap = b->cap ? b->cap * 2 : 256;
    while (cap < b->len + extra)
        cap *= 2;
    char *p = (char *)realloc(b->p, cap);
    if (!p)
    {
        b->failed = 1;
        return 0;
    }
    b->p = p;
    b->cap = cap;
    return 1;
}
static void bb_put(BBuf *b, const char *s, size_t n)
{
    if (!bb_reserve(b, n))
        return;
    memcpy(b->p + b->len, s, n);
    b->len += n;
}
static void bb_str(BBuf *b, const char *s) { bb_put(b, s, strlen(s)); }

/* UTF-16 -> UTF-8, lone surrogates become U+FFFD. */
static void bb_utf16(BBuf *b, const sal_Unicode *s, sal_Int32 n)
{
    if (!bb_reserve(b, (size_t)n * 3))   /* enough: a surrogate pair, 2 units, becomes 4 bytes */
        return;
    for (sal_Int32 i = 0; i < n; ++i)
    {
        unsigned long c = s[i];
        if (c >= 0xD800 && c <= 0xDFFF)
        {
            if (c < 0xDC00 && i + 1 < n && s[i + 1] >= 0xDC00 && s[i + 1] <= 0xDFFF)
            {
                c = 0x10000 + ((c - 0xD800) << 10) + (s[i + 1] - 0xDC00);
                ++i;
            }
            else
                c = 0xFFFD;
        }
        char *o = b->p + b->len;
        if (c < 0x80) { o[0] = (char)c; b->len += 1; }
        else if (c < 0x800) { o[0] = (char)(0xC0 | (c >> 6)); o[1] = (char)(0x80 | (c & 0x3F)); b->len += 2; }
        else if (c < 0x10000)
        {
            o[0] = (char)(0xE0 | (c >> 12)); o[1] = (char)(0x80 | ((c >> 6) & 0x3F));
            o[2] = (char)(0x80 | (c & 0x3F)); b->len += 3;
        }
        else
        {
            o[0] = (char)(0xF0 | (c >> 18)); o[1] = (char)(0x80 | ((c >> 12) & 0x3F));
            o[2] = (char)(0x80 | ((c >> 6) & 0x3F)); o[3] = (char)(0x80 | (c & 0x3F)); b->len += 4;
        }
    }
}

/* UTF-8 -> UTF-16, invalid sequences become U+FFFD. */
static void wb_utf8(WBuf *b, const char *s, size_t n)
{
    const unsigned char *u = (const unsigned char *)s;
    size_t i = 0;
    wb_reserve(b, (sal_Int32)n);
    while (i < n)
    {
        unsigned long c = u[i];
        int extra = c < 0x80 ? 0 : (c & 0xE0) == 0xC0 ? 1 : (c & 0xF0) == 0xE0 ? 2 : (c & 0xF8) == 0xF0 ? 3 : -1;
        unsigned long min = extra == 1 ? 0x80 : extra == 2 ? 0x800 : 0x10000;
        if (extra < 0 || i + (size_t)extra >= n + (extra ? 0 : 1))
        {
            wb_put(b, 0xFFFD);
            ++i;
            continue;
        }
        if (extra > 0)
        {
            c &= (0x3F >> extra);
            int ok = 1;
            for (int k = 1; k <= extra; ++k)
            {
                if ((u[i + k] & 0xC0) != 0x80) { ok = 0; break; }
                c = (c << 6) | (u[i + k] & 0x3F);
            }
            if (!ok || c < min || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF))
            {
                wb_put(b, 0xFFFD);
                ++i;
                continue;
            }
        }
        i += (size_t)extra + 1;
        if (c >= 0x10000)
        {
            c -= 0x10000;
            wb_put(b, (sal_Unicode)(0xD800 + (c >> 10)));
            wb_put(b, (sal_Unicode)(0xDC00 + (c & 0x3FF)));
        }
        else
            wb_put(b, (sal_Unicode)c);
    }
}

static int ustr_eq(const rtl_uString *s, const char *a)
{
    size_t n = strlen(a);
    if ((size_t)s->length != n)
        return 0;
    for (size_t i = 0; i < n; ++i)
        if (s->buffer[i] != (sal_Unicode)(unsigned char)a[i])
            return 0;
    return 1;
}
static const char *ascii(const rtl_uString *s, char *out, size_t n)
{
    size_t i = 0;
    for (; i + 1 < n && i < (size_t)s->length; ++i)
        out[i] = s->buffer[i] < 128 ? (char)s->buffer[i] : '?';
    out[i] = 0;
    return out;
}

/* ------------------------------------------------- constructing return values */
static void ret_ascii(void *pReturn, const char *s)
{
    rtl_uString **r = (rtl_uString **)pReturn;
    *r = NULL;
    p_rtl_uString_newFromAscii(r, s);
}
static void ret_wbuf(void *pReturn, WBuf *b)
{
    static const sal_Unicode empty = 0;
    rtl_uString **r = (rtl_uString **)pReturn;
    *r = NULL;
    p_rtl_uString_newFromStr_WithLength(r, b->p ? b->p : &empty, b->len);
    free(b->p);
    b->p = NULL;
    b->len = b->cap = 0;
}
static void any_wbuf(uno_Any *a, WBuf *b)
{
    rtl_uString *s = NULL;
    ret_wbuf(&s, b);
    p_uno_type_any_construct(a, &s, t_string, NULL);
    p_rtl_uString_release(s);
}
static void any_text(uno_Any *a, const char *utf8, size_t n)
{
    WBuf b = { 0 };
    wb_utf8(&b, utf8, n);
    any_wbuf(a, &b);
}
static void any_double(uno_Any *a, double d) { p_uno_type_any_construct(a, &d, t_double, NULL); }
static void any_void(uno_Any *a) { p_uno_any_construct(a, NULL, NULL, NULL); }
/* "#JULIA: " + message: what a cell shows when Julia can't answer. */
static void any_error(uno_Any *a, const char *msg, size_t n)
{
    WBuf b = { 0 };
    wb_ascii(&b, "#JULIA: ");
    wb_utf8(&b, msg, n);
    any_wbuf(a, &b);
}
static void any_errorz(uno_Any *a, const char *msg) { any_error(a, msg, strlen(msg)); }

static void ret_string_seq(void *pReturn, const char *a, const char *b)
{
    rtl_uString *elems[2] = { NULL, NULL };
    p_rtl_uString_newFromAscii(&elems[0], a);
    p_rtl_uString_newFromAscii(&elems[1], b);
    p_uno_type_sequence_construct((uno_Sequence **)pReturn, t_string_seq, elems, 2, NULL);
    p_rtl_uString_release(elems[0]);
    p_rtl_uString_release(elems[1]);
}
static void ret_default(void *pReturn, typelib_TypeDescriptionReference *t)
{
    switch (t->eTypeClass)
    {
        case typelib_TypeClass_VOID: break;
        case typelib_TypeClass_DOUBLE: *(double *)pReturn = 0; break;
        case typelib_TypeClass_BOOLEAN: *(sal_Bool *)pReturn = 0; break;
        case typelib_TypeClass_LONG: *(sal_Int32 *)pReturn = 0; break;
        case typelib_TypeClass_STRING: ret_ascii(pReturn, ""); break;
        case typelib_TypeClass_ANY: any_void((uno_Any *)pReturn); break;
        case typelib_TypeClass_INTERFACE: *(uno_Interface **)pReturn = NULL; break;
        default: logf_("ret_default: unhandled return type class %d", (int)t->eTypeClass); break;
    }
}

/* ====================================================== connection to Julia */

/* Calls are serialised by LibreOffice's SolarMutex, but may arrive on different threads; this
   lock protects the connection state regardless. */
#ifdef _WIN32
static SRWLOCK g_lock = SRWLOCK_INIT;
#define LOCK() AcquireSRWLockExclusive(&g_lock)
#define UNLOCK() ReleaseSRWLockExclusive(&g_lock)
#else
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
#define LOCK() pthread_mutex_lock(&g_lock)
#define UNLOCK() pthread_mutex_unlock(&g_lock)
#endif

typedef struct
{
    sock_t sock;
    int port;
    char token[128];
    char server_token[128];
    /* After a failed connection, fail fast (without trying again) until this time, unless the
       port file changes: otherwise every cell would wait for the connect timeout. */
    unsigned long long fail_until;
    char failed_portfile[512];
    const char *timeout_env;   /* how long to wait for an answer: this variable, ... */
    long timeout_default;      /* ... else this many ms */
} Conn;

/* The connection for calls Calc makes (on its calculating thread), under g_lock. Each async
   worker thread has its own. */
static Conn g_conn = { BAD_SOCK, 0, "", "", 0, "", "CALLFROMCALC_TIMEOUT_MS", 60000 };

static void conn_close(Conn *c)
{
    if (c->sock != BAD_SOCK)
        close_sock(c->sock);
    c->sock = BAD_SOCK;
}

/* ======================================== settings, the comms folder and starting Julia
   The extension carries the add-in's settings next to the library, in callfromcalc.config
   (written by addin_config in src/extension.jl): one key=value per line,
     comms_dir=<folder of Julia's port file>
     launch=<program>\x1F<argument>\x1F...   (how to start Julia; empty: never) */

/* Opens the file `name` in the folder of this library (the installed extension). */
static FILE *open_beside(const char *name)
{
#ifdef _WIN32
    HMODULE h = NULL;
    wchar_t path[MAX_PATH + 64], wname[64];
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            (LPCWSTR)(void *)&open_beside, &h))
        return NULL;
    DWORD n = GetModuleFileNameW(h, path, MAX_PATH);
    if (n == 0 || n >= MAX_PATH)
        return NULL;
    wchar_t *slash = wcsrchr(path, L'\\');
    if (!slash || !MultiByteToWideChar(CP_UTF8, 0, name, -1, wname, 64))
        return NULL;
    wcscpy(slash + 1, wname);
    return _wfopen(path, L"rb");
#else
    Dl_info info;
    if (!dladdr((void *)&open_beside, &info) || !info.dli_fname)
        return NULL;
    char path[4096];
    snprintf(path, sizeof path, "%s", info.dli_fname);
    char *slash = strrchr(path, '/');
    if (!slash)
        return NULL;
    snprintf(slash + 1, sizeof path - (size_t)(slash + 1 - path), "%s", name);
    return fopen(path, "rb");
#endif
}

/* g_launch_lock: one launch at a time (held while waiting for Julia). g_cfg_lock: loading the
   settings, which launch_julia's waiting reads, so the two must differ. */
#ifdef _WIN32
static SRWLOCK g_launch_lock = SRWLOCK_INIT, g_cfg_lock = SRWLOCK_INIT;
#define LLOCK() AcquireSRWLockExclusive(&g_launch_lock)
#define LUNLOCK() ReleaseSRWLockExclusive(&g_launch_lock)
#define CLOCK() AcquireSRWLockExclusive(&g_cfg_lock)
#define CUNLOCK() ReleaseSRWLockExclusive(&g_cfg_lock)
#else
static pthread_mutex_t g_launch_lock = PTHREAD_MUTEX_INITIALIZER, g_cfg_lock = PTHREAD_MUTEX_INITIALIZER;
#define LLOCK() pthread_mutex_lock(&g_launch_lock)
#define LUNLOCK() pthread_mutex_unlock(&g_launch_lock)
#define CLOCK() pthread_mutex_lock(&g_cfg_lock)
#define CUNLOCK() pthread_mutex_unlock(&g_cfg_lock)
#endif

static char g_cfg_comms[2048];      /* UTF-8; empty: not set */
static char g_cfg_launch[8192];     /* fields separated by 0x1F; empty: never start Julia */
static char g_cfg_version[32];      /* the package version this extension was made by */
static int g_cfg_loaded;

static void load_config(void)
{
    if (__atomic_load_n(&g_cfg_loaded, __ATOMIC_ACQUIRE))
        return;
    CLOCK();
    if (!g_cfg_loaded)
    {
        FILE *f = open_beside("callfromcalc.config");
        if (f)
        {
            char line[8192];
            while (fgets(line, sizeof line, f))
            {
                size_t n = strlen(line);
                while (n && (line[n - 1] == '\n' || line[n - 1] == '\r'))
                    line[--n] = 0;
                if (strncmp(line, "comms_dir=", 10) == 0)
                    snprintf(g_cfg_comms, sizeof g_cfg_comms, "%s", line + 10);
                else if (strncmp(line, "launch=", 7) == 0)
                    snprintf(g_cfg_launch, sizeof g_cfg_launch, "%s", line + 7);
                else if (strncmp(line, "version=", 8) == 0)
                    snprintf(g_cfg_version, sizeof g_cfg_version, "%s", line + 8);
            }
            fclose(f);
        }
        __atomic_store_n(&g_cfg_loaded, 1, __ATOMIC_RELEASE);
    }
    CUNLOCK();
}

/* The folder of Julia's port file: CALLFROMCALC_COMMS_DIR, else the settings' comms_dir, else
   the default (as comms_folder in src/server.jl). */
#ifdef _WIN32
static int comms_dir(wchar_t *dir, DWORD n)
{
    DWORD k = GetEnvironmentVariableW(L"CALLFROMCALC_COMMS_DIR", dir, n);
    if (k > 0 && k < n)
        return 1;
    load_config();
    if (g_cfg_comms[0] && MultiByteToWideChar(CP_UTF8, 0, g_cfg_comms, -1, dir, (int)n) > 0)
        return 1;
    k = GetTempPathW(n, dir);   /* as Julia's tempdir() */
    if (k == 0 || k + wcslen(L"@CallFromCalc") >= n)
        return 0;
    wcscat(dir, L"@CallFromCalc");
    return 1;
}
#else
static int comms_dir(char *dir, size_t n)
{
    const char *e = getenv("CALLFROMCALC_COMMS_DIR");
    if (e && *e)
        return snprintf(dir, n, "%s", e) < (int)n;
    load_config();
    if (g_cfg_comms[0])
        return snprintf(dir, n, "%s", g_cfg_comms) < (int)n;
#ifdef __APPLE__
    const char *tmp = getenv("TMPDIR");   /* as Julia's tempdir() */
    if (!tmp || !*tmp)
        tmp = "/tmp";
    size_t l = strlen(tmp);
    return snprintf(dir, n, "%s%s@CallFromCalc", tmp, (l && tmp[l - 1] == '/') ? "" : "/") < (int)n;
#else
    const char *home = getenv("HOME");
    return home && *home && snprintf(dir, n, "%s/.cache/CallFromCalc", home) < (int)n;
#endif
}
#endif

/* Reads <comms dir>/Port.txt into buf (NUL-terminated). Returns 0 if absent. */
static int read_portfile(char *buf, size_t n)
{
    FILE *f = NULL;
#ifdef _WIN32
    wchar_t dir[MAX_PATH + 64], path[MAX_PATH + 96];
    if (!comms_dir(dir, MAX_PATH))
        return 0;
    _snwprintf(path, MAX_PATH + 96, L"%ls\\Port.txt", dir);
    f = _wfopen(path, L"rb");
#else
    char dir[4096], path[4200];
    if (!comms_dir(dir, sizeof dir))
        return 0;
    snprintf(path, sizeof path, "%s/Port.txt", dir);
    f = fopen(path, "rb");
#endif
    if (!f)
        return 0;
    size_t got = fread(buf, 1, n - 1, f);
    fclose(f);
    buf[got] = 0;
    return got > 0;
}

/* Deletes the port file if it still says `text` (a server that no longer answers). */
static void remove_stale_portfile(const char *text)
{
    char now[1024];
    if (!read_portfile(now, sizeof now) || strcmp(now, text) != 0)
        return;
#ifdef _WIN32
    wchar_t dir[MAX_PATH + 64], path[MAX_PATH + 96];
    if (comms_dir(dir, MAX_PATH))
    {
        _snwprintf(path, MAX_PATH + 96, L"%ls\\Port.txt", dir);
        DeleteFileW(path);
    }
#else
    char dir[4096], path[4200];
    if (comms_dir(dir, sizeof dir))
    {
        snprintf(path, sizeof path, "%s/Port.txt", dir);
        unlink(path);
    }
#endif
}

#ifdef _WIN32
static HANDLE g_child;
static int child_running(void) { return g_child && WaitForSingleObject(g_child, 0) == WAIT_TIMEOUT; }

static void mkdirs_w(wchar_t *dir)
{
    for (wchar_t *p = dir + 3; *p; ++p)
        if (*p == L'\\' || *p == L'/')
        {
            wchar_t c = *p;
            *p = 0;
            CreateDirectoryW(dir, NULL);
            *p = c;
        }
    CreateDirectoryW(dir, NULL);
}

/* Appends argument `a` (UTF-8) to a Windows command line, quoted as CommandLineToArgvW reads it. */
static void wb_arg(WBuf *b, const char *a)
{
    WBuf w = { 0 };
    wb_utf8(&w, a, strlen(a));
    if (b->len)
        wb_put(b, L' ');
    wb_put(b, L'"');
    sal_Int32 slashes = 0;
    for (sal_Int32 i = 0; i < w.len; ++i)
    {
        if (w.p[i] == L'\\') { ++slashes; continue; }
        if (w.p[i] == L'"')
            slashes = 2 * slashes + 1;
        for (; slashes > 0; --slashes)
            wb_put(b, L'\\');
        wb_put(b, w.p[i]);
    }
    for (slashes *= 2; slashes > 0; --slashes)
        wb_put(b, L'\\');
    wb_put(b, L'"');
    free(w.p);
}

static int spawn_julia(void)
{
    wchar_t dir[MAX_PATH + 64], logpath[MAX_PATH + 96];
    if (!comms_dir(dir, MAX_PATH))
        return 0;
    mkdirs_w(dir);
    _snwprintf(logpath, MAX_PATH + 96, L"%ls\\julia.log", dir);
    SECURITY_ATTRIBUTES sa = { sizeof sa, NULL, TRUE };
    HANDLE log = CreateFileW(logpath, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                             &sa, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    HANDLE nul = CreateFileW(L"NUL", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa, OPEN_EXISTING, 0, NULL);
    /* the command line */
    WBuf cmd = { 0 };
    char launch[sizeof g_cfg_launch];
    snprintf(launch, sizeof launch, "%s", g_cfg_launch);
    for (char *a = launch, *sep; a; a = sep ? sep + 1 : NULL)
    {
        sep = strchr(a, '\x1f');
        if (sep)
            *sep = 0;
        wb_arg(&cmd, a);
    }
    wb_put(&cmd, 0);
    /* the environment: ours, with CALLFROMCALC_HOST_PID and CALLFROMCALC_COMMS_DIR */
    WBuf env = { 0 };
    wchar_t *mine = GetEnvironmentStringsW();
    for (wchar_t *e = mine; e && *e; e += wcslen(e) + 1)
        if (_wcsnicmp(e, L"CALLFROMCALC_HOST_PID=", wcslen(L"CALLFROMCALC_HOST_PID=")) != 0 && _wcsnicmp(e, L"CALLFROMCALC_COMMS_DIR=", wcslen(L"CALLFROMCALC_COMMS_DIR=")) != 0)
            for (wchar_t *c = e; ; ++c) { wb_put(&env, *c); if (!*c) break; }
    if (mine)
        FreeEnvironmentStringsW(mine);
    wchar_t extra[MAX_PATH + 128];
    int k = _snwprintf(extra, MAX_PATH + 128, L"CALLFROMCALC_HOST_PID=%lu", (unsigned long)GetCurrentProcessId());
    for (int i = 0; i <= k; ++i) wb_put(&env, extra[i]);
    k = _snwprintf(extra, MAX_PATH + 128, L"CALLFROMCALC_COMMS_DIR=%ls", dir);
    for (int i = 0; i <= k; ++i) wb_put(&env, extra[i]);
    wb_put(&env, 0);
    /* inherit only the log and NUL handles, not LibreOffice's sockets and files */
    STARTUPINFOEXW si;
    memset(&si, 0, sizeof si);
    si.StartupInfo.cb = sizeof si;
    si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    si.StartupInfo.hStdInput = nul;
    si.StartupInfo.hStdOutput = log;
    si.StartupInfo.hStdError = log;
    HANDLE inherit[2] = { log, nul };
    SIZE_T asize = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &asize);
    si.lpAttributeList = (LPPROC_THREAD_ATTRIBUTE_LIST)malloc(asize);
    int ok = si.lpAttributeList && InitializeProcThreadAttributeList(si.lpAttributeList, 1, 0, &asize)
             && UpdateProcThreadAttribute(si.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, inherit,
                                          sizeof inherit, NULL, NULL);
    PROCESS_INFORMATION pi;
    ok = ok && log != INVALID_HANDLE_VALUE && nul != INVALID_HANDLE_VALUE
         && CreateProcessW(NULL, cmd.p, NULL, NULL, TRUE,
                           CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT | CREATE_NEW_PROCESS_GROUP,
                           env.p, NULL, &si.StartupInfo, &pi);
    if (ok)
    {
        if (g_child)
            CloseHandle(g_child);
        g_child = pi.hProcess;
        CloseHandle(pi.hThread);
    }
    else
        logf_("could not start Julia (error %lu)", (unsigned long)GetLastError());
    if (si.lpAttributeList)
    {
        DeleteProcThreadAttributeList(si.lpAttributeList);
        free(si.lpAttributeList);
    }
    if (log != INVALID_HANDLE_VALUE) CloseHandle(log);
    if (nul != INVALID_HANDLE_VALUE) CloseHandle(nul);
    free(cmd.p);
    free(env.p);
    return ok;
}
#else
static pid_t g_child;
static int child_running(void) { return g_child > 0 && waitpid(g_child, NULL, WNOHANG) == 0; }

static void mkdirs(char *dir)
{
    for (char *p = dir + 1; *p; ++p)
        if (*p == '/')
        {
            *p = 0;
            mkdir(dir, 0700);
            *p = '/';
        }
    mkdir(dir, 0700);
}

static int spawn_julia(void)
{
    char dir[4096], logpath[4200];
    if (!comms_dir(dir, sizeof dir))
        return 0;
    mkdirs(dir);
    snprintf(logpath, sizeof logpath, "%s/julia.log", dir);
    char launch[sizeof g_cfg_launch];
    snprintf(launch, sizeof launch, "%s", g_cfg_launch);
    char *argv[64];
    int argc = 0;
    for (char *a = launch, *sep; a && argc < 63; a = sep ? sep + 1 : NULL)
    {
        sep = strchr(a, '\x1f');
        if (sep)
            *sep = 0;
        argv[argc++] = a;
    }
    argv[argc] = NULL;
    size_t ne = 0;
    while (environ[ne])
        ++ne;
    char **envp = (char **)calloc(ne + 3, sizeof *envp);
    if (!envp)
        return 0;
    char pidvar[64], dirvar[4200];
    size_t k = 0;
    for (size_t i = 0; i < ne; ++i)
        if (strncmp(environ[i], "CALLFROMCALC_HOST_PID=", strlen("CALLFROMCALC_HOST_PID=")) != 0 && strncmp(environ[i], "CALLFROMCALC_COMMS_DIR=", strlen("CALLFROMCALC_COMMS_DIR=")) != 0)
            envp[k++] = environ[i];
    snprintf(pidvar, sizeof pidvar, "CALLFROMCALC_HOST_PID=%ld", (long)getpid());
    snprintf(dirvar, sizeof dirvar, "CALLFROMCALC_COMMS_DIR=%s", dir);
    envp[k++] = pidvar;
    envp[k++] = dirvar;
    envp[k] = NULL;
    posix_spawn_file_actions_t fa;
    posix_spawnattr_t attr;
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&fa, 1, logpath, O_WRONLY | O_CREAT | O_APPEND, 0600);
    posix_spawn_file_actions_adddup2(&fa, 1, 2);
    posix_spawnattr_init(&attr);
    short flags = 0;
#ifdef POSIX_SPAWN_SETSID
    flags |= POSIX_SPAWN_SETSID;           /* not in LibreOffice's session */
#endif
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;  /* macOS: inherit only the descriptors set up above */
#endif
    posix_spawnattr_setflags(&attr, flags);
    pid_t pid;
    int rc = argc ? posix_spawn(&pid, argv[0], &fa, &attr, argv, envp) : -1;
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&attr);
    free(envp);
    if (rc != 0)
    {
        logf_("could not start Julia (%d)", rc);
        return 0;
    }
    g_child = pid;
    return 1;
}
#endif

/* When no Julia server answers: start Julia with the settings' launch command (once at a time;
   not again for 30 s after a failure) and wait for its port file. Returns 1 when a new port
   file is there, 0 if the settings say never to start Julia, -1 with *msg on failure.
   `stale`: the port file text of the server that did not answer, or NULL. */
static unsigned long long g_launch_fail_until;

static int launch_julia(const char *stale, const char **msg)
{
    load_config();
    if (!g_cfg_launch[0])
        return 0;
    int result = -1;
    char pf[1024];
    LLOCK();
    if (read_portfile(pf, sizeof pf) && (!stale || strcmp(pf, stale) != 0))
        result = 1;                          /* another thread has started it meanwhile */
    else if (now_ms() < g_launch_fail_until)
        *msg = "not connected (starting Julia failed; see julia.log in the CallFromCalc comms folder)";
    else
    {
        if (stale)
            remove_stale_portfile(stale);
        if (child_running() || (logf_("starting Julia"), spawn_julia()))
        {
            long timeout = env_long("CALLFROMCALC_LAUNCH_TIMEOUT_MS", 120000);
            unsigned long long until = now_ms() + (unsigned long long)timeout;
            *msg = "not connected (Julia did not start in time; see julia.log in the CallFromCalc comms folder)";
            while (now_ms() < until)
            {
                if (read_portfile(pf, sizeof pf) && (!stale || strcmp(pf, stale) != 0))
                {
                    result = 1;
                    break;
                }
                if (!child_running())
                {
                    *msg = "not connected (Julia exited while starting; see julia.log in the CallFromCalc comms folder)";
                    break;
                }
#ifdef _WIN32
                Sleep(100);
#else
                usleep(100000);
#endif
            }
        }
        else
            *msg = "not connected (could not start Julia; see the CallFromCalc log)";
        if (result != 1)
            g_launch_fail_until = now_ms() + 30000;
        logf_(result == 1 ? "Julia started" : "starting Julia failed");
    }
    LUNLOCK();
    return result;
}

/* Line i (0-based) of s, without \r, copied into out. */
static int portfile_line(const char *s, int i, char *out, size_t n)
{
    for (; i > 0 && *s; ++s)
        if (*s == '\n')
            --i;
    if (i > 0 || !*s)
        return 0;
    size_t k = 0;
    while (s[k] && s[k] != '\n' && s[k] != '\r' && k + 1 < n)
    {
        out[k] = s[k];
        ++k;
    }
    out[k] = 0;
    return k > 0;
}

static void set_timeout(sock_t s, long ms)
{
#ifdef _WIN32
    DWORD t = (DWORD)ms;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&t, sizeof t);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *)&t, sizeof t);
#else
    struct timeval tv = { ms / 1000, (ms % 1000) * 1000 };
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
#endif
}

/* Non-blocking connect with a timeout: on Windows, connecting to a closed loopback port can
   otherwise take about two seconds to fail. */
static sock_t connect_loopback(int port, long timeout_ms)
{
    sock_t s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == BAD_SOCK)
        return BAD_SOCK;
    struct sockaddr_in a;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons((unsigned short)port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    int ok = 0;
#ifdef _WIN32
    u_long nb = 1;
    ioctlsocket(s, FIONBIO, &nb);
    if (connect(s, (struct sockaddr *)&a, sizeof a) == 0)
        ok = 1;
    else if (WSAGetLastError() == WSAEWOULDBLOCK)
    {
        fd_set w, e;
        FD_ZERO(&w); FD_SET(s, &w);
        FD_ZERO(&e); FD_SET(s, &e);
        struct timeval tv = { timeout_ms / 1000, (timeout_ms % 1000) * 1000 };
        ok = select(0, NULL, &w, &e, &tv) > 0 && FD_ISSET(s, &w) && !FD_ISSET(s, &e);
    }
    nb = 0;
    ioctlsocket(s, FIONBIO, &nb);
#else
    int fl = fcntl(s, F_GETFL, 0);
    fcntl(s, F_SETFL, fl | O_NONBLOCK);
    if (connect(s, (struct sockaddr *)&a, sizeof a) == 0)
        ok = 1;
    else if (errno == EINPROGRESS)
    {
        struct pollfd p = { s, POLLOUT, 0 };
        int err = 0;
        socklen_t el = sizeof err;
        ok = poll(&p, 1, (int)timeout_ms) == 1 && getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &el) == 0 && err == 0;
    }
    fcntl(s, F_SETFL, fl);
#ifdef SO_NOSIGPIPE
    int one_ = 1;
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one_, sizeof one_);
#endif
#endif
    if (!ok)
    {
        close_sock(s);
        return BAD_SOCK;
    }
    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&one, sizeof one);
    return s;
}

#define NOT_ANSWERING "not connected (Julia is not answering; run serve() again)"
#define NO_MEMORY "LibreOffice does not have enough memory for this call"

/* Connects to the server that port file text `pf` names. */
static const char *connect_portfile(Conn *c, const char *pf)
{
    char portstr[16];
    if (!portfile_line(pf, 0, portstr, sizeof portstr) || !portfile_line(pf, 1, c->token, sizeof c->token)
        || !portfile_line(pf, 3, c->server_token, sizeof c->server_token))
        return "not connected (the port file is incomplete)";
    c->port = atoi(portstr);
    c->sock = connect_loopback(c->port, env_long("CALLFROMCALC_CONNECT_TIMEOUT_MS", 500));
    if (c->sock == BAD_SOCK)
    {
        logf_("connect to port %d failed", c->port);
        c->fail_until = now_ms() + 2000;
        snprintf(c->failed_portfile, sizeof c->failed_portfile, "%s", pf);
        return NOT_ANSWERING;
    }
    c->fail_until = 0;
    logf_("connected to port %d", c->port);
    return NULL;
}

/* Connects using the port file, starting Julia if the settings say so and none answers.
   Returns NULL on success, else a message for the cell. */
static const char *conn_open(Conn *c)
{
    char pf[1024];
    const char *msg = NULL;
    if (!read_portfile(pf, sizeof pf))
    {
        int l = launch_julia(NULL, &msg);
        if (l < 0)
            return msg;
        if (l == 0 || !read_portfile(pf, sizeof pf))
            return "not connected (start Julia and run: using CallFromCalc; serve())";
    }
    if (c->fail_until && now_ms() < c->fail_until && strcmp(pf, c->failed_portfile) == 0)
        return NOT_ANSWERING;
    const char *err = connect_portfile(c, pf);
    if (!err || strcmp(err, NOT_ANSWERING) != 0)
        return err;
    int l = launch_julia(pf, &msg);   /* a port file left by a Julia that has gone */
    if (l < 0)
        return msg;
    if (l > 0 && read_portfile(pf, sizeof pf))
        return connect_portfile(c, pf);
    return err;
}

static int send_all(sock_t s, const char *p, size_t n)
{
    while (n > 0)
    {
#ifdef MSG_NOSIGNAL
        int k = (int)send(s, p, n > 1 << 30 ? 1 << 30 : (int)n, MSG_NOSIGNAL);
#else
        int k = (int)send(s, p, n > 1 << 30 ? 1 << 30 : (int)n, 0);
#endif
        if (k <= 0)
            return 0;
        p += k;
        n -= (size_t)k;
    }
    return 1;
}

static int ci_prefix(const char *line, const char *name)   /* case-insensitive "Name:" */
{
    for (; *name; ++line, ++name)
    {
        char a = *line, b = *name;
        if (a >= 'A' && a <= 'Z') a = (char)(a + 32);
        if (b >= 'A' && b <= 'Z') b = (char)(b + 32);
        if (a != b)
            return 0;
    }
    return 1;
}

typedef enum { RR_OK, RR_SEND_FAILED, RR_CLOSED_EARLY, RR_TIMEOUT, RR_BAD_RESPONSE, RR_NO_MEMORY } RResult;

typedef struct
{
    int status;
    int close_after;
    int sweep;                 /* X-CallFromCalc-Sweep: Julia asks for a handle sweep */
    char server_token[128];
    BBuf body;
} Response;

/* One request/response on the open connection. */
static RResult exchange(Conn *c, const char *path, const char *extra_headers, const char *body, size_t body_len, Response *r)
{
    BBuf req = { 0 };
    char hdr[1024];
    load_config();
    snprintf(hdr, sizeof hdr,
             "POST %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nX-CallFromCalc-Token: %s\r\n"
             "X-CallFromCalc-Version: %s\r\n%sContent-Length: %llu\r\n\r\n",
             path, c->port, c->token, g_cfg_version, extra_headers, (unsigned long long)body_len);
    bb_str(&req, hdr);
    bb_put(&req, body, body_len);
    if (req.failed)
    {
        free(req.p);
        return RR_NO_MEMORY;
    }
    set_timeout(c->sock, env_long(c->timeout_env, c->timeout_default));
    int sent = send_all(c->sock, req.p, req.len);
    free(req.p);
    if (!sent)
        return RR_SEND_FAILED;

    BBuf in = { 0 };
    size_t head_end = 0;
    long long content_length = -1;
    for (;;)
    {
        if (!bb_reserve(&in, 4096))
        {
            free(in.p);
            return RR_NO_MEMORY;
        }
        size_t room = in.cap - in.len;
        int k = (int)recv(c->sock, in.p + in.len, room > (1u << 30) ? (1 << 30) : (int)room, 0);
        if (k <= 0)
        {
            int timed_out = 0;
#ifdef _WIN32
            timed_out = k < 0 && WSAGetLastError() == WSAETIMEDOUT;
#else
            timed_out = k < 0 && (errno == EAGAIN || errno == EWOULDBLOCK);
#endif
            int nothing = in.len == 0;
            free(in.p);
            return timed_out ? RR_TIMEOUT : nothing ? RR_CLOSED_EARLY : RR_BAD_RESPONSE;
        }
        in.len += (size_t)k;
        if (!head_end)
        {
            for (size_t i = 3; i < in.len; ++i)
                if (in.p[i] == '\n' && in.p[i - 1] == '\r' && in.p[i - 2] == '\n' && in.p[i - 3] == '\r')
                {
                    head_end = i + 1;
                    break;
                }
            if (head_end)
            {
                /* Status line and the headers we need. */
                r->status = 0;
                r->close_after = 0;
                r->sweep = 0;
                r->server_token[0] = 0;
                if (in.len < 12 || memcmp(in.p, "HTTP/1.", 7) != 0)
                {
                    free(in.p);
                    return RR_BAD_RESPONSE;
                }
                r->status = atoi(in.p + 9);
                const char *line = in.p;
                const char *end = in.p + head_end;
                while (line < end)
                {
                    const char *eol = memchr(line, '\n', (size_t)(end - line));
                    if (!eol)
                        break;
                    if (ci_prefix(line, "content-length:"))
                        content_length = strtoll(line + 15, NULL, 10);
                    else if (ci_prefix(line, "connection:") && strstr(line, "close") && strstr(line, "close") < eol)
                        r->close_after = 1;
                    else if (ci_prefix(line, "transfer-encoding:"))
                    {
                        free(in.p);
                        return RR_BAD_RESPONSE;   /* not used by the CallFromCalc server */
                    }
                    else if (ci_prefix(line, "x-callfromcalc-sweep:"))
                        r->sweep = 1;
                    else if (ci_prefix(line, "x-callfromcalc-server:"))
                    {
                        const char *v = line + strlen("x-callfromcalc-server:");
                        while (*v == ' ')
                            ++v;
                        size_t n = 0;
                        while (v + n < eol && v[n] != '\r' && n + 1 < sizeof r->server_token)
                            ++n;
                        memcpy(r->server_token, v, n);
                        r->server_token[n] = 0;
                    }
                    line = eol + 1;
                }
                if (content_length < 0)
                {
                    free(in.p);
                    return RR_BAD_RESPONSE;
                }
                if (head_end + (size_t)content_length > in.len)   /* one allocation for the body */
                    bb_reserve(&in, head_end + (size_t)content_length + 1 - in.len);   /* (checked above) */
            }
        }
        if (head_end && in.len >= head_end + (size_t)content_length)
            break;
    }
    memmove(in.p, in.p + head_end, (size_t)content_length);
    in.len = (size_t)content_length;
    r->body = in;
    return RR_OK;
}

/* POST to Julia, reconnecting once if a kept-alive connection turns out to be dead.
   Returns NULL with *r filled in, or a message for the cell. Call with the connection's lock held, if it has one. */
static const char *julia_post(Conn *c, const char *path, const char *extra_headers, const char *body, size_t body_len, Response *r)
{
    for (int attempt = 0; attempt < 2; ++attempt)
    {
        int reused = c->sock != BAD_SOCK;
        if (!reused)
        {
            const char *err = conn_open(c);
            if (err)
                return err;
        }
        RResult rr = exchange(c, path, extra_headers, body, body_len, r);
        if (rr == RR_OK)
        {
            if (strcmp(r->server_token, c->server_token) != 0)
            {
                free(r->body.p);
                conn_close(c);
                logf_("reply from port %d has the wrong server token", c->port);
                return "not connected (another program answered on Julia's port; run serve() again)";
            }
            if (r->close_after)
                conn_close(c);
            return NULL;
        }
        conn_close(c);
        if (rr == RR_TIMEOUT)
        {
            logf_("timed out waiting for Julia");
            return "timed out waiting for Julia";
        }
        if (rr == RR_NO_MEMORY)
        {
            logf_("not enough memory for a call");
            return NO_MEMORY;
        }
        logf_("request failed (%d) on a %s connection", (int)rr, reused ? "reused" : "new");
        /* A stale kept-alive connection (Julia restarted, or the server closed it): the
           request never reached Julia, so it is safe to retry on a fresh connection. */
        if (!(reused && (rr == RR_SEND_FAILED || rr == RR_CLOSED_EARLY)))
            return "not connected (the connection to Julia failed)";
    }
    return "not connected";
}

/* ================================================== value encoding (src/codec.jl) */

/* ---- Calc -> Julia: arguments */
static void put_u8(BBuf *b, unsigned char v) { bb_put(b, (const char *)&v, 1); }
static void put_u32(BBuf *b, sal_uInt32 v) { bb_put(b, (const char *)&v, 4); }   /* little-endian hosts */
static void put_f64(BBuf *b, double d) { bb_put(b, (const char *)&d, 8); }
static void put_ustr(BBuf *b, const rtl_uString *s)
{
    size_t at = b->len;
    put_u8(b, 'S');
    put_u32(b, 0);
    bb_utf16(b, s->buffer, s->length);
    if (b->failed)
        return;
    sal_uInt32 n = (sal_uInt32)(b->len - at - 5);
    memcpy(b->p + at + 1, &n, 4);
}

static int any_is_number(const uno_Any *a, double *d)
{
    switch (a->pType->eTypeClass)
    {
        case typelib_TypeClass_DOUBLE: *d = *(double *)a->pData; return 1;
        case typelib_TypeClass_FLOAT: *d = *(float *)a->pData; return 1;
        case typelib_TypeClass_LONG: *d = *(sal_Int32 *)a->pData; return 1;
        case typelib_TypeClass_UNSIGNED_LONG: *d = *(sal_uInt32 *)a->pData; return 1;
        case typelib_TypeClass_SHORT: *d = *(sal_Int16 *)a->pData; return 1;
        case typelib_TypeClass_UNSIGNED_SHORT: *d = *(sal_uInt16 *)a->pData; return 1;
        case typelib_TypeClass_BYTE: *d = *(sal_Int8 *)a->pData; return 1;
        case typelib_TypeClass_HYPER: *d = (double)*(sal_Int64 *)a->pData; return 1;
        case typelib_TypeClass_UNSIGNED_HYPER: *d = (double)*(sal_uInt64 *)a->pData; return 1;
        default: return 0;
    }
}

static void put_scalar(BBuf *b, const uno_Any *a)
{
    double d;
    if (a->pType->eTypeClass == typelib_TypeClass_DOUBLE)
    {
        put_u8(b, 'D');
        put_f64(b, *(double *)a->pData);
    }
    else if (a->pType->eTypeClass == typelib_TypeClass_STRING)
        put_ustr(b, *(rtl_uString **)a->pData);
    else if (a->pType->eTypeClass == typelib_TypeClass_BOOLEAN)
    {
        put_u8(b, 'B');
        put_u8(b, *(sal_Bool *)a->pData ? 1 : 0);
    }
    else if (any_is_number(a, &d))
    {
        put_u8(b, 'D');
        put_f64(b, d);
    }
    else
        put_u8(b, 'E');   /* void, and anything unexpected */
}

/* A range ([][]any, row-major from Calc) goes column-major; one column is a vector;
   all-number ranges go as a raw Float64 block. */
static void put_range(BBuf *b, const uno_Sequence *outer)
{
    sal_Int32 nr = outer->nElements;
    uno_Sequence *const *rows = (uno_Sequence *const *)outer->elements;
    sal_Int32 nc = nr ? rows[0]->nElements : 0;
    for (sal_Int32 r = 1; r < nr; ++r)
        if (rows[r]->nElements < nc)
            nc = rows[r]->nElements;   /* ragged (not from a range): use the common part */
    if (nr == 0 || nc == 0)
    {
        put_u8(b, 'E');
        return;
    }
#define ELEM(r, c) (&((const uno_Any *)rows[r]->elements)[c])
    if (nr == 1 && nc == 1)
    {
        put_scalar(b, ELEM(0, 0));
        return;
    }
    int all_double = 1;
    for (sal_Int32 r = 0; r < nr && all_double; ++r)
        for (sal_Int32 c = 0; c < nc && all_double; ++c)
            all_double = ELEM(r, c)->pType->eTypeClass == typelib_TypeClass_DOUBLE;
    put_u8(b, nc == 1 ? (all_double ? 'V' : 'v') : (all_double ? 'M' : 'm'));
    put_u32(b, (sal_uInt32)nr);
    if (nc > 1)
        put_u32(b, (sal_uInt32)nc);
    if (all_double)
    {
        if (!bb_reserve(b, (size_t)nr * (size_t)nc * 8))
            return;
        for (sal_Int32 c = 0; c < nc; ++c)
            for (sal_Int32 r = 0; r < nr; ++r)
            {
                memcpy(b->p + b->len, ELEM(r, c)->pData, 8);
                b->len += 8;
            }
    }
    else
        for (sal_Int32 c = 0; c < nc; ++c)
            for (sal_Int32 r = 0; r < nr; ++r)
                put_scalar(b, ELEM(r, c));
#undef ELEM
}

static void put_arg(BBuf *b, const uno_Any *a)
{
    if (a->pType->eTypeClass == typelib_TypeClass_SEQUENCE)
    {
        const uno_Sequence *s = *(uno_Sequence **)a->pData;
        if (ustr_eq(a->pType->pTypeName, "[][]any"))
            put_range(b, s);
        else if (ustr_eq(a->pType->pTypeName, "[]any"))
        {
            const uno_Any *e = (const uno_Any *)s->elements;
            if (s->nElements == 0) { put_u8(b, 'E'); return; }
            put_u8(b, 'v');
            put_u32(b, (sal_uInt32)s->nElements);
            for (sal_Int32 i = 0; i < s->nElements; ++i)
                put_scalar(b, &e[i]);
        }
        else
            put_u8(b, 'E');
    }
    else
        put_scalar(b, a);
}

/* ---- Julia -> Calc: results */
typedef struct { const unsigned char *p, *end; } Rd;

static int rd_u8(Rd *r, unsigned char *v)
{
    if (r->p + 1 > r->end) return 0;
    *v = *r->p++;
    return 1;
}
static int rd_u32(Rd *r, sal_uInt32 *v)
{
    if (r->p + 4 > r->end) return 0;
    memcpy(v, r->p, 4);
    r->p += 4;
    return 1;
}
static int rd_f64(Rd *r, double *v)
{
    if (r->p + 8 > r->end) return 0;
    memcpy(v, r->p, 8);
    r->p += 8;
    return 1;
}

/* Calc keeps error values as NaNs with the error number in the low 32 bits of the mantissa
   (formula::CreateDoubleError); a double like that becomes the error, also inside arrays. */
static void any_calc_error(uno_Any *a, sal_uInt32 calc_code)
{
    sal_uInt64 q = 0x7FF8000000000000ULL | calc_code;
    double d;
    memcpy(&d, &q, sizeof d);
    any_double(a, d);
}
#define CALC_ERR_NA 32767u      /* FormulaError::NotAvailable,       #N/A    */
#define CALC_ERR_NUM 503u       /* FormulaError::IllegalFPOperation, #NUM!   */
#define CALC_ERR_VALUE 519u     /* FormulaError::NoValue,            #VALUE! */
#define CALC_ERR_DIV0 532u      /* FormulaError::DivisionByZero,     #DIV/0! */

static void any_number(uno_Any *a, double d)
{
    if (d != d)
        any_calc_error(a, CALC_ERR_NA);   /* Julia's NaN -> #N/A */
    else
        any_double(a, d);                 /* +-Inf -> #NUM! (Calc's own conversion) */
}

/* The format types of numbers: constants of com.sun.star.util.NumberFormat. */
#define FMT_NONE 0              /* ALL: a number without a format */
#define FMT_DATE 2
#define FMT_TIME 4
#define FMT_DATETIME 6
#define FMT_LOGICAL 1024
#define FMT_DURATION 8196
#define FMT_NOT_A_NUMBER (-1)   /* ours: text or an error, which a format doesn't affect */

/* One scalar (tag already read) into *out, and its format type into *fmt. Returns 0 if the
   data is malformed. */
static int rd_scalar(Rd *r, unsigned char tag, uno_Any *out, sal_Int16 *fmt)
{
    static const sal_Int16 kinds[] = { FMT_NONE, FMT_DATE, FMT_TIME, FMT_DATETIME, FMT_DURATION };   /* codec.jl's F_... */
    *fmt = FMT_NOT_A_NUMBER;
    double d;
    unsigned char u;
    sal_uInt32 n;
    switch (tag)
    {
        case 'D':
            if (!rd_f64(r, &d)) return 0;
            any_number(out, d);
            *fmt = FMT_NONE;
            return 1;
        case 'F':
            if (!rd_u8(r, &u) || !rd_f64(r, &d)) return 0;
            any_number(out, d);
            *fmt = u < sizeof kinds / sizeof *kinds ? kinds[u] : FMT_NONE;
            return 1;
        case 'S':
            if (!rd_u32(r, &n) || r->p + n > r->end) return 0;
            any_text(out, (const char *)r->p, n);
            r->p += n;
            return 1;
        case 'E':
            any_text(out, "", 0);
            return 1;
        case 'B':
            if (!rd_u8(r, &u)) return 0;
            any_double(out, u ? 1.0 : 0.0);   /* a returned UNO boolean shows as 0 */
            *fmt = FMT_LOGICAL;
            return 1;
        case 'N':
            if (!rd_u8(r, &u)) return 0;
            any_calc_error(out, u == 1 ? CALC_ERR_NA : u == 2 ? CALC_ERR_NUM : u == 3 ? CALC_ERR_VALUE
                                : u == 4 ? CALC_ERR_DIV0 : CALC_ERR_VALUE);
            return 1;
        default:
            return 0;
    }
}

/* Turns the result *out into a FormattedResult, if any of its nr x nc values has a format and
   LibreOffice knows the type. fmts holds each value's format type, column-major. If there is no
   memory for it, the result stays as it is. */
static void add_formats(uno_Any *out, const sal_Int16 *fmts, sal_uInt32 nr, sal_uInt32 nc)
{
    if (!td_formatted)
        return;
    int formatted = 0, same = 1;
    sal_Int16 first = FMT_NOT_A_NUMBER;
    size_t n = (size_t)nr * nc;
    for (size_t k = 0; k < n; ++k)
    {
        if (fmts[k] == FMT_NOT_A_NUMBER)
            continue;
        formatted |= fmts[k] != FMT_NONE;
        if (first == FMT_NOT_A_NUMBER)
            first = fmts[k];
        same &= fmts[k] == first;
    }
    if (!formatted)
        return;
    if (same)   /* one format can stand for every value */
    {
        fmts = &first;
        nr = nc = 1;
    }
    char *res = (char *)calloc(1, (size_t)td_formatted->aBase.nSize);
    uno_Sequence **rows = (uno_Sequence **)calloc(nr, sizeof *rows);
    sal_Int16 *row = (sal_Int16 *)malloc((size_t)nc * sizeof *row);
    if (res && rows && row)
    {
        for (sal_uInt32 i = 0; i < nr; ++i)
        {
            for (sal_uInt32 c = 0; c < nc; ++c)
            {
                sal_Int16 f = fmts[(size_t)c * nr + i];
                row[c] = f == FMT_NOT_A_NUMBER ? FMT_NONE : f;
            }
            p_uno_type_sequence_construct(&rows[i], t_short_seq, row, (sal_Int32)nc, NULL);
        }
        const sal_Int32 *at = td_formatted->pMemberOffsets;
        /* Constructed in place, as an any that holds a number points into itself. */
        p_uno_type_any_construct((uno_Any *)(res + at[0]), out->pData, out->pType, NULL);
        p_uno_type_sequence_construct((uno_Sequence **)(res + at[1]), t_short_seq_seq, rows, (sal_Int32)nr, NULL);
        p_uno_type_sequence_construct((uno_Sequence **)(res + at[2]), t_string_seq_seq, NULL, 0, NULL);
        p_uno_any_destruct(out, NULL);
        p_uno_type_any_construct(out, res, t_formatted, NULL);
        p_uno_type_destructData(res, t_formatted, NULL);
        for (sal_uInt32 i = 0; i < nr; ++i)
            p_uno_type_destructData(&rows[i], t_short_seq, NULL);
    }
    free(res);
    free(rows);
    free(row);
}

static double calc_number(double d)   /* NaN -> #N/A, as in any_number */
{
    if (d != d)
    {
        sal_uInt64 q = 0x7FF8000000000000ULL | CALC_ERR_NA;
        memcpy(&d, &q, sizeof d);
    }
    return d;
}

/* A numbers-only array result: [][]double, row-major, from Julia's column-major block. Calc
   converts this without a UNO any per cell. */
static int rd_double_array(Rd *r, sal_uInt32 nr, sal_uInt32 nc, uno_Any *out)
{
    const unsigned char *base = r->p;
    uno_Sequence **rows = (uno_Sequence **)calloc(nr, sizeof *rows);
    double *row = (double *)malloc((size_t)nc * sizeof(double));
    if (!rows || !row) { free(rows); free(row); return 0; }
    for (sal_uInt32 i = 0; i < nr; ++i)
    {
        for (sal_uInt32 c = 0; c < nc; ++c)
        {
            double d;
            memcpy(&d, base + ((size_t)c * nr + i) * 8, 8);
            row[c] = calc_number(d);
        }
        p_uno_type_sequence_construct(&rows[i], t_dbl_seq, row, (sal_Int32)nc, NULL);
    }
    r->p += (size_t)nr * nc * 8;
    uno_Sequence *outer = NULL;
    p_uno_type_sequence_construct(&outer, t_dbl_seq_seq, rows, (sal_Int32)nr, NULL);
    p_uno_type_any_construct(out, &outer, t_dbl_seq_seq, NULL);
    p_uno_type_destructData(&outer, t_dbl_seq_seq, NULL);
    for (sal_uInt32 i = 0; i < nr; ++i)
        p_uno_type_destructData(&rows[i], t_dbl_seq, NULL);
    free(rows);
    free(row);
    return 1;
}

/* An array result: [][]any, row-major, built from Julia's column-major data, with the formats
   of its values if it has any. */
static int rd_array(Rd *r, unsigned char tag, uno_Any *out)
{
    sal_uInt32 nr, nc = 1;
    if (!rd_u32(r, &nr)) return 0;
    if ((tag == 'M' || tag == 'm') && !rd_u32(r, &nc)) return 0;
    if (nr == 0 || nc == 0 || nr > 0x7FFFFFFF || nc > 0x7FFFFFFF)
        return 0;
    int floats = tag == 'V' || tag == 'M';
    if (floats && (size_t)(r->end - r->p) / 8 < (size_t)nr * nc)
        return 0;
    if (floats && !getenv("CALLFROMCALC_ANY_ARRAYS"))   /* the env var: for comparing, in tests */
        return rd_double_array(r, nr, nc, out);
    uno_Sequence **rows = (uno_Sequence **)calloc(nr, sizeof *rows);
    sal_Int16 *fmts = td_formatted && !floats ? (sal_Int16 *)malloc((size_t)nr * nc * sizeof *fmts) : NULL;
    if (!rows) { free(fmts); return 0; }
    int ok = 1;
    for (sal_uInt32 i = 0; i < nr; ++i)
        p_uno_type_sequence_construct(&rows[i], t_any_seq, NULL, (sal_Int32)nc, NULL);   /* void anys */
    for (sal_uInt32 c = 0; c < nc && ok; ++c)
        for (sal_uInt32 i = 0; i < nr && ok; ++i)
        {
            uno_Any *slot = &((uno_Any *)rows[i]->elements)[c];
            p_uno_any_destruct(slot, NULL);
            if (floats)
            {
                double d;
                memcpy(&d, r->p, 8);
                r->p += 8;
                any_number(slot, d);
            }
            else
            {
                unsigned char t;
                sal_Int16 fmt;
                ok = rd_u8(r, &t) && rd_scalar(r, t, slot, &fmt);
                if (ok && fmts)
                    fmts[(size_t)c * nr + i] = fmt;
                if (!ok)
                    any_void(slot);   /* keep the sequence valid for destruction */
            }
        }
    if (ok)
    {
        uno_Sequence *outer = NULL;
        p_uno_type_sequence_construct(&outer, t_any_seq_seq, rows, (sal_Int32)nr, NULL);
        p_uno_type_any_construct(out, &outer, t_any_seq_seq, NULL);
        p_uno_type_destructData(&outer, t_any_seq_seq, NULL);
        if (fmts)
            add_formats(out, fmts, nr, nc);
    }
    free(fmts);
    for (sal_uInt32 i = 0; i < nr; ++i)
        p_uno_type_destructData(&rows[i], t_any_seq, NULL);
    free(rows);
    return ok;
}

/* Turns Julia's reply (src/codec.jl) into the cell value. */
static void decode_result(uno_Any *ret, const char *s, size_t n)
{
    Rd r = { (const unsigned char *)s, (const unsigned char *)s + n };
    unsigned char tag;
    if (rd_u8(&r, &tag))
    {
        if (tag == 'X')
        {
            sal_uInt32 k;
            if (rd_u32(&r, &k) && r.p + k <= r.end)
            {
                any_error(ret, (const char *)r.p, k);
                return;
            }
        }
        else if (tag == 'V' || tag == 'M' || tag == 'v' || tag == 'm')
        {
            if (rd_array(&r, tag, ret))
                return;
        }
        else
        {
            sal_Int16 fmt;
            if (rd_scalar(&r, tag, ret, &fmt))
            {
                add_formats(ret, &fmt, 1, 1);
                return;
            }
        }
    }
    any_errorz(ret, "CallFromCalc could not read Julia's reply (are the add-in and package versions the same?)");
}

/* ---- the document's null date, from the hidden XPropertySet argument (the document's model).
   Returns 0 if the model gives none: after its document has closed, it has no document left. */
static int get_null_date(uno_Interface *props, int *py, int *pm, int *pd)
{
    int got = 0;
    if (props && td_getPropertyValue)
    {
        rtl_uString *name = NULL;
        p_rtl_uString_newFromAscii(&name, "NullDate");
        void *args[1] = { &name };
        uno_Any ret, exc, *pexc = &exc;
        props->pDispatcher(props, td_getPropertyValue, &ret, args, &pexc);
        p_rtl_uString_release(name);
        if (pexc)
            p_uno_any_destruct(pexc, NULL);
        else
        {
            if (ustr_eq(ret.pType->pTypeName, "com.sun.star.util.Date"))
            {
                struct { sal_uInt16 Day, Month; sal_Int16 Year; } dt;
                memcpy(&dt, ret.pData, sizeof dt);
                *py = dt.Year; *pm = dt.Month; *pd = dt.Day;
                got = 1;
            }
            p_uno_any_destruct(&ret, NULL);
        }
    }
    return got;
}

static void null_date(uno_Interface *props, char *hdr, size_t n)
{
    int y = 1899, m = 12, d = 30;
    get_null_date(props, &y, &m, &d);
    snprintf(hdr, n, "X-CallFromCalc-NullDate: %04d-%02d-%02d\r\n", y, m, d);
}

static void finish(uno_Any *ret, const char *err, Response *r)
{
    if (err)
    {
        any_errorz(ret, err);
        return;
    }
    if (r->status == 200)
        decode_result(ret, r->body.p, r->body.len);
    else
    {
        char msg[64];
        snprintf(msg, sizeof msg, "HTTP %d: ", r->status);
        BBuf m = { 0 };
        bb_str(&m, msg);
        bb_put(&m, r->body.p ? r->body.p : "", r->body.len);
        any_error(ret, m.p, m.len);
        free(m.p);
    }
    free(r->body.p);
}

static int is_props_param(const typelib_MethodParameter *p)
{
    return ustr_eq(p->pTypeRef->pTypeName, "com.sun.star.beans.XPropertySet");
}

static int is_async_method(const rtl_uString *method);
static int method_has_flag(const rtl_uString *method, char flag);
static void touch_handle(const BBuf *body, const char *hdr);
static long g_sweep_marking;   /* set while a sweep recalculates the documents */
static void async_invoke(BBuf *body, const char *hdr, uno_Any *ret);
static void add_model(uno_Interface *props);
static void maybe_start_sweep(void);

/* Every worksheet function: POST /invoke with the method's name and its visible arguments
   (a trailing sequence<any> flattened); Julia decides what the method means (server.jl).
   A function registered with async=true returns at once (async_invoke). */
static void jl_invoke(const typelib_InterfaceMethodTypeDescription *m, uno_Any *ret, void *pArgs[])
{
    int timing = timing_on();
    double t0 = timing ? now_us() : 0;
    uno_Interface *props = NULL;
    BBuf body = { 0 };
    put_ustr(&body, m->aBase.pMemberName);
    size_t count_at = body.len;
    put_u32(&body, 0);
    sal_uInt32 n = 0;
    for (sal_Int32 i = 0; i < m->nParams; ++i)
    {
        const typelib_MethodParameter *par = &m->pParams[i];
        const typelib_TypeDescriptionReference *t = par->pTypeRef;
        if (is_props_param(par))
        {
            props = *(uno_Interface **)pArgs[i];
            continue;
        }
        switch (t->eTypeClass)
        {
            case typelib_TypeClass_STRING: put_ustr(&body, *(rtl_uString **)pArgs[i]); ++n; break;
            case typelib_TypeClass_DOUBLE: put_u8(&body, 'D'); put_f64(&body, *(double *)pArgs[i]); ++n; break;
            case typelib_TypeClass_ANY: put_arg(&body, (const uno_Any *)pArgs[i]); ++n; break;
            case typelib_TypeClass_SEQUENCE:
            {
                const uno_Sequence *seq = *(uno_Sequence **)pArgs[i];
                if (ustr_eq(t->pTypeName, "[]any"))
                {
                    const uno_Any *e = (const uno_Any *)seq->elements;
                    for (sal_Int32 k = 0; k < seq->nElements; ++k, ++n)
                        put_arg(&body, &e[k]);
                }
                else
                {
                    if (ustr_eq(t->pTypeName, "[][]any")) put_range(&body, seq);
                    else put_u8(&body, 'E');
                    ++n;
                }
                break;
            }
            default: put_u8(&body, 'E'); ++n; break;
        }
    }
    if (body.failed)
    {
        free(body.p);
        any_errorz(ret, NO_MEMORY);
        return;
    }
    memcpy(body.p + count_at, &n, 4);
    char hdr[256], nd[64];
    null_date(props, nd, sizeof nd);
    snprintf(hdr, sizeof hdr, "%sContent-Type: application/octet-stream\r\n%s", nd,
             td_formatted ? "X-CallFromCalc-Formats: 1\r\n" : "");   /* formats of numbers in the reply */
    add_model(props);
    if (is_async_method(m->aBase.pMemberName))
    {
        if (__atomic_load_n(&g_sweep_marking, __ATOMIC_SEQ_CST) && method_has_flag(m->aBase.pMemberName, 'h'))
            touch_handle(&body, hdr);
        async_invoke(&body, hdr, ret);
        return;
    }
    double t1 = timing ? now_us() : 0;
    Response r;
    LOCK();
    const char *err = julia_post(&g_conn, "/invoke", hdr, body.p, body.len, &r);
    UNLOCK();
    if (!err && r.sweep)
        maybe_start_sweep();
    double t2 = timing ? now_us() : 0;
    size_t sent = body.len, got = err ? 0 : r.body.len;
    free(body.p);
    finish(ret, err, &r);
    if (timing)
    {
        char nm[128];
        logf_("timing %s: encode %.0f us (%lu bytes), julia+transport %.0f us (%lu bytes back), decode %.0f us",
              ascii(m->aBase.pMemberName, nm, sizeof nm), t1 - t0, (unsigned long)sent, t2 - t1,
              (unsigned long)got, now_us() - t2);
    }
}

/* ============================================================== UNO object */
typedef struct { uno_Interface iface; long refcount; } CObj;

static void query_interface(uno_Interface *pThis, void *pReturn, void *pArgs[], const char *const *names)
{
    typelib_TypeDescriptionReference *req = *(typelib_TypeDescriptionReference **)pArgs[0];
    for (; *names; ++names)
        if (ustr_eq(req->pTypeName, *names))
        {
            p_uno_type_any_construct((uno_Any *)pReturn, &pThis, req, NULL);
            return;
        }
    any_void((uno_Any *)pReturn);
}

static const char *const ADDIN_IFACES[] = {
    "com.sun.star.uno.XInterface", MY_IFACE, "com.sun.star.sheet.XAddIn",
    "com.sun.star.lang.XLocalizable", "com.sun.star.lang.XServiceName",
    "com.sun.star.lang.XServiceInfo", "com.sun.star.lang.XTypeProvider", NULL };

static void SAL_CALL addin_acquire(uno_Interface *p)
{
    __atomic_add_fetch(&((CObj *)p)->refcount, 1, __ATOMIC_SEQ_CST);
}
static void SAL_CALL addin_release(uno_Interface *p)
{
    if (__atomic_sub_fetch(&((CObj *)p)->refcount, 1, __ATOMIC_SEQ_CST) == 0)
        free(p);
}

/* ---- names. Generated functions (methods named jf<mangled>, see mangle in src/expose.jl) show
   their Julia-side name; the add-in's own show their method name upper-cased. */
static void demangle(WBuf *out, const sal_Unicode *s, sal_Int32 n)
{
    for (sal_Int32 i = 0; i < n; ++i)
    {
        if (s[i] == '_' && i + 1 < n)
        {
            if (s[i + 1] == '0') { wb_put(out, '_'); ++i; continue; }
            if (s[i + 1] == '1') { wb_put(out, '.'); ++i; continue; }
            if (s[i + 1] == 'x')
            {
                unsigned long cp = 0;
                sal_Int32 k = i + 2;
                for (; k < n && s[k] != 'z'; ++k)
                    cp = cp * 16 + (unsigned long)(s[k] <= '9' ? s[k] - '0' : s[k] - 'a' + 10);
                if (cp >= 0x10000)
                {
                    cp -= 0x10000;
                    wb_put(out, (sal_Unicode)(0xD800 + (cp >> 10)));
                    wb_put(out, (sal_Unicode)(0xDC00 + (cp & 0x3FF)));
                }
                else
                    wb_put(out, (sal_Unicode)cp);
                i = k;
                continue;
            }
        }
        wb_put(out, s[i]);
    }
}

static void display_name(WBuf *out, const sal_Unicode *m, sal_Int32 n)
{
    sal_Int32 start = out->len;
    if (n > 2 && m[0] == 'j' && m[1] == 'f')
        demangle(out, m + 2, n - 2);
    else
        for (sal_Int32 i = 0; i < n; ++i)
            wb_put(out, m[i]);
    for (sal_Int32 i = start; i < out->len; ++i)
        if (out->p[i] >= 'a' && out->p[i] <= 'z')
            out->p[i] = (sal_Unicode)(out->p[i] - 32);
}

/* Our interface's method (full type description, to be released) named `prog`, or NULL. */
static typelib_TypeDescription *find_method(const rtl_uString *prog)
{
    rtl_uString *ifaceName = NULL;
    typelib_TypeDescription *td = NULL, *found = NULL;
    p_rtl_uString_newFromAscii(&ifaceName, MY_IFACE);
    p_typelib_typedescription_getByName(&td, ifaceName);
    p_rtl_uString_release(ifaceName);
    if (!td)
        return NULL;
    typelib_InterfaceTypeDescription *itd = (typelib_InterfaceTypeDescription *)td;
    for (sal_Int32 i = 0; i < itd->nAllMembers && !found; ++i)
    {
        const rtl_uString *full = itd->ppAllMembers[i]->pTypeName;   /* "iface::method" */
        sal_Int32 n = full->length - prog->length;
        if (n >= 2 && full->buffer[n - 1] == ':' && full->buffer[n - 2] == ':'
            && memcmp(full->buffer + n, prog->buffer, (size_t)prog->length * sizeof(sal_Unicode)) == 0)
            p_typelib_typedescriptionreference_getDescription(&found, itd->ppAllMembers[i]);
    }
    p_typelib_typedescription_release(td);
    return found;
}

/* Programmatic name for a display name (case-insensitive), from our interface's type
   description, so it also works for methods generated later. */
static void programmatic_name(void *pReturn, const rtl_uString *display)
{
    rtl_uString *ifaceName = NULL;
    typelib_TypeDescription *td = NULL;
    p_rtl_uString_newFromAscii(&ifaceName, MY_IFACE);
    p_typelib_typedescription_getByName(&td, ifaceName);
    p_rtl_uString_release(ifaceName);
    if (td)
    {
        typelib_InterfaceTypeDescription *itd = (typelib_InterfaceTypeDescription *)td;
        for (sal_Int32 i = 0; i < itd->nAllMembers; ++i)
        {
            const rtl_uString *full = itd->ppAllMembers[i]->pTypeName;
            sal_Int32 start = 0;
            for (sal_Int32 k = 0; k + 1 < full->length; ++k)
                if (full->buffer[k] == ':' && full->buffer[k + 1] == ':')
                    start = k + 2;
            WBuf d = { 0 };
            display_name(&d, full->buffer + start, full->length - start);
            int same = d.len == display->length;
            for (sal_Int32 k = 0; k < d.len && same; ++k)
            {
                sal_Unicode y = display->buffer[k];
                if (y >= 'a' && y <= 'z') y = (sal_Unicode)(y - 32);
                same = d.p[k] == y;
            }
            free(d.p);
            if (same)
            {
                rtl_uString **r = (rtl_uString **)pReturn;
                *r = NULL;
                p_rtl_uString_newFromStr_WithLength(r, full->buffer + start, full->length - start);
                p_typelib_typedescription_release(td);
                return;
            }
        }
        p_typelib_typedescription_release(td);
    }
    ret_ascii(pReturn, "");
}

/* ---- the function table: callfromcalc.functions next to this library in the extension,
   written by functions_table in src/extension.jl. Records separated by 0x1E, fields by 0x1F:
   method, display name, description, flags ("a": asynchronous), then (name, description) per
   visible parameter. */
typedef struct { const char *method, *display, *desc, *flags; int nargs; const char **arg; } FnInfo;
static FnInfo *g_fns;
static int g_nfns, g_fns_loaded;

static void load_function_table(void)
{
    if (g_fns_loaded)
        return;
    g_fns_loaded = 1;
    FILE *f = open_beside("callfromcalc.functions");
    if (!f)
    {
        logf_("function table callfromcalc.functions not found");
        return;
    }
    fseek(f, 0, SEEK_END);
    long size = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *data = (char *)malloc((size_t)size + 1);
    if (!data || size <= 0 || fread(data, 1, (size_t)size, f) != (size_t)size)
    {
        fclose(f);
        free(data);
        return;
    }
    fclose(f);
    data[size] = 0;
    int nrec = 1, nfields = 1;
    for (long i = 0; i < size; ++i)
    {
        if (data[i] == '\x1e') ++nrec, ++nfields;
        else if (data[i] == '\x1f') ++nfields;
    }
    g_fns = (FnInfo *)calloc((size_t)nrec, sizeof *g_fns);
    const char **fields = (const char **)calloc((size_t)nfields, sizeof *fields);
    if (!g_fns || !fields)
        return;
    /* split in place: every separator becomes a NUL */
    int nf = 0, rec_start = 0;
    fields[nf++] = data;
    for (long i = 0; i <= size; ++i)
    {
        int end_rec = i == size || data[i] == '\x1e';
        if (end_rec || data[i] == '\x1f')
        {
            if (i < size)
                data[i] = 0;
            if (end_rec)
            {
                int k = nf - rec_start;
                if (k >= 4)
                {
                    FnInfo *fn = &g_fns[g_nfns++];
                    fn->method = fields[rec_start];
                    fn->display = fields[rec_start + 1];
                    fn->desc = fields[rec_start + 2];
                    fn->flags = fields[rec_start + 3];
                    fn->nargs = (k - 4) / 2;
                    fn->arg = &fields[rec_start + 4];
                }
                rec_start = nf;
            }
            if (i < size)
                fields[nf++] = data + i + 1;
        }
    }
    logf_("function table: %d functions", g_nfns);
}

static const FnInfo *find_fn(const rtl_uString *prog)
{
    LOCK();
    load_function_table();
    UNLOCK();
    for (int i = 0; i < g_nfns; ++i)
        if (ustr_eq(prog, g_fns[i].method))
            return &g_fns[i];
    return NULL;
}

static void ret_utf8(void *pReturn, const char *s)
{
    WBuf b = { 0 };
    wb_utf8(&b, s, strlen(s));
    ret_wbuf(pReturn, &b);
}

/* Argument k of method `prog`, as Calc numbers them: every UNO parameter, the hidden
   XPropertySet (0) included. `want_desc` chooses the description over the name. */
static void argument_text(void *pReturn, const rtl_uString *prog, sal_Int32 k, int want_desc)
{
    typelib_TypeDescription *td = find_method(prog);
    const FnInfo *fn = find_fn(prog);
    WBuf b = { 0 };
    if (td)
    {
        const typelib_InterfaceMethodTypeDescription *m = (const typelib_InterfaceMethodTypeDescription *)td;
        if (k >= 0 && k < m->nParams && !is_props_param(&m->pParams[k]))
        {
            int v = 0;   /* index among visible parameters */
            for (sal_Int32 i = 0; i < k; ++i)
                v += !is_props_param(&m->pParams[i]);
            if (fn && v < fn->nargs)
                wb_utf8(&b, fn->arg[2 * v + want_desc], strlen(fn->arg[2 * v + want_desc]));
            else if (!want_desc)
            {
                const rtl_uString *pn = m->pParams[k].pName;
                if (prog->length > 2 && prog->buffer[0] == 'j' && prog->buffer[1] == 'f' && pn->length > 1)
                    demangle(&b, pn->buffer + 1, pn->length - 1);
                else
                    for (sal_Int32 j = 0; j < pn->length; ++j)
                        wb_put(&b, pn->buffer[j]);
            }
        }
        p_typelib_typedescription_release(td);
    }
    ret_wbuf(pReturn, &b);
}


static int method_has_flag(const rtl_uString *method, char flag)
{
    const FnInfo *fn = find_fn(method);
    return fn && strchr(fn->flags, flag) != NULL;
}

static int is_async_method(const rtl_uString *method)
{
    return method_has_flag(method, 'a');
}

/* During a sweep: tell Julia (/touch) that a cell still makes this call of an asynchronous
   handle function, so that Julia marks the handle the call made. The result itself may come
   from the table below, or Julia may see the request only after the sweep has ended: without
   this, the sweep would free a handle that the cell shows. Runs on Calc's thread, inside the
   sweep's recalculation, so it reaches Julia before the sweep ends. */
static void touch_handle(const BBuf *body, const char *hdr)
{
    Response r;
    LOCK();
    const char *err = julia_post(&g_conn, "/touch", hdr, body->p, body->len, &r);
    UNLOCK();
    if (!err)
        free(r.body.p);
}

/* ===================================================== asynchronous functions
   A function registered with async=true returns a com.sun.star.sheet.XVolatileResult (inside
   its `any` result) and is computed by a worker thread. How Calc uses such a result
   (sc/source/core/tool/interpr4.cxx ScInterpreter::ScExternal, addinlis.cxx):
   - Calc identifies a result by object identity: for an object it has seen, it reads the value
     its listener last received; for a new one it calls addResultListener, which must report
     the current value at once (modified), else the cell shows #N/A.
   - When the result changes (modified), the cells using it are recalculated, which calls the
     function again: it must then return the same object, or each answer would start a new
     computation for ever.
   - Calc calls removeResultListener only when the document closes (or at once, for the
     Function Wizard's temporary listener).
   So results are kept in a table keyed by the request (function, arguments, null date). A
   finished result is removed from the table once the calls that its modified() caused have
   asked for it again, so a later recalculation computes afresh, as Excel-DNA's async functions
   do. Several cells may share one result (the same formula in each): `waiting` counts the calls
   that were given it unfinished, and each may ask once more. A cell can be recalculated while
   it waits, or cleared, so that count can be too high: hence the time limit, KEEP_MS, after
   which a finished result is not handed out again. Locks: g_vlock guards the table, queue,
   models and each result's fields; it is never held while calling into LibreOffice. */
#define KEEP_MS 3000

typedef struct VRes
{
    uno_Interface iface;
    long refcount;
    int done;
    uno_Any value;                 /* when done */
    uno_Interface **ls;            /* listeners, acquired */
    int nls, cap;
    char *body;                    /* the request */
    size_t body_len;
    char hdr[256];
    unsigned hash;
    int in_table;
    int waiting;                   /* calls given this result before it was done */
    unsigned long long done_at;    /* now_ms() when done */
    struct VRes *next;             /* hash chain */
    struct VRes *qnext;            /* job queue */
} VRes;

#define VTABLE_SIZE 1024
static VRes *g_vtable[VTABLE_SIZE];
static VRes *g_qhead, *g_qtail;
static int g_workers;
static uno_Interface **g_models;   /* documents that called us, for sweeps */
static int g_nmodels, g_models_cap;
static int g_models_missed;        /* no memory to record one: a sweep would free handles it shows */
static long g_sweeping;

#ifdef _WIN32
static SRWLOCK g_vlock = SRWLOCK_INIT;
static CONDITION_VARIABLE g_vcond = CONDITION_VARIABLE_INIT;
#define VLOCK() AcquireSRWLockExclusive(&g_vlock)
#define VUNLOCK() ReleaseSRWLockExclusive(&g_vlock)
#define VWAIT() SleepConditionVariableSRW(&g_vcond, &g_vlock, INFINITE, 0)
#define VSIGNAL() WakeConditionVariable(&g_vcond)
#else
static pthread_mutex_t g_vlock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_vcond = PTHREAD_COND_INITIALIZER;
#define VLOCK() pthread_mutex_lock(&g_vlock)
#define VUNLOCK() pthread_mutex_unlock(&g_vlock)
#define VWAIT() pthread_cond_wait(&g_vcond, &g_vlock)
#define VSIGNAL() pthread_cond_signal(&g_vcond)
#endif

static void SAL_CALL vres_acquire(uno_Interface *p)
{
    __atomic_add_fetch(&((VRes *)p)->refcount, 1, __ATOMIC_SEQ_CST);
}

static void SAL_CALL vres_release(uno_Interface *p)
{
    VRes *v = (VRes *)p;
    if (__atomic_sub_fetch(&v->refcount, 1, __ATOMIC_SEQ_CST) != 0)
        return;
    if (v->done)
        p_uno_any_destruct(&v->value, NULL);
    for (int i = 0; i < v->nls; ++i)
        v->ls[i]->release(v->ls[i]);
    free(v->ls);
    free(v->body);
    free(v);
}

/* Tell listener l the value (XResultListener::modified(ResultEvent { Source, Value })). */
static void notify(uno_Interface *l, VRes *v, const uno_Any *value)
{
    if (!td_modified)
        return;
    struct { uno_Interface *Source; uno_Any Value; } ev;   /* binary-UNO layout of ResultEvent */
    ev.Source = &v->iface;
    ev.Value = *value;                                      /* the callee copies what it keeps */
    void *args[1] = { &ev };
    uno_Any exc, *pexc = &exc;
    l->pDispatcher(l, td_modified, NULL, args, &pexc);
    if (pexc)
    {
        logf_("a result listener threw an exception");
        p_uno_any_destruct(pexc, NULL);
    }
}

static void unlink_vres(VRes *v)   /* with g_vlock held; the caller releases the table's reference */
{
    VRes **pp = &g_vtable[v->hash % VTABLE_SIZE];
    while (*pp && *pp != v)
        pp = &(*pp)->next;
    if (*pp)
        *pp = v->next;
    v->in_table = 0;
}

static void SAL_CALL vres_dispatch(uno_Interface *pThis, const typelib_TypeDescription *pMember,
                                   void *pReturn, void *pArgs[], uno_Any **ppException)
{
    static const char *const VRES_IFACES[] = {
        "com.sun.star.uno.XInterface", "com.sun.star.sheet.XVolatileResult", NULL };
    *ppException = NULL;
    if (pMember->eTypeClass != typelib_TypeClass_INTERFACE_METHOD)
        return;
    VRes *v = (VRes *)pThis;
    const typelib_InterfaceMethodTypeDescription *m = (const typelib_InterfaceMethodTypeDescription *)pMember;
    const rtl_uString *name = m->aBase.pMemberName;
    if (ustr_eq(name, "queryInterface")) query_interface(pThis, pReturn, pArgs, VRES_IFACES);
    else if (ustr_eq(name, "acquire")) vres_acquire(pThis);
    else if (ustr_eq(name, "release")) vres_release(pThis);
    else if (ustr_eq(name, "addResultListener"))
    {
        uno_Interface *l = *(uno_Interface **)pArgs[0];
        if (!l)
            return;
        uno_Any copy;
        int done;
        VLOCK();
        if (v->nls == v->cap)
        {
            int cap = v->cap ? 2 * v->cap : 2;
            uno_Interface **ls = (uno_Interface **)realloc(v->ls, (size_t)cap * sizeof *ls);
            if (!ls)   /* no memory: the cell stays #N/A */
            {
                VUNLOCK();
                return;
            }
            v->ls = ls;
            v->cap = cap;
        }
        l->acquire(l);
        v->ls[v->nls++] = l;
        done = v->done;
        if (done)
            p_uno_type_any_construct(&copy, v->value.pData, v->value.pType, NULL);
        VUNLOCK();
        if (done)   /* else the listener's value stays void, which Calc shows as #N/A */
        {
            notify(l, v, &copy);
            p_uno_any_destruct(&copy, NULL);
        }
    }
    else if (ustr_eq(name, "removeResultListener"))
    {
        uno_Interface *l = *(uno_Interface **)pArgs[0], *found = NULL;
        VLOCK();
        for (int i = 0; i < v->nls; ++i)
            if (v->ls[i] == l)
            {
                found = l;
                v->ls[i] = v->ls[--v->nls];
                break;
            }
        VUNLOCK();
        if (found)
            found->release(found);
    }
    else
        ret_default(pReturn, m->pReturnTypeRef);
}

static unsigned fnv1a(unsigned h, const char *p, size_t n)
{
    for (size_t i = 0; i < n; ++i)
        h = (h ^ (unsigned char)p[i]) * 16777619u;
    return h;
}

static void finish(uno_Any *ret, const char *err, Response *r);

static int expired(const VRes *v) { return v->done && now_ms() - v->done_at > KEEP_MS; }

/* Takes the finished results that no call will be given any more out of the table, so that
   they don't keep their memory. */
static void drop_expired(void)
{
    VRes *dead = NULL;
    VLOCK();
    for (int i = 0; i < VTABLE_SIZE; ++i)
        for (VRes *v = g_vtable[i], *next; v; v = next)
        {
            next = v->next;
            if (expired(v))
            {
                unlink_vres(v);
                v->next = dead;
                dead = v;
            }
        }
    VUNLOCK();
    while (dead)
    {
        VRes *next = dead->next;
        vres_release(&dead->iface);   /* the table's reference */
        dead = next;
    }
}

static void *worker_main(void *arg)
{
    (void)arg;
    Conn c = { BAD_SOCK, 0, "", "", 0, "", "CALLFROMCALC_ASYNC_TIMEOUT_MS", 3600000 };
    for (;;)
    {
        VLOCK();
        while (!g_qhead)
            VWAIT();
        VRes *v = g_qhead;
        g_qhead = v->qnext;
        if (!g_qhead)
            g_qtail = NULL;
        VUNLOCK();

        char hdr[320];
        snprintf(hdr, sizeof hdr, "%sX-CallFromCalc-Async: 1\r\n", v->hdr);
        Response r;
        const char *err = julia_post(&c, "/invoke", hdr, v->body, v->body_len, &r);
        int sweep = !err && r.sweep;
        uno_Any value;
        finish(&value, err, &r);
        if (sweep)
            maybe_start_sweep();

        drop_expired();
        VLOCK();
        v->value = value;
        v->done = 1;
        v->done_at = now_ms();
        int n = v->nls;
        uno_Interface **ls = n ? (uno_Interface **)malloc((size_t)n * sizeof *ls) : NULL;
        if (!ls)
            n = 0;
        for (int i = 0; i < n; ++i)
        {
            ls[i] = v->ls[i];
            ls[i]->acquire(ls[i]);
        }
        /* Nobody is listening (the cell was deleted, or Calc has not yet called
           addResultListener, which will report the value at once): nothing will ask again. */
        int drop = v->nls == 0 && v->in_table;
        if (drop)
            unlink_vres(v);
        VUNLOCK();
        for (int i = 0; i < n; ++i)
        {
            notify(ls[i], v, &v->value);
            ls[i]->release(ls[i]);
        }
        free(ls);
        if (drop)
            vres_release(&v->iface);   /* the table's reference */
        vres_release(&v->iface);       /* the queue's reference */
    }
    return NULL;
}

/* Threads that call into this library must keep it loaded: pin it (Windows), and never
   join the threads (they block waiting for work until the process ends). */
typedef void *(*thread_fn)(void *);
#ifdef _WIN32
static DWORD WINAPI thread_trampoline(LPVOID fn)
{
    ((thread_fn)fn)(NULL);
    return 0;
}
#endif

static void start_thread(thread_fn fn)
{
#ifdef _WIN32
    HMODULE h;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                       (LPCWSTR)(void *)&start_thread, &h);
    HANDLE t = CreateThread(NULL, 0, thread_trampoline, (LPVOID)fn, 0, NULL);
    if (t)
        CloseHandle(t);
#else
    pthread_t t;
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    pthread_create(&t, &a, fn, NULL);
    pthread_attr_destroy(&a);
#endif
}

/* Return the result object for this request, starting the computation if it is new. */
static void async_invoke(BBuf *body, const char *hdr, uno_Any *ret)
{
    unsigned h = fnv1a(fnv1a(2166136261u, body->p, body->len), hdr, strlen(hdr));
    VRes *v, *consumed = NULL, *old = NULL;
    VLOCK();
    for (v = g_vtable[h % VTABLE_SIZE]; v; v = v->next)
        if (v->hash == h && v->body_len == body->len && strcmp(v->hdr, hdr) == 0
            && memcmp(v->body, body->p, body->len) == 0)
            break;
    if (v && expired(v))
    {
        unlink_vres(v);
        old = v;
        v = NULL;
    }
    if (v)
    {
        if (!v->done)
            ++v->waiting;
        else if (--v->waiting <= 0)   /* the last recalculation its answer caused */
        {
            unlink_vres(v);
            consumed = v;
        }
        p_uno_type_any_construct(ret, &v, t_volres, NULL);   /* acquires */
        VUNLOCK();
        free(body->p);
        if (consumed)
            vres_release(&consumed->iface);
        return;
    }
    v = (VRes *)calloc(1, sizeof *v);
    if (!v)
    {
        VUNLOCK();
        free(body->p);
        if (old)
            vres_release(&old->iface);
        any_errorz(ret, NO_MEMORY);
        return;
    }
    v->waiting = 1;
    v->iface.acquire = vres_acquire;
    v->iface.release = vres_release;
    v->iface.pDispatcher = vres_dispatch;
    v->refcount = 2;               /* the table's and the job queue's */
    v->body = body->p;             /* takes the buffer */
    v->body_len = body->len;
    snprintf(v->hdr, sizeof v->hdr, "%s", hdr);
    v->hash = h;
    v->in_table = 1;
    v->next = g_vtable[h % VTABLE_SIZE];
    g_vtable[h % VTABLE_SIZE] = v;
    if (g_qtail) g_qtail->qnext = v; else g_qhead = v;
    g_qtail = v;
    int start = 0;
    if (g_workers == 0)
    {
        long n = env_long("CALLFROMCALC_ASYNC_THREADS", 4);
        g_workers = start = (int)(n < 1 ? 1 : n > 64 ? 64 : n);
    }
    p_uno_type_any_construct(ret, &v, t_volres, NULL);
    VSIGNAL();
    VUNLOCK();
    if (old)
        vres_release(&old->iface);
    for (int i = 0; i < start; ++i)
        start_thread(worker_main);
}

/* ================================================================== sweeps
   Calc never says when a cell stops using a handle (see above), so Julia frees handles by
   mark and sweep (src/core/handles.jl): when it wants a sweep it says so in a reply
   (X-CallFromCalc-Sweep), and a sweep thread here tells Julia it begins, recalculates every
   document that has called the add-in (XCalculatable::calculateAll, like Ctrl+Shift+F9), and
   tells Julia it has ended; Julia then frees the handles no formula asked for. If a document
   can't be recalculated, it tells Julia to abandon the sweep instead, which frees nothing. */

static void add_model(uno_Interface *props)
{
    if (!props)
        return;
    VLOCK();
    int known = 0;
    for (int i = 0; i < g_nmodels && !known; ++i)
        known = g_models[i] == props;
    if (!known && g_nmodels == g_models_cap)
    {
        int cap = g_models_cap ? 2 * g_models_cap : 16;
        uno_Interface **p = (uno_Interface **)realloc(g_models, (size_t)cap * sizeof *p);
        if (p)
        {
            g_models = p;
            g_models_cap = cap;
        }
        else
            g_models_missed = known = 1;
    }
    if (!known)
    {
        props->acquire(props);
        g_models[g_nmodels++] = props;
    }
    VUNLOCK();
}

/* Recalculates the document (props: its model, as XPropertySet). Returns 0 if it has gone. */
static int recalc_document(uno_Interface *props)
{
    int y, m, d;
    if (!get_null_date(props, &y, &m, &d))   /* closed: calculateAll would quietly do nothing */
        return 0;
    void *qargs[1] = { &t_calculatable };
    uno_Any q, exc, *pexc = &exc;
    props->pDispatcher(props, td_queryInterface, &q, qargs, &pexc);
    if (pexc)
    {
        p_uno_any_destruct(pexc, NULL);
        return 0;
    }
    uno_Interface *calc = q.pType->eTypeClass == typelib_TypeClass_INTERFACE ? *(uno_Interface **)q.pData : NULL;
    if (calc)
        calc->acquire(calc);
    p_uno_any_destruct(&q, NULL);
    if (!calc)
        return 0;
    pexc = &exc;
    calc->pDispatcher(calc, td_calculateAll, NULL, NULL, &pexc);
    calc->release(calc);
    if (pexc)   /* e.g. DisposedException: the document was closed */
    {
        p_uno_any_destruct(pexc, NULL);
        return 0;
    }
    return 1;
}

static void *sweep_main(void *arg)
{
    (void)arg;
    Conn c = { BAD_SOCK, 0, "", "", 0, "", "CALLFROMCALC_TIMEOUT_MS", 60000 };
    Response r;
    const char *err = julia_post(&c, "/sweep-begin", "", "", 0, &r);
    if (err || r.status != 200)
    {
        logf_("sweep: could not start (%s)", err ? err : "HTTP error");
        if (!err)
            free(r.body.p);
        conn_close(&c);
        __atomic_store_n(&g_sweeping, 0, __ATOMIC_SEQ_CST);
        return NULL;
    }
    free(r.body.p);
    __atomic_store_n(&g_sweep_marking, 1, __ATOMIC_SEQ_CST);
    VLOCK();
    int n = g_nmodels;
    uno_Interface **models = (uno_Interface **)malloc((size_t)(n ? n : 1) * sizeof *models);
    int complete = models && !g_models_missed && td_queryInterface && td_calculateAll;
    if (!complete)
        n = 0;
    for (int i = 0; i < n; ++i)
    {
        models[i] = g_models[i];
        models[i]->acquire(models[i]);
    }
    VUNLOCK();
    int alive = 0;
    for (int i = 0; i < n; ++i)
    {
        if (recalc_document(models[i]))
            ++alive;
        else
        {
            VLOCK();
            for (int k = 0; k < g_nmodels; ++k)
                if (g_models[k] == models[i])
                {
                    g_models[k] = g_models[--g_nmodels];
                    models[i]->release(models[i]);   /* the list's reference */
                    break;
                }
            VUNLOCK();
        }
        models[i]->release(models[i]);
    }
    free(models);
    __atomic_store_n(&g_sweep_marking, 0, __ATOMIC_SEQ_CST);
    if (complete)
    {
        err = julia_post(&c, "/sweep-end", "", "", 0, &r);
        if (!err && r.status != 200)
        {
            free(r.body.p);
            err = "HTTP error";
        }
    }
    if (!complete || err)   /* else Julia would wait for the end, and not ask for another sweep */
    {
        logf_("sweep: abandoned (%s)", complete ? err : "could not recalculate every document");
        if (!julia_post(&c, "/sweep-abort", "", "", 0, &r))
            free(r.body.p);
    }
    else
    {
        char freed[32];
        size_t k = r.body.len < sizeof freed - 1 ? r.body.len : sizeof freed - 1;
        memcpy(freed, r.body.p ? r.body.p : "", k);
        freed[k] = 0;
        logf_("sweep: recalculated %d of %d documents; Julia freed %s handles", alive, n, freed);
        free(r.body.p);
    }
    conn_close(&c);
    __atomic_store_n(&g_sweeping, 0, __ATOMIC_SEQ_CST);
    return NULL;
}

static void maybe_start_sweep(void)
{
    long expected = 0;
    if (__atomic_compare_exchange_n(&g_sweeping, &expected, 1, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST))
        start_thread(sweep_main);
}

/* Whether a member belongs to our own interface (a worksheet function). */
static int is_my_method(const typelib_TypeDescription *member)
{
    static const char prefix[] = MY_IFACE "::";
    const rtl_uString *n = member->pTypeName;
    sal_Int32 k = (sal_Int32)sizeof prefix - 1;
    if (n->length <= k)
        return 0;
    for (sal_Int32 i = 0; i < k; ++i)
        if (n->buffer[i] != (sal_Unicode)prefix[i])
            return 0;
    return 1;
}

static void SAL_CALL addin_dispatch(uno_Interface *pThis, const typelib_TypeDescription *pMember,
                                    void *pReturn, void *pArgs[], uno_Any **ppException)
{
    *ppException = NULL;
    char nm[256];
    if (pMember->eTypeClass != typelib_TypeClass_INTERFACE_METHOD)
        return;
    const typelib_InterfaceMethodTypeDescription *m = (const typelib_InterfaceMethodTypeDescription *)pMember;
    const rtl_uString *name = m->aBase.pMemberName;
#define IS(s) ustr_eq(name, s)

    /* The worksheet functions first: they are by far the most frequent calls. */
    if (is_my_method(pMember)) jl_invoke(m, (uno_Any *)pReturn, pArgs);
    else if (IS("queryInterface")) query_interface(pThis, pReturn, pArgs, ADDIN_IFACES);
    else if (IS("acquire")) addin_acquire(pThis);
    else if (IS("release")) addin_release(pThis);
    /* XTypeProvider */
    else if (IS("getTypes"))
        p_uno_type_sequence_construct((uno_Sequence **)pReturn, t_type_seq, t_types, 5, NULL);
    else if (IS("getImplementationId"))
        p_uno_type_sequence_construct((uno_Sequence **)pReturn, t_byte_seq, NULL, 0, NULL);
    /* XAddIn */
    else if (IS("getProgrammaticFuntionName"))  /* sic */
        programmatic_name(pReturn, *(rtl_uString **)pArgs[0]);
    else if (IS("getDisplayFunctionName"))
    {
        const rtl_uString *prog = *(rtl_uString **)pArgs[0];
        const FnInfo *fn = find_fn(prog);
        if (fn)
            ret_utf8(pReturn, fn->display);
        else
        {
            WBuf b = { 0 };
            display_name(&b, prog->buffer, prog->length);
            ret_wbuf(pReturn, &b);
        }
    }
    /* Descriptions: from the function table (callfromcalc.functions). */
    else if (IS("getFunctionDescription"))
    {
        const FnInfo *fn = find_fn(*(rtl_uString **)pArgs[0]);
        ret_utf8(pReturn, fn ? fn->desc : "");
    }
    else if (IS("getDisplayArgumentName") || IS("getArgumentDescription"))
        argument_text(pReturn, *(rtl_uString **)pArgs[0], *(sal_Int32 *)pArgs[1], IS("getArgumentDescription"));
    else if (IS("getProgrammaticCategoryName"))
        ret_ascii(pReturn, "Add-In");
    else if (IS("getDisplayCategoryName"))
        ret_ascii(pReturn, "Add-In");
    /* XLocalizable */
    else if (IS("setLocale")) { }
    else if (IS("getLocale"))
    {
        rtl_uString **loc = (rtl_uString **)pReturn;  /* struct Locale { Language, Country, Variant } */
        for (int i = 0; i < 3; ++i) { loc[i] = NULL; p_rtl_uString_new(&loc[i]); }
    }
    /* XServiceName / XServiceInfo */
    else if (IS("getServiceName") || IS("getImplementationName")) ret_ascii(pReturn, IMPL_NAME);
    else if (IS("supportsService"))
    {
        const rtl_uString *s = *(rtl_uString **)pArgs[0];
        *(sal_Bool *)pReturn = (sal_Bool)(ustr_eq(s, IMPL_NAME) || ustr_eq(s, ADDIN_SERVICE));
    }
    else if (IS("getSupportedServiceNames")) ret_string_seq(pReturn, IMPL_NAME, ADDIN_SERVICE);
    else
    {
        logf_("unknown method %s", ascii(pMember->pTypeName, nm, sizeof nm));
        ret_default(pReturn, m->pReturnTypeRef);
    }
#undef IS
}

/* -------------------------------------------- factory (one static instance) */
static const char *const FACTORY_IFACES[] = {
    "com.sun.star.uno.XInterface", "com.sun.star.lang.XSingleComponentFactory", NULL };

static void SAL_CALL factory_acquire(uno_Interface *p) { (void)p; }
static void SAL_CALL factory_release(uno_Interface *p) { (void)p; }

static uno_Interface *new_addin(void)
{
    CObj *o = (CObj *)calloc(1, sizeof(CObj));
    if (!o)
        return NULL;
    o->iface.acquire = addin_acquire;
    o->iface.release = addin_release;
    o->iface.pDispatcher = addin_dispatch;
    o->refcount = 1;  /* returned acquired */
    return &o->iface;
}

static void SAL_CALL factory_dispatch(uno_Interface *pThis, const typelib_TypeDescription *pMember,
                                      void *pReturn, void *pArgs[], uno_Any **ppException)
{
    *ppException = NULL;
    if (pMember->eTypeClass != typelib_TypeClass_INTERFACE_METHOD)
        return;
    const typelib_InterfaceMethodTypeDescription *m = (const typelib_InterfaceMethodTypeDescription *)pMember;
    const rtl_uString *name = m->aBase.pMemberName;
    if (ustr_eq(name, "queryInterface")) query_interface(pThis, pReturn, pArgs, FACTORY_IFACES);
    else if (ustr_eq(name, "acquire") || ustr_eq(name, "release")) { }
    else if (ustr_eq(name, "createInstanceWithContext")
             || ustr_eq(name, "createInstanceWithArgumentsAndContext"))
        *(uno_Interface **)pReturn = new_addin();
    else
        ret_default(pReturn, m->pReturnTypeRef);
}

static CObj g_factory = { { factory_acquire, factory_release, factory_dispatch }, 1 };

/* ------------------------------------------------------- component exports */
CFO_EXPORT void SAL_CALL component_getImplementationEnvironment(
    const char **ppEnvTypeName, uno_Environment **ppEnv)
{
    (void)ppEnv;
    *ppEnvTypeName = "uno";   /* binary UNO: no C++ ABI involved */
}

CFO_EXPORT void *SAL_CALL component_getFactory(
    const char *pImplName, void *pServiceManager, void *pRegistryKey)
{
    (void)pServiceManager;
    (void)pRegistryKey;
    if (!pImplName || strcmp(pImplName, IMPL_NAME) != 0)
        return NULL;
    if (!resolve())
    {
        logf_("resolve() failed: sal3/cppu3 functions not found");
        return NULL;
    }
    logf_("CallFromCalc add-in loaded");
    return &g_factory.iface;
}
