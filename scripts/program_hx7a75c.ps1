param(
    [string]$Vivado = 'G:\AMDDesignTools\2025.2\Vivado\bin\vivado.bat',
    [switch]$CheckOnly,
    [switch]$DebugBitstream
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$bitstream = Join-Path $root 'build/hx7a75c_course/fpga_cpu_course_hx7a75c.bit'
$tcl = Join-Path $PSScriptRoot 'program_hx7a75c.tcl'
$stage = $null

try {
    foreach ($required in @($Vivado, $bitstream, $tcl)) {
        if (!(Test-Path -LiteralPath $required -PathType Leaf)) {
            throw "Required file missing: $required"
        }
    }
    $Vivado = (Resolve-Path -LiteralPath $Vivado).Path
    $stage = Join-Path ([IO.Path]::GetTempPath()) ('hx7_program_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    Copy-Item -LiteralPath $tcl -Destination (Join-Path $stage 'program.tcl')
    Copy-Item -LiteralPath $bitstream -Destination (Join-Path $stage 'design.bit')
    Write-Host "Bitstream: $bitstream"
    if ($CheckOnly) {
        Write-Host 'Input files and staging verified. JTAG was not opened.'
        exit 0
    }

    Push-Location -LiteralPath $stage
    try {
        & $Vivado -mode batch -source program.tcl -nojournal -nolog -tclargs design.bit
        if ($LASTEXITCODE -ne 0) {
            throw "Vivado programming failed (exit code $LASTEXITCODE). Check the JTAG connection and messages above."
        }
    } finally {
        Pop-Location
    }
    Write-Host 'HX7A75C configured via JTAG.'
    exit 0
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
} finally {
    if ($stage -and (Test-Path -LiteralPath $stage -PathType Container)) {
        foreach ($file in @('program.tcl', 'design.bit')) {
            Remove-Item -LiteralPath (Join-Path $stage $file) -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $stage -ErrorAction SilentlyContinue
    }
}
