/* ===========================================================================
 * nn_demo.c - 8x8 Handwritten Digit Recognition on rv32im_soc_top.
 *
 * Demonstrates:
 *   1. Hardware MAC Accelerator (mac_accel.v, DMA from Data BRAM Port B)
 *   2. Dual-mode inference: Pure CPU software loop vs. Hardware MAC
 *   3. Performance counters (PERF_CYCLES, PERF_INSTRET, speedup ratio)
 *   4. Peripherals: 7-segment display (predicted digit), LEDs (confidence meter)
 *   5. Web Serial UI / UART bidirectional packet communication
 * ======================================================================== */
#include "rvsys.h"
#include "mlp_weights.h"

/* 7-Segment digit patterns (segments g f e d c b a, bit 7 = dp) */
static const uint8_t seg7_hex_table[16] = {
    0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07,  /* 0 - 7 */
    0x7F, 0x6F, 0x77, 0x7C, 0x39, 0x5E, 0x79, 0x71   /* 8 - F */
};

/* Display: the predicted digit on the rightmost 7-segment digit, the rest blank */
static void seg7_show_digit(int digit, uint32_t conf_pct)
{
    SEG7_HI = 0;
    SEG7_LO = (digit >= 0 && digit <= 9) ? seg7_hex_table[digit] : 0x40;

    /* LEDs: [9:0] one-hot digit indicator, [15:12] confidence meter */
    uint32_t led_val = (1u << digit);
    uint32_t conf_bars = (conf_pct >= 80) ? 0xF000u :
                         (conf_pct >= 60) ? 0x7000u :
                         (conf_pct >= 40) ? 0x3000u :
                         (conf_pct >= 20) ? 0x1000u : 0x0000u;
    GPIO_LED = (led_val & 0x03FFu) | conf_bars;
}

/* ---------------------------------------------------------------------------
 * Software CPU Inference Loop (Q8 Fixed-Point)
 * ------------------------------------------------------------------------ */
static int infer_software(const int32_t *x, int32_t *logits, uint32_t *out_cyc, uint32_t *out_inst)
{
    int32_t a1[MLP_HIDDEN_SIZE];

    uint32_t c0 = PERF_CYCLES;
    uint32_t i0 = PERF_INSTRET;

    /* Layer 1: 16 neurons x 64 inputs */
    for (int j = 0; j < MLP_HIDDEN_SIZE; j++) {
        int32_t sum = 0;
        const int32_t *w_row = &mlp_w1[j][0];
        for (int i = 0; i < MLP_INPUT_SIZE; i++) {
            sum += x[i] * w_row[i];
        }
        sum += mlp_b1[j];
        a1[j] = (sum > 0) ? (sum >> 8) : 0; /* ReLU -> Q8 */
    }

    /* Layer 2: 10 outputs x 16 inputs */
    for (int k = 0; k < MLP_OUTPUT_SIZE; k++) {
        int32_t sum = 0;
        const int32_t *w_row = &mlp_w2[k][0];
        for (int j = 0; j < MLP_HIDDEN_SIZE; j++) {
            sum += a1[j] * w_row[j];
        }
        sum += mlp_b2[k];
        logits[k] = sum;
    }

    uint32_t c1 = PERF_CYCLES;
    uint32_t i1 = PERF_INSTRET;

    *out_cyc = c1 - c0;
    *out_inst = i1 - i0;

    int best_digit = 0;
    int32_t best_val = logits[0];
    for (int k = 1; k < MLP_OUTPUT_SIZE; k++) {
        if (logits[k] > best_val) {
            best_val = logits[k];
            best_digit = k;
        }
    }
    return best_digit;
}

/* ---------------------------------------------------------------------------
 * Hardware MAC Accelerator Inference Loop
 * Uses mac_dot() DMA streaming from Data BRAM Port B (2 cycles/element)
 * ------------------------------------------------------------------------ */
static int infer_hardware_mac(const int32_t *x, int32_t *logits, uint32_t *out_cyc, uint32_t *out_mac_cyc)
{
    int32_t a1[MLP_HIDDEN_SIZE];
    uint32_t mac_cyc_total = 0;

    uint32_t c0 = PERF_CYCLES;

    /* Layer 1: 16 neurons x 64 inputs */
    for (int j = 0; j < MLP_HIDDEN_SIZE; j++) {
        uint32_t m0 = rdcycle();
        int32_t dot = mac_dot(&mlp_w1[j][0], x, MLP_INPUT_SIZE);
        mac_cyc_total += (rdcycle() - m0);

        int32_t sum = dot + mlp_b1[j];
        a1[j] = (sum > 0) ? (sum >> 8) : 0; /* ReLU -> Q8 */
    }

    /* Layer 2: 10 outputs x 16 inputs */
    for (int k = 0; k < MLP_OUTPUT_SIZE; k++) {
        uint32_t m0 = rdcycle();
        int32_t dot = mac_dot(&mlp_w2[k][0], a1, MLP_HIDDEN_SIZE);
        mac_cyc_total += (rdcycle() - m0);

        logits[k] = dot + mlp_b2[k];
    }

    uint32_t c1 = PERF_CYCLES;

    *out_cyc = c1 - c0;
    *out_mac_cyc = mac_cyc_total;

    int best_digit = 0;
    int32_t best_val = logits[0];
    for (int k = 1; k < MLP_OUTPUT_SIZE; k++) {
        if (logits[k] > best_val) {
            best_val = logits[k];
            best_digit = k;
        }
    }
    return best_digit;
}

/* 2^(-i/16) in Q16 */
static const uint32_t exp2_neg[16] = {
    65536, 62757, 60097, 57549, 55109, 52773, 50535, 48393,
    46341, 44376, 42495, 40693, 38968, 37316, 35734, 34219
};

/* Softmax probability of the winning digit, in percent (10..99):
 *     p = 1 / sum_k exp(logit[k] - logit[best])
 * Logits are Q16. exp(-d) is evaluated as 2^(-d * log2 e): the integer part of
 * the exponent is a shift, the fraction a table lookup. A digit more than 16
 * logits behind contributes nothing. */
static uint32_t calc_confidence(const int32_t *logits, int best_digit)
{
    uint32_t sum = 0;                                   /* Q16, >= 1.0 */
    for (int k = 0; k < MLP_OUTPUT_SIZE; k++) {
        uint32_t d = (uint32_t)(logits[best_digit] - logits[k]);
        if (d >= (16u << 16))
            continue;
        uint32_t x = ((d >> 6) * 23637u) >> 8;          /* d * log2(e), Q16 */
        sum += exp2_neg[(x >> 12) & 15] >> (x >> 16);
    }
    uint32_t conf = (6553600u + sum / 2) / sum;         /* 100 * 1.0 / sum */
    return conf > 99 ? 99 : conf;
}

/* ---------------------------------------------------------------------------
 * Main Application & Self-Test
 * ------------------------------------------------------------------------ */
int main(void)
{
    printf("\n======================================================\n");
    printf("  RV32IM SoC - Edge ML 8x8 Digit Classifier Demo\n");
    printf("  Hardware MAC Accelerator vs. CPU Software Loop\n");
    printf("======================================================\n");

    /* 1. Self-Test across all 10 canonical test digits */
    int32_t logits[MLP_OUTPUT_SIZE];
    uint32_t total_sw_cyc = 0, total_hw_cyc = 0;
    int passed = 0;

    for (int d = 0; d < 10; d++) {
        uint32_t sw_cyc, sw_inst, hw_cyc, mac_cyc;
        int sw_pred = infer_software(mlp_test_digits[d], logits, &sw_cyc, &sw_inst);
        int hw_pred = infer_hardware_mac(mlp_test_digits[d], logits, &hw_cyc, &mac_cyc);

        CHECK_EQ(hw_pred, sw_pred);
        if (hw_pred == d) passed++;

        total_sw_cyc += sw_cyc;
        total_hw_cyc += hw_cyc;

        uint32_t conf = calc_confidence(logits, hw_pred);
        seg7_show_digit(hw_pred, conf);

        printf("Digit [%d]: SW=%d (%u cyc) | HW_MAC=%d (%u cyc, MAC active: %u cyc) -> %s\n",
               d, sw_pred, sw_cyc, hw_pred, hw_cyc, mac_cyc, (hw_pred == d) ? "MATCH" : "FAIL");
    }

    uint32_t speedup_x100 = (total_sw_cyc * 100) / total_hw_cyc;
    printf("\nSelf-Test Complete: %d/10 correct\n", passed);
    printf("Average Latency: SW = %u cycles | HW MAC = %u cycles\n",
           total_sw_cyc / 10, total_hw_cyc / 10);
    printf("Hardware Accelerator Speedup: %u.%02ux\n", speedup_x100 / 100, speedup_x100 % 100);
    printf("======================================================\n\n");

    /* Blank until the first real prediction */
    SEG7_HI = 0;
    SEG7_LO = 0;
    GPIO_LED = 0;

    /* 2. Interactive Packet Listener for the Web Serial UI */
    printf("Awaiting Web Serial packets (0x55 [mode] [64 pixels])...\n");

    int32_t input_buf[MLP_INPUT_SIZE];
    while (1) {
        /* Check for UART start of frame (0x55) */
        if (!(UART_STATUS & UART_RX_VALID))
            continue;

        uint8_t header = (uint8_t)UART_RX_DATA;
        if (header != 0x55)
            continue;

        /* Byte 1: Mode (0 = SW, 1 = HW MAC) */
        while (!(UART_STATUS & UART_RX_VALID)) ;
        uint8_t mode = (uint8_t)UART_RX_DATA;

        /* Bytes 2..65: 64 pixels (0..255) */
        for (int i = 0; i < MLP_INPUT_SIZE; i++) {
            while (!(UART_STATUS & UART_RX_VALID)) ;
            uint8_t px = (uint8_t)UART_RX_DATA;
            /* Normalize 0..255 to Q8 (0..256): px is already ~Q8 */
            input_buf[i] = (int32_t)px;
        }

        uint32_t cyc = 0, inst = 0, mac_cyc = 0;
        int pred;
        if (mode == 1) {
            pred = infer_hardware_mac(input_buf, logits, &cyc, &mac_cyc);
            inst = cyc; /* approx */
        } else {
            pred = infer_software(input_buf, logits, &cyc, &inst);
            mac_cyc = 0;
        }

        uint32_t conf = calc_confidence(logits, pred);
        seg7_show_digit(pred, conf);

        /* Send 20-byte response packet to UI:
         * [0]: 0xAA
         * [1]: pred digit (0..9)
         * [2]: conf (0..100)
         * [3..6]: cyc (uint32)
         * [7..10]: inst (uint32)
         * [11..14]: mac_cyc (uint32)
         * [15..18]: reserved (0)
         * [19]: checksum */
        uint8_t resp[20];
        resp[0] = 0xAA;
        resp[1] = (uint8_t)pred;
        resp[2] = (uint8_t)conf;

        resp[3] = (uint8_t)(cyc & 0xFF);
        resp[4] = (uint8_t)((cyc >> 8) & 0xFF);
        resp[5] = (uint8_t)((cyc >> 16) & 0xFF);
        resp[6] = (uint8_t)((cyc >> 24) & 0xFF);

        resp[7] = (uint8_t)(inst & 0xFF);
        resp[8] = (uint8_t)((inst >> 8) & 0xFF);
        resp[9] = (uint8_t)((inst >> 16) & 0xFF);
        resp[10] = (uint8_t)((inst >> 24) & 0xFF);

        resp[11] = (uint8_t)(mac_cyc & 0xFF);
        resp[12] = (uint8_t)((mac_cyc >> 8) & 0xFF);
        resp[13] = (uint8_t)((mac_cyc >> 16) & 0xFF);
        resp[14] = (uint8_t)((mac_cyc >> 24) & 0xFF);

        resp[15] = 0; resp[16] = 0; resp[17] = 0; resp[18] = 0;

        uint8_t csum = 0;
        for (int i = 0; i < 19; i++) csum ^= resp[i];
        resp[19] = csum;

        for (int i = 0; i < 20; i++) {
            while (UART_STATUS & UART_TX_BUSY) ;
            UART_TX_DATA = resp[i];
        }
    }

    return 0;
}

