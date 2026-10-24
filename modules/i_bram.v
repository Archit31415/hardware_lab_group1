// ============================================================================
// i_bram.v
// 16 KiB instruction memory (4096 x 32), inferred as dual-port block RAM.
//   Port A : IF-stage instruction fetch, 1-cycle synchronous read.
//   Port B : MEM-stage data reads (constants / .rodata / .data load image),
//            1-cycle synchronous read. The memory is read-only from the CPU.
// INIT_FILE (optional) is a $readmemh image, one 32-bit word per line.
// ============================================================================
`timescale 1ns / 1ps

module i_bram #(
    parameter DEPTH     = 4096,
    parameter AW        = 12,
    parameter INIT_FILE = ""
) (
    input  wire          clk,
    input  wire [AW-1:0] addr_a,
    output reg  [31:0]   rdata_a,
    input  wire [AW-1:0] addr_b,
    output reg  [31:0]   rdata_b
);

    (* ram_style = "block" *) reg [31:0] mem [0:DEPTH-1];

    integer i;
    initial begin
        for (i = 0; i < DEPTH; i = i + 1)
            mem[i] = 32'h0000_0013;               // NOP
        if (INIT_FILE != "")
            $readmemh(INIT_FILE, mem);
    end

    always @(posedge clk)
        rdata_a <= mem[addr_a];

    always @(posedge clk)
        rdata_b <= mem[addr_b];

endmodule
