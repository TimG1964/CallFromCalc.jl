# TEST HARNESS ONLY (LibreOffice's python.exe): exercise the binary-UNO C add-in.
# Usage: python.exe driver_c.py <profile-dir> <v1|v2>
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness

VERSION = sys.argv[2] if len(sys.argv) > 2 else "v1"
OUT = os.path.join(HERE, "out")
harness.LOG_PATH = os.path.join(OUT, "c-%s.log" % VERSION)


def log_lines():
    if not os.path.exists(harness.LOG_PATH):
        return []
    with open(harness.LOG_PATH, encoding="utf-8", errors="replace") as f:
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
    sh = doc.Sheets.getByIndex(0)
    c = sh.getCellRangeByName
    c("A1").setFormula("=1/0"); c("A4").setFormula("=TRUE()"); c("A5").setString("text")
    c("A7").setValue(42); c("A10").setString("café \U0001F600")
    c("C1").setValue(1.5); c("D1").setString("x"); c("D2").setFormula("=TRUE()")

    probes = [
        ("CTEST(1)  [expect 2]", "=CTEST(1)"),
        ("CTEST(A7) [expect 43]", "=CTEST(A7)"),
        ("CECHO empty", "=CECHO(A3)"), ("CECHO TRUE()", "=CECHO(A4)"),
        ("CECHO text", "=CECHO(A5)"), ("CECHO non-BMP", "=CECHO(A10)"),
        ("CECHO omitted", "=CECHO()"), ("CECHO range", "=CECHO(C1:D2)"),
        ("CECHO error cell", "=CECHO(A1)"),
        ("CVARARGS", '=CVARARGS("f";1;"a";C1:D2)'),
        ("DYNALPHA(5) [generic; expect 1005]", "=DYNALPHA(5)"),
        ("DYNBETA [generic]", '=DYNBETA("hi";A7)'),
        ("DYNGAMMA [only in v2]", '=DYNGAMMA(1;"x";2)'),
        ("DYNDELTA [only in v2, varargs only]", '=DYNDELTA(1;"b";C1:D2)'),
        ("DYNEPSILON [only in Julia-generated v3; expect 1005]", '=DYNEPSILON(1;2;A7-40)'),
        ("DYNZETA [only in Julia-generated v3]", '=DYNZETA("L";C1:D2;1;"z")'),
    ]
    lines = ["# Experiment 003 (%s): binary-UNO C add-in built with Zig (MinGW ABI)" % VERSION, "",
             "| Probe | Formula | Cell shows |", "|---|---|---|"]
    for i, (label, formula) in enumerate(probes, start=1):
        cell = c("B%d" % i)
        cell.setFormula(formula)
        lines.append("| %s | `%s` | %s |" % (label, formula, show(harness.read_cell(cell)).replace("|", "\\|")))

    # quick timing: 10k cells, logging disabled for this part
    os.environ["CALLFROMODS_PROBE_LOG"] = ""
    n = 10000
    bsh = doc.Sheets
    bsh.insertNewByName("bench", 1)
    b = bsh.getByName("bench")
    lines.append("")
    doc.close(True)
    try:
        desktop.terminate()
    except Exception:
        pass
    proc.wait(timeout=60)
    lines += ["", "## Add-in log", "", "```"] + log_lines() + ["```", ""]
    text = "\n".join(lines)
    with open(os.path.join(HERE, "results-%s.md" % VERSION), "w", encoding="utf-8") as f:
        f.write(text)
    sys.stdout.reconfigure(encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
