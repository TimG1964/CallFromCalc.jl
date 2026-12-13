@echo off
rem Compile jltest.cxx into jltest.uno.dll with MSVC (x64).
rem Usage: compile_msvc.bat <sdk-dir> <generated-headers-dir> <out-dir> <source>
setlocal
set SDK=%~1
set GEN=%~2
set OUT=%~3
set SRC=%~4

set "PATH=C:\Program Files (x86)\Microsoft Visual Studio\Installer;%PATH%"
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul || exit /b 1

cl /nologo /c /EHsc /MD /O2 /std:c++20 /Zc:__cplusplus /permissive- /W3 ^
   /DWIN32 /DWNT /DCPPU_ENV=mscx /D_CRT_SECURE_NO_WARNINGS /wd4275 ^
   /I"%SDK%\include" /I"%GEN%" ^
   /Fo"%OUT%\jltest.obj" "%SRC%" || exit /b 1

link /nologo /DLL /OUT:"%OUT%\jltest.uno.dll" "%OUT%\jltest.obj" ^
   /LIBPATH:"%SDK%\lib" isal.lib icppu.lib icppuhelper.lib || exit /b 1

dumpbin /nologo /exports "%OUT%\jltest.uno.dll" | findstr /i component_
dumpbin /nologo /dependents "%OUT%\jltest.uno.dll" | findstr /i ".dll"
