// ============================================================================
// regfile.v
// 32 x 32-bit integer register file, x0 hardwired to zero.
//   - Two asynchronous read ports (ID stage), one synchronous write port (WB).
//   - Internal write-before-read bypass: when WB writes rd in the same cycle
//     that ID reads rs1/rs2 (rd == rs, rd != 0) the new value is returned
//     combinationally, eliminating the WB->ID structural hazard.
// The storage array has no reset so Vivado can map it to distributed (LUT)
// RAM on Artix-7; it is zero-initialised via the FPGA configuration bitstream
// (initial block), which Vivado honours for synthesis.
// ============================================================================
`timescale 1ns / 1ps

module regfile (
    input  wire        clk,
    // Read ports (ID)
    input  wire [4:0]  rs1_addr,
    input  wire [4:0]  rs2_addr,
    output wire [31:0] rs1_data,
    output wire [31:0] rs2_data,
    // Write port (WB)
    input  wire        we,
    input  wire [4:0]  rd_addr,
    input  wire [31:0] rd_data
);

    reg [31:0] regs [0:31];

    wire wr_valid = we && (rd_addr != 5'd0);

    integer i;
    initial begin
        for (i = 0; i < 32; i = i + 1)
            regs[i] = 32'd0;
    end

    always @(posedge clk) begin
        if (wr_valid)
            regs[rd_addr] <= rd_data;
    end

    assign rs1_data = (rs1_addr == 5'd0)                    ? 32'd0   :
                      (wr_valid && (rd_addr == rs1_addr))   ? rd_data :
                                                              regs[rs1_addr];

    assign rs2_data = (rs2_addr == 5'd0)                    ? 32'd0   :
                      (wr_valid && (rd_addr == rs2_addr))   ? rd_data :
                                                              regs[rs2_addr];

endmodule
