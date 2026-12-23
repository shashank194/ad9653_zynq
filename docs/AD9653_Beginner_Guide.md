# Run and verify the ADC interface
## 01   Choose how Vivado starts
You need Vivado 2023.1 with Zynq-7000 support. The testbench models the ADC and stream consumer. You do not need a board or programming cable.
### Open the launcher
Save your work and close other copies of these projects. In File Explorer, double-click Run_AD9653.bat in this folder:
```
D:\shashank_vector_space\ad9653_zynq
```
> Press 4 within eight seconds to inspect the RTL without running anything. If you wait, option 1 starts the system simulation automatically.
| Key | Mode | What happens |
| --- | --- | --- |
| 1 | Simulation | Runs the ADC through the FIFO, checks the log and leaves waves open. |
| 2 | Zynq design | Opens the PS, DMA and IP block diagram without a run. |
| 3 | Full run | Checks simulation, then updates stale hardware runs and reports. No bitstream. |
| 4 | Manual | Opens the RTL project. You select a testbench, add waves and control execution. |
| Q | Quit | Exits without opening Vivado. |
### Option 4: inspect and run manually
Expand Design Sources for the RTL and IP Sources for axis_data_fifo_0. In Simulation Sources, right-click the desired set and choose Make Active.
| Simulation set | Testbench top | What to inspect |
| --- | --- | --- |
| sim_1 | tb_ad9653_axis | Whole ADC model through the FIFO. |
| sim_lvds | tb_ad9653_lvds_rx | DDR reception and serial lane words. |
| sim_frame | tb_ad9653_frame_align | Frame lock and BITSLIP pulses. |
| sim_reorder | tb_ad9653_bit_reorder | Bytewise and bitwise reconstruction. |
| sim_axis_if | tb_axis_master_if | Handshake, packet boundaries and drops. |
Choose Run Simulation, then Run Behavioral Simulation. Drag signals from Objects to Wave. Use Run For to step through a short interval or Run All to finish. Close Simulation before changing sets. The next page covers sim_1, not the unit tests.
## 02   Check whether the run passed
### Read the console from the bottom up
Find the last RESULT line, then look for all twelve CHECK lines immediately above the totals. Expect a result like the following with the supplied FIFO. The simulator stops at $finish; that is normal.
```
CHECK 12 PASS  reset and recovery
TOTALS   46263 beats checked, 2878 packets, 46534 beats through the FIFO scoreboard
RESULT tb_ad9653_axis (BITWISE_MODE=0, FIFO 4096, 125.00 MSPS): PASS
```
In a manual run, check all twelve lines and the final PASS yourself. Only the optional automated run prints AD9653 SIM PASS (12/12). If a line is missing, the run is unconfirmed. Do not count the historical reports as your result.
| Checks | What the computer verifies | If one fails, inspect |
| --- | --- | --- |
| 01 and 02 | Clocks and conversion from serial bits to bytes | DCO, FCO and the two lane words |
| 03 and 04 | Finding the frame boundary | fco_word, bitslip and aligned |
| 05 to 07 | Reconstructing all four channels | ADC mode, sample order, m_tdata and m_tkeep |
| 08 to 10 | Handshake, packet boundaries and FIFO crossing | m_tvalid, m_tready, m_tlast and tuser |
| 11 and 12 | Handling deliberate overflow and restarting after faults | overflow_cnt, dco_lost and reset |
### Find your own evidence
For manual runs, check the Tcl Console and the selected set under vivado/ad9653_axis/ad9653_axis.sim, then behav/xsim. Save the wave configuration if you want to reuse it. Automated runs instead archive results under build/gui.
> The pass example is from the saved 7 ns reference run. Exact counts can vary. Use the individual checks and final RESULT, not an exact match on totals.
## 03   Make sense of the wave window
A waveform shows the value of a signal over simulated time. The clock is the repeating square wave. Count one transfer only at a rising clock edge when both VALID and READY are high.
### Find the start of useful data
1. Select the waveform tab. Use Zoom Fit for an overview. Zoom in near 1.3 microseconds to see alignment and near 4.1 microseconds for the first data. One microsecond is 1,000 nanoseconds.
2. Select dut, then u_master and its child scopes; add receiver and alignment signals to Wave. Find fco_word, bitslip and aligned. Right-click a bus and choose Radix, then Hexadecimal. A bus is a group of bits shown as one value.
3. Look for several short bitslip pulses followed by a steady F0 and aligned high. Only then should sample_valid go high. In the reference run the stream is deliberately disabled until later.
![Frame lock in Vivado. Read the middle rows from left to right: slips stop when the frame byte settles at F0.](waveforms/02_frame_alignment_bitslip.png)
### Why different clocks appear
DCO samples the serial wires on both edges. adc_clk groups eight bits per lane into one sample. sys_clk reads the FIFO at a different rate. A brief gap in output VALID can be normal when the reader is faster than the writer.
> The illustrations are existing Vivado captures with a nominal 150 MHz reader. The reference test uses a 7 ns reader, about 142.857 MHz. Expect different event times, especially late in the run.
## 04   Decode one sample by hand
In the Tcl Console find beat 0 in the 7 ns run. The model sends four values together, not four separate transfers. Look at the bottom four hexadecimal digits for channel A.
```
Sample 504       D       C       B       A
m_tdata          AE8B    AAAA    FE00    01F8
m_tkeep          FF      (all eight bytes are valid)
```
| Channel | Pattern | What to check |
| --- | --- | --- |
| A | Counter | 01F8, 01F9, 01FA on successive accepted beats. |
| B | Ramp | FE00, FE40, FE80 on those beats. |
| C | Alternating | AAAA, 5555, AAAA. |
| D | Signed sine | AE8B, B6EC, C000. Choose signed decimal for a numeric view. |
![Four channel traces in the reference capture. A and B rise, C toggles rapidly and D follows a sine wave.](waveforms/04_four_channels.png)
### Inspect the packet boundary
Zoom in until you can distinguish individual sys_clk edges. Find m_tlast. When packet_len is 16, count only the cycles where m_tvalid and m_tready are both high. The sixteenth accepted beat must have m_tlast high. Do not count clock cycles when the receiver is waiting.
## 05   Recognize the intentional failures
The testbench deliberately slows the consumer, shifts the frame and switches the clock off. A good receiver reports those events instead of silently returning bad samples.
| Console stage | Normal behavior | A real problem |
| --- | --- | --- |
| T3 and T4 | Data flows, then READY stalls briefly. No drops in the reference run. | Unexpected loss or changing payload while stalled. |
| T5 | The sink stops long enough to fill the FIFO. A gap is counted, then flagged with TUSER bit 0. | Counter and number of missing samples disagree. |
| T6 | The packet size changes. Zero disables TLAST. | Early, late or missing TLAST at nonzero length. |
| T7 and T8 | Frame fault and clock stop. Lock returns; TUSER bit 1 marks recovery. | No relock, or unmarked discontinuity. |
| T9 | Reset clears buffered data and counters. | Pre-reset data appears after restart. |
![Overflow onset. The output data stays fixed as new ADC samples arrive and the drop counter advances.](waveforms/07_overflow_onset.png)
> In T5 of the 7 ns reference run, 308 samples were intentionally lost and all 308 were counted. This is a passing result. The same loss in an ordinary capture would be a fault.
## 06   Inspect the Zynq design and timing
To see the PS, DMA and other Zynq IP, save and close the RTL project. Open vivado/ad9653_zynq/ad9653_zynq.xpr in Vivado and select Open Block Design. Alternatively, choose option 2 in the launcher. Option 3 also runs simulation and checks implementation.
![Vivado IP Integrator. Follow the stream from adc_if through adc_fifo to axi_dma_0, then through the HP interconnect to ps7.](zynq_block_design.png)
### How to read the outcome
In the implemented design, use Reports and Report Timing Summary. Alternatively, open the new timing_summary.rpt inside the dated session folder. Look for Design Timing Summary, then Intra Clock Table.
| Term | Plain meaning | Saved implementation |
| --- | --- | --- |
| WNS | Worst setup margin. Data must arrive early enough. | Positive: +0.072 ns. |
| WHS | Worst hold margin. Data must stay put long enough. | Negative: -1.664 ns. |
| Failing hold endpoints | Number of capture points missing the requirement. | Nine: eight data lanes plus frame. |
> SIM PASS and TIMING FAILED can both be correct. The first checks digital behavior. The second means the hardware is not cleared to run at that speed. Do not generate or program a bitstream from the example board settings.
### What the full run does not test
It does not boot the ARM processor, transfer samples into real DDR memory or connect to an ADC. The AXI DMA and Zynq project are built, not driven by the ADC testbench.
## 07   Repeat a run or diagnose a problem
### Command Prompt shortcuts
Use Windows Command Prompt for the commands below. Run one launcher command at a time. The check command only verifies paths. No argument shows the timed menu. Use inspect for option 4 without a timer. The sim, design and full commands select options 1, 2 and 3 respectively.
```
cd /d D:\shashank_vector_space\ad9653_zynq
Run_AD9653.bat
Run_AD9653.bat inspect
Run_AD9653.bat check
Run_AD9653.bat design
Run_AD9653.bat sim
Run_AD9653.bat full
```
### To reproduce the system reference run
Make sim_1 active. Under Simulation Sources, confirm tb_ad9653_axis is the simulation top. In Simulation Settings, confirm BITWISE_MODE is 0, T_SAMPLE_NS is 8.0, SYS_CLK_NS is 7.0 and FIFO_DEPTH matches the IP. Choose Run Simulation, then Run Behavioral Simulation. Click Run All if simulation pauses before the final result. To repeat from time zero, use Restart followed by Run All.
| Symptom | Action |
| --- | --- |
| Vivado not found | Run from a Vivado 2023.1 command prompt, or set XILINX_VIVADO to the installation folder above bin. |
| Project locked | Save work and close other copies. Do not delete locks on an active project. |
| Missing axis_data_fifo_0 | Check IP Sources. In Vivado 2023.1 generate the FIFO output products again. Do not upgrade IP just to clear the message. |
| Empty waveform | Add signals from Objects. Use Run For, then Zoom Fit. Restart to collect earlier values. |
| No PASS marker | Look at the first ERROR, not the last warning. Save the current log before retrying. A buffered log may be incomplete until the simulator closes. |
| Implementation fails | Open Design Runs and the failing run log. Keep the timing report even if all twelve simulation checks passed. |
### When asking for help
Send the selected option, Vivado version, first error line, final RESULT if available and the newest session log. Include a waveform with the clock and handshake signals visible.
