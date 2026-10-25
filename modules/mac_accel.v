// ============================================================================
// mac_accel.v
// Memory-mapped DMA-style dual-mode dot-product accelerator:
//     ACC <- ACC + A[i] * B[i],  i = 0 .. MAC_LEN-1
//
//   Integer mode (MAC_CTRL[2] = 0):
//     Each element is a 32-bit word in Data BRAM whose low half [15:0] holds
//     a 16-bit signed fixed-point value. Products are 16x16 -> 32-bit signed
//     and are accumulated modulo 2^32 (one DSP48E1: M-reg + P-accumulator).
//   FP32 mode (MAC_CTRL[2] = 1):
//     Each element is a full 32-bit IEEE-754 single-precision word.
//     prod = fmul_comb(A[i], B[i]); ACC = fadd_comb(ACC, prod), round to
//     nearest-even after every multiply and every add, accumulated strictly
//     in index order (bit-identical to the equivalent FMUL.S / FADD.S loop).
//
// Streaming mode: SINGLE read port (Data BRAM port B), 2 cycles per element.
//   The fetch engine alternates A[i], B[i], A[i+1], B[i+1], ... one word per
//   cycle; the 1-cycle BRAM latency, the product register and the
//   accumulator form a 3-deep pipeline, so N elements take 2N + 3 cycles
//   from the MAC_CTRL write to mac_done (both modes). Because a new product
//   arrives only every 2nd cycle, the FP32 accumulate never has a
//   read-after-write hazard on ACC.
//
// Registers:
//   MAC_CTRL   (W)   bit 0: start (ignored while busy)
//                    bit 1: clear accumulator / result / done (aborts a run)
//                    bit 2: fp_mode - 0: 16-bit integer, 1: IEEE-754 FP32
//                    bit 3: accumulate - with bit 0, keep ACC instead of
//                           clearing it, accumulating across runs
//   MAC_A_BASE (R/W) byte address of vector A (0x1000_xxxx)
//   MAC_B_BASE (R/W) byte address of vector B (0x1000_xxxx)
//   MAC_LEN    (R/W) number of elements N
//   MAC_RESULT (R)   result latched on completion (integer or FP32 bits)
//   MAC_STATUS (R)   bit 0 busy, bit 1 done (sticky until next start / clear),
//                    bit 2 fp_mode of the current / last run
// ============================================================================
`timescale 1ns / 1ps

module mac_accel #(
    parameter AW = 12                    // Data BRAM word-address width
) (
    input  wire          clk,
    input  wire          reset,
    // Bus side
    input  wire          ctrl_we,
    input  wire          a_base_we,
    input  wire          b_base_we,
    input  wire          len_we,
    input  wire [31:0]   wdata,
    output wire [31:0]   a_base_rdata,
    output wire [31:0]   b_base_rdata,
    output wire [31:0]   len_rdata,
    output wire [31:0]   result_rdata,
    output wire [31:0]   status_rdata,
    output wire          mac_busy,
    // Data BRAM port B
    output wire [AW-1:0] bram_addr,
    input  wire [31:0]   bram_rdata
);

    reg [31:0]        a_base, b_base, len;
    reg               busy, done, fp_mode;
    reg [31:0]        acc;
    reg [31:0]        result;

    // Fetch engine
    reg [AW-1:0]      ptr_a, ptr_b;      // word addresses of the next element
    reg [31:0]        issued;            // elements whose A and B have been issued
    reg               phase_b;           // 0: issue A[i], 1: issue B[i]

    // Datapath pipeline
    reg               rd_vld, rd_is_b;   // a read was issued last cycle
    reg [31:0]        a_q;
    reg [31:0]        prod_q;
    reg               prod_vld;

    wire issuing   = busy && (issued != len);
    wire drained   = !rd_vld && !prod_vld;
    wire start_cmd = ctrl_we && wdata[0] && !wdata[1] && !busy;
    wire clear_cmd = ctrl_we && wdata[1];

    assign bram_addr = phase_b ? ptr_b : ptr_a;

    // ---- Multipliers / adder ----------------------------------------------------
    wire signed [15:0] a_i16 = a_q[15:0];
    wire signed [15:0] b_i16 = bram_rdata[15:0];
    wire signed [31:0] int_prod = a_i16 * b_i16;
    wire        [31:0] fp_prod, fp_sum;

    fmul_comb u_fmul (
        .a      (a_q),
        .b      (bram_rdata),
        .result (fp_prod)
    );

    fadd_comb u_fadd (
        .a      (acc),
        .b      (prod_q),
        .sub    (1'b0),
        .result (fp_sum)
    );

    always @(posedge clk) begin
        if (reset) begin
            a_base <= 32'd0;
            b_base <= 32'd0;
            len    <= 32'd0;
        end else begin
            if (a_base_we) a_base <= wdata;
            if (b_base_we) b_base <= wdata;
            if (len_we)    len    <= wdata;
        end
    end

    always @(posedge clk) begin
        if (reset || clear_cmd) begin
            busy     <= 1'b0;
            done     <= 1'b0;
            fp_mode  <= 1'b0;
            acc      <= 32'd0;
            result   <= 32'd0;
            ptr_a    <= {AW{1'b0}};
            ptr_b    <= {AW{1'b0}};
            issued   <= 32'd0;
            phase_b  <= 1'b0;
            rd_vld   <= 1'b0;
            rd_is_b  <= 1'b0;
            a_q      <= 32'd0;
            prod_q   <= 32'd0;
            prod_vld <= 1'b0;
        end else begin
            // ---- stage 1: issue BRAM reads ---------------------------------
            rd_vld  <= issuing;
            rd_is_b <= phase_b;
            if (start_cmd) begin
                busy    <= 1'b1;
                done    <= 1'b0;
                fp_mode <= wdata[2];
                ptr_a   <= a_base[AW+1:2];
                ptr_b   <= b_base[AW+1:2];
                issued  <= 32'd0;
                phase_b <= 1'b0;
                if (!wdata[3])
                    acc <= 32'd0;                // +0 in both modes
            end else if (issuing) begin
                phase_b <= ~phase_b;
                if (phase_b) begin
                    ptr_a  <= ptr_a + 1'b1;
                    ptr_b  <= ptr_b + 1'b1;
                    issued <= issued + 32'd1;
                end
            end

            // ---- stage 2: capture A, multiply with B -------------------------
            if (rd_vld && !rd_is_b)
                a_q <= bram_rdata;
            prod_vld <= rd_vld && rd_is_b;
            if (rd_vld && rd_is_b)
                prod_q <= fp_mode ? fp_prod : int_prod;

            // ---- stage 3: accumulate ----------------------------------------
            if (prod_vld)
                acc <= fp_mode ? fp_sum : (acc + prod_q);

            // ---- completion ---------------------------------------------------
            if (busy && !start_cmd && !issuing && drained) begin
                busy   <= 1'b0;
                done   <= 1'b1;
                result <= acc;
            end
        end
    end

    assign a_base_rdata = a_base;
    assign b_base_rdata = b_base;
    assign len_rdata    = len;
    assign result_rdata = result;
    assign status_rdata = {29'd0, fp_mode, done, busy};
    assign mac_busy     = busy;

endmodule
