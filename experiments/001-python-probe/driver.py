# Phase 0 probe driver (TEST HARNESS ONLY - run with LibreOffice's bundled python.exe).
#
# Starts a headless soffice on an isolated profile (where build.sh installed the
# probe extension), enters probe formulas, recalculates, reads the results, saves
# the document and inspects how the formulas are stored in content.xml, then
# writes results.md next to this file.
#
# Usage: python.exe driver.py <profile-dir>

import os
import re
import sys
import time
import zipfile
import subprocess

import uno
from com.sun.star.beans import PropertyValue
from com.sun.star.connection import NoConnectException

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "out")
PROFILE_DIR = sys.argv[1]
# LibreOffice's program folder: LO_PROGRAM, else that of the Python running this (LibreOffice's
# own Python on Windows; on macOS and with a system Python on Linux, set LO_PROGRAM).
LO_PROGRAM = os.environ.get("LO_PROGRAM") or os.path.dirname(sys.executable)
PORT = 2399
LOG_PATH = os.path.join(OUT, "probe.log")
ODS_PATH = os.path.join(OUT, "probe-result.ods")

ERRORS = {  # Calc FormulaError codes we may meet
    501: "Err:501 invalid char", 502: "Err:502 invalid argument", 503: "#NUM!",
    504: "Err:504 param list", 507: "Err:507 missing pair", 508: "Err:508 missing bracket",
    509: "Err:509 missing operator", 511: "Err:511 missing variable", 519: "#VALUE!",
    522: "Err:522 circular", 523: "Err:523 no convergence", 524: "#REF!",
    525: "#NAME?", 532: "#DIV/0!", 32767: "#N/A (NoValue)",
}


def prop(name, value):
    p = PropertyValue()
    p.Name = name
    p.Value = value
    return p


def url(path):
    return uno.systemPathToFileUrl(os.path.abspath(path))


def start_office():
    env = dict(os.environ)
    env["CALLFROMODS_PROBE_LOG"] = LOG_PATH
    args = [
        os.path.join(LO_PROGRAM, "soffice.exe" if os.name == "nt" else "soffice"),
        "-env:UserInstallation=" + url(PROFILE_DIR),
        "--headless", "--invisible", "--norestore", "--nologo", "--nodefault",
        "--accept=socket,host=127.0.0.1,port=%d;urp;" % PORT,
    ]
    proc = subprocess.Popen(args, env=env)
    local = uno.getComponentContext()
    resolver = local.ServiceManager.createInstanceWithContext(
        "com.sun.star.bridge.UnoUrlResolver", local)
    for _ in range(120):
        try:
            ctx = resolver.resolve(
                "uno:socket,host=127.0.0.1,port=%d;urp;StarOffice.ComponentContext" % PORT)
            return proc, ctx
        except NoConnectException:
            time.sleep(0.5)
    proc.kill()
    raise RuntimeError("soffice did not start")


def read_cell(cell):
    err = cell.getError()
    ftype = cell.FormulaResultType2  # com.sun.star.sheet.FormulaResult: 1 VALUE, 2 STRING, 4 ERROR
    return {
        "formula": cell.getFormula(),
        "error": err,
        "error_name": ERRORS.get(err, "") if err else "",
        "string": cell.getString(),
        "value": cell.getValue(),
        "result_type": {1: "VALUE", 2: "STRING", 4: "ERROR"}.get(ftype, str(ftype)),
    }


def set_addin_formula(cell, display, prog, args):
    """Try the display name first; fall back to the programmatic name."""
    f = "=%s(%s)" % (display, args) if args is not None else "=%s()" % display
    cell.setFormula(f)
    used = "display"
    if cell.getError() == 525:
        f = "=org.julialang.callfromods.probe.ProbeAddIn.%s(%s)" % (prog, args or "")
        cell.setFormula(f)
        used = "programmatic"
    return f, used


def log_lines():
    if not os.path.exists(LOG_PATH):
        return []
    with open(LOG_PATH, encoding="utf-8") as fh:
        return fh.read().splitlines()


def main():
    os.makedirs(OUT, exist_ok=True)
    if os.path.exists(LOG_PATH):
        os.remove(LOG_PATH)
    proc, ctx = start_office()
    smgr = ctx.ServiceManager
    desktop = smgr.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
    doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (prop("Hidden", True),))
    # Save first so the document has a URL (for the PROBEDOC test).
    doc.storeAsURL(url(ODS_PATH), (prop("FilterName", "calc8"),))
    sh = doc.Sheets.getByIndex(0)
    cell = sh.getCellRangeByName
    rows = []  # (section, label, cell name, formula, used-name, log lines produced, result)

    # ---- inputs (column A) ----
    cell("A1").setFormula("=1/0")
    cell("A2").setFormula("=NA()")
    # A3 left empty
    cell("A4").setFormula("=TRUE()")
    cell("A5").setString("text")
    cell("A6").setFormula("=DATE(2026;1;1)")
    cell("A7").setValue(42)
    cell("A8").setFormula('=""')
    cell("A9").setFormula("=1=1")
    cell("A10").setString("caf\u00e9 \U0001F600")  # non-BMP char: UTF-16 surrogate pair
    # mixed range for PROBEARRAY: A1:A10 plus a small block
    cell("C1").setValue(1.5)
    cell("D1").setString("x")
    # C2 empty
    cell("D2").setFormula("=TRUE()")

    def run(section, label, target, display, prog, args):
        before = len(log_lines())
        # setFormula recalculates the new cell immediately (AutoCalculate is on);
        # calculateAll() would re-call every earlier probe and pollute the log.
        f, used = set_addin_formula(cell(target), display, prog, args)
        after = log_lines()[before:]
        rows.append((section, label, target, f, used, after, read_cell(cell(target))))

    # Q: what arrives for each input kind? Are error cells passed at all?
    for i, label in enumerate(["#DIV/0! cell", "#N/A cell", "empty cell", "TRUE()", "text",
                               "DATE(2026;1;1)", "42", 'formula ""', "=1=1",
                               "non-BMP text"], start=1):
        run("input", label, "B%d" % i, "PROBETYPE", "probeType", "A%d" % i)
    run("input", "literal TRUE()", "B11", "PROBETYPE", "probeType", "TRUE()")
    run("input", "literal string", "B12", "PROBETYPE", "probeType", '"lit"')
    run("input", "omitted argument", "B13", "PROBETYPE", "probeType", "")
    run("input", "range C1:D2 by value", "B14", "PROBEARRAY", "probeArray", "C1:D2")
    run("input", "range containing error A1:A2", "B15", "PROBEARRAY", "probeArray", "A1:A2")
    run("input", "single cell to sequence", "B16", "PROBEARRAY", "probeArray", "A7")
    run("input", "range into any param", "B17", "PROBETYPE", "probeType", "C1:D2")

    # Q: varargs
    run("varargs", "no extra args", "B20", "PROBEVARARGS", "probeVarargs", '"f"')
    run("varargs", "3 extra args", "B21", "PROBEVARARGS", "probeVarargs", '"f";1;"a";C1:D2')
    run("varargs", "30 extra args", "B22", "PROBEVARARGS", "probeVarargs",
        '"f";' + ";".join(str(i) for i in range(30)))
    run("varargs", "error cell among args", "B23", "PROBEVARARGS", "probeVarargs", '"f";1;A1')

    # Q: hidden XPropertySet - can we see the document URL?
    run("context", "hidden XPropertySet", "B25", "PROBEDOC", "probeDoc", "1")

    # Q: return values
    for k, label in enumerate(["true", "false", "void", "empty string", "int 42", "NaN", "Inf"]):
        run("return", label, "B%d" % (27 + k), "PROBERETURN", "probeReturn", str(k))

    # Q: exceptions -> Calc errors
    for k, label in enumerate(["IllegalArgumentException", "RuntimeException",
                               "Python ValueError", "NoConvergenceException"]):
        run("raise", label, "B%d" % (35 + k), "PROBERAISE", "probeRaise", str(k))

    # Q: naming
    run("naming", "dotted display name JL.DOTNAME", "B40", "JL.DOTNAME", "probeDotName", None)

    # Q: array results - array formula vs plain formula (spill?)
    rng = sh.getCellRangeByName("F1:G3")
    rng.setArrayFormula("=PROBEMATRIX(3;2)")
    doc.calculateAll()
    array_formula = [[read_cell(sh.getCellByPosition(c, r)) for c in range(5, 7)] for r in range(0, 3)]
    cell("I1").setFormula("=PROBEMATRIX(3;2)")
    doc.calculateAll()
    plain_formula = [[read_cell(sh.getCellByPosition(c, r)) for c in range(8, 10)] for r in range(0, 3)]

    # Q: recalculation counts
    before = len(log_lines())
    cell("K1").setFormula("=PROBECOUNT(A7)")
    n_set = len(log_lines()) - before
    before = len(log_lines())
    doc.calculate()
    n_calc = len(log_lines()) - before
    before = len(log_lines())
    doc.calculateAll()
    n_calcall = len(log_lines()) - before
    before = len(log_lines())
    cell("A5").setString("changed unrelated")
    n_unrelated = len(log_lines()) - before
    before = len(log_lines())
    cell("A7").setValue(43)
    n_dependency = len(log_lines()) - before
    counts = dict(on_entry=n_set, calculate=n_calc, calculateAll=n_calcall,
                  unrelated_edit=n_unrelated, dependency_edit=n_dependency,
                  final_value=cell("K1").getValue())

    # Q: XVolatileResult lifetime and background push
    before = len(log_lines())
    cell("M1").setFormula('=PROBEVOLATILE("v1")')
    cell("M2").setFormula('=PROBEVOLATILE("v2")')
    cell("M3").setFormula('=PROBEVOLATILE("v2")')  # same args in two cells
    doc.calculateAll()
    v_initial = [cell(n).getString() for n in ("M1", "M2", "M3")]
    time.sleep(3.5)  # background thread pushes "updated:" after 2 s
    v_after_push = [cell(n).getString() for n in ("M1", "M2", "M3")]
    cell("M1").setString("")  # delete the formula -> removeResultListener?
    cell("M2").setFormula('=PROBEVOLATILE("v2b")')  # change the args
    time.sleep(0.5)
    v_log = log_lines()[before:]

    # Save and inspect how formulas are stored in ODF
    doc.store()
    with zipfile.ZipFile(ODS_PATH) as z:
        content = z.read("content.xml").decode("utf-8")
    stored = sorted(set(re.findall(r'table:formula="([^"]*(?:PROBE|probe|DOTNAME|DotName)[^"]*)"', content)))

    doc.close(True)
    try:
        desktop.terminate()
    except Exception:
        pass
    try:
        proc.wait(timeout=30)
    except subprocess.TimeoutExpired:
        proc.kill()

    write_report(rows, array_formula, plain_formula, counts, v_initial, v_after_push, v_log, stored)


def cellfmt(r):
    if r["error"]:
        return "ERROR %d %s" % (r["error"], r["error_name"])
    return "%s %r (value %r)" % (r["result_type"], r["string"], r["value"])


def md(s):
    return str(s).replace("|", "\\|").replace("\n", " ")


def write_report(rows, array_formula, plain_formula, counts, v_initial, v_after_push, v_log, stored):
    L = ["# Phase 0 probe results (Python test harness)", "",
         "Generated by `driver.py`. LibreOffice: see `soffice.exe` version on this machine.", "",
         "## Formula probes", "",
         "| Section | Probe | Cell | Formula | Name used | Add-in called? / what it received | Cell shows |",
         "|---|---|---|---|---|---|---|"]
    for section, label, target, f, used, logs, res in rows:
        calls = [l.split("] ", 1)[1] for l in logs if "] probe" in l or "] JL" in l]
        called = "; ".join(calls) if calls else "**not called**"
        L.append("| %s | %s | %s | `%s` | %s | %s | %s |" % (
            section, md(label), target, md(f), used, md(called), md(cellfmt(res))))
    L += ["", "## Array results", "",
          "Array formula `{=PROBEMATRIX(3;2)}` in F1:G3:", ""]
    for row in array_formula:
        L.append("- " + " / ".join(md(cellfmt(c)) for c in row))
    L += ["", "Plain formula `=PROBEMATRIX(3;2)` in I1 (does it spill into J1, I2..?):", ""]
    for row in plain_formula:
        L.append("- " + " / ".join(md(cellfmt(c)) for c in row))
    L += ["", "## Recalculation call counts (PROBECOUNT in K1, depends on A7)", "",
          "```", repr(counts), "```", "",
          "## XVolatileResult", "",
          "- Initial values M1..M3: %r" % v_initial,
          "- After 3.5 s (background push at 2 s): %r" % v_after_push, "",
          "Log (add/remove listener events):", "", "```"]
    L += v_log
    L += ["```", "", "## How the formulas are stored in content.xml", "", "```"]
    L += stored
    L += ["```", ""]
    path = os.path.join(HERE, "results.md")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(L))
    sys.stdout.reconfigure(encoding="utf-8")
    print("\n".join(L))


if __name__ == "__main__":
    main()
