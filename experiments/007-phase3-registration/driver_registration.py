# TEST HARNESS ONLY (never shipped): Phase 3 end-to-end checks of named functions.
#
# 1. Julia includes functions.jl (with JL.GONE) and runs register_functions(profile=...),
#    which generates the type library and CalcAddIns.xcu and reinstalls the extension.
# 2. A second Julia session includes functions.jl (without JL.GONE) and serves.
# 3. LibreOffice starts; named functions, JL(...), errors, JLLASTERROR, the function
#    descriptions Calc shows, and the names saved in the .ods file are checked.
#
# Usage: python.exe driver_registration.py <profile-dir> <comms-dir>
import os
import re
import shutil
import subprocess
import sys
import time
import zipfile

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
os.environ["CALLFROMODS_LOG"] = os.path.join(OUT, "native.log")
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
PORTFILE = os.path.join(COMMS, "Port.txt")
JULIA = shutil.which("julia")
FAILS = []


def julia(code, extra=False, wait=True):
    env = dict(os.environ)
    if extra:
        env["CFO_EXTRA"] = "1"
    log = open(os.path.join(OUT, "julia.log"), "ab")
    p = subprocess.Popen([JULIA, "--project=" + PKG, "--startup-file=no", "-e", code],
                         stdout=log, stderr=subprocess.STDOUT, env=env)
    if wait:
        if p.wait() != 0:
            raise RuntimeError("julia failed: see out/julia.log")
    return p


def show(cell):
    r = harness.read_cell(cell)
    if r["error"]:
        return "ERROR %d %s" % (r["error"], r["error_name"])
    return "%s %r" % (r["result_type"], r["value"] if r["result_type"] == "VALUE" else r["string"])


def check(label, got, expect):
    if expect is None:
        print("   %s -> %s" % (label, got))
    elif (expect.startswith("~") and got.startswith(expect[1:])) or got == expect:
        print("ok %s -> %s" % (label, got))
    else:
        print("XX %s -> %s   expected %s" % (label, got, expect))
        FAILS.append(label)


def main():
    print("-- 1. register_functions")
    t0 = time.perf_counter()
    julia('include("%s"); CallFromODS.register_functions(profile=raw"%s")' % (FUNCS, PROFILE), extra=True)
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
        doc.Sheets.insertNewByName("Data", 1)
        sh = doc.Sheets.getByIndex(0)
        data = doc.Sheets.getByName("Data")
        data.getCellRangeByName("A1:B5").setDataArray(tuple((float(i), float(10 * i)) for i in range(1, 6)))
        data.getCellRangeByName("D1:D2").setDataArray(((1.0,), (2.0,)))
        data.getCellRangeByName("D4").setValue(4.0)   # D3 empty

        print("-- 2. named functions")
        cases = [
            ("=JL.BIRTHDAY(23)", "~VALUE 0.507297"),
            ("=JL.BIRTHDAY(23;366)", "~VALUE 0.5063"),
            ("=JL.BIRTHDAY(2.5)", "~STRING '#JULIA: MethodError: no method matching birthday(::Float64)"),
            ('=JL("JL.birthday";23)', "~VALUE 0.507297"),
            ('=JL("jl.BIRTHDAY";23)', "~VALUE 0.507297"),
            ("=JL.WEEKDAY(46369)", "STRING 'Sunday'"),
            ("=JL.WEEKDAY(DATE(2026;12;14))", "STRING 'Monday'"),
            ("=JL.σ($Data.A1:A5)", "~VALUE 1.58113883"),
            ("=JL.NEXTDAY(46369)", "VALUE 46370.0"),
            ("=JL.COUNTMISSING($Data.D1:D4)", "VALUE 1.0"),
            ('=JL.UPPER("abc")', "STRING 'ABC'"),
            ("=JL.GONE(1)", '~STRING "#JULIA: ArgumentError: `JL.gone` isn\'t exposed'),
            ("=JL.BIRTHDAY()", None),
            ("=JL.BIRTHDAY(23;365;1)", None),
            ("=JL.FAILS(7)", "~STRING '#JULIA: deliberate failure with x = 7.0"),
        ]
        for i, (f, expect) in enumerate(cases):
            c = sh.getCellByPosition(0, i)
            c.setFormula(f)
            check(f, show(c), expect)
        c = sh.getCellByPosition(1, 0)
        c.setFormula("=JLLASTERROR()")
        err = c.getString()
        check("=JLLASTERROR()", "has stack trace" if "deliberate failure" in err and "Stacktrace" in err else err[:200],
              "has stack trace")

        print("-- 3. array results and broadcasting")
        for rng_name, f, expect in [
            ("C1:C3", "=JL.BIRTHDAY($Data.A1:A3*10)", [["~VALUE 0.1169"], ["~VALUE 0.4114"], ["~VALUE 0.7063"]]),
            ("C1:D1", "=JL.COLSUM($Data.A1:B5)", [["VALUE 15.0", "VALUE 150.0"]]),
        ]:
            sh.getCellRangeByName("C1:D3").clearContents(1023)  # all flags: removes the previous array
            rng = sh.getCellRangeByName(rng_name)
            rng.setArrayFormula(f)
            got = [[show(rng.getCellByPosition(c, r)) for c in range(rng.Columns.Count)] for r in range(rng.Rows.Count)]
            ok = all((e.startswith("~") and g.startswith(e[1:])) or g == e for gr, er in zip(got, expect) for g, e in zip(gr, er))
            check("{%s}" % f, got if not ok else "as expected", None if ok else str(expect))
            if not ok:
                FAILS.append(f)

        print("-- 4. what Calc shows in the Function Wizard")
        fd = ctx.ServiceManager.createInstanceWithContext("com.sun.star.sheet.FunctionDescriptions", ctx)
        names = {}
        for i in range(fd.getCount()):
            props = {p.Name: p.Value for p in fd.getByIndex(i)}
            names[props["Name"]] = props
        for n in ("JL.BIRTHDAY", "JL.WEEKDAY", "JL.Σ", "JLEVAL", "JLCALL", "JL", "JLLASTERROR"):
            p = names.get(n)
            if p is None:
                cand = [k for k in names if k.upper() == n.upper()]
                print("XX %s not in FunctionDescriptions%s" % (n, " (found %s)" % cand if cand else ""))
                FAILS.append("desc " + n)
                continue
            args = [(a.Name, a.Description, a.IsOptional) for a in (p["Arguments"] or ())]
            print("   %s [category %s]: %r\n      args %r" % (n, p.get("Category"), p.get("Description"), args))
        p = names.get("JL.BIRTHDAY")
        if p:
            check("JL.BIRTHDAY description from docstring", p["Description"],
                  "The probability that, in a group of people, at least two share a birthday.")
            check("JL.BIRTHDAY argument names", str([a.Name for a in p["Arguments"]]), "['people', 'days']")
        p = names.get("JLCALL")
        if p:
            check("JLCALL argument names", str([a.Name for a in p["Arguments"]]), "['function', 'argument']")

        print("-- 5. names stored in the saved file")
        path = os.path.join(OUT, "phase3.ods")
        doc.storeToURL(harness.url(path), (harness.prop("FilterName", "calc8"),))
        content = zipfile.ZipFile(path).read("content.xml").decode("utf-8")
        for f in sorted(set(re.findall(r'table:formula="([^"]*)"', content)))[:12]:
            print("   ", f.replace("&quot;", '"'))
        doc.close(True)
        print("RESULT:", "PASS" if not FAILS else "FAIL: %s" % FAILS)
    finally:
        try:
            desktop.terminate()
        except Exception:
            pass
        office.wait(timeout=120)
        server.kill()


if __name__ == "__main__":
    main()
