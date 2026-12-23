# Attaching to a running Julia session

Normally Calc starts its own Julia process, which has no window, at the first call. If you'd rather use a Julia session you already have open - for example one running inside VS Code, where you can set breakpoints and step through code - you can have that session serve Calc instead. Run this in it before Calc first calls Julia:

```julia
using CallFromCalc
serve()
```

The session then echoes each expression from Calc, and its result, in the REPL - since seeing each call arrive is what you want when attached like this for interactive debugging. Use `serve(false)` to keep the REPL quiet, or [`display_results`](@ref) to change it later. Define or include your functions in the same session: the [startup file](@ref startup-file) is only for a Julia that Calc starts.

[`serve`](@ref) writes a small file, in a folder that the add-in watches, saying how to reach the session, and the add-in connects to it at the first call. It then stays connected, so if Calc has already called another Julia, run `serve()` and restart LibreOffice to change to this one.

If you always want to start Julia yourself, install with `CallFromCalc.installme(launch=false)`, and Calc will never start one. Formulas then show `#JULIA: not connected` until you run `serve()`. A Flatpak LibreOffice always works this way.

Other functions for managing a session started this way:
* [`stop_server()`](@ref stop_server) stops the session serving Calc, without closing Julia itself.
* [`server_status()`](@ref server_status) says whether this session is serving, on which port, and whether it echoes calls.
* [`answer_again()`](@ref answer_again) repeats the last call - see [Debugging](debugging.md).
* [`CallFromCalc.status()`](@ref CallFromCalc.status) reports which LibreOffice was found, which version of the extension is installed, whether it registers the functions exposed in this session, and whether this session is serving.

When LibreOffice closes, a session attached with `serve` stays open and goes on serving, so it is ready when you open LibreOffice again. (A Julia that Calc started exits instead.)
