/*
 * ad9653_capture.c - bare-metal example for the Zynq system built by
 * scripts/create_zynq_bd.tcl (ARM Cortex-A9, Xilinx standalone BSP).
 *
 * EXAMPLE ONLY: written against the address map of the block design, not
 * compiled or run on hardware in this project.
 *
 *   1. release the ADC interface from reset, configure the AD9653 over the
 *      bit-banged 3-wire SPI and switch on its checkerboard test pattern
 *   2. sweep the IDELAY taps, find the widest window in which the frame stays
 *      aligned and the test pattern reads back correctly, load the centre tap
 *   3. capture packets into DDR with the AXI DMA (S2MM, simple mode, interrupt)
 */
#include "xparameters.h"
#include "xil_io.h"
#include "xil_cache.h"
#include "xil_exception.h"
#include "xaxidma.h"
#include "xscugic.h"
#include "sleep.h"

/* Address map (build/zynq_address_map.txt) */
#define DMA_BASE          0x40400000u
#define GPIO_CTRL_BASE    0x41200000u
#define GPIO_SPI_BASE     0x41210000u
#define GPIO_STATUS_BASE  0x41220000u

/* AXI GPIO registers */
#define GPIO_DATA   0x00u
#define GPIO_TRI    0x04u
#define GPIO2_DATA  0x08u

/* gpio_ctrl channel 1 */
#define CTRL_ENABLE      (1u << 0)
#define CTRL_RESET       (1u << 1)
#define CTRL_LEN_SHIFT   16
/* gpio_status channel 2 */
#define STAT_ALIGNED     (1u << 0)
#define STAT_DCO_LOST    (1u << 1)
#define STAT_IDELAY_RDY  (1u << 2)
#define STAT_STREAMING   (1u << 3)

/* gpio_spi pins */
#define SPI_CSB   (1u << 0)
#define SPI_SCLK  (1u << 1)
#define SPI_SDIO  (1u << 2)

#define SAMPLES_PER_PACKET  4096u                 /* tlast spacing (packet_len) */
#define BYTES_PER_PACKET    (SAMPLES_PER_PACKET * 8u)
#define DMA_IRQ_ID          61u                   /* IRQ_F2P[0] */

static XAxiDma dma;
static XScuGic gic;
static volatile int rx_done;
static u64 rx_buffer[SAMPLES_PER_PACKET] __attribute__((aligned(64)));

/* ------------------------------------------------------------------ SPI -- */
static u32 spi_out = SPI_CSB;
static u32 spi_tri = 0;                           /* 0 = output */

static void spi_pins(void)
{
    Xil_Out32(GPIO_SPI_BASE + GPIO_DATA, spi_out);
    Xil_Out32(GPIO_SPI_BASE + GPIO_TRI, spi_tri);
    usleep(1);                                    /* SCLK far below 25 MHz */
}

static void spi_send(u32 value, int bits)
{
    for (int i = bits - 1; i >= 0; i--) {
        spi_out = (spi_out & ~(SPI_SDIO | SPI_SCLK)) | (((value >> i) & 1u) ? SPI_SDIO : 0u);
        spi_pins();
        spi_out |= SPI_SCLK;                      /* ADC samples SDIO on the rising edge */
        spi_pins();
    }
    spi_out &= ~SPI_SCLK;
    spi_pins();
}

/* 16-bit instruction: R/W, W1, W0 (0 0 = one data byte), A12..A0; MSB first */
static void ad9653_write(u16 address, u8 data)
{
    spi_tri = 0;
    spi_out &= ~SPI_CSB;
    spi_pins();
    spi_send(address & 0x1FFFu, 16);
    spi_send(data, 8);
    spi_out |= SPI_CSB;
    spi_pins();
}

static u8 ad9653_read(u16 address)
{
    u8 data = 0;

    spi_tri = 0;
    spi_out &= ~SPI_CSB;
    spi_pins();
    spi_send(0x8000u | (address & 0x1FFFu), 16);
    spi_tri = SPI_SDIO;                           /* ADC drives SDIO now */
    for (int i = 0; i < 8; i++) {
        spi_out |= SPI_SCLK;
        spi_pins();
        data = (u8)((data << 1) | ((Xil_In32(GPIO_SPI_BASE + GPIO_DATA) >> 2) & 1u));
        spi_out &= ~SPI_SCLK;
        spi_pins();
    }
    spi_out |= SPI_CSB;
    spi_tri = 0;
    spi_pins();
    return data;
}

/* --------------------------------------------------------- ADC interface -- */
static u32 status(void)       { return Xil_In32(GPIO_STATUS_BASE + GPIO2_DATA); }
static u32 overflow_cnt(void) { return Xil_In32(GPIO_STATUS_BASE + GPIO_DATA); }

static void set_idelay_all(u32 tap)
{
    Xil_Out32(GPIO_CTRL_BASE + GPIO2_DATA, (tap & 0x1Fu) | (0x1FFu << 5));  /* tap + load, 9 lanes */
    Xil_Out32(GPIO_CTRL_BASE + GPIO2_DATA, tap & 0x1Fu);
}

static void dma_isr(void *context)
{
    XAxiDma *instance = (XAxiDma *)context;
    u32 pending = XAxiDma_IntrGetIrq(instance, XAXIDMA_DEVICE_TO_DMA);

    XAxiDma_IntrAckIrq(instance, pending, XAXIDMA_DEVICE_TO_DMA);
    if (pending & XAXIDMA_IRQ_IOC_MASK) {
        rx_done = 1;
    }
}

/* One packet into rx_buffer; returns 0 when it arrived */
static int capture_packet(void)
{
    rx_done = 0;
    Xil_DCacheInvalidateRange((UINTPTR)rx_buffer, BYTES_PER_PACKET);
    if (XAxiDma_SimpleTransfer(&dma, (UINTPTR)rx_buffer, BYTES_PER_PACKET,
                               XAXIDMA_DEVICE_TO_DMA) != XST_SUCCESS) {
        return -1;
    }
    Xil_Out32(GPIO_CTRL_BASE + GPIO_DATA, (SAMPLES_PER_PACKET << CTRL_LEN_SHIFT) | CTRL_ENABLE);
    for (int wait_ms = 0; !rx_done && wait_ms < 100; wait_ms++) {
        usleep(1000);
    }
    /* enable low: the interface finishes the packet in progress and stops */
    Xil_Out32(GPIO_CTRL_BASE + GPIO_DATA, SAMPLES_PER_PACKET << CTRL_LEN_SHIFT);
    Xil_DCacheInvalidateRange((UINTPTR)rx_buffer, BYTES_PER_PACKET);
    return rx_done ? 0 : -1;
}

/* Checkerboard test mode: every channel alternates 0xAAAA / 0x5555 */
static int pattern_ok(void)
{
    for (u32 i = 0; i < SAMPLES_PER_PACKET; i++) {
        u64 word = rx_buffer[i];
        if (word != 0xAAAAAAAAAAAAAAAAull && word != 0x5555555555555555ull) {
            return 0;
        }
        if (i && word == rx_buffer[i - 1]) {
            return 0;
        }
    }
    return 1;
}

/* IDELAY calibration: centre of the widest run of good taps */
static int calibrate_idelay(void)
{
    int best_start = -1, best_len = 0, run_start = -1;

    for (int tap = 0; tap <= 32; tap++) {
        int good = 0;
        if (tap < 32) {
            set_idelay_all((u32)tap);
            usleep(200);                           /* re-alignment needs < 1 us */
            good = (status() & STAT_ALIGNED) && capture_packet() == 0 && pattern_ok();
        }
        if (good && run_start < 0) {
            run_start = tap;
        }
        if (!good && run_start >= 0) {
            if (tap - run_start > best_len) {
                best_len = tap - run_start;
                best_start = run_start;
            }
            run_start = -1;
        }
    }
    if (best_len < 3) {
        return -1;                                 /* eye too small: check the PCB */
    }
    set_idelay_all((u32)(best_start + best_len / 2));
    usleep(200);
    return best_start + best_len / 2;
}

int main(void)
{
    XAxiDma_Config *dma_config = XAxiDma_LookupConfig(XPAR_AXIDMA_0_DEVICE_ID);
    XScuGic_Config *gic_config = XScuGic_LookupConfig(XPAR_SCUGIC_SINGLE_DEVICE_ID);

    XAxiDma_CfgInitialize(&dma, dma_config);
    XScuGic_CfgInitialize(&gic, gic_config, gic_config->CpuBaseAddress);
    XScuGic_SetPriorityTriggerType(&gic, DMA_IRQ_ID, 0xA0, 0x3);      /* rising edge */
    XScuGic_Connect(&gic, DMA_IRQ_ID, (Xil_InterruptHandler)dma_isr, &dma);
    XScuGic_Enable(&gic, DMA_IRQ_ID);
    Xil_ExceptionRegisterHandler(XIL_EXCEPTION_ID_INT,
                                 (Xil_ExceptionHandler)XScuGic_InterruptHandler, &gic);
    Xil_ExceptionEnable();
    XAxiDma_IntrEnable(&dma, XAXIDMA_IRQ_IOC_MASK | XAXIDMA_IRQ_ERROR_MASK, XAXIDMA_DEVICE_TO_DMA);

    /* AD9653: soft reset, check the chip ID, select the output format */
    spi_pins();
    ad9653_write(0x00, 0x3C);                      /* soft reset (self-clearing) */
    usleep(1000);
    if (ad9653_read(0x01) != 0xB5) {
        return -1;                                 /* chip ID of the AD9653 */
    }
    ad9653_write(0x21, 0x30);                      /* DDR, two-lane, bytewise, 1x frame, 16 bit
                                                      (0x20 = bitwise, needs BITWISE_MODE = 1) */
    ad9653_write(0x0D, 0x04);                      /* test mode: checkerboard */
    ad9653_write(0xFF, 0x01);                      /* transfer */

    /* Release the ADC interface and wait for IDELAYCTRL, DCO and alignment */
    Xil_Out32(GPIO_CTRL_BASE + GPIO_DATA, SAMPLES_PER_PACKET << CTRL_LEN_SHIFT);
    usleep(1000);
    if ((status() & (STAT_IDELAY_RDY | STAT_DCO_LOST)) != STAT_IDELAY_RDY) {
        return -2;                                 /* no reference clock or no DCO */
    }

    if (calibrate_idelay() < 0) {
        return -3;
    }

    ad9653_write(0x0D, 0x00);                      /* test mode off: real samples */
    ad9653_write(0xFF, 0x01);

    while (1) {
        if (capture_packet() == 0) {
            /* rx_buffer[i]: bits 15:0 channel A, 31:16 B, 47:32 C, 63:48 D (twos complement) */
        }
        if (overflow_cnt() != 0 || (status() >> 16) != 0) {
            /* samples were dropped or frame alignment was lost: see docs */
        }
    }
}
