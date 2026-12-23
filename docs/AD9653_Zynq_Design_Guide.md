# AD9653 quad ADC to AXI4-Stream on Zynq-7000 - design guide

Target: XC7Z020-1CLG400, Vivado 2023.1, Verilog. ADC: Analog Devices AD9653, four channels,
16 bit, up to 125 MSPS, serial LVDS, two lanes per channel, 1x frame.

Everything in this guide that is called "measured", "simulated" or "implemented" was run with
Vivado 2023.1 in this project; the logs and reports are in `docs/sim_logs/` and `docs/reports/`.
Hardware was not available: nothing here has been tested on a board.

Contents

- [Status and the three findings that matter](#status-and-the-three-findings-that-matter)
- [File map](#file-map)
- [Phase 1 - AD9653 LVDS timing and data format](#phase-1---ad9653-lvds-timing-and-data-format)
- [Phase 2 - Clock architecture](#phase-2---clock-architecture)
- [Phase 3 - LVDS receiver](#phase-3---lvds-receiver-ad9653_lvds_rxv)
- [Phase 4 - Frame alignment FSM](#phase-4---frame-alignment-fsm-ad9653_frame_alignv)
- [Phase 5 - Bit reordering](#phase-5---bit-reordering-ad9653_bit_reorderv)
- [Phase 6 - AXI4-Stream master](#phase-6---axi4-stream-master-axis_master_ifv-and-ad9653_axis_masterv)
- [Phase 7 - AXI4-Stream Data FIFO](#phase-7---axi4-stream-data-fifo)
- [Phase 8 - ADC simulation model](#phase-8---adc-simulation-model-ad9653_modelv)
- [Phase 9 - Testbench](#phase-9---testbench-and-self-checking-verification)
- [Phase 10 - Zynq processing system and AXI DMA](#phase-10---zynq-processing-system-and-axi-dma)
- [Phase 11 - Synthesis, implementation, timing](#phase-11---synthesis-implementation-and-timing)
- [Real hardware](#real-hardware)
- [Debugging checklist](#debugging-checklist)

---

## Status and the three findings that matter

| Item | Result |
| --- | --- |
| Module testbenches (5) | all pass |
| System testbench, 12 checks | pass in 6 configurations (bytewise and bitwise, FIFO 1024/2048/4096, 125 and 20 MSPS, consumer clock 143/150/250 MHz) |
| Zynq block design | builds and validates |
| Implementation, XC7Z020-1 | routed; all internal clocks meet timing (WNS +0.072 ns) |
| LVDS input capture | static timing does **not** close (hold -1.664 ns at tap 0): needs run-time IDELAY calibration |
| Hardware | not tested |

1. **The lane format of the reference diagram is not the power-on default.** The reference
   interleaves the lanes bit by bit, `{d1[7],d0[7],...,d1[0],d0[0]}`. AD9653 datasheet Figure 2
   calls that *bitwise* mode, register 0x21 = 0x20. The device powers up with 0x21 = 0x30,
   *bytewise*: D1 carries D15..D8, D0 carries D7..D0. The RTL supports both through the
   parameter `BITWISE_MODE` (default 0 = power-on default); both were simulated.

2. **125 MSPS is outside the data sheet of the -1 speed grade.** Two lanes at 125 MSPS run at
   1000 Mb/s each. DS187 gives 950 Mb/s for an LVDS DDR receiver in an HR bank at speed grade
   -1 (1250 Mb/s at -2 and -3). Inside the specification a -1 part reaches
   2 x 950 / 16 = 118.75 MSPS. For guaranteed operation at 125 MSPS use an XC7Z020-2.
   BUFIO at 500 MHz is within its 600 MHz limit; Vivado reports no pulse-width violation.

3. **The LVDS capture cannot be closed by static timing.** At 125 MSPS the ADC guarantees data
   stable only 200 ps before and after each DCO edge. Implementation shows the clock path longer
   than the data path by 0.32 ns (fast corner) to 1.66 ns (slow corner). That spread is larger
   than the 1 ns bit, so no fixed IDELAY tap is right for every device. The interface must be
   calibrated at start-up (tap sweep with the ADC test pattern). The RTL provides per-lane
   IDELAY loading for that; a calibration routine is in `sw/ad9653_capture.c`.

Changes made to the reference architecture, and why:

| Change | Reason |
| --- | --- |
| `BITWISE_MODE` parameter | finding 1 |
| DCO activity monitor, `dco_lost`, separate receiver reset `rx_rst` | when the ADC stops and restarts its clocks one corrupted sample passed with a correct FCO word; found in simulation |
| BUFR is never cleared | with BUFR held in clear the FIFO lost its write clock and could not be reset |
| `ad9653_status_sync.v` (extra file) | status counters cross into the system clock domain as one consistent snapshot |
| `packet_len` copied only while disabled | safe crossing of a 16-bit quasi-static value |
| consumer clock 142.857 MHz in the Zynq design | 150 MHz missed timing inside the AXI DMA by 0.06 ns on this -1 part |

## File map

```
rtl/                              SYNTHESIZABLE
  ad9653_axis_top.v               ad9653_axis_master + FIFO IP + status sync (standalone top)
  ad9653_axis_master.v            LVDS in, AXI4-Stream out (adc_clk)
  ad9653_lvds_rx.v                IBUFDS, IDELAYE2, ISERDESE2, BUFIO/BUFR, resets, DCO monitor
  ad9653_frame_align.v            FCO check and BITSLIP FSM
  ad9653_bit_reorder.v            two lane words -> 16-bit sample
  axis_master_if.v                AXI4-Stream master, skid buffer, tlast, overflow
  ad9653_status_sync.v            status into the system clock domain
sim/                              SIMULATION ONLY
  ad9653_model.v                  behavioural AD9653 LVDS outputs
  tb_ad9653_axis.v                system testbench, 12 checks
  tb_ad9653_lvds_rx.v  tb_ad9653_frame_align.v  tb_ad9653_bit_reorder.v  tb_axis_master_if.v
constraints/
  ad9653.xdc                      LVDS pins (example), clocks, input delays, CDC
  zynq_system.xdc                 SPI pins of the Zynq design (example)
scripts/
  run_unit_tests.ps1              module testbenches with xsim
  create_project.tcl              RTL project + FIFO IP
  run_sim.tcl                     system simulation, batch
  run_sim_waves.tcl  wave_screenshots.tcl  capture_vivado_window.ps1   waveform screenshots
  create_zynq_bd.tcl              Zynq block design
  run_impl.tcl                    synthesis, implementation, reports
sw/ad9653_capture.c               bare-metal example (not compiled here)
docs/                             this guide, Verification_Report.md, reports/, waveforms/, sim_logs/
```

Quick start (Vivado 2023.1 settings loaded, from the project folder):

```
powershell -ExecutionPolicy Bypass -File scripts\run_unit_tests.ps1
vivado -mode batch -source scripts/create_project.tcl -tclargs 4096
vivado -mode batch -source scripts/run_sim.tcl -tclargs 0 4096 8.0 7.0
vivado -mode batch -source scripts/create_zynq_bd.tcl -tclargs 4096 0
vivado -mode batch -source scripts/run_impl.tcl
```

---

## Phase 1 - AD9653 LVDS timing and data format

Source: AD9653 data sheet Rev. E, Table 6, Figure 2, Table 19 (`docs/reference/AD9653_RevE.pdf`).

```
            |<------------------- tSAMPLE = 1/fs = 8 ns ------------------->|
 bit slot   |   0   |   1   |   2   |   3   |   4   |   5   |   6   |   7   |
 FCO        |‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾|_______________________________|
 DCO        ____|‾‾‾‾‾‾‾|_______|‾‾‾‾‾‾‾|_______|‾‾‾‾‾‾‾|_______|‾‾‾‾‾‾‾|____
 bytewise D1|  D15  |  D14  |  D13  |  D12  |  D11  |  D10  |  D09  |  D08  |
 bytewise D0|  D07  |  D06  |  D05  |  D04  |  D03  |  D02  |  D01  |  D00  |
 bitwise  D1|  D15  |  D13  |  D11  |  D09  |  D07  |  D05  |  D03  |  D01  |
 bitwise  D0|  D14  |  D12  |  D10  |  D08  |  D06  |  D04  |  D02  |  D00  |
```

| Property | Value at 125 MSPS | Source |
| --- | --- | --- |
| DCO | 4 x fs = 500 MHz, both edges used (DDR) | Table 19, Figure 2 |
| FCO | fs = 125 MHz, high for the first 4 bits | Figure 2 |
| Lane rate | 8 bits per sample per lane = 1000 Mb/s | page 30 |
| First bit | MSB (register 0x21 bit 7 selects LSB first) | Figure 2 |
| DCO edge position | tSAMPLE/16 = 500 ps after the data transition, +/-300 ps | Table 6, tDATA |
| FCO to DCO | tSAMPLE/16 +/-300 ps | Table 6, tFRAME |
| Data-to-data skew | +/-50 ps typ, +/-200 ps max | Table 6 |
| Lane delay D1 against D0 | 90 ps typ | Table 6, tLD |
| Pipeline latency | 16 clock cycles | Table 6 |
| Output coding | twos complement by default | page 29 |
| Power-on register 0x21 | 0x30 = DDR, two-lane, **bytewise**, 1x frame, 16 bit | Table 19 and page 39 |
| Register 0x21 = 0x20 | DDR, two-lane, **bitwise** | page 39 |
| Minimum conversion rate | 20 MSPS | Table 6 |

Consequences for the RTL:

- a deserialised FCO word with the first received bit in the MSB reads `8'b1111_0000 = 8'hF0`
  when the word boundary is on the frame boundary; the eight rotations of F0 are all different,
  so the word is a unique alignment marker;
- the valid window is only 1000 - 2 x 300 = 400 ps wide at the ADC pins, before PCB skew;
- the sample is `{d1[7:0], d0[7:0]}` (bytewise) or `{d1[7],d0[7],...,d1[0],d0[0]}` (bitwise).

Simulated waveform (Vivado, 125 MSPS, bytewise). `d1_p[0]` and `d0_p[0]` are the two lanes of
channel A; `sample_bus` is what the ADC model sends; `fco_word` reads F0; the same value
appears in `samples` four `adc_clk` cycles later:

![LVDS frame, lane bits and deserialised words](waveforms/01_lvds_frame_bits.png)

Test cases: `tb_ad9653_lvds_rx` step 2 (DCO 2.000 ns, FCO 8.000 ns, FCO to DCO 0.500 ns),
`tb_ad9653_bit_reorder` (both formats, written from the table above, independent of the model),
system testbench CHECK 01.

Debugging: if the data looks like the right numbers with the two bytes or alternate bits in
the wrong places, `BITWISE_MODE` does not match register 0x21.

---

## Phase 2 - Clock architecture

```
                    bank 35 (one I/O bank = one clock region)
  DCO+/- --IBUFDS--+--BUFIO----------- clk_ser 500 MHz --> CLK/CLKB of 9 ISERDESE2
  (MRCC pair)      |
                   +--BUFR (divide 4)- adc_clk 125 MHz --> CLKDIV of 9 ISERDESE2,
                                                           frame align, reorder, AXIS master,
                                                           FIFO s_axis_aclk
  FCLK_CLK2 200 MHz -- ref_clk_200 --> IDELAYCTRL, reset sequencer, DCO monitor
  FCLK_CLK0 100 MHz -- dly_clk / AXI4-Lite --> IDELAYE2 tap loading, GPIO, status
  FCLK_CLK1 142.857 MHz -- sys_clk --> FIFO m_axis_aclk, AXI DMA, S_AXI_HP0
```

| Clock | Frequency | Buffer | Loads |
| --- | --- | --- | --- |
| `adc_dco` / `clk_ser` | 500 MHz | BUFIO | ISERDESE2 CLK, CLKB (18 pins) |
| `adc_clk` | 125 MHz | BUFR, divide by 4 | 431 flip-flops of the ADC interface, FIFO write side |
| `ref_clk_200` | 200 MHz | BUFG | IDELAYCTRL, 37 endpoints |
| `dly_clk` / AXI4-Lite | 100 MHz | BUFG | IDELAYE2 C, GPIO, interconnect |
| `sys_clk` | 142.857 MHz | BUFG | FIFO read side, DMA, SmartConnect |

7-series rules the design obeys:

- BUFIO drives only I/O logic of one bank; BUFR drives only the clock region of that bank.
  DCO, FCO and the eight data pairs therefore sit in **one bank**, DCO on an MRCC or SRCC pair.
- BUFIO and BUFR are driven from the same IBUFDS output, so CLK and CLKDIV of every ISERDESE2
  are phase aligned, as the primitive requires.
- One IDELAYCTRL for the bank, `IODELAY_GROUP` shared with the nine IDELAYE2; 200 MHz reference
  gives 78 ps per tap, 32 taps, 2.4 ns range. (-1 parts support only the 200 MHz reference.)
- BUFIO maximum 600 MHz at -1 (DS187): 500 MHz leaves margin. Vivado: worst pulse-width slack
  of `adc_dco` +0.333 ns. BUFR output 125 MHz against a 315 MHz limit.
- No MMCM or PLL: the ADC clock is used as it arrives, which keeps the data-to-clock
  relationship fixed by the PCB and the IDELAY taps only.

Reset tree (`ad9653_lvds_rx.v`):

```
 rst (async) --> 2-FF sync (ref_clk) --> 160 ns stretch = ref_rst --> IDELAYCTRL.RST
 IDELAYCTRL.RDY --> 2-FF sync (ref_clk) --+
 ref_rst ---------------------------------+--> adc_arst (flip-flop) --> async set of the
                                          |      adc_clk reset synchroniser --> adc_rst
 dco_lost --------------------------------+--> rx_arst  (flip-flop) --> ... --> rx_rst
```

- `adc_rst` resets the AXI4-Stream side and (inverted, `adc_aresetn`) the FIFO.
- `rx_rst` = the same, or DCO missing; it resets ISERDES, the alignment FSM and the reorder
  stage only. After a DCO interruption the receiver aligns again without flushing the FIFO.
- Both are asserted asynchronously (they must work with `adc_clk` stopped) and released
  synchronously, 32 `adc_clk` cycles after the clock runs.
- DCO monitor: a toggle flip-flop on `adc_clk` is sampled with `ref_clk_200`; 32 reference
  cycles (160 ns) without a change raise `dco_lost`. The slowest legal ADC clock (20 MSPS)
  toggles every 50 ns.

Vivado 2023.1 steps: none by hand; `constraints/ad9653.xdc` creates `adc_dco` on `dco_p` and
names the BUFR output `adc_clk`. Check after implementation with
`report_clock_utilization` and `report_pulse_width` (`docs/reports/`).

Test cases: `tb_ad9653_lvds_rx` steps 1, 2 and 7; system testbench T1, T8, T9.

Debugging:

| Symptom | Look at |
| --- | --- |
| `[Place 30-...]` BUFIO/BUFR cannot be placed | DCO is not on a clock-capable pair, or lanes are in another bank |
| `idelay_rdy` stays low | 200 MHz reference missing or `rst` held |
| `dco_lost` high | ADC not clocked, powered down, or DCO pair not connected |
| `adc_clk` runs but `aligned` never rises | see Phase 4 |

---

## Phase 3 - LVDS receiver (`ad9653_lvds_rx.v`)

```
 lane_p/n --IBUFDS (LVDS_25, DIFF_TERM)--IDELAYE2 (VAR_LOAD)--ISERDESE2 (DDR, 1:8, NETWORKING)
                                            ^ dly_clk, LD, CNTVALUEIN      |Q8..Q1 -> word[7:0]
                                            | CNTVALUEOUT -> dly_tap_rb    +-- register (adc_clk)
 nine identical lanes: 0..3 = D0 of A..D, 4..7 = D1 of A..D, 8 = FCO
```

Key points of the code:

- `ISERDESE2`: `DATA_RATE "DDR"`, `DATA_WIDTH 8`, `INTERFACE_TYPE "NETWORKING"`,
  `IOBDELAY "IFD"` (data taken from `DDLY`), `CLK = clk_ser`, `CLKB = ~clk_ser`,
  `CLKDIV = adc_clk`. `Q8` holds the oldest bit, so `word = {Q8,...,Q1}` puts the first
  received bit in bit 7.
- `IDELAYE2`: `IDELAY_TYPE "VAR_LOAD"`. In this mode the tap count starts at 0, so
  `IDELAY_INIT` is loaded into all lanes once IDELAYCTRL is ready; later loads come from
  `dly_ld` (one bit per lane) and `dly_tap`. The control clock `dly_clk` is independent of
  the data clocks.
- One register stage after the ISERDES keeps the nine words in the same `adc_clk` cycle.
- `LANE_INVERT` (9 bits) inverts a lane whose P and N are swapped on the PCB.

Parameters

| Parameter | Default | Meaning |
| --- | --- | --- |
| `IDELAY_INIT` | 0 | tap loaded after reset (0..31) |
| `LANE_INVERT` | 0 | bit per lane, 1 = invert |
| `IODELAY_GRP` | "ad9653_iodelay" | IODELAY_GROUP name |
| `DIFF_TERM` | "TRUE" | internal 100 ohm, only with VCCO = 2.5 V |
| `IOSTANDARD` | "LVDS_25" | |
| `REFCLK_MHZ` | 200.0 | IDELAYCTRL reference |

Ports

| Port | Dir | Width | Clock | Description |
| --- | --- | --- | --- | --- |
| `dco_p/n`, `fco_p/n` | in | 1 | - | ADC clocks |
| `d0_p/n`, `d1_p/n` | in | 4 | - | lanes, index 0..3 = channel A..D |
| `ref_clk_200` | in | 1 | - | IDELAYCTRL reference |
| `rst` | in | 1 | async | reset, active high |
| `dly_clk` | in | 1 | - | clock of the tap interface |
| `dly_ld` | in | 9 | dly_clk | load `dly_tap` into lane n |
| `dly_tap` | in | 5 | dly_clk | tap value |
| `dly_tap_rb` | out | 45 | dly_clk | current tap of each lane |
| `adc_clk` | out | 1 | - | DCO / 4 |
| `adc_rst`, `rx_rst` | out | 1 | adc_clk | resets, see Phase 2 |
| `dco_lost` | out | 1 | ref_clk_200 | DCO not toggling |
| `bitslip` | in | 1 | adc_clk | one-cycle pulse, all lanes |
| `fco_word` | out | 8 | adc_clk | FCO lane |
| `d0_word`, `d1_word` | out | 32 | adc_clk | lanes {D,C,B,A} |
| `idelay_rdy` | out | 1 | ref_clk_200 | IDELAYCTRL ready |

Simulation (`tb_ad9653_lvds_rx`, Xilinx unisim models, `docs/sim_logs/tb_ad9653_lvds_rx_*.log`):

| Step | Result |
| --- | --- |
| 1 reset sequence | IDELAYCTRL ready, ISERDES reset released |
| 2 clocks | DCO 2.000 ns, FCO 8.000 ns, `adc_clk` 8.000 ns, FCO to DCO 0.500 ns |
| 3 deserialisation | `fco_word` = F0 after slipping, 200 words equal to the transmitted lanes |
| 4 eight frame phases | each one-bit shift is recovered with 7 or 3 BITSLIP pulses |
| 5 IDELAY | taps loaded and read back on all nine lanes |
| 6 tap sweep | taps 0..11 capture correctly, 12..31 land on the neighbouring bit |
| 7 DCO stop and restart | `dco_lost` and `rx_rst` asserted, `adc_rst` not; data correct afterwards |

About step 6: in the simulation models the eye is 12 taps wide (12 x 78 ps = 0.94 ns, one bit)
and starts at tap 0, which is consistent with a fixed delay of about 0.6 ns in the IDELAYE2
model and none in the clock path. The system testbench therefore uses tap 5. **This says
nothing about the right tap on a board**, where the clock path is longer than the data path
(Phase 11).

Debugging: `fco_word` constant 00 or FF means FCO is not toggling at the pin (wrong pair,
missing termination); a word that changes every cycle between rotations of F0 means the
capture is on a data edge: move the taps.

---

## Phase 4 - Frame alignment FSM (`ad9653_frame_align.v`)

```
           rst
            v
        +-------+    +------+  WAIT_CYCLES   +-------+  LOCK_CYCLES good words  +--------+
        | RESET |--->| WAIT |--------------->| CHECK |------------------------->| LOCKED |
        +-------+    +------+                +-------+                          +--------+
                        ^      one BITSLIP      | word != F0                        |
                        +------ SLIP <----------+        word != F0: frame_err      |
                                                 <----------------------------------+
```

- `WAIT_CYCLES = 8`: an ISERDESE2 in DDR mode needs three CLKDIV cycles after BITSLIP before
  its output is valid; one more for the output register.
- `LOCK_CYCLES = 8`: eight consecutive good words before `aligned` (the reference FSM locks on
  the first; the confirmation costs 64 ns once and avoids locking on a lucky word).
- `frame_ok` = LOCKED and the word of this cycle is F0. It gates the sample valid, so a sample
  is passed on only if its own FCO word was correct.
- `slip_cnt` counts BITSLIP pulses since the last receiver reset. More than 8 without lock
  means the FCO lane itself is wrong (delay tap on an edge, 2x frame mode, polarity).
- In DDR 1:8 mode the ISERDESE2 moves by one bit to one side and by three to the other on
  alternate pulses; all eight positions are still reached. Seen in simulation: a one-bit
  shift is recovered with 7 or with 3 pulses.

Ports

| Port | Dir | Width | Description |
| --- | --- | --- | --- |
| `clk` | in | 1 | `adc_clk` |
| `rst` | in | 1 | synchronous, active high (`rx_rst`) |
| `fco_word` | in | 8 | deserialised FCO |
| `bitslip` | out | 1 | one-cycle pulse |
| `aligned` | out | 1 | FSM in LOCKED |
| `frame_ok` | out | 1 | LOCKED and current word correct |
| `frame_err` | out | 1 | one-cycle pulse, lock lost |
| `slip_cnt` | out | 8 | BITSLIP pulses, saturating |
| `state_dbg` | out | 3 | 0 RESET, 1 WAIT, 2 CHECK, 3 SLIP, 4 LOCKED |

Simulated: reset release to lock, five BITSLIP pulses, `fco_word` 0F, 78, 3C, E1, F0:

![Frame alignment and BITSLIP](waveforms/02_frame_alignment_bitslip.png)

Loss of alignment while streaming (the ADC frame is moved by one bit): `frame_err`, seven
BITSLIP pulses, lock, and the first beat after the gap carries `tuser = 2'b10`:

![Frame error and recovery](waveforms/09_frame_error_and_recovery.png)

Test cases (`tb_ad9653_frame_align`): every start offset 0..7 locks with exactly that many
pulses; a single bad word gives one `frame_err` and re-lock without BITSLIP; a real shift by
three positions gives one `frame_err` and three pulses; reset clears lock and counter; BITSLIP
is one cycle wide and never closer than `WAIT_CYCLES`.

Debugging: put `fco_word`, `state_dbg`, `bitslip`, `slip_cnt` on an ILA clocked by `adc_clk`.

---

## Phase 5 - Bit reordering (`ad9653_bit_reorder.v`)

```
 d1_word[8n +: 8] --+   BITWISE_MODE = 0:  sample = { d1, d0 }
 d0_word[8n +: 8] --+   BITWISE_MODE = 1:  sample = { d1[7],d0[7], d1[6],d0[6], ... , d1[0],d0[0] }
                    +--> register --> samples[16n +: 16],  n = 0..3 = channel A..D
```

| Port | Dir | Width | Description |
| --- | --- | --- | --- |
| `clk`, `rst` | in | 1 | `adc_clk`, synchronous reset |
| `d0_word`, `d1_word` | in | 32 | lane words {D,C,B,A} |
| `in_valid` | in | 1 | `frame_ok` |
| `samples` | out | 64 | {CH-D, CH-C, CH-B, CH-A} |
| `sample_valid` | out | 1 | `in_valid` one cycle later |

Test cases (`tb_ad9653_bit_reorder`): a walking one through all 16 bits of all four channels
and 2000 random samples, both formats, against a serialiser written from the data sheet figure.

Debugging: set the ADC to "one bit high" (register 0x0D = 0x0B, pattern 0x8000) or to a user
pattern and read which output bit is set.

---

## Phase 6 - AXI4-Stream master (`axis_master_if.v` and `ad9653_axis_master.v`)

```
 samples, sample_valid --> [ output register ] --> m_axis_tdata/tlast/tuser, tvalid
        (cannot wait)      [ skid register   ]  <-- m_axis_tready
        both full and no transfer this cycle  --> sample dropped, overflow_cnt + 1
```

Rules implemented:

- one 64-bit beat per `adc_clk` cycle, `tdata = {CH-D, CH-C, CH-B, CH-A}`, `tkeep = 8'hFF`;
- `tvalid` never depends on `tready`; `tdata`, `tlast`, `tuser` are held while
  `tvalid && !tready`;
- `tlast` on every `packet_len`-th transferred beat; the length is latched at the first beat
  of a packet; `packet_len = 0` means no `tlast`;
- `enable` low: the open packet is completed (so an AXI DMA transfer always ends), then the
  stream stops;
- a dropped sample is counted, never silently lost: `tuser[0]` on the next transferred beat
  marks the gap, `overflow_cnt` counts the samples (32 bit, saturating);
- `tuser[1]` marks the first beat after alignment was lost and regained;
- reset: `tvalid` low, counters cleared.

With a source that cannot stall, the two registers absorb one cycle of back-pressure in total,
not one per event: after the first stall the skid register stays occupied. Every further
stalled cycle costs one sample. That is why the FIFO, not this module, has to provide the
elasticity.

`ad9653_axis_master` ports (the reference table, plus the additions marked +)

| Port | Dir | Width | Description |
| --- | --- | --- | --- |
| `dco_p/n`, `fco_p/n` | in | 1 | ADC clocks |
| `d0_p/n[3:0]`, `d1_p/n[3:0]` | in | 4+4 | two lanes per channel |
| `ref_clk_200` | in | 1 | IDELAYCTRL reference |
| `rst` | in | 1 | asynchronous reset |
| `enable` | in | 1 | start streaming; any clock domain, synchronised inside |
| `packet_len` | in | 16 | beats per packet; write while `enable` is low |
| + `dly_clk`, `dly_ld[8:0]`, `dly_tap[4:0]`, `dly_tap_rb[44:0]` | in/out | | IDELAY taps |
| `adc_clk` | out | 1 | fs clock, clock of `m_axis` |
| + `adc_aresetn` | out | 1 | reset for the FIFO slave side |
| `m_axis_tdata` | out | 64 | {CH-D, CH-C, CH-B, CH-A} |
| `m_axis_tvalid` / `m_axis_tready` | out / in | 1 | handshake |
| `m_axis_tlast` | out | 1 | last beat of a packet |
| `m_axis_tkeep` | out | 8 | 8'hFF |
| `m_axis_tuser` | out | 2 | [0] samples dropped before this beat, [1] alignment lost before this beat |
| `aligned` | out | 1 | frame alignment locked |
| + `frame_err` | out | 1 | pulse: alignment lost |
| + `dco_lost` | out | 1 | DCO not toggling (ref_clk_200 domain) |
| + `overflow` | out | 1 | sticky |
| `overflow_cnt` | out | 32 | samples dropped |
| + `slip_cnt`, `streaming`, `idelay_rdy` | out | 8, 1, 1 | debug and status |

Start of a stream (packet_len 16): `adc_tvalid` rises, `tlast` every 16th beat, the FIFO output
follows on the 150 MHz consumer clock:

![Stream start through the FIFO](waveforms/03_axis_stream_start.png)

Test cases (`tb_axis_master_if`, the source data is a sample number): no drops with the sink
always ready; first one-cycle stall absorbed, second costs exactly one sample; 60 % random
`tready`: 1631 samples dropped, counter 1631, every gap flagged; `enable` low ends on `tlast`;
`packet_len` 5, 1, 0; frame error flag; reset while stalled.

Debugging: `overflow_cnt` not zero means the consumer was slower than the ADC for longer than
the FIFO depth; look at `fifo_rd_count` and the DMA, not at this module.

---

## Phase 7 - AXI4-Stream Data FIFO

```
 ad9653_axis_master.m_axis --> S_AXIS [ axis_data_fifo, independent clocks ] M_AXIS --> AXI DMA
        adc_clk, adc_aresetn --> s_axis_aclk, s_axis_aresetn      m_axis_aclk <-- sys_clk
```

`scripts/create_project.tcl` (standalone) and `scripts/create_zynq_bd.tcl` (block design) create
`xilinx.com:ip:axis_data_fifo:2.0`. Every parameter the IP has in Vivado 2023.1
(`build/axis_data_fifo_0_config.txt`):

| GUI name | Parameter | Value | Why |
| --- | --- | --- | --- |
| TDATA width (bytes) | `TDATA_NUM_BYTES` | 8 | 64-bit data |
| Enable TKEEP | `HAS_TKEEP` | 1 | `tkeep = 8'hFF` is carried through (AXI DMA uses it) |
| Enable TSTRB | `HAS_TSTRB` | 0 | not used |
| Enable TLAST | `HAS_TLAST` | 1 | packet boundary for the DMA |
| TUSER width (bits) | `TUSER_WIDTH` | 2 | overflow and frame-error markers travel with the data |
| TID width | `TID_WIDTH` | 0 | not used |
| TDEST width | `TDEST_WIDTH` | 0 | not used |
| (fixed) | `HAS_TREADY` | 1 | back-pressure towards the master |
| FIFO depth | `FIFO_DEPTH` | 1024, 2048 or 4096 | script argument; 4096 in the Zynq design |
| Memory type | `FIFO_MEMORY_TYPE` | auto | block RAM is inferred at these depths |
| Enable packet mode | `FIFO_MODE` | 1 (normal) | data leaves as soon as it arrives; store-and-forward would add a packet of latency |
| Independent clocks | `IS_ACLK_ASYNC` | 1 | `adc_clk` in, `sys_clk` out: this is the clock-domain crossing |
| Synchronization stages | `SYNCHRONIZATION_STAGES` | 3 | pointer synchronisers; 3 gives more MTBF margin than 2 at 125/143 MHz |
| Enable read data count | `HAS_RD_DATA_COUNT` | 1 (standalone and block design) | fill level in the `sys_clk` domain, `axis_rd_data_count[31:0]` |
| Enable write data count | `HAS_WR_DATA_COUNT` | 0 | not needed |
| Almost empty / almost full | `HAS_AEMPTY`, `HAS_AFULL` | 0 | not needed |
| Programmable empty / full | `HAS_PROG_EMPTY`, `HAS_PROG_FULL`, thresholds | 0 | not needed |
| ECC | `ENABLE_ECC`, `HAS_ECC_ERR_INJECT` | 0 | not needed |
| ACLKEN conversion | `ACLKEN_CONV_MODE` | 0 | no clock enables |

Ports of the generated IP: `s_axis_aresetn`, `s_axis_aclk`, `s_axis_t{valid,ready,data,keep,last,user}`,
`m_axis_aclk`, `m_axis_t{valid,ready,data,keep,last,user}`, `axis_rd_data_count`. There is one
reset, on the slave side; the IP synchronises it to the master side itself.

Behaviour measured in simulation:

- `s_axis_tready` goes high 32 to 33 `adc_clk` cycles after `adc_aresetn` is released. Frame
  alignment takes longer than that, so the master never meets a FIFO that is still in reset as
  long as `enable` is set after `aligned`.
- The read count peaks at depth + 1 (4097 for 4096) because of the output stage.
- Width in memory: 64 + 8 + 1 + 2 = 75 bits. Depth 4096 uses 8 RAMB36 + 1 RAMB18
  (implementation report).

Sizing. The FIFO has to cover the longest time the consumer cannot take data.

- With `sys_clk` faster than the sample rate the level only grows while the consumer stalls:
  4096 entries cover 4096 x 8 ns = 32.8 us at 125 MSPS.
- With `sys_clk` at or below 125 MHz the FIFO fills even without stalls; a capture can then be
  only a little longer than the FIFO. Use a consumer clock above the sample rate.

Random `tready` with the FIFO in between; the master side never stalls, `overflow_cnt` stays 0:

![Back-pressure absorbed by the FIFO](waveforms/05_backpressure_handshake.png)

Consumer stalled for good: the FIFO fills to 4096 in 33 us, `adc_tready` drops, the master
counts the dropped samples (308 here), then the stream continues:

![Overflow overview](waveforms/06_overflow_overview.png)

The moment the FIFO is full: `adc_tready` low, `adc_tdata` held, `overflow_cnt` counting:

![Overflow onset](waveforms/07_overflow_onset.png)

The first beat after the gap, 4096 beats later at the FIFO output, carries `tuser = 2'b01`
(the testbench measures the jump in channel A at that beat: 308 samples, equal to `overflow_cnt`):

![tuser marks the gap](waveforms/08_overflow_flag_tuser0.png)

Vivado steps by hand: IP Catalog, "AXI4-Stream Data FIFO", set the values above; in a block
design connect `s_axis_aclk` to `adc_clk` and `s_axis_aresetn` to `adc_aresetn`.

Debugging: `m_axis_tvalid` never rises: `s_axis_aresetn` low (no DCO, so no `adc_clk`), or
`enable` not set.

---

## Phase 8 - ADC simulation model (`ad9653_model.v`)

Simulation only, not synthesizable.

| Parameter | Default | Meaning |
| --- | --- | --- |
| `T_SAMPLE_NS` | 8.0 | 1/fs; 50.0 gives 20 MSPS |
| `BITWISE_MODE` | 0 | lane format, as in the RTL |
| `START_DELAY_NS` | 50.0 | outputs start this long after power-up |
| `SINE_PERIOD` | 64 | samples per sine period on channel D |
| `T_LD_NS` | 0.0 | delay of the D1 lanes against D0 (data sheet typ 0.09) |

| Channel | Data for sample n |
| --- | --- |
| A | incrementing count, n |
| B | ramp, 0x8000 + 64 n |
| C | alternating 0xAAAA / 0x5555 |
| D | sine, 29491 sin(2 pi n / 64), twos complement |

Outputs: `dco_p/n`, `fco_p/n`, `d0_p/n[3:0]`, `d1_p/n[3:0]`. Input `pdwn` stops all outputs
(power-down). The testbench can set `slip_req` to stretch one frame by one bit, which moves the
frame boundary against the receiver's divided clock, and reads `sample_idx` and `sample_bus`
for its scoreboard.

Not modelled: analogue behaviour, the 16-sample pipeline latency, LVDS levels, jitter.

The four channels at the AXI4-Stream output, drawn by Vivado as analogue traces:

![Four channel patterns at the output](waveforms/04_four_channels.png)

---

## Phase 9 - Testbench and self-checking verification

`sim/tb_ad9653_axis.v`: model, `ad9653_axis_top` with the real FIFO IP and the Xilinx unisim
primitives, and an AXI4-Stream sink with selectable `tready` behaviour.

- Scoreboard 1: every output beat is looked up in the list of samples the model really sent
  (index taken from channel A) and compared in full, then each channel is compared with its
  formula. Consecutive beats must be consecutive samples unless the beat carries a `tuser` flag.
- Scoreboard 2: every beat written into the FIFO must come out once, in order, with `tdata`,
  `tlast` and `tuser` unchanged.
- Protocol monitors on both stream interfaces: payload stable while `tvalid && !tready`.

| Test | What it does | Checks |
| --- | --- | --- |
| T1 | reset, clock measurement at the ADC pins | 01 |
| T2 | lane words against transmitted words, FCO word, BITSLIP count | 02, 03, 04 |
| T3 | 2000 beats, sink always ready, packets of 16 | 05, 06, 07, 09 |
| T4 | 26000 beats with random and burst back-pressure | 08, 10, 11 |
| T5 | sink stalled until 300 samples are lost | 08, 11 |
| T6 | stop on packet boundary, packet_len 100, 1, 0 | 09, 10 |
| T7 | ADC frame moved by one bit, eight times, while streaming | 03, 04, 12 |
| T8 | ADC outputs stopped for 0.6 us | 12 |
| T9 | reset with the sink stalled, recovery | 12 |

Results are in `docs/Verification_Report.md`. Run:

```
vivado -mode batch -source scripts/run_sim.tcl -tclargs <bitwise 0|1> <depth> <tsample ns> <sys clk ns>
```

Waveforms: `scripts/run_sim_waves.tcl` records a waveform database,
`scripts/wave_screenshots.tcl` opens it in the Vivado GUI and saves the screenshots in
`docs/waveforms/`. To look yourself: open Vivado, `open_wave_database
build/waves/tb_ad9653_axis_125msps.wdb`, then `open_wave_config` on a file in
`build/waves/views_125msps/`.

---

## Phase 10 - Zynq processing system and AXI DMA

`scripts/create_zynq_bd.tcl` builds this block design (validated without errors):

![Zynq block design](zynq_block_design.png)

```
 AD9653 --LVDS--> adc_if (ad9653_axis_master) --m_axis--> adc_fifo --> axi_dma_0 (S2MM)
                     |  ^                                                |        |
            status   |  | enable, rst, packet_len, IDELAY     M_AXI_S2MM |        | s2mm_introut
                     v  |                                                v        v
              adc_status   gpio_ctrl          axi_hp_sc (SmartConnect) --> S_AXI_HP0   IRQ_F2P[0]
                     |        ^                                              |
                     v        |                                           DDR3 (PS)
              gpio_status   axi_lite_ic <-- M_AXI_GP0 (ARM Cortex-A9)
              gpio_spi ----> CSB, SCLK, SDIO of the AD9653
```

| Block | IP | Configuration |
| --- | --- | --- |
| `ps7` | processing_system7 5.5 | M_AXI_GP0, S_AXI_HP0 64 bit, IRQ_F2P, FCLK0 100 MHz, FCLK1 142.857 MHz, FCLK2 200 MHz |
| `adc_if` | RTL module `ad9653_axis_master` | `BITWISE_MODE` from the script argument |
| `adc_fifo` | axis_data_fifo 2.0 | Phase 7, depth 4096 |
| `axi_dma_0` | axi_dma 7.1 | S2MM only, simple mode (no scatter-gather), stream and memory data 64 bit, burst 256, length register 26 bit, address 32 bit |
| `axi_hp_sc` | smartconnect 1.0 | DMA M_AXI_S2MM to S_AXI_HP0 |
| `axi_lite_ic` | axi_interconnect 2.1 | GP0 to DMA registers and three GPIOs |
| `adc_status` | RTL module `ad9653_status_sync` | status into the FCLK0 domain |
| `gpio_ctrl`, `gpio_status`, `gpio_spi` | axi_gpio 2.0 | see register map |
| `rst_100`, `rst_150` | proc_sys_reset 5.0 | resets for the FCLK0 and FCLK1 domains |

Clock and reset connections

| Net | Source | Loads |
| --- | --- | --- |
| FCLK_CLK0 100 MHz | PS | GP0, AXI4-Lite of DMA and GPIOs, `adc_if/dly_clk`, `adc_status/sys_clk` |
| FCLK_CLK1 142.857 MHz | PS | `adc_fifo/m_axis_aclk`, `axi_dma_0/m_axi_s2mm_aclk`, SmartConnect, `S_AXI_HP0_ACLK` |
| FCLK_CLK2 200 MHz | PS | `adc_if/ref_clk_200` |
| `adc_clk` | `adc_if` | `adc_fifo/s_axis_aclk`, `adc_status/adc_clk` |
| `adc_aresetn` | `adc_if` | `adc_fifo/s_axis_aresetn`, `adc_status/adc_aresetn` |
| `rst` of `adc_if` | `gpio_ctrl` bit 1 | high after power-up until software clears it |

Address map (`build/zynq_address_map.txt`)

| Address | Block | Use |
| --- | --- | --- |
| 0x4040_0000 | `axi_dma_0` | S2MM control 0x30, status 0x34, destination 0x48, length 0x58 |
| 0x4120_0000 | `gpio_ctrl` | control |
| 0x4121_0000 | `gpio_spi` | ADC serial port |
| 0x4122_0000 | `gpio_status` | status |
| 0x0000_0000 - 0x1FFF_FFFF | DDR through HP0 | DMA destination |

Register map (AXI GPIO data registers: channel 1 at offset 0x0, channel 2 at 0x8)

| Register | Bits | Dir | Meaning |
| --- | --- | --- | --- |
| `gpio_ctrl` ch1 | 0 | W | `enable` |
| | 1 | W | reset of the ADC interface (1 after power-up) |
| | 31:16 | W | `packet_len`; write with `enable` = 0 |
| `gpio_ctrl` ch2 | 4:0 | W | IDELAY tap |
| | 13:5 | W | IDELAY load, bit n = lane n (0..3 D0 A..D, 4..7 D1 A..D, 8 FCO); level, set then clear |
| `gpio_status` ch1 | 31:0 | R | `overflow_cnt` |
| `gpio_status` ch2 | 0 | R | `aligned` |
| | 1 | R | `dco_lost` |
| | 2 | R | `idelay_rdy` |
| | 3 | R | `streaming` |
| | 15:8 | R | `slip_cnt` |
| | 31:16 | R | `frame_err_cnt` |
| `gpio_spi` | 0, 1, 2 | R/W | CSB, SCLK, SDIO (tri-state register at 0x4 for SDIO read-back) |

Data path notes

- **AXI DMA** takes `tdata`, `tkeep`, `tlast`. It has no `tuser` input: the two marker bits end
  at the FIFO output in this design. Software sees gaps through `overflow_cnt` and
  `frame_err_cnt`; user logic between FIFO and DMA can use `tuser` directly.
- One DMA transfer = one packet. Program the length register with at least
  `packet_len x 8` bytes; the DMA ends the transfer on `tlast` and reports the received bytes.
  A 26-bit length allows 64 MB, that is 8.38 million samples or 67 ms at 125 MSPS.
- **AXI HP0**, 64 bit at 142.857 MHz, can carry 1143 MB/s; the ADC produces 1000 MB/s. Whether
  the DDR3 of a given board sustains that is **not verified here**; while the memory side is
  slower the FIFO fills and `overflow_cnt` counts.
- **Interrupt**: `s2mm_introut` to `IRQ_F2P[0]` (ID 61, rising edge). The handler acknowledges
  the completion bit in the DMA status register.
- **DDR3**: the PS is left at its generic configuration. Select the board's DDR part, MIO and
  UART in the PS customisation before using the design in hardware.

Software sequence on the Cortex-A9 (`sw/ad9653_capture.c`, an example that was not compiled or
run here):

1. Configure the AD9653 over `gpio_spi`: soft reset, read chip ID (register 0x01 = 0xB5),
   register 0x21 (0x30 bytewise or 0x20 bitwise), test pattern 0x0D, transfer 0xFF = 0x01.
2. Clear the reset bit, write `packet_len`, check `idelay_rdy` = 1 and `dco_lost` = 0.
3. Calibrate IDELAY (see Real hardware).
4. Per capture: start the DMA transfer, set `enable`, wait for the interrupt, clear `enable`,
   invalidate the data cache for the buffer, read `overflow_cnt` and `frame_err_cnt`.

Vivado 2023.1 by hand: Create Block Design; add ZYNQ7 Processing System and set the clocks,
HP0 and interrupt as in the table; Add Module for `ad9653_axis_master` and
`ad9653_status_sync`; add the IP blocks; connect as in the script; Validate Design; Create HDL
Wrapper.

---

## Phase 11 - Synthesis, implementation and timing

```
vivado -mode batch -source scripts/create_zynq_bd.tcl -tclargs 4096 0
vivado -mode batch -source scripts/run_impl.tcl
```

Out-of-context synthesis of every IP, then synthesis of the wrapper, then implementation with
the strategy `Performance_ExplorePostRoutePhysOpt`. No bitstream is written because pinout and
PS settings are examples. Reports: `docs/reports/`.

### Utilisation (post-route, XC7Z020, FIFO depth 4096)

| Block | LUT | FF | RAMB36 | RAMB18 |
| --- | --- | --- | --- | --- |
| **ADC interface** `adc_if` | 177 | 431 | 0 | 0 |
| **FIFO** `adc_fifo` | 78 | 210 | 8 | 1 |
| **Status** `adc_status` | 8 | 138 | 0 | 0 |
| AXI DMA | 1230 | 2144 | 5 | 2 |
| SmartConnect (HP0) | 542 | 450 | 0 | 0 |
| AXI4-Lite interconnect | 564 | 658 | 0 | 0 |
| three AXI GPIO | 252 | 793 | 0 | 0 |
| two reset blocks | 33 | 70 | 0 | 0 |
| **Whole design** | **2881** (5.4 %) | **4894** (4.6 %) | **13** (9.3 %) | **3** (1.1 %) |

The first three rows are this project's logic: 263 LUT, 779 FF, 8.5 block RAM tiles.

| Resource | Used | Available |
| --- | --- | --- |
| Bonded IOB | 23 (20 LVDS + 3 SPI) | 125 |
| IBUFDS | 10 | |
| ISERDESE2 | 9 | 125 |
| IDELAYE2 | 9 | 200 |
| IDELAYCTRL | 1 | 4 |
| BUFIO | 1 | 16 |
| BUFR | 1 | 16 |
| BUFG | 4 | 32 |
| MMCM / PLL | 0 | 4 / 4 |

Vivado's power estimate is 1.86 W total with confidence level "Low" (no switching activity
file); most of it is the PS.

### Timing (post-route)

| Clock | Period | Setup WNS | Hold WHS | Pulse width | Endpoints |
| --- | --- | --- | --- | --- | --- |
| `adc_dco` (LVDS capture) | 2.000 ns | +0.418 ns | **-1.664 ns, 9 failing** | +0.333 ns | 9 |
| `adc_clk` | 8.000 ns | +0.541 ns | +0.050 ns | +3.500 ns | 1471 |
| `clk_fpga_0` | 10.000 ns | +2.792 ns | +0.050 ns | +4.020 ns | 4226 |
| `clk_fpga_1` | 7.000 ns | +0.072 ns | +0.057 ns | +2.250 ns | 7204 |
| `clk_fpga_2` | 5.000 ns | +2.445 ns | +0.083 ns | +0.264 ns | 37 |

All paths between clock domains meet their constraints (worst slack +4.443 ns).

- **Internal logic meets timing**, with only 0.072 ns to spare on the 142.857 MHz DMA clock.
- With FCLK1 at 150 MHz the design failed inside the AXI DMA: -0.094 ns with the default
  strategy, -0.060 ns with the Explore strategy (`docs/reports_150mhz/`). Hence 142.857 MHz.
  For more margin shorten the DMA length register (fewer carry stages) or lower FCLK1 further;
  it only has to stay above the sample rate.
- **The nine LVDS capture paths fail hold by 1.664 ns.** This is the static check of a
  centre-aligned DDR input at IDELAY tap 0 and is expected; see below.

### LVDS input timing in detail

Constraint (`constraints/ad9653.xdc`): data valid 200 ps before and 200 ps after every DCO
edge, from tDATA = tSAMPLE/16 +/- 300 ps.

| Corner | Data path (IBUFDS + IDELAYE2 tap 0) | Clock path (IBUFDS + BUFIO) | Clock later than data by |
| --- | --- | --- | --- |
| fast (setup analysis) | 0.801 ns | 1.121 ns | 0.320 ns |
| slow (hold analysis) | 1.635 ns | 3.290 ns | 1.655 ns |

The data must be delayed to put its eye back on the clock edge. The required delay differs by
1.34 ns between the corners, more than one bit, so one fixed tap value cannot satisfy both: on
a fast device the centre is near tap 4, on a slow one beyond tap 21, with the opening only
400 ps (5 taps) wide. A real device sits at one point between those corners and moves little
with temperature and voltage, which is why a start-up sweep works where a constant cannot.
An offset of a whole bit does not matter: BITSLIP absorbs it.

What this means for sign-off: these nine endpoints stay red in the timing report. They are
accepted on the strength of the calibration, or constrained after calibration data exists for
the board. No other path is waived.

### Can the XC7Z020 do 500 MHz DCO and 125 MSPS?

| Limit (DS187) | -1 | -2 / -3 | Needed |
| --- | --- | --- | --- |
| LVDS DDR receiver, HR bank | 950 Mb/s | 1250 Mb/s | 1000 Mb/s |
| BUFIO | 600 MHz | 680 MHz | 500 MHz |
| BUFR output | 315 MHz | 375 / 420 MHz | 125 MHz |
| IDELAYCTRL reference | 200 MHz | 200, 300, 400 MHz | 200 MHz |

- The clocking resources are sufficient on every speed grade, and Vivado confirms it.
- The data rate is 5 % above the -1 limit. The design may well work on a -1 part, but it is
  outside what AMD guarantees: use an XC7Z020-**2**, or run the ADC at 118.75 MSPS or below.
- At any speed grade the capture relies on IDELAY calibration.
- DS187 values were taken from a web search of the data sheet, not read from the PDF here;
  confirm them in the current DS187 revision.

### Remaining tool messages

| Report | Message | Assessment |
| --- | --- | --- |
| Methodology | TIMING-15, large hold violation, 9 | the LVDS capture paths above |
| Methodology | PDRC-190, synchroniser placement, 32 | 32 in `axi_dma_0` |
| Methodology | TIMING-9, unknown CDC logic, 1 | a false-path crossing without a two-flop synchroniser; `packet_len` (quasi-static by design) is the one this design has on purpose |
| Methodology | XDCB-5, slow `get_pins` filter, 3 | run-time only |
| CDC | clk_fpga_0 to adc_clk, 16 endpoints "unknown" | matches the 16 bits of `packet_len`; confirm with `report_cdc -details` |
| CDC | clk_fpga_2 to adc_clk, 2 endpoints "unknown" | not broken down in this report; run `report_cdc -details` |
| DRC | PLBUFGOPT-1, 1 | BUFG replicated by the optimiser on FCLK1 |

---

## Real hardware

Nothing in this section has been tested.

### Pins and I/O banks

- Put DCO, FCO and all eight data pairs in **one HR bank** (34 or 35 on the CLG400), DCO on an
  MRCC or SRCC pair. The example in `constraints/ad9653.xdc` uses bank 35:

| Signal | P / N | Pin function |
| --- | --- | --- |
| DCO | K17 / K18 | IO_L12_T1_MRCC_35 |
| FCO | L16 / L17 | IO_L11_T1_SRCC_35 |
| D0A, D1A | M19 / M20, M17 / M18 | L7, L8 |
| D0B, D1B | L19 / L20, K19 / J19 | L9, L10 |
| D0C, D1C | H16 / H17, J18 / H18 | L13, L14 |
| D0D, D1D | F19 / F20, G17 / G18 | L15, L16 |

  These are legal for the device and were placed and routed, but they do not come from a board.
- **Bank voltage.** `LVDS_25` with `DIFF_TERM TRUE` needs VCCO = 2.5 V on that bank. With
  VCCO = 3.3 V or 1.8 V the inputs still work as LVDS receivers but the internal termination
  must be off and replaced by external 100 ohm resistors at the FPGA pins. The AD9653 output
  common mode (about 1.2 V, ANSI-644) is inside the LVDS_25 input range.
- **ADC serial port** is 1.8 V logic: put CSB, SCLK, SDIO on a 1.8 V bank (the example uses
  bank 34 with LVCMOS18) or use level shifters. SDIO is bidirectional.

### Termination and PCB

- 100 ohm differential termination at the receiver, internal (`DIFF_TERM`) or external within
  a few millimetres of the FPGA balls; never both.
- 100 ohm differential routing, pairs tightly coupled, reference plane unbroken.
- Length-match within each pair to about 0.1 mm, and every data and FCO pair to DCO to about
  1 mm (6 to 7 ps). The whole eye is 400 ps at 125 MSPS; pair-to-pair skew comes straight off
  it, and per-lane IDELAY can only remove it in 78 ps steps.
- Keep the LVDS group away from the ADC analogue inputs and the sample clock; the data sheet
  recommends traces under 24 inches and the "reduced range" mode only for short links.
- The ADC sample clock sets the SNR: use a low-jitter source directly at the ADC, not an FPGA
  output.

### IDELAY calibration

1. Program the ADC to a known pattern: checkerboard (register 0x0D = 0x04, 0xAAAA / 0x5555 on
   every channel) exercises every lane at the full bit rate.
2. For tap = 0..31 on all nine lanes: load the tap, wait for `aligned`, capture a packet, check
   the pattern and that `frame_err_cnt` did not move.
3. Take the longest run of good taps and load its centre. A run shorter than 3 taps (234 ps)
   means the eye is too small: check termination and skew.
4. For more margin repeat per lane with a pattern that isolates the lane, and store the taps.
5. Repeat after a large temperature change, or monitor `frame_err_cnt`.

`sw/ad9653_capture.c` implements steps 1 to 3. The simulated sweep
(`docs/sim_logs/tb_ad9653_lvds_rx_bytewise.log`) shows the mechanism: 12 good taps, then the
neighbouring bit.

### ADC configuration over SPI

16-bit instruction (R/W, W1, W0, 13-bit address), MSB first, then data; SCLK up to 25 MHz.

| Register | Value | Purpose |
| --- | --- | --- |
| 0x00 | 0x3C | soft reset |
| 0x01 | read 0xB5 | chip ID |
| 0x21 | 0x30 or 0x20 | bytewise (default) or bitwise; must match `BITWISE_MODE` |
| 0x14 | default | twos complement, ANSI-644 LVDS |
| 0x0D | 0x04 / 0x00 | checkerboard for calibration / normal data |
| 0x16 | default 0x03 | DCO 90 degrees from the data edge; change only if calibration cannot centre |
| 0xFF | 0x01 | transfer the settings |

Check the values against Table 19 of the current data sheet before use.

### Clock synchronisation

- `adc_clk` is derived from DCO and is the only clock of the sample path; no sample crosses a
  clock domain before the FIFO.
- After any change of the ADC clock, divider, power mode or register 0x21 the DCO may stop or
  glitch. `dco_lost` and the FCO check then re-align the receiver; the stream marks the gap
  with `tuser[1]` and `frame_err_cnt`.
- Several ADCs: use the AD9653 SYNC input for a common sampling phase; each ADC needs its own
  bank, BUFIO/BUFR and instance of `ad9653_axis_master` with its own `IODELAY_GRP`.

---

## Debugging checklist

| Step | Check | Expected |
| --- | --- | --- |
| 1 | `idelay_rdy` | 1 a few hundred ns after reset |
| 2 | `dco_lost` | 0 with the ADC clocked |
| 3 | `adc_clk` frequency (ILA or counter) | fs |
| 4 | `fco_word` on an ILA | rotations of F0 during alignment, then F0 |
| 5 | `aligned`, `slip_cnt` | 1, at most 7 |
| 6 | ADC test pattern through the DMA | exact pattern on all four channels |
| 7 | IDELAY sweep | a run of good taps at least 4 wide |
| 8 | `overflow_cnt` after a capture | 0 |
| 9 | `frame_err_cnt` over time | 0 |

| Symptom | Likely cause |
| --- | --- |
| `aligned` toggles, `frame_err_cnt` climbs | sampling near a data edge: recalibrate; termination; skew |
| pattern correct on some channels only | per-lane skew: calibrate per lane; check `LANE_INVERT` |
| values look right but bytes or alternate bits misplaced | `BITWISE_MODE` and register 0x21 disagree |
| every sample inverted on one lane | P and N swapped: `LANE_INVERT` |
| DMA transfer never completes | `packet_len` = 0 (no `tlast`), `enable` not set, or no alignment |
| DMA completes early | length register smaller than `packet_len x 8` bytes |
| `overflow_cnt` grows | consumer clock at or below fs, DDR too slow, or DMA not re-armed fast enough |
| stale first samples | read the buffer before invalidating the cache |
