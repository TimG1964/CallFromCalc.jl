# Vendored LibreOffice SDK headers

The C headers that `callfromcalc.c` includes, copied unchanged from the LibreOffice 26.8.3.1 SDK
(`sdk/include`), so that the add-in builds without the SDK, on any platform and in
BinaryBuilder. They declare LibreOffice's binary-UNO C ABI (`sal`, `rtl`, `typelib`, `uno`),
which is stable across releases.

Licence: Mozilla Public License 2.0 (see the header of each file; https://mozilla.org/MPL/2.0/).
MPL-2.0 is file-level copyleft: these files stay under MPL-2.0, and they are distributed here
unmodified. The rest of CallFromCalc is under its own licence.

Exception: `sal/typesizes.h` is CallFromCalc's own (the SDK's copy is generated for one
platform; this one takes the sizes from the compiler).

To refresh: copy the same files from a newer SDK's `include` folder, except `sal/typesizes.h`.
