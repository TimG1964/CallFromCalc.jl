REM TEST ONLY: the macro of e2e_async.jl, which says what it checks. Uses e2e_helpers.bas.
Function Values(sh As Object) As String
    Dim k As Integer, s As String
    For k = 1 To 6
        s = s & " " & Show(sh.getCellRangeByName("A" & k))
    Next k
    Values = Trim(s)
End Function

Function WaitForValues(sh As Object) As String
    Dim t As Long
    Do While InStr(Values(sh), "Err:") > 0 And t < 300
        Wait 100
        t = t + 1
    Loop
    WaitForValues = Values(sh)
End Function

Sub Main
    Dim text As String, doc As Object, sh As Object, k As Integer
    On Error GoTo Failed
    Dim args(0) As New com.sun.star.beans.PropertyValue
    args(0).Name = "Hidden"
    args(0).Value = True
    doc = StarDesktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, args())
    sh = doc.Sheets.getByIndex(0)
    Scratch = sh.getCellRangeByName("Z1")
    text = "julia=" & Jl("6*7") & Chr(10)
    For k = 1 To 6
        sh.getCellRangeByName("A" & k).setFormula("=JL.COUNTED(7)")
    Next k
    text = text & "values=" & WaitForValues(sh) & Chr(10)
    Wait 3000   ' any further computations finish
    text = text & "calls=" & Jl("calls[]") & Chr(10)
    Wait 4000   ' longer than the add-in keeps a finished result for cells still to ask for it
    doc.calculateAll()
    Wait 2500
    text = text & "again=" & WaitForValues(sh) & Chr(10)
    Wait 3000
    text = text & "calls_again=" & Jl("calls[]") & Chr(10)
    Report(text)
    doc.close(True)
    StarDesktop.terminate()
    Exit Sub
Failed:
    Report(text & "basic error " & Err & " at line " & Erl & ": " & Error$ & Chr(10))
    StarDesktop.terminate()
End Sub
