# TEST HARNESS ONLY (never shipped): Phase 2 end-to-end checks of marshalling.
#
# Needs the CallFromODS extension installed in <profile-dir> (CallFromODS.install(profile=...)).
# Starts Julia (CallFromODS.serve()) and a headless LibreOffice, then checks:
#   1. JLEVAL regressions (Phase 1 values, now over the binary encoding)
#   2. JLCALL with scalars, ranges (types that arrive in Julia), broadcasting
#   3. array results via array formulas, NaN / errors inside arrays
#   4. dates and the document's NullDate (hidden XPropertySet argument)
#   5. throughput: 1000x1000 round trip, identity on 100k, sort on 1M
#
# Usage: python.exe driver_marshal.py <profile-dir> <comms-dir> [--no-bench]
import os
import shutil
import subprocess
import sys
import time

import uno
from com.sun.star.util import Date as UnoDate

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness  # noqa: E402

COMMS = sys.argv[2]
BENCH = "--no-bench" not in sys.argv
PKG = os.path.abspath(os.path.join(HERE, "..", "..", "CallFromODS.jl"))
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)
os.makedirs(COMMS, exist_ok=True)
os.environ["CALLFROMODS_COMMS_DIR"] = COMMS
os.environ["CALLFROMODS_LOG"] = os.path.join(OUT, "native.log")
if BENCH:
    os.environ["CALLFROMODS_TIMING"] = "1"
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
PORTFILE = os.path.join(COMMS, "Port.txt")
FAILS = []


def start_julia():
    if os.path.exists(PORTFILE):
        os.remove(PORTFILE)
    code = "using CallFromODS, Dates; serve(); while true; sleep(1); end"
    log = open(os.path.join(OUT, "julia.log"), "ab")
    proc = subprocess.Popen([shutil.which("julia"), "--project=" + PKG, "--startup-file=no", "-e", code],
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


def check(label, got, expect):
    if expect is None:
        print("   %s -> %s" % (label, got))
    elif got == expect:
        print("ok %s -> %s" % (label, got))
    else:
        print("XX %s -> %s   expected %s" % (label, got, expect))
        FAILS.append(label)


def cell_cases(sh, title, cases, col=0):
    print("--", title)
    for i, (f, _) in enumerate(cases):
        sh.getCellByPosition(col, i).setFormula(f)
    for i, (f, expect) in enumerate(cases):
        check(f, show(sh.getCellByPosition(col, i)), expect)
    sh.getCellRangeByPosition(col, 0, col, len(cases) - 1).clearContents(1023)


def array_case(sh, rng_name, formula, expect):
    rng = sh.getCellRangeByName(rng_name)
    rng.setArrayFormula(formula)
    got = [[show(rng.getCellByPosition(c, r)) for c in range(rng.Columns.Count)] for r in range(rng.Rows.Count)]
    check("{%s} in %s" % (formula, rng_name), got, expect)
    rng.clearContents(1023)


def timed(doc, reps=3):
    ts = []
    for _ in range(reps):
        t0 = time.perf_counter()
        doc.calculateAll()
        ts.append(time.perf_counter() - t0)
    return min(ts), ts


V = lambda x: "VALUE %r" % float(x)  # noqa: E731
S = lambda x: "STRING %r" % x  # noqa: E731


def main():
    julia = start_julia()
    office, ctx = harness.start_office()
    try:
        desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
        doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
        doc.Sheets.insertNewByName("Data", 1)
        sh = doc.Sheets.getByIndex(0)

        # data used by the range tests: numbers in Data.A1:B5, mixed in Data.D1:D6 (D5 empty)
        data = doc.Sheets.getByName("Data")
        data.getCellRangeByName("A1:B5").setDataArray(tuple((float(i), float(10 * i)) for i in range(1, 6)))
        data.getCellRangeByName("D1:D4").setDataArray((("x",), (2.0,), ("",), (4.0,)))
        data.getCellByPosition(3, 5).setFormula("=1=1")   # TRUE in D6
        data.getCellByPosition(5, 0).setValue(46369.0)    # F1: a number (2026-12-13 with the default null date)

        cell_cases(sh, "1. JLEVAL regressions", [
            ('=JLEVAL("1+1")', V(2)),
            ('=JLEVAL("0.1+0.2")', V(0.30000000000000004)),
            ('=JLEVAL("""héllo 世界 \U0001F600""")', S("héllo 世界 \U0001F600")),
            ('=JLEVAL("true")', V(1)),
            ('=JLEVAL("nothing")', S("")),
            ('=JLEVAL("1/0")', "ERROR 503 #NUM!"),
            ('=JLEVAL("NaN")', "ERROR 32767 #N/A (NoValue)"),
            ('=JLEVAL("ERR_VALUE")', "ERROR 519 #VALUE!"),
            ('=JLEVAL("ERR_DIV0")', "ERROR 532 #DIV/0!"),
            ('=JLEVAL("sqrt(-1)")', None),
            ('=JLEVAL("f_cfo(x) = 2x; f_cfo(21)")', V(42)),
        ])

        cell_cases(sh, "2. JLCALL scalars and ranges", [
            ('=JLCALL("+";1;2)', V(3)),
            ('=JLCALL("string";"a";1;"b")', S("a1.0b")),
            ('=JLCALL("x -> 2x";21)', V(42)),
            ('=JLCALL("isnothing";)', None),                              # omitted argument
            ('=JLCALL("sum";$Data.A1:A5)', V(15)),
            ('=JLCALL("sum";$Data.A1:B5)', V(165)),
            ('=JLCALL("string∘typeof";$Data.A1:A5)', S("Vector{Float64}")),
            ('=JLCALL("string∘typeof";$Data.A1:B5)', S("Matrix{Float64}")),
            ('=JLCALL("string∘typeof";$Data.A1:B1)', S("Matrix{Float64}")),   # a row stays 1xn
            ('=JLCALL("string∘typeof";$Data.A1)', S("Float64")),
            ('=JLCALL("string∘typeof";$Data.D1:D6)', None),            # mixed, with an empty cell
            ('=JLCALL("repr";$Data.D1:D6)', None),
            ('=JLCALL("string∘typeof";{1;2;3})', S("Matrix{Float64}")),  # inline row: ; separates columns (API grammar)
            ('=JLCALL("string∘typeof";{1|2|3})', S("Vector{Float64}")),  # inline column: | separates rows
            ('=JLCALL("length";$Data.A1:A5;$Data.A1:B5)', None),            # 2 args -> MethodError text
            ('=JLCALL("nosuchfunction";1)', None),
            ('=JLCALL("sqrt.";$Data.A1:A5)', V(1)),                         # array result: top-left in a normal cell
        ])

        print("-- 3. array results")
        array_case(sh, "A1:B3", '=JLEVAL("[1 2; 3 4; 5 6]")', [[V(1), V(2)], [V(3), V(4)], [V(5), V(6)]])
        array_case(sh, "A1:A3", '=JLEVAL("[\"\"a\"\", \"\"b\"\", \"\"c\"\"]")', [[S("a")], [S("b")], [S("c")]])
        array_case(sh, "A1:B2", '=JLEVAL("Any[1 \"\"x\"\"; nothing true]")', [[V(1), S("x")], [S(""), V(1)]])
        array_case(sh, "A1:A3", '=JLEVAL("[1.0, NaN, Inf]")', [[V(1)], ["ERROR 32767 #N/A (NoValue)"], ["ERROR 503 #NUM!"]])
        array_case(sh, "A1:A5", '=JLEVAL("Any[ERR_NA, ERR_NUM, ERR_VALUE, ERR_DIV0, NaN]")',
                   [["ERROR 32767 #N/A (NoValue)"], ["ERROR 503 #NUM!"], ["ERROR 519 #VALUE!"],
                    ["ERROR 532 #DIV/0!"], ["ERROR 32767 #N/A (NoValue)"]])
        array_case(sh, "A1:A5", '=JLCALL("sqrt.";$Data.A1:A5)', [[V(x ** 0.5)] for x in range(1, 6)])
        array_case(sh, "A1:B5", '=JLCALL("x -> 2x";$Data.A1:B5)', [[V(2 * i), V(20 * i)] for i in range(1, 6)])
        array_case(sh, "A1:A2", '=JLEVAL("(1, \"\"two\"\")")', [[V(1)], [S("two")]])
        array_case(sh, "A1:C1", '=JLEVAL("[1 2 3]")', [[V(1), V(2), V(3)]])
        array_case(sh, "A1:A4", '=JLEVAL("[1, 2]")', [[V(1)], [V(2)], ["ERROR 32767 #N/A (NoValue)"], ["ERROR 32767 #N/A (NoValue)"]])

        print("-- 4. dates and NullDate")
        cell_cases(sh, "4a. default null date 1899-12-30", [
            ('=JLEVAL("Dates.Date(2026,12,13)")', V(46369)),
            ('=JLEVAL("Dates.DateTime(2026,12,13,18)")', V(46369.75)),
            ('=JLCALL("x -> Dates.Date(1899,12,30) + Dates.Day(x)";$Data.F1)', V(46369)),
        ])
        nd = UnoDate()
        nd.Day, nd.Month, nd.Year = 1, 1, 1904
        doc.NullDate = nd
        cell_cases(sh, "4b. document null date set to 1904-01-01", [
            ('=JLEVAL("Dates.Date(2026,12,13)")', V(46369 - 1462)),
            ('=JLEVAL("Dates.Date(1904,1,2)")', V(1)),
        ])
        nd.Day, nd.Month, nd.Year = 30, 12, 1899
        doc.NullDate = nd

        if BENCH:
            bench(doc, data, sh)
        doc.close(True)
        print("RESULT:", "PASS" if not FAILS else "FAIL: %s" % FAILS)
    finally:
        try:
            desktop.terminate()
        except Exception:
            pass
        office.wait(timeout=120)
        julia.kill()


def bench(doc, data, sh):
    print("-- 5. throughput (calculateAll, best of 3)")
    big = doc.Sheets.getByName("Data")
    # 1000 x 1000 numbers in Data.H1:ALS1000
    t0 = time.perf_counter()
    src = big.getCellRangeByName("H1:ALS1000")
    src.setDataArray(tuple(tuple(float(r * 1000 + c) for c in range(1000)) for r in range(1000)))
    print("   (filled 1000x1000 in %.1f s)" % (time.perf_counter() - t0))

    def run(label, rng_name, formula, check_cell=None):
        rng = sh.getCellRangeByName(rng_name)
        if rng.Rows.Count * rng.Columns.Count > 1:
            rng.setArrayFormula(formula)
        else:
            rng.getCellByPosition(0, 0).setFormula(formula)
        best, ts = timed(doc)
        extra = ""
        if check_cell:
            c = rng.getCellByPosition(*check_cell)
            extra = "  cell%s=%s" % (check_cell, show(c))
        print("   %-46s %8.1f ms  (%s)%s" % (label, best * 1000, ", ".join("%.0f" % (t * 1000) for t in ts), extra))
        rng.clearContents(1023)
        return best

    run("baseline: empty sheet", "A1", "=1")
    run("1000x1000 in -> scalar: JLCALL(sum)", "A1", '=JLCALL("sum";$Data.H1:ALS1000)', (0, 0))
    run("scalar -> 1000x1000 out: JLEVAL(rand)", "A1:ALL1000", '=JLEVAL("rand(1000,1000)")', (999, 999))
    run("1000x1000 round trip: JLCALL(identity)", "A1:ALL1000", '=JLCALL("identity";$Data.H1:ALS1000)', (999, 999))
    run("Calc built-in 1000x1000 =range*1 (reference)", "A1:ALL1000", "=$Data.H1:ALS1000*1", (999, 999))
    big.getCellRangeByName("H1:ALS1000").clearContents(1023)

    # 100k and 1M columns
    for n, fn in ((100000, "identity"), (1000000, "sort")):
        t0 = time.perf_counter()
        col = big.getCellRangeByName("A1:A%d" % n)
        import random
        rnd = random.Random(n)
        col.setDataArray(tuple((rnd.random(),) for _ in range(n)))
        print("   (filled %d in %.1f s)" % (n, time.perf_counter() - t0))
        run("JLCALL(%s) on %d doubles (column)" % (fn, n), "B1:B%d" % n, '=JLCALL("%s";$Data.A1:A%d)' % (fn, n), (0, n - 1))
        run("Calc built-in =range*1 on %d (reference)" % n, "B1:B%d" % n, '=$Data.A1:A%d*1' % n, (0, n - 1))
        run("Calc built-in =SORT(range) on %d (reference)" % n, "B1:B%d" % n, '=SORT($Data.A1:A%d)' % n, (0, n - 1))
        run("JLCALL(length) on %d doubles (input only)" % n, "B1", '=JLCALL("length";$Data.A1:A%d)' % n, (0, 0))
        col.clearContents(1023)


if __name__ == "__main__":
    main()
