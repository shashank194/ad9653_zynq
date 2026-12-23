# Runs the four module-level testbenches with the Vivado simulator (xsim).
# Usage:  powershell -ExecutionPolicy Bypass -File scripts\run_unit_tests.ps1
# xvlog / xelab / xsim must be on PATH (Vivado 2023.1, 2023.2 or 2026.1 settings64.bat).

$ErrorActionPreference = 'Continue'
$root  = Split-Path -Parent $PSScriptRoot
$vivadoBin = Split-Path -Parent (Get-Command xvlog -ErrorAction Stop).Source
$productDir = Split-Path -Parent $vivadoBin
$release = Split-Path -Leaf $productDir
if ($release -eq 'Vivado') {
    # AMDDesignTools uses <release>\Vivado\bin rather than Vivado\<release>\bin.
    $release = Split-Path -Leaf (Split-Path -Parent $productDir)
}
if ($release -notin @('2023.1','2023.2','2026.1')) {
    throw 'Use a 2023.1, 2023.2 or 2026.1 Vivado command prompt with a versioned installation path.'
}
$build = Join-Path $root "build\$release\unit"
New-Item -ItemType Directory -Force -Path $build | Out-Null
Set-Location $build

$glbl      = Join-Path (Split-Path -Parent $vivadoBin) 'data\verilog\src\glbl.v'

$tests = @(
    @{ Name = 'tb_ad9653_frame_align'; Top = 'tb_ad9653_frame_align'; Unisim = $false; Generic = '';
       Files = @('rtl\ad9653_frame_align.v', 'sim\tb_ad9653_frame_align.v') },
    @{ Name = 'tb_ad9653_bit_reorder'; Top = 'tb_ad9653_bit_reorder'; Unisim = $false; Generic = '';
       Files = @('rtl\ad9653_bit_reorder.v', 'sim\tb_ad9653_bit_reorder.v') },
    @{ Name = 'tb_axis_master_if'; Top = 'tb_axis_master_if'; Unisim = $false; Generic = '';
       Files = @('rtl\axis_master_if.v', 'sim\tb_axis_master_if.v') },
    @{ Name = 'tb_ad9653_lvds_rx_bytewise'; Top = 'tb_ad9653_lvds_rx'; Unisim = $true; Generic = 'BITWISE_MODE=0';
       Files = @('rtl\ad9653_lvds_rx.v', 'sim\ad9653_model.v', 'sim\tb_ad9653_lvds_rx.v') },
    @{ Name = 'tb_ad9653_lvds_rx_bitwise'; Top = 'tb_ad9653_lvds_rx'; Unisim = $true; Generic = 'BITWISE_MODE=1';
       Files = @('rtl\ad9653_lvds_rx.v', 'sim\ad9653_model.v', 'sim\tb_ad9653_lvds_rx.v') }
)

$summary = @()
foreach ($test in $tests) {
    $name    = $test.Name
    $sources = $test.Files | ForEach-Object { Join-Path $root $_ }
    if ($test.Unisim) { $sources += $glbl }

    & xvlog -nolog -work "lib_$name" @sources | Out-File "$name.compile.log"
    $elab = @('-nolog', '-timescale', '1ns/1ps', '-L', "lib_$name", "lib_$name.$($test.Top)", '-s', "snap_$name")
    if ($test.Unisim)  { $elab += @('-L', 'unisims_ver', '-L', 'secureip', "lib_$name.glbl") }
    if ($test.Generic) { $elab += @('-generic_top', ('"' + $test.Generic + '"')) }
    & xelab @elab | Out-File "$name.elab.log"
    & xsim "snap_$name" -nolog -runall | Out-File "$name.sim.log"

    $result = Select-String -Path "$name.sim.log" -Pattern '^RESULT' | Select-Object -Last 1
    if ($result) { $line = $result.Line } else { $line = "RESULT ${name}: NO RESULT (see logs in $build)" }
    $summary += $line
    Write-Output $line
}

$summary | Out-File (Join-Path $build 'unit_summary.txt')
