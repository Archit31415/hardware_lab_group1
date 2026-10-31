// ============================================================================
// seg7_ctrl.v
// MMIO driver for the Nexys A7 8-digit common-anode 7-segment display.
// Software writes raw segment patterns (the font lives in firmware, so digits,
// letters, '-' and the decimal point are all just bit patterns):
//
//   SEG7_LO (R/W) : digits 3..0, byte i = digit i (digit 0 = rightmost)
//   SEG7_HI (R/W) : digits 7..4, byte i = digit 4 + i
//   byte layout   : bit 7 dp, bits 6..0 = segments g f e d c b a (1 = lit)
//
// The digits are time-multiplexed: each anode is enabled for 2^REFRESH_BITS
// cycles (17 -> 1.31 ms @ 100 MHz, 95 Hz full refresh). Cathodes and anodes
// are active low on the board and are driven from registers (glitch free).
// ============================================================================
`timescale 1ns / 1ps

module seg7_ctrl #(
    parameter REFRESH_BITS = 17
) (
    input  wire        clk,
    input  wire        reset,
    // Bus side
    input  wire        lo_we,
    input  wire        hi_we,
    input  wire [31:0] wdata,
    output wire [31:0] lo_rdata,
    output wire [31:0] hi_rdata,
    // Pins (active low)
    output reg  [6:0]  seg,            // seg[0] = CA ... seg[6] = CG
    output reg         dp,
    output reg  [7:0]  an
);

    reg [31:0] lo_reg, hi_reg;
    reg [REFRESH_BITS+2:0] scan_cnt;

    always @(posedge clk) begin
        if (reset) begin
            lo_reg <= 32'd0;
            hi_reg <= 32'd0;
        end else begin
            if (lo_we) lo_reg <= wdata;
            if (hi_we) hi_reg <= wdata;
        end
    end

    wire [2:0]  digit = scan_cnt[REFRESH_BITS+2:REFRESH_BITS];
    wire [63:0] all   = {hi_reg, lo_reg};
    wire [7:0]  pat   = all[digit*8 +: 8];

    always @(posedge clk) begin
        if (reset) begin
            scan_cnt <= {(REFRESH_BITS+3){1'b0}};
            seg      <= 7'h7F;
            dp       <= 1'b1;
            an       <= 8'hFF;
        end else begin
            scan_cnt <= scan_cnt + 1'b1;
            seg      <= ~pat[6:0];
            dp       <= ~pat[7];
            an       <= ~(8'd1 << digit);
        end
    end

    assign lo_rdata = lo_reg;
    assign hi_rdata = hi_reg;

endmodule
