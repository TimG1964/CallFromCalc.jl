# TEST HARNESS ONLY: is the extension's CalcAddIns.xcu in LibreOffice's configuration?
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "001-python-probe"))
import driver as harness
harness.LOG_PATH = "NUL"
sys.stdout.reconfigure(encoding="utf-8")
proc, ctx = harness.start_office()
cp = ctx.ServiceManager.createInstanceWithContext("com.sun.star.configuration.ConfigurationProvider", ctx)
acc = cp.createInstanceWithArguments("com.sun.star.configuration.ConfigurationAccess",
                                     (harness.prop("nodepath", "/org.openoffice.Office.CalcAddIns/AddInInfo"),))
print("services:", acc.getElementNames())
for svc in acc.getElementNames():
    funcs = acc.getByName(svc).getByName("AddInFunctions")
    names = funcs.getElementNames()
    print(svc, len(names), names[:6])
    f = funcs.getByName(names[-1])
    print("  ", names[-1], f.getByName("DisplayName"), "|", f.getByName("Description"), "|", f.getByName("Parameters").getElementNames())
desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
desktop.terminate()
proc.wait(timeout=60)
