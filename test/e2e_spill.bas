REM TEST ONLY: the macro of e2e_spill.jl, which says what it checks. Uses e2e_helpers.bas.
Dim Doc As Object, Sh As Object, Text As String, Sep As String

' The text of each cell of a range: columns separated by a space, rows by a slash.
Function Block(sheet As Object, addr As String) As String
    Dim r As Object, i As Integer, j As Integer, s As String
    r = sheet.getCellRangeByName(addr)
    For i = 0 To r.Rows.Count - 1
        If i > 0 Then s = s & "/"
        For j = 0 To r.Columns.Count - 1
            If j > 0 Then s = s & " "
            s = s & r.getCellByPosition(j, i).getString()
        Next j
    Next i
    Block = s
End Function

' Enters a formula as typing it and pressing Enter does. (setFormula never makes one that
' spills.) It is written with commas, which become the separator this LibreOffice shows.
Sub EnterAt(addr As String, f As String)
    Dim a(0) As New com.sun.star.beans.PropertyValue
    Doc.CurrentController.select(Sh.getCellRangeByName(addr))
    a(0).Name = "StringName"
    a(0).Value = Join(Split(f, ","), Sep)
    createUnoService("com.sun.star.frame.DispatchHelper").executeDispatch(Doc.CurrentController.Frame, ".uno:EnterString", "", 0, a())
End Sub

Sub Main
    Dim k As Integer, n As Integer, col As String, file As Object, fs As Object, typed, supported As Integer
    On Error GoTo Failed
    supported = HasFormattedResult()
    Text = "supported=" & supported & Chr(10)
    Dim args(0) As New com.sun.star.beans.PropertyValue
    args(0).Name = "Hidden"
    args(0).Value = True

    ' Formulas saved in a file: the k-th fills cells from row 5k+1, in D:F ours and in H:J Calc's own.
    file = StarDesktop.loadComponentFromURL(ConvertToURL(Environ("CALLFROMCALC_E2E_FILE")), "_blank", 0, args())
    fs = file.Sheets.getByIndex(0)
    file.calculateAll()
    n = CInt(Environ("CALLFROMCALC_E2E_COUNT"))
    For k = 0 To n - 1
        Text = Text & "file" & (k + 1) & "=" & Block(fs, "D" & (5 * k + 1) & ":F" & (5 * k + 3)) & Chr(10)
        Text = Text & "calc" & (k + 1) & "=" & Block(fs, "H" & (5 * k + 1) & ":J" & (5 * k + 3)) & Chr(10)
    Next k
    fs.getCellRangeByName("A3").setValue(100)       ' the formulas follow their inputs
    file.calculateAll()
    For k = 0 To n - 1
        Text = Text & "changed" & (k + 1) & "=" & Block(fs, "D" & (5 * k + 1) & ":F" & (5 * k + 3)) & Chr(10)
    Next k
    file.close(True)

    If supported = 1 Then
        Doc = StarDesktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, args())
        Sh = Doc.Sheets.getByIndex(0)
        For k = 0 To 2
            Sh.getCellByPosition(0, k).setValue(k + 1)
            Sh.getCellByPosition(1, k).setValue(10 * (k + 1))
        Next k
        Sh.getCellRangeByName("Z1").setFormula("=SUM(1;2)")
        Sep = Mid(Sh.getCellRangeByName("Z1").FormulaLocal, 7, 1)
        typed = Split(Environ("CALLFROMCALC_E2E_TYPED"), Chr(10))
        For k = 0 To UBound(typed)
            EnterAt("D" & (5 * k + 1), typed(k))
        Next k
        Doc.calculateAll()
        For k = 0 To UBound(typed)
            Text = Text & "typed" & (k + 1) & "=" & Block(Sh, "D" & (5 * k + 1) & ":F" & (5 * k + 3)) & Chr(10)
        Next k
        Doc.close(True)
    End If
    Report(Text & "end=1" & Chr(10))
    StarDesktop.terminate()
    Exit Sub
Failed:
    Report(Text & "basic error " & Err & " at line " & Erl & ": " & Error$ & Chr(10))
    StarDesktop.terminate()
End Sub
