param(
    [string]$VivadoBin='G:\AMDDesignTools\2025.2\Vivado\bin',
    [string]$Python='',
    [switch]$Rebuild
)
# 上板前的完整门禁。依次运行 Python 单测、六组 RTL 仿真、可选参考板构建和交付包校验。
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
if(!$Python) {
    $venv=Join-Path $root '.venv\Scripts\python.exe'
    $Python=if(Test-Path -LiteralPath $venv) { $venv } else { 'python' }
}
Push-Location $root
try {
    # 协议和编译器先做快速单元测试，避免将明显错误带入代价较高的 Vivado 仿真。
    & $Python -m unittest discover -s tests -p 'host_test_*.py'
    if($LASTEXITCODE -ne 0) { throw 'Host and compiler unit tests failed' }
    # 覆盖两种 CPU、软件参考差分和端到端 UART 加载路径。
    foreach($suite in @('course','advanced','isa_advanced','differential_course','differential_advanced','serial_course','serial_advanced')) {
        & (Join-Path $PSScriptRoot 'run_sim.ps1') -Suite $suite -VivadoBin $VivadoBin -Python $Python
    }
    if($Rebuild) {
        # 仅在显式请求时调用耗时较长的实现和位流构建。
        foreach($profile in @('course','advanced')) {
            & (Join-Path $PSScriptRoot 'build_7020.ps1') -Profile $profile -VivadoBin $VivadoBin
        }
    }
    & $Python (Join-Path $PSScriptRoot 'package_7020.py')
    if($LASTEXITCODE -ne 0) { throw 'Artifact packaging failed' }
} finally { Pop-Location }
