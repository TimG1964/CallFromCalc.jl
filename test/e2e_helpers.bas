REM TEST ONLY: helpers for the macros that e2e_common.jl's run_macro puts into a test profile.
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

' 1 in LibreOffice 27.2 or later, which has this type, otherwise 0.
Function HasFormattedResult() As Integer
    Dim s As Object
    HasFormattedResult = 0
    On Error GoTo Missing
    s = CreateUnoStruct("com.sun.star.sheet.FormattedResult")   ' Null, not an error, if unknown
    If Not IsNull(s) Then HasFormattedResult = 1
Missing:
End Function

