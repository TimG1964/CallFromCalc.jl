# TEST HARNESS ONLY (LibreOffice's python.exe): exercise the native C++ add-in.
# Usage: python.exe driver_cpp.py <profile-dir>
import os
import re
import sys
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness  # start_office(), prop(), url(), read_cell(), ERRORS

OUT = os.path.join(HERE, "out")
harness.LOG_PATH = os.path.join(OUT, "cpp.log")
ODS = os.path.join(OUT, "jltest-result.ods")


def log_lines():
    if not os.path.exists(harness.LOG_PATH):
        return []
    with open(harness.LOG_PATH, encoding="utf-8") as f:
        return f.read().splitlines()


def show(r):
    if r["error"]:
        return "ERROR %d %s" % (r["error"], r["error_name"])
    return "%s %r" % (r["result_type"], r["string"])


def main():
    os.makedirs(OUT, exist_ok=True)
    if os.path.exists(harness.LOG_PATH):
        os.remove(harness.LOG_PATH)
    proc, ctx = harness.start_office()
    desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
    doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
    doc.storeAsURL(harness.url(ODS), (harness.prop("FilterName", "calc8"),))
    sh = doc.Sheets.getByIndex(0)
    c = sh.getCellRangeByName
    lines = ["# Experiment 002: native C++ add-in results", ""]

    # inputs, as in experiment 001
    c("A1").setFormula("=1/0"); c("A2").setFormula("=NA()")
    c("A4").setFormula("=TRUE()"); c("A5").setString("text"); c("A6").setFormula("=DATE(2026;1;1)")
    c("A7").setValue(42); c("A8").setFormula('=""'); c("A10").setString("café \U0001F600")
    c("C1").setValue(1.5); c("D1").setString("x"); c("D2").setFormula("=TRUE()")

    probes = [
        ("JLTEST(1)  [success criterion: 2]", "=JLTEST(1)"),
        ("JLTEST(A7)", "=JLTEST(A7)"),
        ("JLTEST(\"text\")", '=JLTEST("text")'),
        ("CPPTYPE #DIV/0!", "=CPPTYPE(A1)"), ("CPPTYPE #N/A", "=CPPTYPE(A2)"),
        ("CPPTYPE empty", "=CPPTYPE(A3)"), ("CPPTYPE TRUE()", "=CPPTYPE(A4)"),
        ("CPPTYPE text", "=CPPTYPE(A5)"), ("CPPTYPE date", "=CPPTYPE(A6)"),
        ("CPPTYPE =\"\"", "=CPPTYPE(A8)"), ("CPPTYPE non-BMP", "=CPPTYPE(A10)"),
        ("CPPTYPE omitted", "=CPPTYPE()"), ("CPPTYPE range", "=CPPTYPE(C1:D2)"),
        ("CPPARRAY C1:D2", "=CPPARRAY(C1:D2)"),
        ("CPPVARARGS", '=CPPVARARGS("f";1;"a";C1:D2)'),
        ("CPPRETURN bool true", "=CPPRETURN(0)"), ("CPPRETURN bool false", "=CPPRETURN(1)"),
        ("CPPRETURN void", "=CPPRETURN(2)"), ("CPPRETURN double 1", "=CPPRETURN(3)"),
        ("CPPTHREAD (1st)", "=CPPTHREAD(1)"), ("CPPTHREAD (2nd)", "=CPPTHREAD(2)"),
        ("CPPDOCURL()", "=CPPDOCURL()"),
    ]
    lines += ["| Probe | Formula | Cell shows | Add-in log |", "|---|---|---|---|"]
    for i, (label, formula) in enumerate(probes, start=1):
        target = c("B%d" % i)
        before = len(log_lines())
        target.setFormula(formula)
        r = harness.read_cell(target)
        called = [l.split("] ", 1)[1] for l in log_lines()[before:]]
        lines.append("| %s | `%s` | %s | %s |" % (
            label, formula, show(r).replace("|", "\\|"),
            "; ".join(called).replace("|", "\\|") if called else "**not called**"))

    # push from a std::thread
    c("E1").setFormula('=CPPVOLATILE("n")')
    first = c("E1").getString()
    time.sleep(3.5)
    lines += ["", "## XVolatileResult pushed from a std::thread", "",
              "- initial: %r, after 3.5 s: %r" % (first, c("E1").getString())]

    # benchmark: 10,000 cells calling JLTEST, recalculated by calculateAll()
    bench = doc.Sheets
    bench.insertNewByName("bench", 1)
    bsh = bench.getByName("bench")
    n = 10000
    bsh.getCellRangeByName("A1:A%d" % n).setFormulaArray(tuple(("=JLTEST(%d)" % i,) for i in range(n)))
    ok = bsh.getCellByPosition(0, n - 1).getValue() == n  # forces evaluation
    times = []
    for _ in range(3):
        t0 = time.perf_counter()
        doc.calculateAll()
        times.append(time.perf_counter() - t0)
    lines += ["", "## Benchmark", "",
              "- %d cells `=JLTEST(i)`, last value correct: %s" % (n, ok),
              "- `calculateAll()` times (s): %s -> about %.1f microseconds per cell "
              "(includes the other cells and the UNO round trip from this script)"
              % (", ".join("%.3f" % t for t in times), min(times) / n * 1e6)]

    doc.store()
    with zipfile.ZipFile(ODS) as z:
        content = z.read("content.xml").decode("utf-8")
    stored = sorted(set(re.findall(r'table:formula="(of:=ORG\.JULIALANG[^"(]*)', content)))
    lines += ["", "## Stored names in content.xml", ""] + ["- `%s`" % s for s in stored]

    doc.close(True)
    try:
        desktop.terminate()
    except Exception:
        pass
    proc.wait(timeout=60)

    log = log_lines()
    lines += ["", "## Listener events in the log", "", "```"]
    lines += [l for l in log if "volatile" in l or "constructed" in l]
    lines += ["```", ""]
    text = "\n".join(lines)
    with open(os.path.join(HERE, "results.md"), "w", encoding="utf-8") as f:
        f.write(text)
    sys.stdout.reconfigure(encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
