REM TEST ONLY: the macro test/e2e_sweep.jl installs into a test profile and LibreOffice runs.
REM See e2e_sweep.jl for what it checks.
Option Explicit
Dim Scratch As Object

Function Jl(expr As String)
    Scratch.setFormula("=JLEVAL(""" & Replace(expr, """", """""") & """)")
    If Scratch.getError() <> 0 Then
        Jl = "Err:" & Scratch.getError()
    ElseIf Scratch.FormulaResultType2 = 1 Then
        Jl = Scratch.getValue()
    Else
        Jl = Scratch.getString()
    End If
End Function

Function Show(c As Object) As String
    If c.getError() <> 0 Then
        Show = "Err:" & c.getError()
    ElseIf c.FormulaResultType2 = 1 Then
        Show = CStr(c.getValue())
    Else
        Show = c.getString()
    End If
End Function

Sub Report(text As String)
    Dim f As Integer
    f = FreeFile
    Open Environ("CALLFROMCALC_E2E_OUT") For Output As #f
    Print #f, text
    Close #f
End Sub

Sub Main
    Dim text As String, doc As Object, sh As Object, i1 As Object, i3 As Object
    Dim t As Long, k As Integer, swept As Integer, g0 As Long, hi As String
    On Error GoTo Failed
    Dim args(0) As New com.sun.star.beans.PropertyValue
    args(0).Name = "Hidden"
    args(0).Value = True
    doc = StarDesktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, args())
    sh = doc.Sheets.getByIndex(0)
    Scratch = sh.getCellRangeByName("Z1")
    text = "julia=" & Jl("6*7") & Chr(10)

    i1 = sh.getCellRangeByName("I1")
    i1.setFormula("=JL.SLOWMODEL(4)")
    t = 0
    Do While Left(i1.getString(), 9) <> "jl:Model#" And t < 1200
        Wait 100
        t = t + 1
    Loop
    hi = i1.getString()
    text = text & "handle=" & hi & Chr(10)

    For k = 1 To 4
        sh.getCellRangeByName("J" & k).setFormula("=JL.SLOWDOUBLE(" & (199 + k) & ")")
    Next k
    Wait 300
    swept = 0
    For k = 1 To 2
        g0 = Jl("CallFromCalc.HANDLES.generation")
        Jl("sweep_handles()")
        sh.getCellRangeByName("A5").setFormula("=JLEVAL(""" & k & "+0"")")  ' a call, which carries the sweep request
        t = 0
        Do While t < 200
            Wait 100
            t = t + 1
            If Jl("Int(CallFromCalc.HANDLES.generation > " & g0 & " && !CallFromCalc.HANDLES.sweeping)") = 1 Then
                swept = swept + 1
                Exit Do
            End If
        Loop
    Next k
    text = text & "swept=" & swept & Chr(10)

    i3 = sh.getCellRangeByName("I3")
    i3.setFormula("=JL.APPLY(""" & hi & """;3)")
    text = text & "i3=" & Show(i3) & Chr(10)
    If i3.getError() <> 0 Then text = text & "lasterror=" & Jl("CallFromCalc._last_error[]") & Chr(10)
    Report(text)
    doc.close(True)
    StarDesktop.terminate()
    Exit Sub
Failed:
    Report(text & "basic error " & Err & " at line " & Erl & ": " & Error$ & Chr(10))
    StarDesktop.terminate()
End Sub
