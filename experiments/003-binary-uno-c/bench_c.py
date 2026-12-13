# TEST HARNESS ONLY: time native add-in calls with logging disabled (log -> NUL).
# Usage: python.exe bench_cpp.py <profile-dir>
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))  # bench_c.py: generated from 002/bench_cpp.py
import driver as harness

harness.LOG_PATH = "NUL"


def main():
    proc, ctx = harness.start_office()
    desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
    doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
    sh = doc.Sheets.getByIndex(0)
    results = []
    for n in (100000,):
        for formula, label in (("=%d+1", "built-in arithmetic"), ("=JLTEST(%d)", "C++ add-in JLTEST"), ("=CTEST(%d)", "binary-UNO C CTEST"), ("=DYNALPHA(%d)", "C generic DYNALPHA")):
            rng = sh.getCellRangeByName("A1:A%d" % n)
            rng.setFormulaArray(tuple((formula % i,) for i in range(n)))
            sh.getCellByPosition(0, n - 1).getValue()
            best = min(_time(doc) for _ in range(3))
            results.append("%-22s n=%6d  calculateAll %.3f s  = %.2f us/cell" % (label, n, best, best / n * 1e6))
            rng.clearContents(1023)
    doc.close(True)
    try:
        desktop.terminate()
    except Exception:
        pass
    proc.wait(timeout=60)
    print("\n".join(results))


def _time(doc):
    t0 = time.perf_counter()
    doc.calculateAll()
    return time.perf_counter() - t0


if __name__ == "__main__":
    main()
