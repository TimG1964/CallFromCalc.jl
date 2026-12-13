# TEST HARNESS ONLY: create/initialise an isolated LibreOffice profile by
# starting headless soffice once and shutting it down cleanly.
import driver  # argv[1] = profile dir

proc, ctx = driver.start_office()
desktop = ctx.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", ctx)
try:
    desktop.terminate()
except Exception:
    pass
proc.wait(timeout=60)
print("profile initialised, soffice exit code", proc.returncode)
