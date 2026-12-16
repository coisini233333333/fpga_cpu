param(
    [string]$Port = 'COM3',
    [string]$Vivado = 'G:\AMDDesignTools\2025.2\Vivado\bin\vivado.bat',
    [string]$Python = '',
    [string]$OutputDir = ''
)
# ILA 采集协调器。Vivado 负责 JTAG 和采样，Python 负责按请求经 UART 注入测试程序。
# 两个进程借助暂存目录中的 .request 和 .done 文件同步，隔离 Vivado 修改的运行环境。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$out = if ($OutputDir) { (Resolve-Path -LiteralPath $OutputDir).Path } else { Join-Path $root 'build/hx7a75c_regression' }
if (!$Python) { $Python = Join-Path $root '.venv/Scripts/python.exe' }
# 每次采集使用新的目录，避免上次的 CSV 或请求文件被误读。
$stage = Join-Path ([IO.Path]::GetTempPath()) ('hx7_capture_' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
$stem = 'fpga_cpu_advanced_hx7a75c_ila'
Copy-Item -LiteralPath (Join-Path $out "$stem.bit"), (Join-Path $out "$stem.ltx"), (Join-Path $PSScriptRoot 'capture_hx7a75c.tcl') -Destination $stage
$launch = Join-Path $stage 'capture.cmd'
'@echo off', ('"{0}" -mode batch -source capture_hx7a75c.tcl -nojournal -log capture.log' -f $Vivado) |
    Set-Content -LiteralPath $launch -Encoding ascii
# 后台启动 Vivado。其 Tcl 脚本会在每次布置好触发器后写出请求文件。
$process = Start-Process -FilePath $env:ComSpec -ArgumentList '/d', '/c', 'capture.cmd' -WorkingDirectory $stage -WindowStyle Hidden -PassThru
$records = [ordered]@{}
while (!$process.HasExited) {
    foreach ($request in Get-ChildItem -LiteralPath $stage -Filter '*.request' -File) {
        if ($records.Contains($request.BaseName)) { continue }
        $stimulus = (Get-Content -LiteralPath $request.FullName -Raw).Trim()
        # board_regression.py 根据 stimulus 选择 UART、停止或乱序样例。
        $reply = & $Python -X utf8 (Join-Path $root 'tests/board_regression.py') --port $Port --capture $stimulus
        $rc = $LASTEXITCODE
        $records[$request.BaseName] = @{ exit_code = $rc; response = ($reply -join "`n") }
        $temp = Join-Path $stage ($request.BaseName + '.reply')
        Set-Content -LiteralPath $temp -Encoding ascii -Value $rc
        Move-Item -LiteralPath $temp -Destination (Join-Path $stage ($request.BaseName + '.done'))
    }
    Start-Sleep -Milliseconds 75
}
$process.WaitForExit()
# 导出波形 CSV、硬件采样数据和日志，供独立的 check_ila_capture.py 复核。
Get-ChildItem -LiteralPath $stage -File | Where-Object Extension -in '.csv','.ila','.log' | Copy-Item -Destination $out -Force
$records | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $out 'capture_stimuli.json') -Encoding utf8
Get-Content -LiteralPath (Join-Path $stage 'capture.log') -Tail 35
if ($process.ExitCode -ne 0 -or $records.Count -ne 4) { throw "ILA capture failed. Logs: $out" }
