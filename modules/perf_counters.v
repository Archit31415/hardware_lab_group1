// ============================================================================
// perf_counters.v
// 32-bit hardware performance counters (wrap on overflow).
//   PERF_CYCLES    : every clock cycle                        (mcycle)
//   PERF_INSTRET   : valid instruction commits in WB           (minstret)
//   PERF_BRANCHES  : conditional branches resolved in EX
//   PERF_MISPREDS  : branch / jump mispredictions (EX flush)
//   PERF_STALL_DIV : cycles stalled on div_busy
//   PERF_STALL_LU  : cycles stalled on a load-use hazard
//   PERF_FP_OPS    : OP-FP (FADD.S/FSUB.S/FMUL.S/FDIV.S) commits in WB
// A write of 1 to PERF_CLEAR zeroes all counters (the clear wins over any
// event in the same cycle).
// ============================================================================
`timescale 1ns / 1ps

module perf_counters (
    input  wire        clk,
    input  wire        reset,
    input  wire        clear_we,
    input  wire [31:0] wdata,
    input  wire        ev_instret,
    input  wire        ev_branch,
    input  wire        ev_mispred,
    input  wire        ev_stall_div,
    input  wire        ev_stall_lu,
    input  wire        ev_fp_op,
    output reg  [31:0] cycles,
    output reg  [31:0] instret,
    output reg  [31:0] branches,
    output reg  [31:0] mispreds,
    output reg  [31:0] stall_div,
    output reg  [31:0] stall_lu,
    output reg  [31:0] fp_ops
);

    wire clear = reset || (clear_we && wdata[0]);

    always @(posedge clk) begin
        if (clear) begin
            cycles    <= 32'd0;
            instret   <= 32'd0;
            branches  <= 32'd0;
            mispreds  <= 32'd0;
            stall_div <= 32'd0;
            stall_lu  <= 32'd0;
            fp_ops    <= 32'd0;
        end else begin
            cycles <= cycles + 32'd1;
            if (ev_instret)   instret   <= instret   + 32'd1;
            if (ev_branch)    branches  <= branches  + 32'd1;
            if (ev_mispred)   mispreds  <= mispreds  + 32'd1;
            if (ev_stall_div) stall_div <= stall_div + 32'd1;
            if (ev_stall_lu)  stall_lu  <= stall_lu  + 32'd1;
            if (ev_fp_op)     fp_ops    <= fp_ops    + 32'd1;
        end
    end

endmodule
