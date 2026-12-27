REM TEST ONLY: the macro of e2e_formats.jl, which says what it checks. Uses e2e_helpers.bas.
Dim Doc As Object, Sh As Object, Text As String
Dim Keys(20) As String, Cells(20) As String, Count As Integer

Sub Add(key As String, addr As String)
    Text = Text & key & "=" & Sh.getCellRangeByName(addr).getString() & Chr(10)
End Sub

Sub Formula(key As String, addr As String, f As String)
    Sh.getCellRangeByName(addr).setFormula(f)
    Keys(Count) = key
    Cells(Count) = addr
    Count = Count + 1
End Sub

Sub Main
    Dim i As Integer, j As Integer, t As Long, s As String, c As Object, r As Object
    Dim loc As New com.sun.star.lang.Locale
    On Error GoTo Failed
    Text = "supported=" & HasFormattedResult() & Chr(10)
    Dim args(0) As New com.sun.star.beans.PropertyValue
    args(0).Name = "Hidden"
    args(0).Value = True
    Doc = StarDesktop.loadComponentFromURL("private:factory/scalc", "_blank", 0, args())
    Sh = Doc.Sheets.getByIndex(0)
    ' What Calc's own functions show, in whatever language this LibreOffice has.
    Formula("calc_date", "A1", "=DATE(2026;12;27)")
    Formula("calc_time", "A2", "=TIME(6;30;0)")
    Formula("calc_true", "A3", "=TRUE()")
    Formula("calc_false", "A4", "=FALSE()")

    Formula("date", "B1", "=JLEVAL(""Date(2026,12,27)"")")
    Formula("time", "B2", "=JLEVAL(""Time(6,30)"")")
    Formula("true", "B3", "=JLEVAL(""true"")")
    Formula("datetime", "B4", "=JLEVAL(""DateTime(2026,12,27,6)"")")
    Formula("duration", "B5", "=JLEVAL(""Hour(36)"")")
    Formula("days", "B6", "=JLEVAL(""Date(2026,12,27)-Date(2026,12,24)"")")
    Formula("number", "B7", "=JLEVAL(""1.5"")")
    Formula("text", "B8", "=JLEVAL(""string(Date(2026,12,27))"")")
    Formula("day_after", "B9", "=JLEVAL(""Date(2026,12,26)"")+1")

    c = Sh.getCellRangeByName("B10")     ' a format the user has given the cell
    c.NumberFormat = Doc.NumberFormats.queryKey("0.00", loc, False)
    Formula("user_format", "B10", "=JLEVAL(""Date(2026,12,27)"")")

    r = Sh.getCellRangeByName("D1:G3")
    r.setArrayFormula("=JLEVAL(""(d=[Date(2026,12,27),missing], n=[1.5,2.5], b=[true,false], s=[:x,:y])"")")
    Sh.getCellRangeByName("I1:I2").setArrayFormula("=JLEVAL(""[Date(2026,12,27),Date(2026,12,27)]"")")
    Sh.getCellRangeByName("J1:J2").setArrayFormula("=JLEVAL(""[true,false]"")")

    ' A cell set by a macro takes the format of its result, Calc's own functions' too, only when
    ' it is next calculated.
    Doc.calculateAll()
    For i = 0 To Count - 1
        Add(Keys(i), Cells(i))
    Next i
    For i = 0 To 2
        For j = 0 To 3
            s = s & "[" & r.getCellByPosition(j, i).getString() & "]"
        Next j
    Next i
    Text = Text & "table=" & s & Chr(10)
    Add("dates_1", "I1") : Add("dates_2", "I2")
    Add("bools_1", "J1") : Add("bools_2", "J2")

    c = Sh.getCellRangeByName("L1")
    c.setFormula("=JL.SLOWDATE()")
    Do While c.getError() <> 0 And t < 300
        Wait 100
        t = t + 1
    Loop
    Add("async_date", "L1")
    Report(Text)
    Doc.close(True)
    StarDesktop.terminate()
    Exit Sub
Failed:
    Report(Text & "basic error " & Err & " at line " & Erl & ": " & Error$ & Chr(10))
    StarDesktop.terminate()
End Sub
