# AD9653 to Zynq-7000 · Four-channel LVDS acquisition

A Verilog receiver for the **AD9653** on the **XC7Z020-1**. It reconstructs four
16-bit samples from eight DDR data lanes and streams each sample group as one
64-bit AXI4-Stream beat. An asynchronous FIFO bridges the ADC and DMA clocks.

```mermaid
flowchart LR
    A[AD9653] -->|LVDS| B[Input delay and DDR capture]
    B --> C[Frame alignment and lane merge]
    C -->|AXI4-Stream| D[Async FIFO]
    D --> E[AXI DMA S2MM]
    E -->|HP0| F[Zynq DDR]
    G[PS GP0] -->|SmartConnect| H[DMA controls and GPIO]
```

> [!WARNING]
> **Not ready for hardware.** Routing completed, but the eight data inputs and
> frame clock fail hold timing. The pin assignments and PS settings are examples.
> No bitstream or board test is included.

## Verified in Vivado 2026.1

| Check | Result |
| :--- | :--- |
| Unit simulations | 5/5 passed, including both LVDS lane formats |
| ADC through FIFO | 12/12 passed at 125 MSPS, bytewise mode, FIFO depth 4096 |
| Zynq integration | Block design validated; synthesis and routing completed |
| Setup | WNS +0.020 ns, no failing endpoints |
| Hold | WHS −1.664 ns, 9 failing endpoints |
| Scope | DMA-to-DDR transfers and the C example have not been tested on hardware |

[2026.1 reports and simulation logs](docs/vivado-2026.1-reports.zip) ·
[Design guide](docs/AD9653_Zynq_Design_Guide.md) ·
[Historical waveforms](docs/waveforms) · [Software example](sw/ad9653_capture.c)

## Project map

| Directory | Contents |
| :--- | :--- |
| [rtl](rtl) | LVDS capture, frame alignment, sample reconstruction, AXI streaming and status CDC |
| [sim](sim) | ADC behavioral model and self-checking Verilog testbenches |
| [constraints](constraints) | Example pin assignments and timing constraints |
| [scripts](scripts) | Vivado project generation, block design, simulation and implementation |
| [build/waves](build/waves) | Saved XSim signal layouts |
| [sw](sw) | Bare-metal C capture example |
| [docs](docs) | Guides, waveform screenshots, verification records and reference material |

## Vivado 2026.1 quick start

Install Vivado with Zynq-7000 support. Use a short checkout path on Windows.
The launcher generates the project files and IP from source; there is no need to
copy caches, checkpoints or the original generated projects.

```bat
git clone https://github.com/shashank194/ad9653_zynq.git
cd ad9653_zynq
Run_AD9653.bat check
Run_AD9653.bat sim 2026.1
```

For a different action, choose one of the following instead of `sim`:

```bat
Run_AD9653.bat inspect 2026.1
Run_AD9653.bat design 2026.1
Run_AD9653.bat full 2026.1
```

Close the preceding Vivado session before running another action on the same project.
After generation, the RTL and Zynq projects can also be opened directly in Vivado:

- `vivado/2026.1/ad9653_axis/ad9653_axis.xpr` for ADC/FIFO simulation.
- `vivado/2026.1/ad9653_zynq/ad9653_zynq.xpr` for the block design and implementation.

The 2026.1 generator uses SmartConnect for the 100 MHz GP0 control bus. The 2023.x
generator keeps AXI Interconnect. The controller, SPI and status GPIOs and the DMA
retain the base addresses in the software example. No changes to the ADC RTL,
clock or pin constraints are required for this migration.

On 2026.1, the five unit cases and all 12 ADC-to-FIFO checks passed with the default
system configuration (125 MSPS, bytewise, 4096 beats, 7 ns consumer). The BD was
validated for `xc7z020clg400-1`. Simulation does not cover DMA-to-DDR transfers.
Consult `build/2026.1/reports/` after implementation, not the historical reports.
Do not program hardware using these example pins and generic PS settings.

## Portable Windows launcher

1. Extract the whole archive into a short, writable local path such as `C:\ADC`. Avoid spaces, special characters and long nested directories. Close any open copies of the project.
2. Install Vivado 2023.1, 2023.2 or 2026.1 with Zynq-7000 support. Double-click `Run_AD9653.bat`. If multiple releases are detected, select 1 for 2023.1, 2 for 2023.2 or 3 for 2026.1. The release prompt does not time out. A single detected release is selected automatically.
3. At the **action menu** press **4** within eight seconds to inspect sources without starting a simulation. Otherwise option 1 starts automatically. To avoid any timer, run `Run_AD9653.bat inspect 2023.2` from the extracted project folder.

| Key | Action | Result |
| --- | --- | --- |
| 1 | sim | Run ADC through the real FIFO model, check the twelve results and keep waveforms open. |
| 2 | design | Inspect Zynq PS, AXI DMA, GPIO, FIFO and interconnect in IP Integrator. |
| 3 | full | Run simulation first, then validate the BD and update stale or incomplete synthesis/implementation runs. No bitstream. |
| 4 | inspect | Browse RTL and IP and select one of five simulation sets. No simulation, synthesis or implementation starts. |
| Q | quit | Leave the menu without launching Vivado. |

First use creates the selected project from RTL, constraints and Tcl using the local IP catalog. Allow time for IP generation. No prebuilt XPR, caches, runs or waveform databases are required in the portable bundle. Existing matching projects are reopened, not forcibly replaced. Generated project edits do not transfer between releases; all use the same editable RTL and constraints. The portable package reflects the scripted settings, not unscripted GUI changes.

## Manual simulation and release checks

In Sources, use Design Sources for RTL, IP Sources for the FIFO, and Simulation Sources for testbenches. Right-click the desired set, choose Make Active and use Run Simulation > Run Behavioral Simulation. Add signals, use Run For to step through time, or Run All to finish. `sim_1` is the system test; `sim_frame`, `sim_reorder`, `sim_lvds` and `sim_axis_if` are the four unit sets. The system reference is bytewise, 4096 beats, 8 ns sampling and a 7 ns reader. Check all twelve CHECK lines and the final RESULT PASS for your own system run.

Run `Run_AD9653.bat check` to list launcher candidates without opening Vivado. Detection uses per-version overrides, XILINX_VIVADO, PATH and conventional drive-root installation folders. For nonstandard installs set these variables in Command Prompt to the actual directories above bin, then run the launcher in that same window:

```bat
set "AD9653_VIVADO_2023_1=C:\Xilinx\Vivado\2023.1"
set "AD9653_VIVADO_2023_2=D:\Xilinx\Vivado\2023.2"
set "AD9653_VIVADO_2026_1=C:\AMDDesignTools\2026.1\Vivado"
Run_AD9653.bat inspect 2026.1
```

The running tool must match the selected version. Vivado checks the device, required IP definitions, lock state, expected BD cells and FIFO settings. See the Tcl Console and `build/gui/<release>_<date>_<time>_<pid>/` for IP status reports and run-dependent outputs. No automatic IP upgrade is attempted. If creation stops, save work, close Vivado, resolve the reported issue and move the affected partial project folder to a backup before retrying. Keep each XPR in its native Vivado release.

| Release | Project root | Batch outputs |
| --- | --- | --- |
| 2023.1 | `vivado/` | `build/2023.1/` |
| 2023.2 | `vivado/2023.2/` | `build/2023.2/` |
| 2026.1 | `vivado/2026.1/` | `build/2026.1/` |

Under each project root, `ad9653_axis` is the RTL project and `ad9653_zynq` is the PS/DMA project. Use the release-specific root instead of literal 2023.1 paths in the historical guides. Start with `docs/Vivado_Dual_Version_Quick_Start.pdf`. Original waveforms, measurements and reports refer to 2023.1 only. The 2023.x flows have not been rerun as part of this migration. Reverify simulation, IP status, CDC and post-route timing separately per release. Do not program the example hardware configuration.

## Historical results · 2023.1

AD9653 (4 x 16 bit, up to 125 MSPS, two LVDS lanes per channel) to a 64-bit AXI4-Stream,
through the Xilinx AXI4-Stream Data FIFO, into an AXI DMA on a Zynq-7000.

| Document | Content |
| --- | --- |
| `docs/AD9653_Zynq_Design_Guide.md` | the eleven development phases, Zynq integration, timing, hardware notes |
| `docs/Verification_Report.md` | simulation results and Vivado waveform screenshots |
| `docs/reports/` | post-route utilisation, timing, CDC, DRC, methodology, power |
| `docs/reports_150mhz/` | the earlier runs with a 150 MHz DMA clock, which missed timing |
| `docs/sim_logs/` | logs of every simulation |

Historical 2023.1 status

- Simulation: 5 module testbenches and the system testbench (12 checks) pass in every
  configuration that was run.
- Implementation: routed for XC7Z020-1; internal clocks meet timing (WNS +0.072 ns).
- The nine LVDS capture paths fail static hold timing (-1.664 ns): timing is not closed. IDELAY calibration alone does not prove closure. The DS187 SPI-4.2 rate is an application-specific comparison, not an ADC sign-off limit.
- Not tested on hardware. Pin locations and the PS configuration are examples. The software
  example was not compiled.

Two things to decide before using it

1. Lane format: `BITWISE_MODE = 0` matches the AD9653 power-on default (register 0x21 = 0x30,
   bytewise). The interleaved format of the reference block diagram is `BITWISE_MODE = 1` and
   needs register 0x21 = 0x20.
2. Assess a faster grade or a lower sample rate and verify the actual input timing budget against board delays and implementation results.

## Advanced batch workflow

Run from a matching Vivado command prompt, new project folders only; skip the creation lines for existing projects.

```
powershell -ExecutionPolicy Bypass -File scripts\run_unit_tests.ps1
vivado -mode batch -source scripts/create_project.tcl -tclargs 4096
vivado -mode batch -source scripts/run_sim.tcl -tclargs 0 4096 8.0 7.0
vivado -mode batch -source scripts/create_zynq_bd.tcl -tclargs 4096 0
vivado -mode batch -source scripts/run_impl.tcl
```

