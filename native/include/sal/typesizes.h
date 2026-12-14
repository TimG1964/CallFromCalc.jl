/*
 * CallFromCalc: a portable replacement for the LibreOffice SDK's sal/typesizes.h, which the
 * SDK generates for one platform (it says sizeof(long) is 4 on Windows, 8 elsewhere). These
 * values come from the compiler instead (GCC and Clang predefine __SIZEOF_*__), so the vendored
 * headers in this folder serve every platform. Not part of LibreOffice.
 */
#ifndef CONFIG_TYPESIZES_H
#define CONFIG_TYPESIZES_H

#if !defined(__SIZEOF_LONG__) || !defined(__SIZEOF_POINTER__)
#error "CallFromCalc's sal/typesizes.h needs a GCC- or Clang-compatible compiler"
#endif

#define SAL_TYPES_ALIGNMENT2 2
#define SAL_TYPES_ALIGNMENT4 4
#define SAL_TYPES_ALIGNMENT8 8
#define SAL_TYPES_SIZEOFSHORT __SIZEOF_SHORT__
#define SAL_TYPES_SIZEOFINT __SIZEOF_INT__
#define SAL_TYPES_SIZEOFLONG __SIZEOF_LONG__
#define SAL_TYPES_SIZEOFLONGLONG __SIZEOF_LONG_LONG__
#define SAL_TYPES_SIZEOFPOINTER __SIZEOF_POINTER__

#endif
