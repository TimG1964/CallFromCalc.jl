# Phase 0 probe add-in for LibreOffice Calc.
#
# TEST HARNESS ONLY. CallFromODS itself will not use Python (see
# docs/feasibility-plan.md). This file exists to observe Calc's add-in
# behaviour quickly, before the native component builds. Every call is
# appended to a log file so we can see *whether* Calc called us, not only
# what the cell shows.

import os
import threading
import datetime
import traceback

import uno
import unohelper

from org.julialang.callfromods.probe import XJuliaProbe
from com.sun.star.sheet import XAddIn, XVolatileResult
from com.sun.star.lang import XServiceName, XServiceInfo, XLocalizable
from com.sun.star.lang import IllegalArgumentException
from com.sun.star.uno import RuntimeException

IMPL_NAME = "org.julialang.callfromods.probe.ProbeAddIn"
SERVICE_NAME = "org.julialang.callfromods.probe.ProbeAddIn"
ADDIN_SERVICE = "com.sun.star.sheet.AddIn"

LOG_PATH = os.environ.get(
    "CALLFROMODS_PROBE_LOG",
    os.path.join(os.environ.get("TEMP", "/tmp"), "callfromods-probe.log"),
)

_lock = threading.Lock()


def log(*parts):
    line = "%s [%s] %s\n" % (
        datetime.datetime.now().isoformat(timespec="milliseconds"),
        threading.current_thread().name,
        " ".join(str(p) for p in parts),
    )
    with _lock:
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(line)


def describe(v):
    """Short, unambiguous description of a value as PyUNO delivered it."""
    if v is None:
        return "void"
    if isinstance(v, bool):
        return "bool:%s" % v
    if isinstance(v, int):
        return "int:%d" % v
    if isinstance(v, float):
        return "double:%r" % v
    if isinstance(v, str):
        return "string:%r" % v
    if isinstance(v, tuple):
        return "seq[%d]" % len(v)
    if isinstance(v, uno.Any):
        return "Any(%s):%r" % (v.type.typeName, v.value)
    return "%s:%r" % (type(v).__name__, v)


# Display name -> (programmatic name, description, argument names)
FUNCTIONS = [
    ("PROBETYPE", "probeType", "Describe the value received", ["x"]),
    ("PROBEARRAY", "probeArray", "Describe a range received by value", ["range"]),
    ("PROBEVARARGS", "probeVarargs", "Varargs test", ["fn", "args"]),
    ("PROBEDOC", "probeDoc", "Describe the hidden document property set", ["x"]),
    ("PROBERETURN", "probeReturn", "Return a value of the given kind", ["kind"]),
    ("PROBEMATRIX", "probeMatrix", "Return a rows x cols array", ["rows", "cols"]),
    ("PROBERAISE", "probeRaise", "Throw an exception of the given kind", ["kind"]),
    ("PROBEVOLATILE", "probeVolatile", "Push-update result", ["name"]),
    ("PROBECOUNT", "probeCount", "Count calls", ["x"]),
    ("JL.DOTNAME", "probeDotName", "Dotted display name test", []),
]
BY_DISPLAY = {d.upper(): p for d, p, _, _ in FUNCTIONS}
BY_PROG = {p: (d, desc, args) for d, p, desc, args in FUNCTIONS}


class ProbeResult(unohelper.Base, XVolatileResult):
    """One push-update result per name, as in the SDK's ExampleAddIn."""

    def __init__(self, name):
        self.name = name
        self.value = "initial:" + name
        self.listeners = []
        self.timer_started = False

    def _event(self):
        ev = uno.createUnoStruct("com.sun.star.sheet.ResultEvent")
        ev.Source = self
        ev.Value = self.value
        return ev

    def addResultListener(self, listener):
        log("volatile.addResultListener", self.name, "count_before=%d" % len(self.listeners))
        self.listeners.append(listener)
        listener.modified(self._event())
        if not self.timer_started:
            self.timer_started = True
            t = threading.Timer(2.0, self._push_update)
            t.name = "probe-push-" + self.name
            t.daemon = True
            t.start()

    def removeResultListener(self, listener):
        log("volatile.removeResultListener", self.name, "count_before=%d" % len(self.listeners))
        try:
            self.listeners.remove(listener)
        except ValueError:
            log("volatile.removeResultListener: listener not found")

    def _push_update(self):
        # Deliberately called from a non-main thread: does Calc cope?
        self.value = "updated:" + self.name
        log("volatile.push", self.name, "listeners=%d" % len(self.listeners))
        for l in list(self.listeners):
            try:
                l.modified(self._event())
            except Exception:
                log("volatile.push failed", traceback.format_exc())


class ProbeAddIn(unohelper.Base, XJuliaProbe, XAddIn, XServiceName, XServiceInfo, XLocalizable):

    def __init__(self, ctx):
        self.ctx = ctx
        self.locale = None
        self.count = 0
        self.results = {}
        log("ProbeAddIn constructed")

    # ---- XJuliaProbe -------------------------------------------------
    def probeType(self, x):
        d = describe(x)
        log("probeType", d)
        return d

    def probeArray(self, x):
        rows = len(x)
        cols = len(x[0]) if rows else 0
        cells = [describe(v) for row in x for v in row]
        d = "%dx%d %s" % (rows, cols, " | ".join(cells))
        log("probeArray", d)
        return d

    def probeVarargs(self, fn, args):
        d = "fn=%s n=%d [%s]" % (fn, len(args), ", ".join(describe(a) for a in args))
        log("probeVarargs", d)
        return d

    def probeDoc(self, props, x):
        out = []
        try:
            info = props.getPropertySetInfo()
            for p in info.getProperties():
                try:
                    val = props.getPropertyValue(p.Name)
                    out.append("%s=%s" % (p.Name, describe(val) if not hasattr(val, "Year") else
                                          "%04d-%02d-%02d" % (val.Year, val.Month, val.Day)))
                except Exception as e:
                    out.append("%s=<%s>" % (p.Name, type(e).__name__))
        except Exception:
            out.append("getPropertySetInfo failed: " + traceback.format_exc())
        for meth in ("getURL", "getLocation", "getImplementationName"):
            try:
                out.append("%s()=%r" % (meth, getattr(props, meth)()))
            except Exception as e:
                out.append("%s()=<%s>" % (meth, type(e).__name__))
        d = "; ".join(out)
        log("probeDoc", d)
        return d

    def probeReturn(self, kind):
        log("probeReturn", kind)
        values = {0: True, 1: False, 2: None, 3: "", 4: 42, 5: float("nan"), 6: float("inf")}
        if kind == 2:
            return uno.Any("void", None)
        return values.get(kind, "unknown kind")

    def probeMatrix(self, rows, cols):
        log("probeMatrix", rows, cols)
        out = []
        for r in range(rows):
            row = []
            for c in range(cols):
                k = (r * cols + c) % 4
                row.append([float(r * cols + c), "s%d" % (r * cols + c), True, None][k])
            out.append(tuple(row))
        return tuple(out)

    def probeRaise(self, kind):
        log("probeRaise", kind)
        if kind == 0:
            raise IllegalArgumentException("probe IllegalArgumentException", self, 0)
        if kind == 1:
            raise RuntimeException("probe RuntimeException", self)
        if kind == 2:
            raise ValueError("probe Python ValueError")
        if kind == 3:
            exc = uno.getClass("com.sun.star.sheet.NoConvergenceException")
            raise exc("probe NoConvergenceException", self)
        return 1.0

    def probeVolatile(self, name):
        log("probeVolatile", name)
        r = self.results.get(name)
        if r is None:
            r = ProbeResult(name)
            self.results[name] = r
        return r

    def probeCount(self, x):
        self.count += 1
        log("probeCount", self.count, describe(x))
        return self.count

    def probeDotName(self):
        log("probeDotName")
        return "dotname ok"

    # ---- XAddIn ------------------------------------------------------
    def getProgrammaticFuntionName(self, aDisplayName):  # sic: frozen API typo
        return BY_DISPLAY.get(aDisplayName.upper(), "")

    def getDisplayFunctionName(self, aProgrammaticName):
        f = BY_PROG.get(aProgrammaticName)
        return f[0] if f else ""

    def getFunctionDescription(self, aProgrammaticName):
        f = BY_PROG.get(aProgrammaticName)
        return f[1] if f else ""

    def getDisplayArgumentName(self, aProgrammaticName, nArgument):
        f = BY_PROG.get(aProgrammaticName)
        if f and 0 <= nArgument < len(f[2]):
            return f[2][nArgument]
        return "arg%d" % nArgument

    def getArgumentDescription(self, aProgrammaticName, nArgument):
        return self.getDisplayArgumentName(aProgrammaticName, nArgument)

    def getProgrammaticCategoryName(self, aProgrammaticName):
        return "Add-In"

    def getDisplayCategoryName(self, aProgrammaticName):
        return "Add-In"

    # ---- XLocalizable --------------------------------------------------
    def setLocale(self, eLocale):
        self.locale = eLocale
        log("setLocale", eLocale.Language, eLocale.Country)

    def getLocale(self):
        return self.locale

    # ---- XServiceName / XServiceInfo ----------------------------------
    def getServiceName(self):
        return SERVICE_NAME

    def getImplementationName(self):
        return IMPL_NAME

    def supportsService(self, name):
        return name in (SERVICE_NAME, ADDIN_SERVICE)

    def getSupportedServiceNames(self):
        return (SERVICE_NAME, ADDIN_SERVICE)


g_ImplementationHelper = unohelper.ImplementationHelper()
g_ImplementationHelper.addImplementation(ProbeAddIn, IMPL_NAME, (SERVICE_NAME, ADDIN_SERVICE))
