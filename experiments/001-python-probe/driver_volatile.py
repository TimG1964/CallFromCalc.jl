# TEST HARNESS ONLY: when (if ever) does Calc call removeResultListener on an
# XVolatileResult? That is the candidate signal for freeing Julia handles.
# Usage: python.exe driver_volatile.py <profile-dir>
import os
import sys
import time

import driver  # start_office(), prop(), url(), LOG_PATH

PROFILE = sys.argv[1]


def mark(label):
    with open(driver.LOG_PATH, "a", encoding="utf-8") as f:
        f.write("---- %s\n" % label)


def main():
    os.makedirs(driver.OUT, exist_ok=True)
    if os.path.exists(driver.LOG_PATH):
        os.remove(driver.LOG_PATH)
    proc, ctx = driver.start_office()
    desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
    doc = desktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, (driver.prop("Hidden", True),))
    sh = doc.Sheets.getByIndex(0)
    c = sh.getCellRangeByName

    mark("1. enter M1=PROBEVOLATILE(\"a\"), M2=PROBEVOLATILE(\"b\"), M3=PROBEVOLATILE(\"b\")")
    c("M1").setFormula('=PROBEVOLATILE("a")')
    c("M2").setFormula('=PROBEVOLATILE("b")')
    c("M3").setFormula('=PROBEVOLATILE("b")')
    print("values:", [c(n).getString() for n in ("M1", "M2", "M3")])

    mark("2. clear M1 (only user of \"a\"), then calculateAll")
    c("M1").setString("")
    doc.calculateAll()
    time.sleep(1)

    mark("3. clear M2 (\"b\" still used by M3), then calculateAll")
    c("M2").setString("")
    doc.calculateAll()
    time.sleep(1)

    mark("4. change M3 args \"b\" -> \"c\" and read it")
    c("M3").setFormula('=PROBEVOLATILE("c")')
    print("M3:", c("M3").getString())
    time.sleep(1)

    mark("5. delete row 3 (M3 holds \"c\")")
    sh.getRows().removeByIndex(2, 1)
    doc.calculateAll()
    time.sleep(1)

    mark("6. enter N1=PROBEVOLATILE(\"d\") then close the document")
    c("N1").setFormula('=PROBEVOLATILE("d")')
    print("N1:", c("N1").getString())
    doc.close(True)
    time.sleep(1)
    mark("7. after close")
    try:
        desktop.terminate()
    except Exception:
        pass
    proc.wait(timeout=30)
    with open(driver.LOG_PATH, encoding="utf-8") as f:
        for line in f:
            if line.startswith("----") or "volatile" in line or "probeVolatile" in line:
                print(line.rstrip())


if __name__ == "__main__":
    main()
