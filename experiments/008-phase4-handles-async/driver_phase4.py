# TEST HARNESS ONLY (never shipped): Phase 4 end-to-end checks of handles and asynchronous
# functions.
#
# 1. Julia includes functions.jl and runs register_functions(profile=...).
# 2. A second Julia session includes functions.jl and serves.
# 3. LibreOffice starts (headless); the checks below run through the UNO socket bridge, so cell
#    reads happen on a bridge thread, as a macro's would.
#
# Usage: python.exe driver_phase4.py <profile-dir> <comms-dir>
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness  # noqa: E402

PROFILE = sys.argv[1]
COMMS = sys.argv[2]
PKG = os.path.abspath(os.path.join(HERE, "..", "..", "CallFromODS.jl"))
FUNCS = os.path.join(HERE, "functions.jl").replace("\\", "/")
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)
os.makedirs(COMMS, exist_ok=True)
os.environ["CALLFROMODS_COMMS_DIR"] = COMMS
NATIVE_LOG = os.path.join(OUT, "native.log")
if os.path.exists(NATIVE_LOG):
    os.remove(NATIVE_LOG)
os.environ["CALLFROMODS_LOG"] = NATIVE_LOG
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
PORTFILE = os.path.join(COMMS, "Port.txt")
JULIA = shutil.which("julia")
FAILS = []
NA = 32767


def julia(code, wait=True):
    log = open(os.path.join(OUT, "julia.log"), "ab")
    p = subprocess.Popen([JULIA, "--project=" + PKG, "--startup-file=no", "-e", code],
                         stdout=log, stderr=subprocess.STDOUT)
    if wait and p.wait() != 0:
        raise RuntimeError("julia failed: see out/julia.log")
    return p


def show(cell):
    r = harness.read_cell(cell)
    if r["error"]:
        return "ERROR %d" % r["error"]
    return "%s %r" % (r["result_type"], r["value"] if r["result_type"] == "VALUE" else r["string"])


def check(label, ok, detail=""):
    print("%s %s%s" % ("ok" if ok else "XX", label, "  [%s]" % detail if detail else ""))
    if not ok:
        FAILS.append(label)


def wait_for(cell, pred, timeout):
    """Poll until pred(cell) holds; returns (ok, seconds)."""
    t0 = time.perf_counter()
    while time.perf_counter() - t0 < timeout:
        if pred(cell):
            return True, time.perf_counter() - t0
        time.sleep(0.1)
    return False, time.perf_counter() - t0


def main():
    print("-- 1. register_functions")
    t0 = time.perf_counter()
    julia('include("%s"); CallFromODS.register_functions(profile=raw"%s")' % (FUNCS, PROFILE))
    print("   registered in %.1f s" % (time.perf_counter() - t0))
    if os.path.exists(PORTFILE):
        os.remove(PORTFILE)
    server = julia('include("%s"); serve(); while true; sleep(1); end' % FUNCS, wait=False)
    for _ in range(240):
        if os.path.exists(PORTFILE):
            break
        time.sleep(0.25)
    office, ctx = harness.start_office()
    try:
        desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
        doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
        sh = doc.Sheets.getByIndex(0)
        cell = sh.getCellRangeByName
        scratch = cell("Z1")

        def jl(expr):
            scratch.setFormula('=JLEVAL("%s")' % expr.replace('"', '""'))
            return scratch.getValue() if scratch.FormulaResultType2 == 1 else scratch.getString()

        print("-- 2. asynchronous functions")
        a1 = cell("A1")
        t0 = time.perf_counter()
        a1.setFormula("=JL.SLOWDOUBLE(21)")
        first = show(a1)
        dt = time.perf_counter() - t0
        check("JL.SLOWDOUBLE(21) returns at once, showing #N/A", dt < 1.0 and first == "ERROR %d" % NA,
              "%s after %.2f s" % (first, dt))
        cell("B1").setFormula("=A1+1")
        t0 = time.perf_counter()
        v = jl("1+1")
        check("other Julia calls answer while it runs", v == 2.0 and time.perf_counter() - t0 < 1.0,
              "%r in %.2f s" % (v, time.perf_counter() - t0))
        ok, secs = wait_for(a1, lambda c: c.getError() == 0 and c.getValue() == 42.0, 15)
        check("result arrives", ok, "%s after %.1f s more" % (show(a1), secs))
        ok, _ = wait_for(cell("B1"), lambda c: c.getError() == 0 and c.getValue() == 43.0, 5)
        check("a dependent cell updates", ok, show(cell("B1")))
        time.sleep(4)
        n = jl("slowcalls[]")
        check("computed once (no recalculation loop)", n == 1.0, "slowcalls = %r" % n)
        doc.calculateAll()
        ok, secs = wait_for(a1, lambda c: jl("slowcalls[]") == 2.0, 10)
        check("a hard recalculation computes it again", ok, "slowcalls = %r" % jl("slowcalls[]"))
        wait_for(a1, lambda c: c.getError() == 0, 10)
        check("... and shows the result again", show(a1) == "VALUE 42.0", show(a1))

        cell("A2").setFormula("=JL.SLOWFAIL(7)")
        ok, _ = wait_for(cell("A2"), lambda c: c.getString().startswith("#JULIA"), 10)
        check("an asynchronous error arrives as text", ok and "slow failure with x = 7.0" in cell("A2").getString(),
              show(cell("A2")))

        rng = cell("C1:C3")
        rng.setArrayFormula("=JL.SLOWVEC(3)")
        ok, _ = wait_for(cell("C3"), lambda c: c.getError() == 0 and c.getValue() == 3.0, 10)
        check("an asynchronous array result fills its range",
              ok and [cell("C%d" % i).getValue() for i in (1, 2, 3)] == [1.0, 2.0, 3.0],
              ", ".join(show(cell("C%d" % i)) for i in (1, 2, 3)))

        before = jl("slowcalls[]")
        t0 = time.perf_counter()
        cell("D1:D10").setFormulaArray(tuple(("=JL.SLOWDOUBLE(%d)" % (100 + i),) for i in range(10)))
        setdt = time.perf_counter() - t0
        ok, secs = wait_for(cell("D10"), lambda c: all(cell("D%d" % i).getError() == 0 for i in range(1, 11)), 30)
        vals = [cell("D%d" % i).getValue() for i in range(1, 11)]
        check("10 at once: entered quickly, all done in well under 10 x 3 s",
              ok and setdt < 1.0 and vals == [2.0 * (100 + i) for i in range(10)],
              "entered in %.2f s, done after %.1f s more; calls %r" % (setdt, secs, jl("slowcalls[]") - before))

        print("-- 3. handles")
        e1, f1 = cell("E1"), cell("F1")
        e1.setFormula("=JL.MAKEMODEL(2)")
        h1 = e1.getString()
        check("JL.MAKEMODEL(2) shows a handle", h1.startswith("jl:Model#"), h1)
        f1.setFormula("=JL.APPLY(E1;5)")
        check("JL.APPLY(E1;5) receives the object", show(f1) == "VALUE 10.0", show(f1))
        doc.calculateAll()
        check("recalculating keeps the handle and does not rebuild",
              e1.getString() == h1 and jl("made[]") == 1.0, "%s, made = %r" % (e1.getString(), jl("made[]")))
        e1.setFormula("=JL.MAKEMODEL(3)")
        h2 = e1.getString()
        check("new arguments give a new handle; dependents follow",
              h2 != h1 and show(f1) == "VALUE 15.0", "%s, F1 %s" % (h2, show(f1)))
        cell("H1").setString(h1)
        cell("H2").setFormula("=JL.APPLY(H1;1)")
        check("handle text typed in a cell works while the object exists", show(cell("H2")) == "VALUE 2.0", show(cell("H2")))
        cell("H1").setString("")
        g1 = cell("G1")
        for k in range(10, 21):
            g1.setFormula("=JL.MAKEMODEL(%d)" % k)
            g1.getString()
        made = jl("made[]")
        # the sweep runs on its own thread after a reply asks for it; give it time
        ok, secs = wait_for(scratch, lambda c: jl("handle_count()") <= 3.0, 15)
        log = open(NATIVE_LOG, encoding="utf-8", errors="replace").read() if os.path.exists(NATIVE_LOG) else ""
        sweeps = [l for l in log.splitlines() if "sweep" in l]
        check("superseded handles are swept (threshold 5)", ok,
              "made %r, now %r handles after %.1f s; %s" % (made, jl("handle_count()"), secs, sweeps[-1:] or "no sweep logged"))
        check("live handles survive the sweep", show(f1) == "VALUE 15.0" and g1.getString().startswith("jl:Model#"),
              "F1 %s, G1 %s" % (show(f1), g1.getString()))
        cell("H1").setString(h1)
        cell("H2").setFormula("=JL.APPLY(H1;1)")
        check("a freed handle gives a clear error", "not found" in cell("H2").getString(), cell("H2").getString())
        e1.setFormula("=JL.MAKEMODEL(3)")
        check("asking again after a sweep keeps the memoised handle", e1.getString() == h2, e1.getString())

        print("-- 3b. 1000 recalculations with new arguments")
        t0 = time.perf_counter()
        peak = 0.0
        for k in range(1000):
            g1.setFormula("=JL.MAKEMODEL(%d)" % (1000 + k))
            g1.getString()
            if k % 100 == 99:
                peak = max(peak, jl("handle_count()"))
        dt = time.perf_counter() - t0
        time.sleep(2)
        n = jl("handle_count()")
        sweeps = sum(1 for l in open(NATIVE_LOG, encoding="utf-8", errors="replace") if "sweep:" in l)
        check("handles stay bounded", n <= 10 and peak <= 12 and show(f1) == "VALUE 15.0",
              "%.1f s, %.1f ms per call; peak sampled %r, now %r handles; %d sweeps so far" % (dt, dt, peak, n, sweeps))

        print("-- 4. async + handle")
        cell("I1").setFormula("=JL.SLOWMODEL(4)")
        ok, _ = wait_for(cell("I1"), lambda c: c.getString().startswith("jl:Model#"), 10)
        cell("I2").setFormula("=JL.APPLY(I1;2)")
        wait_for(cell("I2"), lambda c: c.getError() == 0, 5)
        check("an asynchronous handle", ok and show(cell("I2")) == "VALUE 8.0", "%s / %s" % (cell("I1").getString(), show(cell("I2"))))

        print("-- 5. closing a document while a computation is pending")
        doc2 = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
        c2 = doc2.Sheets.getByIndex(0).getCellRangeByName("A1")
        c2.setFormula("=JL.SLOWDOUBLE(99)")
        check("(the cell in the second document is pending)", c2.getError() == NA, show(c2))
        doc2.close(True)
        time.sleep(4)
        check("LibreOffice is still fine", jl("1+2") == 3.0)
        jl("sweep_handles()")
        cell("A5").setFormula("=JL.APPLY(E1;1)")   # a call, which carries the sweep request
        time.sleep(3)
        log = open(NATIVE_LOG, encoding="utf-8", errors="replace").read() if os.path.exists(NATIVE_LOG) else ""
        last = [l for l in log.splitlines() if "sweep" in l][-1:]
        check("a sweep after a document closed skips it", bool(last) and "recalculated 1 of 2 documents" in last[0], str(last))

        doc.close(True)
        print("RESULT:", "PASS" if not FAILS else "FAIL: %s" % FAILS)
    finally:
        try:
            desktop.terminate()
        except Exception:
            pass
        try:
            office.wait(timeout=60)
            print("   LibreOffice exited with code %r" % office.returncode)
        except Exception:
            print("XX LibreOffice did not exit within 60 s")
            office.kill()
        server.kill()


if __name__ == "__main__":
    main()
