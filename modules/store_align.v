// ============================================================================
// store_align.v
// MEM-stage store alignment: byte-write strobes and lane-replicated write data
// for SB / SH / SW based on addr[1:0].
// ============================================================================
`timescale 1ns / 1ps

module store_align (
    input  wire        mem_write,
    input  wire [2:0]  funct3,
    input  wire [1:0]  addr_lo,
    input  wire [31:0] rs2_data,
    output reg  [3:0]  wstrb,
    output reg  [31:0] wdata
);

    `include "rv32im_defs.vh"

    always @(*) begin
        case (funct3)
            SB: begin
                wdata = {4{rs2_data[7:0]}};
                wstrb = 4'b0001 << addr_lo;
            end
            SH: begin
                wdata = {2{rs2_data[15:0]}};
                wstrb = addr_lo[1] ? 4'b1100 : 4'b0011;
            end
            default: begin // SW
                wdata = rs2_data;
                wstrb = 4'b1111;
            end
        endcase
        if (!mem_write)
            wstrb = 4'b0000;
    end

endmodule
