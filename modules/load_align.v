// ============================================================================
// load_align.v
// MEM-stage load alignment and sign/zero extension for
// LB / LBU / LH / LHU / LW based on addr[1:0].
// ============================================================================
`timescale 1ns / 1ps

module load_align (
    input  wire [2:0]  funct3,
    input  wire [1:0]  addr_lo,
    input  wire [31:0] rdata,
    output reg  [31:0] load_data
);

    `include "rv32im_defs.vh"

    reg [7:0]  byte_sel;
    reg [15:0] half_sel;

    always @(*) begin
        case (addr_lo)
            2'd0:    byte_sel = rdata[7:0];
            2'd1:    byte_sel = rdata[15:8];
            2'd2:    byte_sel = rdata[23:16];
            default: byte_sel = rdata[31:24];
        endcase

        half_sel = addr_lo[1] ? rdata[31:16] : rdata[15:0];

        case (funct3)
            LB:      load_data = {{24{byte_sel[7]}}, byte_sel};
            LBU:     load_data = {24'd0, byte_sel};
            LH:      load_data = {{16{half_sel[15]}}, half_sel};
            LHU:     load_data = {16'd0, half_sel};
            default: load_data = rdata; // LW
        endcase
    end

endmodule
