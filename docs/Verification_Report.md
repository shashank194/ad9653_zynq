# AD9653 AXI4-Stream interface - verification report

Simulator: Vivado 2023.1 (xsim), behavioural simulation with the Xilinx unisim models of
IBUFDS, IDELAYE2, IDELAYCTRL, ISERDESE2, BUFIO, BUFR and the generated AXI4-Stream Data FIFO IP.
All results below are from the final RTL; the logs are in `docs/sim_logs/`.

Scope: simulation only. No hardware was available.

## 1. Result

| Level | Testbench | Configurations | Result |
| --- | --- | --- | --- |
| Module | `tb_ad9653_frame_align` | - | PASS |
| Module | `tb_ad9653_bit_reorder` | bytewise and bitwise in one run | PASS |
| Module | `tb_axis_master_if` | - | PASS |
| Module | `tb_ad9653_lvds_rx` | bytewise, bitwise | PASS, PASS |
| System | `tb_ad9653_axis` | 6, see section 3 | 6 x PASS, 12 of 12 checks each |

## 2. The twelve verification items

Main run: bytewise, 125 MSPS, FIFO 4096, consumer clock 142.857 MHz
(`docs/sim_logs/system_sim_mode0_fifo4096_125msps_sys143mhz.log`), 46263 beats checked.

| # | Item | How it is checked | Measured | Result |
| --- | --- | --- | --- | --- |
| 1 | DCO and FCO relationship | periods and edge distance at the ADC pins | DCO 2.000 ns, FCO 8.000 ns, 4 DCO cycles per frame, FCO to DCO 0.500 ns, `adc_clk` 8.000 ns | PASS |
| 2 | LVDS deserialisation | lane words against the words the model sent | 300 word sets, 0 wrong | PASS |
| 3 | Frame alignment | FCO word after lock; lock after every disturbance | `fco_word` = F0; re-locked 8 of 8 times after a one-bit frame shift, each counted once | PASS |
| 4 | BITSLIP | pulse width, pulse count against `slip_cnt` | 5 pulses at start-up, one cycle wide; 7 or 3 pulses per one-bit shift | PASS |
| 5 | D0/D1 lane merge | each beat equals a sample the model sent | 0 mismatches | PASS |
| 6 | 16-bit channel reconstruction | each channel against its formula | A count, B ramp, C AAAA/5555, D sine: 0 mismatches | PASS |
| 7 | 64-bit AXI4-Stream output | `{D,C,B,A}` position, `tkeep`, sample continuity | consecutive samples; `tkeep` = FF | PASS |
| 8 | tvalid/tready handshake | payload stable while stalled, on both stream interfaces | 3380 stalled cycles at the FIFO output, 0 violations | PASS |
| 9 | Packets and tlast | `tlast` position for packet_len 16, 100, 1, 0; stop on a packet boundary | 2878 packets; 1100 beats in 11 packets of 100; no `tlast` at 0 | PASS |
| 10 | FIFO clock-domain crossing | every beat written comes out once, in order, with `tlast` and `tuser` | 46534 beats through the scoreboard; 38352 written = 38352 read at the idle point | PASS |
| 11 | Overflow detection | missing samples against `overflow_cnt`, marker on the next beat | 308 samples missing, `overflow_cnt` = 308, 1 beat with `tuser[0]`; 0 drops with back-pressure the FIFO can absorb (peak level 564) | PASS |
| 12 | Reset and recovery | reset with the sink stalled; ADC clock interruption | `aligned` and `tvalid` drop, counters cleared, no sample from before the reset afterwards; DCO stop raises `dco_lost` and is counted as one alignment loss | PASS |

First beats of the stream, from the log:

```
beat 0: sample 504  A=01f8 B=fe00 C=aaaa D=ae8b  tlast=0 tuser=00
beat 1: sample 505  A=01f9 B=fe40 C=5555 D=b6ec  tlast=0 tuser=00
beat 2: sample 506  A=01fa B=fe80 C=aaaa D=c000  tlast=0 tuser=00
```

## 3. Configurations of the system testbench

| Lane format | fs | FIFO depth | Consumer clock | Log | Result |
| --- | --- | --- | --- | --- | --- |
| bytewise | 125 MSPS | 1024 | 150 MHz | `system_sim_mode0_fifo1024_125msps_sys150mhz.log` | PASS |
| bytewise | 125 MSPS | 2048 | 150 MHz | `system_sim_mode0_fifo2048_125msps_sys150mhz.log` | PASS |
| bytewise | 125 MSPS | 4096 | 142.857 MHz | `system_sim_mode0_fifo4096_125msps_sys143mhz.log` | PASS |
| bitwise | 125 MSPS | 4096 | 142.857 MHz | `system_sim_mode1_fifo4096_125msps_sys143mhz.log` | PASS |
| bytewise | 125 MSPS | 4096 | 250 MHz | `system_sim_mode0_fifo4096_125msps_sys250mhz.log` | PASS |
| bytewise | 20 MSPS | 4096 | 150 MHz | `system_sim_mode0_fifo4096_20msps_sys150mhz.log` | PASS |

A consumer clock at or below the sample rate (for example 100 MHz at 125 MSPS) was not run:
the FIFO must then overflow in the continuous-stream tests, by arithmetic rather than by a fault.

## 4. Module testbenches

`tb_ad9653_frame_align`

```
start offset 0..7 : locked after 0..7 BITSLIP pulses
transient FCO error : frame_err pulse, re-locked without BITSLIP
lost alignment      : frame_err pulse, re-locked after 3 BITSLIP pulses
```

`tb_ad9653_bit_reorder`: walking one through 4 channels x 16 bits and 2000 random samples, both
lane formats, against a serialiser written from data sheet Figure 2.

`tb_axis_master_if`

```
1 reset: tvalid low, no stream before enable
2 tready=1: 399 beats, 24 packets of 16, 0 dropped
3 skid: first 1-cycle stall absorbed, second drops 1 sample (count=1)
4 random tready: 1631 samples dropped, counter = 1631, 986 flagged beats
5 enable low: packet completed with tlast, then idle
6 packet_len = 5: 20 packets
7 packet_len = 0: 100 beats, no tlast
8 frame error: next beat carries tuser[1], packet length kept
9 reset while stalled: tvalid and counters cleared, stream restarts clean
```

`tb_ad9653_lvds_rx` (bytewise; the bitwise run gives the same lines)

```
1 reset released: IDELAYCTRL ready, ISERDES reset released
2 clocks: DCO 2.000 ns (4 fs), FCO 8.000 ns (fs), adc_clk 8.000 ns, FCO->DCO 0.500 ns
3 aligned after 5 BITSLIP pulses, fco_word = f0, 200 words match the model
4 frame shifted by one bit (1..8 of 8): 7 or 3 BITSLIP pulses, data correct
5 IDELAY taps loaded and read back on 9 lanes
6 IDELAY sweep: 12 of 32 taps capture correctly without re-slipping (taps 0..11)
7 DCO stop/restart: dco_lost and rx_rst asserted, released after restart, data correct
```

## 5. Faults found by simulation and fixed

| Found in | Fault | Fix |
| --- | --- | --- |
| system test T8 | after an ADC clock stop one corrupted sample, and one repeated sample, passed with a correct FCO word | DCO monitor, `rx_rst`, sample valid gated with the receiver reset |
| system test T9 | with BUFR held in clear the FIFO had no write clock and kept its data during reset | BUFR runs whenever DCO runs |
| methodology report | asynchronous resets driven through a LUT | reset sources registered in the reference clock domain |
| methodology report | `aligned` crossed clock domains through combinational logic | `aligned` is a flip-flop with asynchronous clear |

## 6. Waveforms

Screenshots of the Vivado 2023.1 waveform window, taken from the main run
(`build/waves/tb_ad9653_axis_125msps.wdb`, wave configurations in `build/waves/views_125msps/`).

| # | File | Shows | Time range |
| --- | --- | --- | --- |
| 1 | `waveforms/01_lvds_frame_bits.png` | DCO, FCO, channel A lanes, deserialised words, samples | 3.001 - 3.028 us |
| 2 | `waveforms/02_frame_alignment_bitslip.png` | reset release, BITSLIP pulses, FCO word reaching F0, lock | 0.78 - 1.36 us |
| 3 | `waveforms/03_axis_stream_start.png` | first beats on both sides of the FIFO, `tlast` | 4.05 - 4.35 us |
| 4 | `waveforms/04_four_channels.png` | count, ramp, alternating pattern, sine at the output | 6 - 10 us |
| 5 | `waveforms/05_backpressure_handshake.png` | random `tready`, payload held, FIFO level | 60.0 - 60.3 us |
| 6 | `waveforms/06_overflow_overview.png` | FIFO filling, `adc_tready` low, `overflow_cnt`, marker | 224 - 300 us |
| 7 | `waveforms/07_overflow_onset.png` | the cycles in which samples are dropped | 260.81 - 261.05 us |
| 8 | `waveforms/08_overflow_flag_tuser0.png` | the beat with `tuser[0]` | 290.56 - 290.72 us |
| 9 | `waveforms/09_frame_error_and_recovery.png` | frame error, 7 BITSLIP pulses, lock, `tuser[1]` | 351.30 - 352.16 us |
| 10 | `waveforms/10_reset_and_recovery.png` | reset while stalled, re-alignment, restart | 392.9 - 396.7 us |

![LVDS frame](waveforms/01_lvds_frame_bits.png)

![Alignment](waveforms/02_frame_alignment_bitslip.png)

![Stream start](waveforms/03_axis_stream_start.png)

![Four channels](waveforms/04_four_channels.png)

![Back-pressure](waveforms/05_backpressure_handshake.png)

![Overflow overview](waveforms/06_overflow_overview.png)

![Overflow onset](waveforms/07_overflow_onset.png)

![Overflow marker](waveforms/08_overflow_flag_tuser0.png)

![Frame error and recovery](waveforms/09_frame_error_and_recovery.png)

![Reset and recovery](waveforms/10_reset_and_recovery.png)

## 7. What simulation does not prove

- Timing. The unisim models have no setup or hold requirement; the eye in simulation is a full
  bit wide. Real margins are in `docs/reports/` and in the design guide, Phase 11.
- The right IDELAY tap on a board (the testbench uses tap 5, the centre of the simulated eye).
- Analogue behaviour, jitter, the 16-sample pipeline latency of the ADC, LVDS levels.
- The AXI DMA, the processing system and the software: the block design was built and
  implemented but not simulated, and `sw/ad9653_capture.c` was not compiled.
- Any consumer slower than the ADC for longer than the FIFO depth: it loses samples by design.

## 8. Reproduce

```
powershell -ExecutionPolicy Bypass -File scripts\run_unit_tests.ps1
vivado -mode batch -source scripts/create_project.tcl -tclargs 4096
vivado -mode batch -source scripts/run_sim.tcl -tclargs 0 4096 8.0 7.0
vivado -mode batch -source scripts/run_sim_waves.tcl -tclargs 0 8.0 125msps
vivado -mode gui   -source scripts/wave_screenshots.tcl -tclargs 125msps
```
