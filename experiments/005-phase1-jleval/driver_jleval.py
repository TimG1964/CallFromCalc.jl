# TEST HARNESS ONLY (never shipped): Phase 1 end-to-end checks of =JLEVAL(...).
#
# Starts Julia running CallFromODS.serve() and a headless LibreOffice on an isolated profile
# (with the CallFromODS extension already installed by CallFromODS.install(profile=...)), then:
#   1. values: numbers, strings (incl. non-BMP), booleans, nothing, NaN/Inf, errors, state
#   2. kill Julia -> "#JULIA: not connected", and how long a recalculation takes
#   3. restart Julia (new port and tokens) -> cells work again without restarting LibreOffice
#   4. latency: 10k cells of =JLEVAL("1+<i>"), calculateAll
#
# Usage: python.exe driver_jleval.py <profile-dir> <comms-dir> [n-bench]
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness  # noqa: E402

COMMS = sys.argv[2]
NBENCH = int(sys.argv[3]) if len(sys.argv) > 3 else 10000
PKG = os.path.abspath(os.path.join(HERE, "..", "..", "CallFromODS.jl"))
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)
os.makedirs(COMMS, exist_ok=True)
os.environ["CALLFROMODS_COMMS_DIR"] = COMMS
os.environ["CALLFROMODS_LOG"] = os.path.join(OUT, "native.log")
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
PORTFILE = os.path.join(COMMS, "Port.txt")


def start_julia():
    if os.path.exists(PORTFILE):
        os.remove(PORTFILE)
    julia = shutil.which("julia")
    code = "using CallFromODS; serve(); while true; sleep(1); end"
    log = open(os.path.join(OUT, "julia.log"), "ab")
    proc = subprocess.Popen([julia, "--project=" + PKG, "--startup-file=no", "-e", code],
                            stdout=log, stderr=subprocess.STDOUT)
    for _ in range(240):
        if os.path.exists(PORTFILE):
            return proc
        time.sleep(0.25)
    proc.kill()
    raise RuntimeError("Julia server did not start")


def show(cell):
    r = harness.read_cell(cell)
    if r["error"]:
        return "ERROR %d %s" % (r["error"], r["error_name"])
    return "%s %r" % (r["result_type"], r["value"] if r["result_type"] == "VALUE" else r["string"])


CASES = [
    ('"1+1"', "VALUE 2.0"),
    ('"0.1+0.2"', "VALUE 0.30000000000000004"),
    ('"2^62"', "VALUE 4.611686018427388e+18"),
    ('"""hello"""', "STRING 'hello'"),
    ('"""h\u00e9llo \u4e16\u754c \U0001F600"""', "STRING 'h\u00e9llo \u4e16\u754c \U0001F600'"),
    ('"repeat(""x"", 3)"', "STRING 'xxx'"),
    ('"true"', "VALUE 1.0"),
    ('"nothing"', "STRING ''"),
    ('"1/0"', "ERROR 503 #NUM!"),
    ('"NaN"', "ERROR 32767 #N/A (NoValue)"),
    ('"[1,2]"', None),                            # shown as text for now (arrays: Phase 2)
    ('"sqrt(-1)"', None),                         # "#JULIA: DomainError ..."
    ('"this is not julia"', None),                # parse error
    ('"cfo_x = 41"', "VALUE 41.0"),
    ('"cfo_x + 1"', "VALUE 42.0"),                # state persists between calls
    ('"f_cfo(x) = 2x; f_cfo(21)"', "VALUE 42.0"),  # world age: a new method is callable
]


def check_cases(sh, label):
    ok = True
    print("--", label)
    for i, (arg, expect) in enumerate(CASES):
        c = sh.getCellByPosition(0, i)
        c.setFormula("=JLEVAL(%s)" % arg)
    for i, (arg, expect) in enumerate(CASES):
        got = show(sh.getCellByPosition(0, i))
        flag = "  " if expect is None else ("ok" if got == expect else "XX")
        ok &= flag != "XX"
        print("%s JLEVAL(%s) -> %s%s" % (flag, arg, got, "" if flag != "XX" else "   expected " + expect))
    return ok


def timed_recalc(doc):
    t0 = time.perf_counter()
    doc.calculateAll()
    return time.perf_counter() - t0


def main():
    julia = start_julia()
    office, ctx = harness.start_office()
    try:
        desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
        doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
        sh = doc.Sheets.getByIndex(0)
        ok = check_cases(sh, "1. values")

        print("-- 2. kill Julia")
        julia.kill()
        julia.wait()
        dt = timed_recalc(doc)
        got = show(sh.getCellByPosition(0, 0))
        print("   after kill: A1 -> %s; calculateAll over %d cells took %.3f s" % (got, len(CASES), dt))
        ok &= got.startswith("STRING '#JULIA: not connected")
        dt = timed_recalc(doc)
        print("   second recalculation (fail-fast window): %.3f s" % dt)

        print("-- 3. restart Julia")
        julia = start_julia()
        dt = timed_recalc(doc)
        got = show(sh.getCellByPosition(0, 0))
        print("   after restart: A1 -> %s (recalc %.3f s)" % (got, dt))
        ok &= got == "VALUE 2.0"
        ok &= check_cases(sh, "3b. values in the new session")
        sh.getCellRangeByName("A1:A100").clearContents(1023)

        print("-- 4. latency, n=%d" % NBENCH)
        rng = sh.getCellRangeByName("A1:A%d" % NBENCH)
        rng.setFormulaArray(tuple(('=JLEVAL("1+%d")' % i,) for i in range(NBENCH)))
        last = sh.getCellByPosition(0, NBENCH - 1)
        print("   last cell:", show(last))
        times = [timed_recalc(doc) for _ in range(3)]
        best = min(times)
        print("   calculateAll: %s s -> best %.1f us/cell" % (", ".join("%.3f" % t for t in times), best / NBENCH * 1e6))
        same = sh.getCellRangeByName("B1:B%d" % NBENCH)
        rng.clearContents(1023)
        same.setFormulaArray(tuple(('=JLEVAL("1+1")',) for _ in range(NBENCH)))
        times = [timed_recalc(doc) for _ in range(3)]
        print("   identical =JLEVAL(\"1+1\") x%d: best %.1f us/cell" % (NBENCH, min(times) / NBENCH * 1e6))
        doc.close(True)
        print("RESULT:", "PASS" if ok else "FAIL")
    finally:
        try:
            desktop.terminate()
        except Exception:
            pass
        office.wait(timeout=60)
        julia.kill()


if __name__ == "__main__":
    main()
