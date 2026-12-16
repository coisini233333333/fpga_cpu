param(
    [string]$VivadoBin = 'G:\AMDDesignTools\2025.2\Vivado\bin',
    [string]$ProjectDir = '',
    [switch]$Force
)

# Generate the GUI project without copying RTL.  The Tcl script resolves the
# repository root from its own location, so this wrapper is safe to call from
# any PowerShell working directory.
$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $PSCommandPath
$tcl = Join-Path $scriptDir 'create_hx7a75c_project.tcl'
$vivado = Join-Path $VivadoBin 'vivado.bat'
if (!(Test-Path -LiteralPath $vivado)) {
    throw "Vivado was not found at $vivado"
}

$arguments = @('-mode', 'batch', '-nojournal', '-source', $tcl)
if ($ProjectDir -or $Force) {
    $arguments += '-tclargs'
    if ($ProjectDir) {
        $resolvedProjectDir = if (Test-Path -LiteralPath $ProjectDir) {
            (Resolve-Path -LiteralPath $ProjectDir).Path
        } else {
            [System.IO.Path]::GetFullPath($ProjectDir)
        }
        $arguments += $resolvedProjectDir
    }
    if ($Force) {
        $arguments += '-force'
    }
}

& $vivado @arguments
if ($LASTEXITCODE -ne 0) {
    throw "Vivado project generation failed with exit code $LASTEXITCODE"
}
