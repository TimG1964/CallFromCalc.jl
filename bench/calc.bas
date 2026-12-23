REM The macro of calc.jl: times the formulas in cases.tsv. Uses test/e2e_helpers.bas.
Function CellsOf(sh As Object, rows As Long, cols As Long) As Object
    CellsOf = sh.getCellRangeByPosition(0, 0, cols - 1, rows - 1)
End Function

REM Fills a column of the Data sheet with values that Julia makes.
Sub Fill(sh As Object, col As Integer, expr As String, n As Long)
    Dim r As Object
    r = sh.getCellRangeByPosition(col, 0, col, n - 1)
    r.setArrayFormula("=JLEVAL(""" & expr & """)")
    Dim values
    values = r.getDataArray()
    r.setArrayFormula("")
    r.setDataArray(values)
End Sub

Sub Main
    Dim text As String, line As String, doc As Object, data As Object, out As Object, area As Object
    Dim f As Integer, k As Long, i As Integer, t As Long, p, rows As Long, cols As Long, last As Object
    On Error GoTo Failed
    Dim args(0) As New com.sun.star.beans.PropertyValue
    args(0).Name = "Hidden"
    args(0).Value = True
    doc = StarDesktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, args())
    data = doc.Sheets.getByIndex(0)
    data.Name = "Data"
    doc.Sheets.insertNewByName("Out", 1)
    out = doc.Sheets.getByName("Out")
    Scratch = data.getCellRangeByName("Z1")
    text = "julia=" & Jl("string(VERSION)") & Chr(10)
    Scratch.setFormula("")
    Fill(data, 0, "bench_numbers(100000)", 100000)
    Fill(data, 1, "bench_mixed(100000)", 100000)
    Fill(data, 2, "bench_text(100000)", 100000)
    Fill(data, 3, "bench_numbers(1000000)", 1000000)

    f = FreeFile
    Open Environ("CALLFROMCALC_BENCH_CASES") For Input As #f
    Do While Not Eof(f)
        Line Input #f, line
        If Len(line) > 0 And Left(line, 1) <> "#" Then
            p = Split(line, Chr(9))
            rows = CLng(p(2))
            cols = CLng(p(3))
            area = CellsOf(out, rows, cols)
            doc.lockControllers()
            If p(4) = "array" Then
                area.setArrayFormula(p(6))
            Else
                For k = 1 To rows
                    out.getCellByPosition(0, k - 1).setFormula(Replace(p(6), "{k}", CStr(k)))
                Next k
            End If
            doc.calculateAll()     ' not counted
            line = p(0) & "="
            For i = 1 To CInt(p(5))
                t = GetSystemTicks()
                doc.calculateAll() ' the only formulas in the document are this case's
                line = line & (GetSystemTicks() - t) & " "
            Next i
            last = out.getCellByPosition(cols - 1, rows - 1)
            If last.getError() <> 0 Or last.getString() = "" Or Left(last.getString(), 7) = "#JULIA:" Then line = line & "FAILED " & Show(last)
            text = text & line & Chr(10)
            area.clearContents(1023)
            If p(4) = "array" Then area.setArrayFormula("")
            doc.unlockControllers()
        End If
    Loop
    Close #f
    ' four asynchronous calls of a second each, at once
    t = GetSystemTicks()
    For k = 1 To 4
        out.getCellByPosition(0, k - 1).setFormula("=JL.BENCH_SLOW(" & k & ")")
    Next k
    i = 0
    Do While i < 4 And GetSystemTicks() - t < 60000
        Wait 10
        i = 0
        For k = 1 To 4
            If out.getCellByPosition(0, k - 1).getError() = 0 Then i = i + 1
        Next k
    Loop
    text = text & "4 async calls of 1 s=" & (GetSystemTicks() - t) & Chr(10)
    Report(text)
    doc.close(True)
    StarDesktop.terminate()
    Exit Sub
Failed:
    Report(text & "basic error=" & Err & " at line " & Erl & ": " & Error$ & Chr(10))
    StarDesktop.terminate()
End Sub
