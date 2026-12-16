param(
    [ValidateSet('course','advanced','isa_advanced','serial_course','serial_advanced','differential_course','differential_advanced')]
    [string]$Suite='serial_advanced',
    [string]$VivadoBin='G:\AMDDesignTools\2025.2\Vivado\bin',
    [string]$Python=''
)
# 单个仿真套件的可复现入口。每次运行建立独立目录，便于保留日志和波形。
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
# 套件名决定 CPU 配置、测试顶层和是否包含 UART 或差分参考模型。
$profile=if($Suite.EndsWith('advanced')) { 'advanced' } else { 'course' }
$isSerial=$Suite.StartsWith('serial')
$isDifferential=$Suite.StartsWith('differential')
$top=if($isSerial) { 'tb_serial' } elseif($isDifferential) { 'tb_differential' } elseif($Suite -eq 'isa_advanced') { 'tb_course_isa' } else { "tb_$profile" }
$baseOut=Join-Path $root "build\sim_$Suite"
$out=Join-Path $baseOut ((Get-Date -Format 'yyyyMMdd_HHmmss')+'_'+[guid]::NewGuid().ToString('N').Substring(0,6))
New-Item -ItemType Directory -Force -Path $out | Out-Null
$sources=@(Get-ChildItem -LiteralPath (Join-Path $root "rtl\$profile") -File |
    Where-Object Extension -in '.v','.sv' | ForEach-Object FullName)
# 串口集成仿真需要 SoC、UART 与加载器 RTL，纯 CPU 仿真不需要。
if($isSerial) {
    $sources+=@(Get-ChildItem -LiteralPath (Join-Path $root 'rtl\soc') -Filter '*.sv' | ForEach-Object FullName)
}
$sources+=Join-Path $root "sim\$top.sv"
function Invoke-Stage([string]$tool,[string[]]$argv) {
    # Vivado 子工具以一致的错误处理方式调用，失败时立即停止后续阶段。
    & (Join-Path $VivadoBin "$tool.bat") @argv
    if($LASTEXITCODE -ne 0) { throw "$tool failed ($LASTEXITCODE)" }
}
Push-Location $out
try {
    if(($isSerial -or $isDifferential) -and !$Python) {
        $localPython=Join-Path $env:USERPROFILE 'miniforge3\python.exe'
        $Python=if(Test-Path -LiteralPath $localPython) { $localPython } else { 'python' }
    }
    $defines=if($profile -eq 'course') { @('-d','COURSE') } else { @() }
    if($isDifferential) {
        # 先生成由软件参考模型给出的输入与期望状态向量。
        & $Python (Join-Path $root 'tests\generate_cpu_vectors.py') --output-dir .
        if($LASTEXITCODE -ne 0) { throw 'Reference corpus generation failed' }
        $defines=@($defines)+@('-i','.')
    }
    Invoke-Stage 'xvlog' (@('--sv')+@($defines)+$sources)
    Invoke-Stage 'xelab' @("work.$top",'-s','cpu_test','--debug','typical','--mt','off')
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'sim_waves.tcl') -Destination 'sim_waves.tcl' -Force
    $simArgs=@('cpu_test','-tclbatch','sim_waves.tcl','-onfinish','stop','-onerror','quit')
    if($isSerial) {
        # 用真正的编译器生成装载镜像，而不是把测试字直接塞入内部存储器。
        & $Python (Join-Path $root 'compiler\fpga_cc.py') (Join-Path $root 'examples\sum_1_100.cpp') --profile $profile -o 'compiled_sum'
        if($LASTEXITCODE -ne 0) { throw 'Compiler failed for the UART integration fixture' }
        $words=(Get-Item -LiteralPath 'compiled_sum.bin').Length/2
        $simArgs+=@('-testplusarg',('"COMPILED_WORDS='+$words+'"'))
    }
    Invoke-Stage 'xsim' $simArgs
    if(!(Select-String -LiteralPath 'xsim.log' -Pattern 'PASS' -Quiet) -or
        (Select-String -LiteralPath 'xsim.log' -Pattern 'Fatal:|ERROR:' -Quiet)) {
        throw "No clean PASS in $out\xsim.log"
    }
    Set-Content -LiteralPath (Join-Path $baseOut 'latest_success.txt') -Value $out
    Write-Output "Verified output: $out"
} finally { Pop-Location }
