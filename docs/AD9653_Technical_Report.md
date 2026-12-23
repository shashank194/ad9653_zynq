# AD9653 acquisition on Zynq-7000
## 01   Design decision and scope
The implemented design can receive and packetize four simulated 16-bit channels at 125 MSPS. It is suitable for logic development and simulation. Do not release it for a physical 125 MSPS acquisition system: all nine serial capture paths fail the routed hold check on the selected device.
### Evidence by boundary
| Boundary | Evidence | Decision |
| --- | --- | --- |
| ADC pins to FIFO read port | Five unit configurations and six system simulations using XSim, UNISIM and generated FIFO IP. | Functional model passed the exercised cases. |
| FPGA fabric through AXI DMA | Fully routed system_wrapper for XC7Z020-1CLG400. The DMA clock is 142.857 MHz. | Resources fit. Positive internal margins are narrow. |
| Source-synchronous inputs | Eight data lanes and one frame lane. Worst hold slack is -1.664 ns. | Timing fails. No input waiver or hardware release. |
| HP0, DDR and processor | Validated block design and address map. No board preset, DDR workload or application run. | Sustainable capture rate unknown. |
### Implementation boundary
The simulation top wraps an ADC receiver, a packetizer, a status crossing and a dual-clock FIFO. A testbench supplies ideal differential signals and drives the output READY input. The hardware project instantiates the receiver and FIFO separately in IP Integrator and replaces the testbench sink with an AXI DMA.
```
AD9653    ->  8 data pairs + FCO  ->  capture, alignment, merge
DCO       ->  BUFIO / BUFR        ->  serial and parallel clocks
64-bit samples  ->  packetizer  ->  asynchronous FIFO  ->  sink
Hardware sink   ->  AXI DMA S2MM  ->  SmartConnect  ->  HP0  ->  DDR
ARM control     ->  GP0  ->  AXI-Lite  ->  DMA, control, status, SPI
```
> The simulation and implementation are complementary evidence. Neither proves an ADC-to-DDR transfer on a board. The two projects are not a single end-to-end PS simulation.
## 02   Wire format and channel identity
The input contract is Figure 2 of the AD9653 data sheet, Rev. E, printed page 10. One sample spans eight serial bit intervals per lane. The first DCO rising edge is nominally 0.5 ns after the FCO rising edge. Subsequent captures alternate falling and rising edges at 1 ns spacing.
| Order on the wire | Slot 0 to slot 7, oldest first |
| --- | --- |
| FCO, 1x framing | 1 1 1 1 0 0 0 0. Stored as F0 when the frame starts at bit 7. |
| Bytewise D1 / D0 | D15 to D8 / D7 to D0. Register 0x21 is 0x30 at power-up. |
| Bitwise D1 / D0 | D15 D13 D11 D9 D7 D5 D3 D1 / D14 D12 D10 D8 D6 D4 D2 D0. Register 0x21 is 0x20. |
### An asymmetric test vector
If channel A sends 0xA53C, bytewise D1 and D0 are A5 and 3C. In bitwise mode the same number becomes C6 and 36. The two modes produce the same frame byte. A correct FCO flag alone cannot detect a format mismatch, a crossed channel pair or a one-bit shift on a data lane.
![Bytewise reference. The first two single-bit rows below FCO are D1A and D0A. The framed bytes emerge in the divided-clock domain.](waveforms/01_lvds_frame_bits.png)
> Use BITWISE_MODE 0 for the device default. Select 1 in both the elaborated hardware and model only when the ADC is configured for bitwise transmission as in the supplied diagram. The parameter is not an AXI register.
## 03   Clock tree and capture implementation
### Keep the serial clock out of ordinary fabric
A clock-capable differential pair feeds one IBUFDS. Its output drives a BUFIO for the serial inputs and a divide-by-four BUFR in the same region. FCO is data, not a separate fabric clock. This arrangement gives all nine deserializers the same word boundary and keeps the 500 MHz clock local.
| Signal | Source | Consumers |
| --- | --- | --- |
| DCO, 500 MHz | ADC, differential | BUFIO to CLK and complementary CLKB. Also feeds BUFR. |
| adc_clk, 125 MHz | BUFR | ISERDES CLKDIV, lane registers, alignment FSM, packetizer and FIFO write port. |
| FCLK0, 100 MHz | PS clock 0 | Control bus, delay programming and status collection in the BD. |
| FCLK1, 142.857 MHz | PS clock 1 | FIFO read port, DMA data mover, SmartConnect and HP0. |
| FCLK2, 200 MHz | PS clock 2 | IDELAYCTRL reference, reset stretch and DCO activity monitor. |
### Implementation details
Each data pair and FCO has its own IBUFDS, VAR_LOAD IDELAYE2 and ISERDESE2 in DDR NETWORKING mode, width eight. The delayed input enters DDLY with IOBDELAY set to IFD. The vector runs from Q8, the oldest bit, through Q1, the newest. Each lane is registered before inspection or merge.
Delay lane indices 0 through 3 correspond to D0A through D0D, 4 through 7 to D1A through D1D and 8 to FCO. CNTVALUEIN is common; nine load enables choose the targets. LANE_INVERT acts on the parallel word, not the DCO pair. The wrapper exposes delay readback, but the current PS GPIO map does not.
> The simulation uses initial delay code 5. The block design leaves IDELAY_INIT at the RTL default of 0. Neither code is a characterized operating point on the intended board.
## 04   Acquisition and recovery
### Reset sequence
A reference-clock synchronizer and counter stretch the control reset for about 160 ns. The design waits for IDELAYCTRL ready and synchronizes reset release into adc_clk. The BUFR stays enabled so the FIFO sees write clocks during ordinary reset. DCO must be running to complete a synchronous recovery.
### Frame search
After reset the frame machine waits eight parallel cycles, then examines the candidate byte. A mismatch triggers one common BITSLIP pulse, then a fresh wait. Eight consecutive matches are required for lock. A single mismatch in lock suppresses that sample and restarts confirmation. A transient fault can recover without any further slip.
![XSim acquisition at 125 MSPS. The FSM checks the delayed FCO word, changes word position five times and locks.](waveforms/02_frame_alignment_bitslip.png)
### Lost clock versus lost frame
The reference domain watches a toggle generated on adc_clk. After roughly 32 quiet reference cycles, dco_lost asserts receiver reset even if the word clock has stopped. The stream buffer and FIFO are not flushed by that event. Already queued words may emerge first. Invalid receiver pipeline data is gated on restart.
A full reset is different: it discards in-flight state and resets counters. Software must reinitialize any dependent DMA operation. The detector is not a clock quality monitor; shorter interruptions and data errors with valid FCO can escape detection.
## 05   AXI stream contract
Each accepted word is one simultaneous four-channel sample. A transfer occurs at the rising edge of the interface clock only when TVALID and TREADY are both asserted. The producer must not replace a held beat while TREADY is low.
| Field | Meaning | Consumer action |
| --- | --- | --- |
| TDATA 15:0, 31:16, 47:32, 63:48 | A, B, C and D respectively. | Extract 16-bit values before interpreting two's complement. |
| TKEEP 7:0 | FF on every valid beat. | All eight bytes are payload. |
| TLAST | Final accepted word of each nonzero packet length. | End the current packet. Zero length is unsuitable for this DMA flow. |
| TUSER bit 0 | At least one aligned sample was dropped before this beat. | Treat it as the start of a new continuous stretch. |
| TUSER bit 1 | Frame lock was lost before the resumed data. | Do not infer continuity from the channel counter alone. |
### Buffer operation
The packetizer has an output register and a skid register. If the output is held, the second slot can absorb one additional word. If both are occupied, a simultaneous dequeue frees space for a new word. Otherwise the incoming word is dropped and the saturating 32-bit count advances. One flag can describe many drops.
Packet position advances on successful internal enqueue, not on attempted ADC samples. Because the buffer preserves order and retains TLAST alongside each word, the consumer sees the intended packet spacing on accepted transfers. A stop request finishes the current nonzero packet; it does not cancel outstanding transfers.
### Integration example
```
Accepted word:   AE8B AAAA FE00 01F8    TKEEP FF   TUSER 0
Channel order:      D    C    B    A    beat 0 of the 7 ns trace
```
> Overflow counts aligned samples lost to lack of space. It does not count every conversion missed while alignment is absent. A downstream capture can have exactly the requested number of bytes yet contain a discontinuity.
## 06   Throughput and buffering
The converter produces 125 million eight-byte samples per second, or 1.000 GB/s of payload. A single 64-bit stream must accept 125 million beats per second on average. Neither more FIFO depth nor an AXI transfer burst can compensate for an indefinitely slower reader.
| Reader | Ideal payload capacity | Consequence at 125 MSPS |
| --- | --- | --- |
| 100 MHz | 0.800 GB/s | Continuous loss is unavoidable. A 4096-entry FIFO fills in about 164 microseconds from empty even if READY stays high. |
| 125 MHz | 1.000 GB/s | Exactly rate matched in the ideal case. No recovery capacity for stalls or clock drift. |
| 142.857 MHz | 1.143 GB/s | At least 87.5 percent of cycles must transfer data on average. This clock was implemented. |
| 150 MHz | 1.200 GB/s | Good simulation reference, but the saved 150 MHz DMA timing runs failed setup. |
| 250 MHz | 2.000 GB/s | Simulated FIFO reader, not a demonstrated routed DMA clock. |
### Stall budget from an empty FIFO
| Depth in beats | Payload storage | Ideal interval with reader completely stopped |
| --- | --- | --- |
| 1024 | 8 KiB | 8.192 microseconds |
| 2048 | 16 KiB | 16.384 microseconds |
| 4096 | 32 KiB | 32.768 microseconds |
The FIFO is independent-clock, normal mode, with three synchronization stages. It carries 64 data bits, eight keep bits, two user bits and one last bit. There is no ID, destination, strobe, ECC or packet store-and-forward. Both interfaces use READY. The read count is an observation, not an exact cross-domain credit counter.
> Size for actual free entries when a stall begins. Subtract headroom for synchronizer delay and repeated stalls. The nominal bandwidth of HP0 is not a measurement of DDR throughput.
## 07   Zynq hardware partition
![Generated IP Integrator design. ADC capture and FIFO feed the S2MM channel. The standalone simulation wrapper is not instantiated again.](zynq_block_design.png)
The 64-bit DMA sends writes through SmartConnect into the PS HP0 slave. The ARM configures the DMA and three GPIO blocks through GP0 and an AXI-Lite interconnect. The reset block named rst_150 is connected to the revised 142.857 MHz domain; the name is historical.
| Base address | Endpoint | Programming contract |
| --- | --- | --- |
| 0x40400000 | AXI DMA | S2MM only. Control at offset 0x30, status at 0x34, destination at 0x48 and length at 0x58. |
| 0x41200000 | Control | Offset 0: enable bit 0, reset bit 1, length bits 31:16. Offset 8: tap bits 4:0 and lane-load mask bits 13:5. |
| 0x41210000 | SPI GPIO | CSB bit 0, SCLK bit 1, SDIO bit 2. Control SDIO direction via the tri-state register at offset 4. |
| 0x41220000 | Status | Offset 0: overflow count. Offset 8: alignment, clock loss, delay ready and streaming in bits 0 to 3; slips in 15:8 and frame loss in 31:16. |
The DMA is simple mode, with 32-bit addressing, a 26-bit length field and no data realigner. The interrupt output goes to IRQ_F2P. The DDR address aperture is not a reservation: use a dedicated, aligned region mapped and owned by the application.
## 08   Firmware and clock-domain review
### Before starting the DMA
1. Apply the board-specific DDR, MIO, clock and reset configuration. Read the ADC ID with an SDIO direction change that avoids contention. Confirm the serial output mode matches the elaborated RTL.
2. Keep acquisition disabled. Set packet length, allow it to settle, release receiver reset, then verify clock presence, delay readiness and lock. Characterize each input with known data before collecting analog samples.
3. Prepare a cache-line-aligned DDR buffer. Coordinate cache maintenance and ownership for the noncoherent HP port. Arm S2MM before enabling the source. Match buffer capacity to one complete packet.
4. Acknowledge completion and error interrupts separately. Verify received length, status and counters before trusting the buffer. On timeout or error, stop acquisition and recover the DMA and FIFO together before starting a new capture.
### Two constraints on sustained acquisition
The 16-bit packet field permits up to 65,535 beats, or 524,280 bytes in a single nonzero packet. The DMA length register is wider but does not increase this packet limit. For uninterrupted capture, provision an adequately sized descriptor ring or another continuously serviced receiver. Simple-mode software rearming is not proven at this data rate.
The supplied C example is uncompiled and not a reference driver. Deasserting enable after a completion interrupt may already leave a following packet in the FIFO. Do not assume that the next capture belongs to a newly loaded delay setting. Quiesce, drain or reset, and validate boundaries between test points. The DMA does not write TUSER into DDR; add a marker recorder if sample-exact gap locations are required.
### CDC review items
The status snapshot holds a counter bus while request and acknowledgement cross via synchronizers. Packet length instead uses a quasi-static contract. The stored CDC report flags 16 unknown control endpoints and two unknown reference-domain endpoints. Confirm those paths with detailed CDC analysis. Add an explicit transfer handshake for dynamic length changes and review ready and streaming flags entering GPIO.
> Positive slack on constrained paths is not a waiver for the remaining CDC findings. Verify reset deassertion and the capture of status bits independently of the FIFO pointer logic.
## 09   Verification strategy and results
The serial model generates an incrementing count, a stepped ramp, alternating words and a signed sine wave. It does not model analog distortion, full converter pipeline latency, package skew distributions or an actual electrical eye. The LVDS unit test uses Xilinx primitive models and manually requests slip; the system test enables the real FSM.
### Six stored system runs
| Format | MSPS | Depth | Reader period | Output beats | T5 drops | Checks |
| --- | --- | --- | --- | --- | --- | --- |
| Bytewise | 125 | 1024 | 6.667 ns | 40,324 | 307 | 12/12 |
| Bytewise | 125 | 2048 | 6.667 ns | 42,212 | 308 | 12/12 |
| Bytewise | 125 | 4096 | 7.000 ns | 46,263 | 308 | 12/12 |
| Bytewise | 125 | 4096 | 4.000 ns | 43,537 | 306 | 12/12 |
| Bytewise | 20 | 4096 | 6.667 ns | 42,958 | 305 | 12/12 |
| Bitwise | 125 | 4096 | 7.000 ns | 46,263 | 308 | 12/12 |
The test compares reconstructed samples against stored model words and channel formulas. A separate queue records accepted FIFO writes and compares the read stream including metadata. The queue read index skips discarded entries on the deliberate reset. It is not a count of transfers delivered to the sink.
### Main 7 ns case
The source was aligned after five slips. The checker compared 300 sets of lane words without mismatches. In the moderate-stall phase it saw 3,380 stalled cycles and a peak read count of 564 with no loss. In the forced-stall phase it measured 308 missing samples and the same overflow count. At the pre-reset idle checkpoint, 38,352 writes matched 38,352 reads.
The test then exercised packet lengths 100, 1 and 0, eight frame shifts, a 0.6 microsecond stopped clock and a stalled reset. It reported 46,263 accepted output beats and 2,878 packets for the whole run. The reference screenshots were recorded separately with SYS_CLK_NS set to 6.667, not 7.0.
> Pass criteria are all twelve check results and the final PASS line. These six runs are selected combinations, not an exhaustive sweep of clocks, delays, packet lengths or reset phases.
## 10   Failure analysis from waveforms
### Buffer exhaustion
![Nominal 150 MHz read clock. The sink stalls, READY falls at the upstream interface after the FIFO fills and the overflow count climbs.](waveforms/06_overflow_overview.png)
The first missing sample was recorded near 260.901 microseconds. The marker reached the downstream consumer near 290.635 microseconds. That separation is expected: the FIFO still contains valid data that predates the gap. The marker belongs with the next successfully queued beat, not with the instant a counter is read.
### Frame disturbance
![A one-bit shift disrupts FCO. Seven BITSLIP pulses precede reacquisition, and the first resumed beat carries the frame-gap indication.](waveforms/09_frame_error_and_recovery.png)
In this trace the loss event was near 351.389 microseconds and alignment returned near 352.013 microseconds. On alternate disturbances the ISERDES used three rather than seven pulses. Do not model a DDR slip as a fixed single-bit rotation when predicting recovery latency.
## 11   Physical implementation and timing
The post-route report uses Performance_ExplorePostRoutePhysOpt on xc7z020clg400-1 with bytewise output and a 4096-beat FIFO. A previous 150 MHz data-path run missed setup inside the DMA. The revised reader period is 7 ns.
| Clock group | MHz | Setup slack, ns | Hold slack, ns | Failing endpoints |
| --- | --- | --- | --- | --- |
| adc_dco | 500 | +0.418 | -1.664 | 9 hold |
| adc_clk | 125 | +0.541 | +0.050 | 0 |
| clk_fpga_0 | 100 | +2.792 | +0.050 | 0 |
| clk_fpga_1 | 142.857 | +0.072 | +0.057 | 0 |
| clk_fpga_2 | 200 | +2.445 | +0.083 | 0 |
### Resource use after routing
| Hierarchy | LUTs | Registers | RAMB36 | RAMB18 |
| --- | --- | --- | --- | --- |
| Receiver and packetizer | 177 | 431 | 0 | 0 |
| Stream FIFO | 78 | 210 | 8 | 1 |
| Status synchronization | 8 | 138 | 0 | 0 |
| AXI DMA | 1230 | 2144 | 5 | 2 |
| Complete design including infrastructure | 2881 | 4894 | 13 | 3 |
The design uses 23 PL I/O pins, ten differential input buffers, nine deserializers, nine input delays and one delay controller. Clock resources include one BUFIO, one BUFR and four BUFGCTRL sites. The routed design uses 14.5 block RAM tiles and no DSP slices.
### What fails
The worst hold report ends at a DDLY input on D0D. Its slow-corner data path is 1.635 ns and its destination clock insertion delay is 3.290 ns. At the constrained timing point the data can change too early relative to the capture edge. Total negative hold slack is -14.547 ns. Reducing the DMA frequency does not repair this input relationship.
## 12   Board design and sign-off criteria
### Device limits are not timing closure
AMD DS187 v1.21 table 50 characterizes the SPI-4.2 DDR LVDS receiver at 950 Mb/s on -1C/-1I/-1LI and 1250 Mb/s on -2. Its note explicitly qualifies receiver performance by the alignment algorithm. The ADC needs 1000 Mb/s per lane. The 118.75 MSPS equivalent of the lower figure is a planning reference, not a guaranteed ADC operating point.
Tables 68 and 69 list 600 MHz BUFIO and 315 MHz regional-clock limits for the relevant -1 grade. A 500 MHz serial clock and 125 MHz divided clock are within those tree limits. They do not prove the serial data eye. Evaluate a faster speed grade or lower rate and repeat implementation, not just functional simulation.
### Example wiring only
| Bank | Pair or signal | Proposed package balls |
| --- | --- | --- |
| 35, HR | DCO, FCO | K17/K18, L16/L17 respectively. DCO uses MRCC. |
| 35, HR | D0A, D1A and D0B, D1B | M19/M20, M17/M18 and L19/L20, K19/J19 |
| 35, HR | D0C, D1C and D0D, D1D | H16/H17, J18/H18 and F19/F20, G17/G18 |
| 34 | CSB, SCLK, bidirectional SDIO | T11, T10, T12. Example assumes 1.8 V. |
Use one 100-ohm differential termination per pair at the receiver. The example uses LVDS_25 and internal termination in a 2.5 V bank. Verify actual VCCO, receiver common mode, input limits and termination eligibility before assignment. Match polarity, minimize vias and stubs, and keep a continuous return plane.
### Required closure work
Recompute DDR input delays on both edges from the relevant converter mode and measured board skew. The existing example uses 0.200 and 0.800 ns, zero PCB skew and 50 ps input jitter. Sweep lane delays and clock phase against a transition-rich known sequence. Use asymmetric patterns and PN data as well as checkerboard. Verify whole-word identity and errors over voltage and temperature.
> Common BITSLIP cannot repair an independent whole-bit error on one lane. A passing tap sweep or switching to -2 is not a timing waiver. Close and review setup, hold, CDC, DRC and sustained DDR capture before release.
## 13   How to reproduce the review
### Choose the correct entry point
Run_AD9653.bat offers 1 (simulation with grouped waves), 2 (Zynq diagram), 3 (simulation and incremental hardware check) and 4 (manual RTL, IP and testbench inspection). Q exits. Option 1 starts after eight seconds. For manual control without the timer, use Run_AD9653.bat inspect. Option 4 adds four unit simulation sets alongside sim_1 and starts no runs. Full mode reuses completed current runs and generates new reports. It is not a clean rebuild, regression sweep or bitstream generator.
The existing project-generation scripts use forced creation. Rebuild only in a controlled copy if you need to preserve project edits. Set the FIFO width to eight bytes, choose a supported depth, enable independent clocks and preserve KEEP, LAST and both USER bits. Confirm the testbench and generated IP depths agree.
### Evidence register
| Question | Primary evidence |
| --- | --- |
| Which wire carries the MSB? | Analog Devices AD9653 Rev. E, Figure 2 and Table 23. Table 6 gives switching specifications. |
| Which primitive and clock limits apply? | AMD DS187 v1.21, tables 50, 68 and 69. Use UG471 for SelectIO and UG472 for clock resources. |
| Which FIFO and DMA options apply? | Generated IP configuration and block design; AMD PG085 stream infrastructure and PG021 AXI DMA. |
| Which results were actually measured? | Stored XSim results under docs/sim_logs, waveforms under docs/waveforms and routed reports under docs/reports. |
| Which Vivado actions are used? | AMD UG900, Logic Simulation, and UG835, Tcl Command Reference, for the 2023.1 tool release. |
### Review order
1. Confirm the target, format, application sample rate and PCB wiring with the hardware owner.
2. Reproduce the simulation PASS and inspect a reset, an overflow marker and an alignment loss in the waveform database.
3. Review routed input timing and detailed CDC. Review non-optimal global-buffer routing and DMA synchronizer placement findings.
4. Validate ADC patterns over environmental corners, then sustain an instrumented transfer through HP0 into uncached or correctly managed DDR. Record longest service gaps and error counters.
> Current disposition: proceed with simulation and board planning. Hold hardware release and performance claims until all physical and system-level checks are supported by evidence.
