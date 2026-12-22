param(
    [string]$VivadoBin = 'G:\AMDDesignTools\2025.2\Vivado\bin'
)

# 生成验收用 WDB。测试程序为课程讲义的 1..100 连加，保留完整取指、
# 微程序、ROB、寄存器和数据端口变化。输出目录每次独立，避免覆盖旧证据。
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root ('build\acceptance_wave\' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
New-Item -ItemType Directory -Force -Path $out | Out-Null
$vivado = Join-Path $VivadoBin 'bin\xvlog.bat'
if (!(Test-Path -LiteralPath $vivado)) { $vivado = Join-Path $VivadoBin 'xvlog.bat' }
if (!(Test-Path -LiteralPath $vivado)) { throw "Vivado xsim tools not found below $VivadoBin" }

$sources = @(
    Get-ChildItem -LiteralPath (Join-Path $root 'rtl\course') -Filter '*.v' | ForEach-Object FullName
) + (Join-Path $root 'sim\tb_course_isa.sv')
$wave = Join-Path $PSScriptRoot 'acceptance_waves.tcl'
Push-Location $out
try {
    # XSim Tcl 路径会把反斜杠解释为转义字符。复制到当前 ASCII 工作目录，
    # 让验收脚本在中英文用户名和仓库路径下都可运行。
    Copy-Item -LiteralPath $wave -Destination 'acceptance_waves.tcl'
    & $vivado --sv @($sources)
    if ($LASTEXITCODE) { throw 'xvlog failed' }
    $xelab = Join-Path (Split-Path $vivado -Parent) 'xelab.bat'
    & $xelab work.tb_course_isa -s acceptance_sum --debug typical --mt off
    if ($LASTEXITCODE) { throw 'xelab failed' }
    $xsim = Join-Path (Split-Path $vivado -Parent) 'xsim.bat'
    & $xsim acceptance_sum -tclbatch acceptance_waves.tcl -wdb acceptance_sum.wdb -testplusarg ACCEPTANCE_ONLY -onfinish stop -onerror quit
    if ($LASTEXITCODE) { throw 'xsim failed' }
    if (!(Select-String -LiteralPath xsim.log -Pattern 'ACCEPTANCE_WAVE_CAPTURED' -Quiet)) {
        throw 'Acceptance waveform marker missing'
    }
    Write-Output "Acceptance waveform: $out\acceptance_sum.wdb"
    Write-Output "Wave layout: $out\acceptance_sum.wcfg"
} finally {
    Pop-Location
}
