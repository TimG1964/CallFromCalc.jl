# TEST HARNESS ONLY: can trailing `any` parameters of an add-in function be omitted?
# Uses experiment 003's C add-in with the Julia-generated v3 type library (installed in Phase 0):
#   dynBeta(string s, any x) -> string ; dynGamma(any a, any b, double c) -> any
#   dynEpsilon(double a, double b, any c) -> double
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
proc, ctx = harness.start_office()
desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (harness.prop("Hidden", True),))
sh = doc.Sheets.getByIndex(0)
for i, f in enumerate(['=DYNBETA("a";1)', '=DYNBETA("a")', '=DYNBETA()', '=DYNEPSILON(1;2)', '=DYNEPSILON(1)',
                       '=DYNGAMMA(1;2;3)', '=DYNGAMMA(1;2)', '=DYNGAMMA(1)', '=DYNBETA("a";1;2)']):
    c = sh.getCellByPosition(0, i)
    c.setFormula(f)
    r = harness.read_cell(c)
    print("%-22s -> err=%s %s  string=%r value=%r  formula=%s" % (f, r["error"], r["error_name"], r["string"], r["value"], c.getFormula()))
doc.close(True)
desktop.terminate()
proc.wait(timeout=60)
