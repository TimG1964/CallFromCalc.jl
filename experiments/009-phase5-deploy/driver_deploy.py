# TEST HARNESS ONLY (never shipped): Phase 5 end-to-end checks of installation and of Julia
# started by the add-in.
#
# 1. Julia runs install(profile=..., startup=functions.jl): the extension's settings name the
#    comms folder and how to start Julia. LibreOffice itself gets no CALLFROMODS_* variables.
# 2. A stale port file (a server that has gone) is left in the comms folder.
# 3. LibreOffice starts; the first call must start Julia, wait for it, and answer.
# 4. status() reports the installation; closing LibreOffice must stop Julia (port file gone);
#    uninstall() removes the extension.
#
# Usage: python.exe driver_deploy.py <profile-dir> <comms-dir>
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness  # noqa: E402

PROFILE = sys.argv[1]
COMMS = os.path.abspath(sys.argv[2])
PKG = os.path.abspath(os.path.join(HERE, "..", "..", "CallFromODS.jl"))
FUNCS = os.path.join(HERE, "functions.jl").replace("\\", "/")
OUT = os.path.join(HERE, "out")
os.makedirs(OUT, exist_ok=True)
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
for v in ("CALLFROMODS_COMMS_DIR", "CALLFROMODS_LOG"):
    os.environ.pop(v, None)                      # LibreOffice must find the folder by itself
JENV = dict(os.environ, CALLFROMODS_COMMS_DIR=COMMS)
PORTFILE = os.path.join(COMMS, "Port.txt")
JULIA = shutil.which("julia")
FAILS = []


def julia(code):
    r = subprocess.run([JULIA, "--project=" + PKG, "--startup-file=no", "-e", code], env=JENV,
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    open(os.path.join(OUT, "julia.log"), "a", encoding="utf-8").write(r.stdout + r.stderr)
    if r.returncode != 0:
        raise RuntimeError("julia failed: " + r.stderr[-2000:])
    return r.stdout + r.stderr


def check(label, ok, detail=""):
    print("%s %s%s" % ("ok" if ok else "XX", label, "  [%s]" % detail if detail else ""))
    if not ok:
        FAILS.append(label)


def main():
    shutil.rmtree(COMMS, ignore_errors=True)
    os.makedirs(COMMS)
    print("-- 1. install")
    t0 = time.perf_counter()
    julia('include("%s"); install(profile=raw"%s", startup="%s")' % (FUNCS, PROFILE, FUNCS))
    print("   installed in %.1f s" % (time.perf_counter() - t0))
    with open(PORTFILE, "w") as f:                # a server that has gone
        f.write("1\nstale-token\n0.0.1\nstale-server\n")

    print("-- 2. the first call starts Julia")
    office, ctx = harness.start_office()
    try:
        desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
        doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
        sh = doc.Sheets.getByIndex(0)
        a1 = sh.getCellRangeByName("A1")
        t0 = time.perf_counter()
        a1.setFormula("=JL.TWICE(21)")
        v = a1.getValue() if a1.getError() == 0 else a1.getString()
        dt = time.perf_counter() - t0
        check("=JL.TWICE(21) starts Julia and answers", v == 42.0, "%r after %.1f s" % (v, dt))
        pf = open(PORTFILE).read() if os.path.exists(PORTFILE) else ""
        check("the stale port file was replaced", pf and "stale-token" not in pf)
        check("Julia's output goes to julia.log in the comms folder", os.path.exists(os.path.join(COMMS, "julia.log")))
        a2 = sh.getCellRangeByName("A2")
        t0 = time.perf_counter()
        a2.setFormula('=JLEVAL("Threads.nthreads()")')
        check("later calls are immediate", a2.getError() == 0 and time.perf_counter() - t0 < 1.0,
              "%r in %.2f s" % (a2.getValue(), time.perf_counter() - t0))

        print("-- 3. status()")
        out = julia('include("%s"); CallFromODS.status(profile=raw"%s")' % (FUNCS, PROFILE))
        print("   " + out.strip().replace("\n", "\n   "))
        check("status: installed, same version, functions current",
              "extension 0.0.1 installed" in out and "registers the 1 functions exposed now" in out)
        doc.close(True)
    finally:
        try:
            desktop.terminate()
        except Exception:
            pass
        office.wait(timeout=60)

    print("-- 4. closing LibreOffice stops Julia")
    t0 = time.perf_counter()
    while os.path.exists(PORTFILE) and time.perf_counter() - t0 < 15:
        time.sleep(0.25)
    check("Julia stopped (port file removed)", not os.path.exists(PORTFILE), "after %.1f s" % (time.perf_counter() - t0))
    log = open(os.path.join(COMMS, "julia.log"), encoding="utf-8", errors="replace").read()
    check("julia.log says why", "has exited: stopping" in log, log.strip().splitlines()[-1:] and log.strip().splitlines()[-1])

    print("-- 5. uninstall()")
    julia('using CallFromODS; CallFromODS.uninstall(profile=raw"%s")' % PROFILE)
    out = julia('using CallFromODS; CallFromODS.status(profile=raw"%s")' % PROFILE)
    check("status: not installed", "not installed" in out)
    print("RESULT:", "PASS" if not FAILS else "FAIL: %s" % FAILS)


if __name__ == "__main__":
    main()
