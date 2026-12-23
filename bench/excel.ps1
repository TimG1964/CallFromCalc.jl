# Times the formulas in cases.tsv in 64-bit Excel, through CallFromExcel, for comparison with
# calc.jl on the same PC. In PowerShell, from the repository root:
#
#   powershell -ExecutionPolicy Bypass -File bench\excel.ps1 [group,group...]
#
# Needs CallFromExcel installed (its installme()), and DataFrames in Julia's default
# environment. Starts a hidden Excel of its own, with a workbook that is never saved, and ends
# it and its Julia; any other Excel is left alone. Groups are in cases.tsv; by default all but "big".
#
# The method follows CallFromExcel.jl's bench/Run-ExcelBench.ps1 (MIT, (c) Philip Swannell):
# retrying while Excel is busy, and ending Excel and Julia afterwards. Each time is a
# recalculation of the case's formulas; the first calculation isn't counted.

param([string]$Groups = "")
$ErrorActionPreference = "Stop"
$started = Get-Date

$options = Get-Item "HKCU:\Software\Microsoft\Office\16.0\Excel\Options"
$xll = $options.GetValueNames() | Where-Object { $_ -like "OPEN*" } | ForEach-Object { $options.GetValue($_) } |
    ForEach-Object { if ($_ -match '"([^"]*CallFromExcel[^"]*\.xll)"') { $matches[1] } } | Select-Object -First 1
if (-not $xll) { throw "CallFromExcel's add-in isn't installed. In Julia: using CallFromExcel; CallFromExcel.installme()" }

Add-Type -Namespace Win32 -Name User32 -MemberDefinition '[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr hWnd, out uint processId);'

# Excel refuses calls while it is busy: try again.
function Retry([scriptblock]$Call) {
    for ($i = 0; $i -lt 300; $i++) {
        try { $r = & $Call; return , $r }
        catch {
            if ($_.Exception.Message -notmatch "0x80010001|0x8001010A|rejected|null-valued expression") { throw }
            Start-Sleep -Milliseconds 200
        }
    }
    throw "Excel stayed busy"
}
function Get-Median([double[]]$v) {
    $s = @($v | Sort-Object); $n = $s.Count
    if ($n % 2) { $s[($n - 1) / 2] } else { ($s[$n / 2 - 1] + $s[$n / 2]) / 2 }
}

$cases = Get-Content (Join-Path $PSScriptRoot "cases.tsv") | Where-Object { $_ -and -not $_.StartsWith("#") } | ForEach-Object {
    $p = $_ -split "`t"
    [pscustomobject]@{ name = $p[0]; group = $p[1]; rows = [int]$p[2]; cols = [int]$p[3]; how = $p[4]; runs = [int]$p[5]; formula = $p[7] }
}
$wanted = if ($Groups) { $Groups -split "," } else { $cases.group | Select-Object -Unique | Where-Object { $_ -ne "big" } }
$cases = $cases | Where-Object { $wanted -contains $_.group }

$excel = New-Object -ComObject Excel.Application
$excelPid = [uint32]0
[void][Win32.User32]::GetWindowThreadProcessId([System.IntPtr]$excel.Hwnd, [ref]$excelPid)
$report = @()
try {
    $excel.Visible = $false
    $excel.DisplayAlerts = $false
    if (-not (Retry { $excel.RegisterXLL($xll) })) { throw "RegisterXLL failed: $xll" }
    $wb = Retry { $excel.Workbooks.Add() }
    Retry { $excel.Calculation = -4135 } | Out-Null       # manual: only what is timed calculates
    $data = Retry { $wb.Worksheets.Item(1) }
    Retry { $data.Name = "Data" } | Out-Null
    $out = Retry { $wb.Worksheets.Add() }

    $cell = Retry { $out.Range("A1") }
    Retry { $cell.Formula2 = "=JuliaLaunch()" } | Out-Null
    $text = Retry { $cell.Text }
    if ($text -match "^#|rror") { throw "JuliaLaunch failed: $text" }
    $functions = (Join-Path $PSScriptRoot "functions.jl") -replace "\\", "/"
    Retry { $cell.Formula2 = "=JuliaInclude(""$functions"")" } | Out-Null
    $text = Retry { $cell.Text }
    if ($text -match "^#") { throw "JuliaInclude failed: $text" }
    $versions = Retry { $excel.Evaluate('JuliaEval("string(VERSION, "", --threads="", Threads.nthreads(), "","", Threads.nthreads(:interactive), ""; CallFromExcel "", pkgversion(CallFromExcel), "", HTTP "", pkgversion(CallFromExcel.HTTP))")') }
    Retry { $out.Cells.Clear() } | Out-Null

    foreach ($fill in @(@("A", "bench_numbers(100000)", 100000), @("B", "bench_mixed(100000)", 100000),
                        @("C", "bench_text(100000)", 100000), @("D", "bench_numbers(1000000)", 1000000))) {
        $c, $expr, $n = $fill
        $top = Retry { $data.Range("${c}1") }
        Retry { $top.Formula2 = "=JuliaEval(""$expr"")" } | Out-Null
        $block = Retry { $r = $data.Range("${c}1:${c}$n"); , $r }
        $values = Retry { $v = $block.Value2; , $v }
        Retry { $block.Clear() } | Out-Null
        Retry { $block.Value2 = $values } | Out-Null
        $values = $null
    }

    foreach ($case in $cases) {
        Retry { $out.Cells.Clear() } | Out-Null
        if ($case.how -eq "array") {
            $timed = Retry { $r = $out.Range("A1"); , $r }
            Retry { $timed.Formula2 = $case.formula } | Out-Null
        }
        else {
            for ($k = 1; $k -le $case.rows; $k++) {
                $c = Retry { $r = $out.Range("A$k"); , $r }
                Retry { $c.Formula2 = $case.formula.Replace("{k}", "$k") } | Out-Null
            }
            $timed = Retry { $r = $out.Range("A1:A$($case.rows)"); , $r }
        }
        Retry { $timed.Calculate() } | Out-Null            # not counted
        $times = for ($i = 0; $i -lt $case.runs; $i++) {
            $clock = [Diagnostics.Stopwatch]::StartNew()
            Retry { $timed.Calculate() } | Out-Null
            $clock.Elapsed.TotalMilliseconds
        }
        $last = Retry { $out.Cells.Item($case.rows, $case.cols).Text }
        if (-not $last -or $last -like "#*") { $report += "| $($case.name) | FAILED: $last | |"; continue }
        $report += "| {0} | {1:0} | {2:0} |" -f $case.name, (Get-Median $times), ($times | Measure-Object -Minimum).Minimum
    }
    $excelVersion = "$($excel.Version) build $($excel.Build)"
}
finally {
    try { $excel.Workbooks | ForEach-Object { $_.Close($false) }; $excel.Quit() } catch {}
    [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($excel)
    # An Excel started like this may not exit by itself. Only ever the one started above.
    if ($excelPid -ne 0) {
        $p = Get-Process -Id $excelPid -ErrorAction SilentlyContinue
        if ($p -and $p.ProcessName -eq "EXCEL" -and -not $p.WaitForExit(5000)) { Stop-Process -Id $excelPid -Force -ErrorAction SilentlyContinue }
    }
    # The Julia that JuliaLaunch started since this script began: the processes running its
    # start-up script (with juliaup, a launcher too) and their children.
    $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object { $_.CreationDate -ge $started })
    $ours = @($all | Where-Object { $_.CommandLine -match "@CallFromExcel[\\/]+StartUp_" } | ForEach-Object { $_.ProcessId })
    do {
        $more = @($all | Where-Object { $_.Name -like "julia*" -and $_.ParentProcessId -in $ours -and $_.ProcessId -notin $ours } | ForEach-Object { $_.ProcessId })
        $ours += $more
    } while ($more.Count -gt 0)
    foreach ($id in $ours) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
}

$cpu = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()
Write-Output "$cpu; Excel $excelVersion; Julia $versions`n"
Write-Output "| Test | Median ms | Fastest ms |`n|:--|--:|--:|"
$report | Write-Output
