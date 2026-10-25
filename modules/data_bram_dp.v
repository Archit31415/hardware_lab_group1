// ============================================================================
// data_bram_dp.v
// 16 KiB data memory (4096 x 32), inferred as true dual-port block RAM.
//   Port A : CPU MEM stage, read/write with 4-bit byte-write enables,
//            1-cycle synchronous read (data is consumed in WB).
//   Port B : read-only port owned by the MAC accelerator.
// ============================================================================
`timescale 1ns / 1ps

module data_bram_dp #(
    parameter DEPTH     = 4096,
    parameter AW        = 12,
    parameter INIT_FILE = ""
) (
    input  wire          clk,
    // Port A (CPU)
    input  wire [AW-1:0] addr_a,
    input  wire [3:0]    we_a,
    input  wire [31:0]   wdata_a,
    output reg  [31:0]   rdata_a,
    // Port B (MAC accelerator)
    input  wire [AW-1:0] addr_b,
    output reg  [31:0]   rdata_b
);

    (* ram_style = "block" *) reg [31:0] mem [0:DEPTH-1];

    integer i;
    initial begin
        for (i = 0; i < DEPTH; i = i + 1)
            mem[i] = 32'd0;
        if (INIT_FILE != "")
            $readmemh(INIT_FILE, mem);
    end

    integer b;
    always @(posedge clk) begin
        for (b = 0; b < 4; b = b + 1)
            if (we_a[b])
                mem[addr_a][8*b +: 8] <= wdata_a[8*b +: 8];
        rdata_a <= mem[addr_a];
    end

    always @(posedge clk)
        rdata_b <= mem[addr_b];

endmodule
