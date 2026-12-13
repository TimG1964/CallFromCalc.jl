# TEST HARNESS ONLY: start headless soffice on the probe profile and inspect why
# the add-in is (not) visible: extension manager state, service registration,
# Python loader availability, and direct instantiation.
import sys, traceback
import driver  # reuse start_office(); argv[1] = profile dir

proc, ctx = driver.start_office()
smgr = ctx.ServiceManager


def show(label, fn):
    try:
        print(label, "->", fn())
    except Exception:
        print(label, "-> EXCEPTION")
        traceback.print_exc()


show("PathSettings UserConfig", lambda: smgr.createInstanceWithContext(
    "com.sun.star.util.PathSettings", ctx).UserConfig)
em = ctx.getValueByName("/singletons/com.sun.star.deployment.ExtensionManager")
show("user extensions", lambda: [(e.getIdentifier().Value, e.isRegistered(None, None).Value.IsPresent and
                                  e.isRegistered(None, None).Value.Value)
                                 for e in em.getDeployedExtensions("user", None, None)])
names = smgr.getAvailableServiceNames()
show("Python loader service available", lambda: "com.sun.star.loader.Python" in names)
show("our service listed", lambda: "org.julialang.callfromods.probe.ProbeAddIn" in names)
show("createInstance", lambda: smgr.createInstanceWithContext(
    "org.julialang.callfromods.probe.ProbeAddIn", ctx))
tdm = ctx.getValueByName("/singletons/com.sun.star.reflection.theTypeDescriptionManager")
show("type known", lambda: tdm.hasByHierarchicalName("org.julialang.callfromods.probe.XJuliaProbe"))
try:
    loader = smgr.createInstanceWithContext("com.sun.star.loader.Python", ctx)
    print("python loader:", loader)
except Exception:
    traceback.print_exc()
try:
    smgr.createInstanceWithContext("com.sun.star.frame.Desktop", ctx).terminate()
except Exception:
    pass
proc.wait(timeout=30)
