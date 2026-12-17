# Recording the documentation's GIFs

On Windows, with LibreOffice and Julia 1.11 or later, from the repository root:

```
julia --project=docs/gifs -e "using Pkg; Pkg.instantiate()"
julia --project=docs/gifs docs/gifs/record.jl demo
```

Give one or more names from `demos.jl`, `birthday` for the screenshot, or `all`. The results go to `images/`.

**While it records, leave the keyboard and mouse alone.** The recorder types into real windows, and captures the top left part of the screen. It stops if a window of another program comes to the front.

- `demos.jl`: for each GIF, the prepared spreadsheet and what is typed. To change a demo, edit this.
- `functions.jl`: the startup file, with the functions the demos call by name.
- `record.jl`: opens the windows, types, records with ffmpeg, and makes the GIF.
- `sheets.jl`, `win32.jl`: writing spreadsheets, and the Windows calls.

LibreOffice runs with a profile of its own, in the temp folder (or `CALLFROMCALC_GIF_DIR`), so your settings and your installed extension aren't touched. Delete that folder to have it made again, as you must after changing `functions.jl`. The profile sets `;` as the separator between arguments, so that the demos look like the formulas in the text.

The demos and the method are adapted from CallFromExcel.jl's `CallFromExcel-GIFMaker.xlsm`, by Philip Swannell.
