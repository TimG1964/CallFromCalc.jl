/*
 * Phase 0, experiment 003: a Calc add-in written in plain C against the
 * binary-UNO ABI ("uno" environment), built with Zig in MinGW mode.
 *
 * Questions this answers:
 *  1. Does a "uno"-environment component load in MSVC-built LibreOffice?
 *     (If so, the C++ ABI problem disappears: BinaryBuilder/MinGW can build it.)
 *  2. Can one compiled DLL serve methods it was never compiled for? Every
 *     method named dyn* is handled generically from the method type
 *     description Calc's call arrives with.
 *
 * No LibreOffice import libraries are linked: the few C functions needed from
 * sal3/cppu3 are resolved at run time from the already-loaded modules.
 *
 * Test code, not the production component.
 */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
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

/* The SDK headers only support MSVC on Windows (#error "unknown platform" for
   MinGW). build.sh defines SAL_UNX, which only changes the export/import macros;
   on x64 there is a single C calling convention, and nothing here is linked
   against LibreOffice, so exports are declared explicitly instead. */
#ifdef _WIN32
#define CTEST_EXPORT __declspec(dllexport)
#else
#define CTEST_EXPORT __attribute__((visibility("default")))
#endif

#define IMPL_NAME "org.julialang.callfromods.ctest.CTestAddIn"
#define ADDIN_SERVICE "com.sun.star.sheet.AddIn"
#define MY_IFACE "org.julialang.callfromods.ctest.XCTest"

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

static typelib_TypeDescriptionReference *t_string, *t_type_seq, *t_string_seq, *t_byte_seq;
static typelib_TypeDescriptionReference *t_types[5];
static int g_resolved;

static void *lookup(const char *lib, const char *name)
{
#ifdef _WIN32
    HMODULE m = GetModuleHandleA(lib);
    return m ? (void *)GetProcAddress(m, name) : NULL;
#else
    (void)lib;
    return dlsym(RTLD_DEFAULT, name);
#endif
}

#define LOAD(lib, name) \
    if (!(p_##name = (__typeof__(p_##name))lookup(lib, #name))) return 0

static int resolve(void)
{
    if (g_resolved)
        return 1;
#ifdef _WIN32
    const char *sal = "sal3.dll", *cppu = "cppu3.dll";
#else
    const char *sal = NULL, *cppu = NULL;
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

    p_typelib_typedescriptionreference_newByAsciiName(&t_string, typelib_TypeClass_STRING, "string");
    p_typelib_typedescriptionreference_newByAsciiName(&t_type_seq, typelib_TypeClass_SEQUENCE, "[]type");
    p_typelib_typedescriptionreference_newByAsciiName(&t_string_seq, typelib_TypeClass_SEQUENCE, "[]string");
    p_typelib_typedescriptionreference_newByAsciiName(&t_byte_seq, typelib_TypeClass_SEQUENCE, "[]byte");
    static const char *const typeNames[5] = {
        MY_IFACE, "com.sun.star.sheet.XAddIn", "com.sun.star.lang.XServiceName",
        "com.sun.star.lang.XServiceInfo", "com.sun.star.lang.XTypeProvider" };
    for (int i = 0; i < 5; ++i)
        p_typelib_typedescriptionreference_newByAsciiName(&t_types[i], typelib_TypeClass_INTERFACE, typeNames[i]);
    g_resolved = 1;
    return 1;
}

/* ------------------------------------------------------------------ logging */
static void logf_(const char *fmt, ...)
{
    const char *path = getenv("CALLFROMODS_PROBE_LOG");
    if (!path || !*path)
        return;
    FILE *f = fopen(path, "ab");
    if (!f)
        return;
#ifdef _WIN32
    fprintf(f, "[c tid=%lu] ", (unsigned long)GetCurrentThreadId());
#else
    fprintf(f, "[c] ");
#endif
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

/* ------------------------------------------------- UTF-16 string building */
typedef struct { sal_Unicode *p; sal_Int32 len, cap; } WBuf;

static void wb_reserve(WBuf *b, sal_Int32 extra)
{
    if (b->len + extra <= b->cap)
        return;
    sal_Int32 cap = b->cap ? b->cap * 2 : 128;
    while (cap < b->len + extra)
        cap *= 2;
    b->p = (sal_Unicode *)realloc(b->p, (size_t)cap * sizeof(sal_Unicode));
    b->cap = cap;
}
static void wb_ascii(WBuf *b, const char *s)
{
    sal_Int32 n = (sal_Int32)strlen(s);
    wb_reserve(b, n);
    for (sal_Int32 i = 0; i < n; ++i)
        b->p[b->len++] = (sal_Unicode)(unsigned char)s[i];
}
static void wb_ustr(WBuf *b, const rtl_uString *s)
{
    wb_reserve(b, s->length);
    memcpy(b->p + b->len, s->buffer, (size_t)s->length * sizeof(sal_Unicode));
    b->len += s->length;
}
static void wb_double(WBuf *b, double d)
{
    char tmp[64];
    snprintf(tmp, sizeof tmp, "%.15g", d);
    wb_ascii(b, tmp);
}
static void wb_int(WBuf *b, long v)
{
    char tmp[32];
    snprintf(tmp, sizeof tmp, "%ld", v);
    wb_ascii(b, tmp);
}
/* ASCII copy for log lines (non-ASCII becomes '?'). */
static const char *ascii(const rtl_uString *s, char *out, size_t n)
{
    size_t i = 0;
    for (; i + 1 < n && i < (size_t)s->length; ++i)
        out[i] = s->buffer[i] < 128 ? (char)s->buffer[i] : '?';
    out[i] = 0;
    return out;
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
static int ustr_starts(const rtl_uString *s, const char *a)
{
    size_t n = strlen(a);
    if ((size_t)s->length < n)
        return 0;
    for (size_t i = 0; i < n; ++i)
        if (s->buffer[i] != (sal_Unicode)(unsigned char)a[i])
            return 0;
    return 1;
}

/* ------------------------------------------------- constructing return values */
static void ret_wbuf(void *pReturn, WBuf *b)
{
    rtl_uString **r = (rtl_uString **)pReturn;
    *r = NULL;
    p_rtl_uString_newFromStr_WithLength(r, b->p ? b->p : (sal_Unicode *)L"", b->len);
    free(b->p);
    b->p = NULL;
}
static void ret_ascii(void *pReturn, const char *s)
{
    rtl_uString **r = (rtl_uString **)pReturn;
    *r = NULL;
    p_rtl_uString_newFromAscii(r, s);
}
static void ret_string_seq(void *pReturn, const char *a, const char *b)
{
    rtl_uString *elems[2] = { NULL, NULL };
    p_rtl_uString_newFromAscii(&elems[0], a);
    p_rtl_uString_newFromAscii(&elems[1], b);
    p_uno_type_sequence_construct((uno_Sequence **)pReturn, t_string_seq, elems, 2, NULL);
    p_rtl_uString_release(elems[0]);
    p_rtl_uString_release(elems[1]);
}
/* Default-construct a return value of the given type (for unknown methods). */
static void ret_default(void *pReturn, typelib_TypeDescriptionReference *t)
{
    switch (t->eTypeClass)
    {
        case typelib_TypeClass_VOID: break;
        case typelib_TypeClass_DOUBLE: *(double *)pReturn = 0; break;
        case typelib_TypeClass_BOOLEAN: *(sal_Bool *)pReturn = 0; break;
        case typelib_TypeClass_LONG: *(sal_Int32 *)pReturn = 0; break;
        case typelib_TypeClass_STRING: ret_ascii(pReturn, ""); break;
        case typelib_TypeClass_ANY: p_uno_any_construct((uno_Any *)pReturn, NULL, NULL, NULL); break;
        case typelib_TypeClass_INTERFACE: *(uno_Interface **)pReturn = NULL; break;
        default: logf_("ret_default: unhandled return type class %d", (int)t->eTypeClass); break;
    }
}

/* ------------------------------------------------------- describing values */
static void describe_any(WBuf *b, const uno_Any *a);

static void describe_seq(WBuf *b, const uno_Sequence *s, const rtl_uString *typeName)
{
    /* "[][]any" -> rows x cols; "[]any" -> list of elements */
    wb_int(b, s->nElements);
    if (ustr_eq(typeName, "[][]any"))
    {
        wb_ascii(b, "x");
        wb_int(b, s->nElements ? (*(uno_Sequence *const *)s->elements)->nElements : 0);
    }
    else if (ustr_eq(typeName, "[]any"))
    {
        const uno_Any *e = (const uno_Any *)s->elements;
        wb_ascii(b, " [");
        for (sal_Int32 i = 0; i < s->nElements; ++i)
        {
            if (i) wb_ascii(b, ", ");
            describe_any(b, &e[i]);
        }
        wb_ascii(b, "]");
    }
}

static void describe_any(WBuf *b, const uno_Any *a)
{
    wb_ustr(b, a->pType->pTypeName);
    wb_ascii(b, ":");
    switch (a->pType->eTypeClass)
    {
        case typelib_TypeClass_DOUBLE: wb_double(b, *(double *)a->pData); break;
        case typelib_TypeClass_LONG: wb_int(b, *(sal_Int32 *)a->pData); break;
        case typelib_TypeClass_BOOLEAN: wb_ascii(b, *(sal_Bool *)a->pData ? "true" : "false"); break;
        case typelib_TypeClass_STRING:
            wb_ascii(b, "'");
            wb_ustr(b, *(rtl_uString **)a->pData);
            wb_ascii(b, "'");
            break;
        case typelib_TypeClass_SEQUENCE:
            describe_seq(b, *(uno_Sequence **)a->pData, a->pType->pTypeName);
            break;
        default: break;
    }
}

/* ------------------------------------------------------------- objects */
typedef struct { uno_Interface iface; long refcount; } CObj;

static int iface_supported(const typelib_TypeDescriptionReference *t, const char *const *names)
{
    for (; *names; ++names)
        if (ustr_eq(t->pTypeName, *names))
            return 1;
    return 0;
}

static void query_interface(uno_Interface *pThis, void *pReturn, void *pArgs[], const char *const *names)
{
    typelib_TypeDescriptionReference *req = *(typelib_TypeDescriptionReference **)pArgs[0];
    char nm[256];
    if (iface_supported(req, names))
        p_uno_type_any_construct((uno_Any *)pReturn, &pThis, req, NULL);
    else
    {
        logf_("queryInterface(%s) -> not supported", ascii(req->pTypeName, nm, sizeof nm));
        p_uno_any_construct((uno_Any *)pReturn, NULL, NULL, NULL);
    }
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
    {
        logf_("CTestAddIn freed");
        free(p);
    }
}

/* Programmatic name for a display name, found by reading our interface's type
   description at run time (so it also works for methods added later). */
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
            const rtl_uString *full = itd->ppAllMembers[i]->pTypeName;   /* "iface::method" */
            sal_Int32 start = 0;
            for (sal_Int32 k = 0; k + 1 < full->length; ++k)
                if (full->buffer[k] == ':' && full->buffer[k + 1] == ':')
                    start = k + 2;
            sal_Int32 n = full->length - start;
            if (n != display->length)
                continue;
            int same = 1;
            for (sal_Int32 k = 0; k < n && same; ++k)
            {
                sal_Unicode x = full->buffer[start + k], y = display->buffer[k];
                if (x >= 'a' && x <= 'z') x = (sal_Unicode)(x - 32);
                if (y >= 'a' && y <= 'z') y = (sal_Unicode)(y - 32);
                same = x == y;
            }
            if (same)
            {
                rtl_uString **r = (rtl_uString **)pReturn;
                *r = NULL;
                p_rtl_uString_newFromStr_WithLength(r, full->buffer + start, n);
                p_typelib_typedescription_release(td);
                return;
            }
        }
        p_typelib_typedescription_release(td);
    }
    ret_ascii(pReturn, "");
}

/* Generic handler for any method named dyn*: everything comes from the method
   type description received with the call. */
static void dispatch_dynamic(const typelib_InterfaceMethodTypeDescription *m, void *pReturn, void *pArgs[])
{
    WBuf b = { 0 };
    double sum = 0;
    wb_ustr(&b, m->aBase.pMemberName);
    wb_ascii(&b, "(");
    for (sal_Int32 i = 0; i < m->nParams; ++i)
    {
        if (i) wb_ascii(&b, "; ");
        const typelib_TypeDescriptionReference *t = m->pParams[i].pTypeRef;
        switch (t->eTypeClass)
        {
            case typelib_TypeClass_DOUBLE:
                sum += *(double *)pArgs[i];
                wb_ascii(&b, "double:");
                wb_double(&b, *(double *)pArgs[i]);
                break;
            case typelib_TypeClass_STRING:
                wb_ascii(&b, "string:'");
                wb_ustr(&b, *(rtl_uString **)pArgs[i]);
                wb_ascii(&b, "'");
                break;
            case typelib_TypeClass_ANY:
            {
                const uno_Any *a = (const uno_Any *)pArgs[i];
                if (a->pType->eTypeClass == typelib_TypeClass_DOUBLE)
                    sum += *(double *)a->pData;
                describe_any(&b, a);
                break;
            }
            case typelib_TypeClass_SEQUENCE:
                wb_ustr(&b, t->pTypeName);
                wb_ascii(&b, ":");
                describe_seq(&b, *(uno_Sequence **)pArgs[i], t->pTypeName);
                break;
            default:
                wb_ascii(&b, "?");
                break;
        }
    }
    wb_ascii(&b, ")");

    switch (m->pReturnTypeRef->eTypeClass)
    {
        case typelib_TypeClass_DOUBLE:
            *(double *)pReturn = 1000.0 + sum;
            free(b.p);
            break;
        case typelib_TypeClass_STRING:
            ret_wbuf(pReturn, &b);
            break;
        case typelib_TypeClass_ANY:
        {
            rtl_uString *s = NULL;
            ret_wbuf(&s, &b);
            p_uno_type_any_construct((uno_Any *)pReturn, &s, t_string, NULL);
            p_rtl_uString_release(s);
            break;
        }
        default:
            free(b.p);
            ret_default(pReturn, m->pReturnTypeRef);
            break;
    }
}

static void SAL_CALL addin_dispatch(uno_Interface *pThis, const typelib_TypeDescription *pMember,
                                    void *pReturn, void *pArgs[], uno_Any **ppException)
{
    *ppException = NULL;
    char nm[256];
    if (pMember->eTypeClass != typelib_TypeClass_INTERFACE_METHOD)
    {
        logf_("attribute access ignored: %s", ascii(pMember->pTypeName, nm, sizeof nm));
        return;
    }
    const typelib_InterfaceMethodTypeDescription *m = (const typelib_InterfaceMethodTypeDescription *)pMember;
    const rtl_uString *name = m->aBase.pMemberName;
#define IS(s) ustr_eq(name, s)

    if (IS("queryInterface")) query_interface(pThis, pReturn, pArgs, ADDIN_IFACES);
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
        WBuf b = { 0 };
        wb_ustr(&b, prog);
        for (sal_Int32 i = 0; i < b.len; ++i)
            if (b.p[i] >= 'a' && b.p[i] <= 'z') b.p[i] = (sal_Unicode)(b.p[i] - 32);
        logf_("getDisplayFunctionName(%s)", ascii(prog, nm, sizeof nm));
        ret_wbuf(pReturn, &b);
    }
    else if (IS("getFunctionDescription"))
    {
        WBuf b = { 0 };
        wb_ascii(&b, "CallFromODS binary-UNO C test: ");
        wb_ustr(&b, *(rtl_uString **)pArgs[0]);
        ret_wbuf(pReturn, &b);
    }
    else if (IS("getDisplayArgumentName") || IS("getArgumentDescription"))
    {
        WBuf b = { 0 };
        wb_ascii(&b, "arg");
        wb_int(&b, *(sal_Int32 *)pArgs[1] + 1);
        ret_wbuf(pReturn, &b);
    }
    else if (IS("getProgrammaticCategoryName") || IS("getDisplayCategoryName"))
        ret_ascii(pReturn, "Add-In");
    /* XLocalizable */
    else if (IS("setLocale")) { /* ignored */ }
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
    /* XCTest: named functions */
    else if (IS("cTest"))
    {
        double x = *(double *)pArgs[0];
        logf_("cTest %g", x);
        *(double *)pReturn = x + 1.0;
    }
    else if (IS("cEcho"))
    {
        WBuf b = { 0 };
        describe_any(&b, (const uno_Any *)pArgs[0]);
        logf_("cEcho");
        ret_wbuf(pReturn, &b);
    }
    else if (IS("cVarargs"))
    {
        WBuf b = { 0 };
        const uno_Sequence *s = *(uno_Sequence **)pArgs[1];
        const uno_Any *e = (const uno_Any *)s->elements;
        wb_ascii(&b, "fn=");
        wb_ustr(&b, *(rtl_uString **)pArgs[0]);
        wb_ascii(&b, " n=");
        wb_int(&b, s->nElements);
        for (sal_Int32 i = 0; i < s->nElements; ++i)
        {
            wb_ascii(&b, " ");
            describe_any(&b, &e[i]);
        }
        logf_("cVarargs n=%d", (int)s->nElements);
        ret_wbuf(pReturn, &b);
    }
    /* XCTest: anything named dyn* is handled generically */
    else if (ustr_starts(name, "dyn"))
    {
        logf_("dynamic dispatch: %s (%d params)", ascii(name, nm, sizeof nm), (int)m->nParams);
        dispatch_dynamic(m, pReturn, pArgs);
    }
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
    o->iface.acquire = addin_acquire;
    o->iface.release = addin_release;
    o->iface.pDispatcher = addin_dispatch;
    o->refcount = 1;  /* returned acquired */
    logf_("CTestAddIn constructed");
    return &o->iface;
}

static void SAL_CALL factory_dispatch(uno_Interface *pThis, const typelib_TypeDescription *pMember,
                                      void *pReturn, void *pArgs[], uno_Any **ppException)
{
    *ppException = NULL;
    char nm[256];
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
    {
        logf_("factory: unknown method %s", ascii(pMember->pTypeName, nm, sizeof nm));
        ret_default(pReturn, m->pReturnTypeRef);
    }
}

static CObj g_factory = { { factory_acquire, factory_release, factory_dispatch }, 1 };

/* ------------------------------------------------------- component exports */
CTEST_EXPORT void SAL_CALL component_getImplementationEnvironment(
    const char **ppEnvTypeName, uno_Environment **ppEnv)
{
    (void)ppEnv;
    *ppEnvTypeName = "uno";   /* binary UNO: no C++ ABI involved */
}

CTEST_EXPORT void *SAL_CALL component_getFactory(
    const char *pImplName, void *pServiceManager, void *pRegistryKey)
{
    (void)pServiceManager;
    (void)pRegistryKey;
    logf_("component_getFactory(%s)", pImplName ? pImplName : "(null)");
    if (!pImplName || strcmp(pImplName, IMPL_NAME) != 0)
        return NULL;
    if (!resolve())
    {
        logf_("resolve() failed: sal3/cppu3 functions not found");
        return NULL;
    }
    return &g_factory.iface;
}
