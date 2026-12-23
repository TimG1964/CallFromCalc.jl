REM TEST ONLY: the macro of e2e_documents.jl, which says what it checks. Uses e2e_helpers.bas.
Sub Main
    Const N = 70
    Dim text As String, docs(N) As Object, k As Integer, t As Long, before As String, after As String
    Dim generation As Long
    On Error GoTo Failed
    Dim args(0) As New com.sun.star.beans.PropertyValue
    args(0).Name = "Hidden"
    args(0).Value = True
    For k = 1 To N
        docs(k) = StarDesktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, args())
        docs(k).Sheets.getByIndex(0).getCellRangeByName("A1").setFormula("=JL.MODEL(" & k & ")")
        before = before & Show(docs(k).Sheets.getByIndex(0).getCellRangeByName("A1")) & " "
    Next k
    Scratch = docs(1).Sheets.getByIndex(0).getCellRangeByName("Z1")
    text = "made=" & Jl("handle_count()") & Chr(10)
    generation = Jl("CallFromCalc.HANDLES.generation")
    Jl("sweep_handles()")
    docs(1).Sheets.getByIndex(0).getCellRangeByName("B1").setFormula("=JLEVAL(""1+0"")")   ' carries the sweep request
    Do While t < 300
        Wait 100
        t = t + 1
        If Jl("Int(CallFromCalc.HANDLES.generation > " & generation & " && !CallFromCalc.HANDLES.sweeping)") = 1 Then
            text = text & "swept=1" & Chr(10)
            Exit Do
        End If
    Loop
    text = text & "kept=" & Jl("handle_count()") & Chr(10)
    For k = 1 To N
        after = after & Show(docs(k).Sheets.getByIndex(0).getCellRangeByName("A1")) & " "
    Next k
    text = text & "same=" & IIf(before = after, "yes", "no") & Chr(10)
    Report(text)
    For k = 1 To N
        docs(k).close(True)
    Next k
    StarDesktop.terminate()
    Exit Sub
Failed:
    Report(text & "basic error " & Err & " at line " & Erl & ": " & Error$ & Chr(10))
    StarDesktop.terminate()
End Sub
