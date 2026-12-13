# CallFromODS security model

Status: 13 Dec 2026, version 0.0.1. Tags: **[F]** tested or read in source; **[C]** conclusion.

## What is protected, and how

| Threat | Protection | Strength |
|---|---|---|
| Another program on the machine calls Julia | The server listens on 127.0.0.1 only. Every request must carry the session token from the port file, compared in constant time. | As strong as the port file's privacy. The file is in the user's temp folder (Windows, macOS) or `~/.cache/CallFromODS` (Linux; folder mode 0700, file 0600). Another local user who can read it can call Julia. [F] |
| A web page in a browser calls Julia (DNS rebinding, cross-site POST) | Requests with an `Origin` header are refused. The `Host` must be 127.0.0.1 or localhost. Only POST is accepted. | Adapted from CallFromExcel. [F, unit tests] |
| A different program takes over Julia's port after Julia exits | The add-in checks the server token in every reply. | [F] |
| A stale port file sends calls to the wrong place | Connecting fails (the port is closed), and the add-in starts a new Julia (when configured) after deleting the stale file. | [F, Phase 5 test] |
| Julia started by the add-in outlives LibreOffice | A watchdog exits Julia when the LibreOffice process ends. | [F, Phase 5 test] |
| The add-in loads untrusted code | The add-in runs only the Julia named in its settings (written by `install`), which are inside the user's LibreOffice profile. | Anyone who can write to the profile can already run code as the user. [C] |

## What is not protected: documents are code

- **Opening a document can run Julia code.** A cell such as `=JLEVAL("run(`…`)")` or `=JLCALL("rm"; "…")` runs arbitrary code with the user's rights whenever it is calculated.
- **LibreOffice's macro security does not apply** to add-in functions [C].
- **When that happens:**
  - Calc's default for ODF files is not to recalculate on load, so cached values show at first. Any later edit, F9, or Ctrl+Shift+F9 runs the formulas [C].
  - Cells whose function returned an asynchronous result are recalculated on load (Calc marks them `ONLOAD_LENIENT`) [F, source].
  - If Julia isn't running and the add-in is set to start it, opening such a document starts Julia.

This is the same exposure CallFromExcel has, and CallFromExcel's author documents it ("Untrusted workbooks can run Julia code" in its `Enhancements.md`).

**Advice for users:**
- Open documents that use CallFromODS only from sources you trust, as you would scripts.
- With `install(launch=false)`, Julia runs only when you start it.
- Keep the functions documents need behind `@calc` names rather than `JLEVAL`.

## Possible future controls

- **A switch to turn off `JLEVAL`/`JLCALL`**, so that only exposed functions can be called. This is easy (Julia side) and was planned for v1 [C].
- **Trusted documents.** The add-in's hidden first argument is the calling document's model [F, source], so it can read the document's URL. Julia could then refuse calls from documents outside trusted folders, or ask once per document. This needs a decision on the user experience.
- **Named pipes or Unix sockets** instead of TCP would replace the token check with operating-system permissions. They were deferred; see `phase5-results.md`.
