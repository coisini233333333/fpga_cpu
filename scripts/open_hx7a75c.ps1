param(
    [string]$VivadoBin='G:\AMDDesignTools\2025.2\Vivado\bin',
    [switch]$Check,
    [switch]$Simulate,
    [switch]$Acceptance
)
# Use a short ASCII drive name for Vivado on Windows. The mapping points to
# the actual checkout, so edits in the IDE and in the repository are identical.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$vivado = Join-Path $VivadoBin 'vivado.bat'
if (!(Test-Path -LiteralPath $vivado)) { throw "Vivado missing: $vivado" }
$xpr = 'vivado\hx7a75c\fpga_cpu_course_hx7a75c.xpr'
if (!(Test-Path -LiteralPath (Join-Path $root $xpr))) { throw 'Run create_hx7a75c_project.ps1 first.' }
$drive = $null
if ($root -match '[^\x00-\x7f]| ') {
    foreach ($letter in 'V','X','Y','Z','W','U','T','S') {
        if (Get-PSDrive -Name $letter -ErrorAction SilentlyContinue) { continue }
        & subst.exe "${letter}:" $root
        if ($LASTEXITCODE -eq 0) { $drive = "${letter}:"; break }
    }
    if (!$drive) { throw 'No spare drive letter available for Vivado.' }
}
try {
    $base = if ($drive) { "$drive\" } else { $root }
    Push-Location -LiteralPath $base
    try {
        if ($Acceptance) {
            New-Item -ItemType Directory -Force build/hx7a75c_course | Out-Null
            & $vivado -mode batch -nojournal -log build/hx7a75c_course/acceptance_sim.log -source scripts/simulate_acceptance_project.tcl
        } elseif ($Simulate) {
            New-Item -ItemType Directory -Force build/hx7a75c_course | Out-Null
            & $vivado -mode batch -nojournal -log build/hx7a75c_course/project_sim.log -source scripts/simulate_hx7a75c_project.tcl
        } elseif ($Check) {
            New-Item -ItemType Directory -Force build/hx7a75c_course | Out-Null
            & $vivado -mode batch -nojournal -log build/hx7a75c_course/check.log -source scripts/check_hx7a75c_project.tcl
        } else {
            & $vivado -mode gui $xpr
        }
        if ($LASTEXITCODE -ne 0) { throw "Vivado exited with code $LASTEXITCODE" }
    } finally { Pop-Location }
} finally {
    # Only release the drive allocated above. Never remove an existing mapping.
    if ($drive) { & subst.exe $drive /D }
}
