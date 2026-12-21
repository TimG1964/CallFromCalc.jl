# Installation

Installation does not require admin rights on the PC.
 * Both Julia and LibreOffice must be installed on your PC.
 * Close LibreOffice.
 * Launch Julia, and copy-paste the following commands into the REPL.
   ```julia
   using Pkg
   Pkg.add(url="https://github.com/TimG1964/CallFromCalc.jl")
   using CallFromCalc
   CallFromCalc.install()

   ```
   `Pkg.add` installs the Julia package (from GitHub, as it isn't registered yet), and `CallFromCalc.install()` installs the LibreOffice extension.
 * Launch LibreOffice Calc, and type `=JLEVAL("1+1")` into a cell. The first call starts Julia, which can take several seconds, and Calc waits for it. Later calls are fast.
 * After updating CallFromCalc, close LibreOffice and run `using CallFromCalc; CallFromCalc.install()` again: the extension and the Julia package should be the same version. `CallFromCalc.status()` shows both, and which LibreOffice was found.
 * To uninstall the extension, close LibreOffice and run `using CallFromCalc; CallFromCalc.uninstall()`. The Julia package is separate: remove it with `using Pkg; Pkg.rm("CallFromCalc")`.

## [A startup file](@id startup-file)
Julia started by Calc runs in the project that was active when you ran `install`. To have your own code loaded each time, put it in a file and tell `install` where it is:

```julia
CallFromCalc.install(startup="C:/MyCode/myfunctions.jl")
```

The file can load packages and define functions, including [your own worksheet functions](own_functions.md). Give `startup` each time you run `install` or `register_functions`, as each call replaces the previous settings.

To start Julia yourself instead, use `CallFromCalc.install(launch=false)`, and see [Attaching to a running Julia session](attaching.md).

To let Calc call only your own worksheet functions, not any Julia code, add `adhoc=false`: see [Turning off ad hoc calls](@ref adhoc).

## Linux with Flatpak
A Flatpak LibreOffice can't start programs outside its sandbox, so `install` sets it up not to start Julia. Run `serve()` in a Julia session before using CallFromCalc's functions - see [Attaching to a running Julia session](attaching.md).

## [Settings](@id settings)
These environment variables are read where LibreOffice runs. You rarely need them.

|Variable|Meaning|Default|
|:-------|:------|:------|
|`CALLFROMCALC_COMMS_DIR`|The folder where Julia and the add-in find each other ("the comms folder")|Set by `install`; otherwise `@CallFromCalc` in the temp folder, or `~/.cache/CallFromCalc` on Linux|
|`CALLFROMCALC_TIMEOUT_MS`|How long a call waits for Julia|60000|
|`CALLFROMCALC_CONNECT_TIMEOUT_MS`|How long to wait for a connection to Julia|500|
|`CALLFROMCALC_LAUNCH_TIMEOUT_MS`|How long the first call waits for Julia to start|120000|
|`CALLFROMCALC_ASYNC_THREADS`|How many [asynchronous](own_functions.md#Asynchronous-functions) calls run at once|4|
|`CALLFROMCALC_ASYNC_TIMEOUT_MS`|How long an asynchronous call may take|3600000|
|`CALLFROMCALC_LOG`|A log file for the add-in|none|

## [Compatibility](@id compatibility)
CallFromCalc requires Julia 1.10 or later and LibreOffice 7.6 or later, on:
 * Windows, x86-64;
 * Linux, x86-64 (glibc), with LibreOffice installed normally or from Flathub;
 * macOS, on Apple Silicon or Intel, with LibreOffice from libreoffice.org or Homebrew.

Each is tested with a real LibreOffice, except macOS on Intel, for which the add-in is built but no longer tested. Snap and the Mac App Store edition (LibreOffice Vanilla) are sandboxed, and are not supported.
