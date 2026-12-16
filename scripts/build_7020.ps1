param(
    [ValidateSet('course','advanced')] [string]$Profile='advanced',
    [string]$VivadoBin='G:\AMDDesignTools\2025.2\Vivado\bin'
)
# 此包装器为 Navigator 构建提供干净的 ASCII 临时目录、输入指纹和清晰的产物目录。
# Vivado 在含非 ASCII 路径的 Windows 环境中可能无法稳定调用工作进程。
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$out=Join-Path $root 'build\navigator7020'
New-Item -ItemType Directory -Force -Path $out | Out-Null
# 将构建所需目录复制到临时目录，原工作区只保留最终产物和日志。
$stage=Join-Path ([System.IO.Path]::GetTempPath()) ('fpga_cpu_'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $stage | Out-Null
foreach($item in @('rtl','boards','scripts')) {
    Copy-Item -LiteralPath (Join-Path $root $item) -Destination $stage -Recurse
}
# 清单记录每个参与构建的源文件哈希，package_7020.py 据此拒绝陈旧位流。
$sourceFiles=@(Get-ChildItem (Join-Path $stage "rtl\$Profile"),(Join-Path $stage 'rtl\soc') -File |
    Where-Object Extension -in '.v','.sv')
$sourceFiles+=Get-Item (Join-Path $stage 'boards\navigator7020.xdc'),(Join-Path $stage 'scripts\build_7020.tcl')
$hashes=[ordered]@{}
foreach($file in $sourceFiles | Sort-Object FullName) {
    $path=$file.FullName.Substring($stage.Length+1).Replace('\','/')
    $hashes[$path]=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
}
Push-Location $stage
try {
    # Tcl 执行综合、布局布线、时序门禁和位流生成。
    & (Join-Path $VivadoBin 'vivado.bat') -mode batch -source 'scripts/build_7020.tcl' -log "vivado_$Profile.log" -nojournal -tclargs $Profile
    $code=$LASTEXITCODE
    Copy-Item -LiteralPath "vivado_$Profile.log" -Destination $out -Force
    if($code -ne 0) { throw "Vivado failed ($code). See $out\vivado_$Profile.log. Staging: $stage" }
    Copy-Item -LiteralPath $Profile -Destination $out -Recurse -Force
    $bitPath=Join-Path $out "$Profile\fpga_cpu_${Profile}_navigator7020.bit"
    $manifest=[ordered]@{
        profile=$Profile
        part='xc7z020clg400-2'
        clock_mhz=50
        bitstream_sha256=(Get-FileHash -LiteralPath $bitPath -Algorithm SHA256).Hash
        source_sha256=$hashes
    }
    $manifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $out "$Profile\manifest.json") -Encoding utf8
    Get-FileHash -Algorithm SHA256 -LiteralPath $bitPath
} finally {
    # 无论 Vivado 成功与否均返回调用目录，便于脚本被其它验证脚本嵌套调用。
    Pop-Location
}
