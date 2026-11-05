// "pass" is 1 at the end if every check was correct ("fail" stays 0).
//
// Cases: cold branch, learn taken, 2-bit counter hysteresis, BTB tag alias,
//        different addresses are independent, return stack (single, nested,
//        empty, non-call JAL, stalled fetch), ENABLE=0, reset.
`timescale 1ns / 1ps

module tb_bpred_simple;

    reg clk = 0, reset = 1;
    always #5 clk = ~clk;                       // 10 ns clock

    localparam NOP  = 32'h0000_0013;
    localparam CALL = 32'h1000_00EF;            // jal  x1, ...   (push)
    localparam JMP  = 32'h0000_006F;            // jal  x0, ...   (not a call)
    localparam RET  = 32'h0000_8067;            // jalr x0, 0(x1) (pop)

    // inputs of the predictor
    reg [31:0] if_pc = 0, if_inst = NOP;
    reg        if_advance = 0;
    reg        ex_update = 0, ex_taken = 0;
    reg [31:0] ex_pc = 0, ex_target = 0;

    // outputs
    wire        pred_taken, off_taken;
    wire [31:0] pred_target, off_target;

    branch_predictor #(.ENABLE(1)) dut (
        .clk(clk), .reset(reset),
        .if_pc(if_pc), .if_inst(if_inst), .if_advance(if_advance),
        .pred_taken(pred_taken), .pred_target(pred_target),
        .ex_update(ex_update), .ex_taken(ex_taken),
        .ex_pc(ex_pc), .ex_target(ex_target));

    // same inputs, prediction switched off: must never predict taken
    branch_predictor #(.ENABLE(0)) dut_off (
        .clk(clk), .reset(reset),
        .if_pc(if_pc), .if_inst(if_inst), .if_advance(if_advance),
        .pred_taken(off_taken), .pred_target(off_target),
        .ex_update(ex_update), .ex_taken(ex_taken),
        .ex_pc(ex_pc), .ex_target(ex_target));

    reg fail = 0, pass = 0;

    always @(negedge clk) if (off_taken !== 1'b0) fail = 1;

    // tell the predictor one branch resolved in EX (takes one clock)
    task train(input [31:0] pc, input taken, input [31:0] target);
        begin
            ex_update = 1; ex_pc = pc; ex_taken = taken; ex_target = target;
            @(negedge clk);
            ex_update = 0;
        end
    endtask

    // look at an address and check the prediction
    task look(input [31:0] pc, input [31:0] inst, input exp_taken, input [31:0] exp_target);
        begin
            if_pc = pc; if_inst = inst;
            #1;
            if (pred_taken !== exp_taken) fail = 1;
            if (exp_taken && pred_target !== exp_target) fail = 1;
        end
    endtask

    // fetch one instruction into IF for one clock (this is what pushes/pops the return stack)
    task fetch(input [31:0] pc, input [31:0] inst, input advance);
        begin
            if_pc = pc; if_inst = inst; if_advance = advance;
            @(negedge clk);
            if_advance = 0;
        end
    endtask

    initial begin
        $dumpfile("bpred_simple.vcd");
        $dumpvars(0, tb_bpred_simple);

        repeat (2) @(negedge clk);
        reset = 0;

        // 1. a branch never seen before: predicted not taken
        look(32'h100, NOP, 0, 0);

        // 2. it resolves taken once: now predicted taken, with its target
        train(32'h100, 1, 32'h80);
        look(32'h100, NOP, 1, 32'h80);

        // 3. 2-bit counter: strongly taken needs two not-taken to flip
        train(32'h100, 1, 32'h80);                  // counter -> strongly taken
        train(32'h100, 0, 32'h80);                  // one not-taken
        look(32'h100, NOP, 1, 32'h80);              // still taken
        train(32'h100, 0, 32'h80);                  // second not-taken
        look(32'h100, NOP, 0, 0);                   // now not taken

        // 4. same index, different upper address bits: BTB tag mismatch
        train(32'h100, 1, 32'h80);
        look(32'h100,   NOP, 1, 32'h80);            // real owner hits
        look(32'h10100, NOP, 0, 0);                 // alias must not hit

        // 5. other addresses are independent
        train(32'h104, 1, 32'h40);
        look(32'h104, NOP, 1, 32'h40);
        look(32'h100, NOP, 1, 32'h80);              // old entry untouched
        look(32'h108, NOP, 0, 0);                   // untrained neighbour

        // 6. return with an empty return stack: not predicted
        look(32'h540, RET, 0, 0);

        // 7. call pushes pc+4, return predicts it (and pops it)
        fetch(32'h200, CALL, 1);
        look(32'h300, RET, 1, 32'h204);
        fetch(32'h300, RET, 1);                     // pop
        look(32'h540, RET, 0, 0);                   // stack empty again

        // 8. a jump that is not a call, and a stalled call, must not push
        fetch(32'h210, JMP,  1);
        fetch(32'h220, CALL, 0);                    // IF frozen: advance = 0
        look(32'h540, RET, 0, 0);

        // 9. nested calls come back in reverse order (last in, first out)
        fetch(32'h600, CALL, 1);                    // push 0x604
        fetch(32'h700, CALL, 1);                    // push 0x704
        look(32'h540, RET, 1, 32'h704);
        fetch(32'h540, RET, 1);                     // pop
        look(32'h540, RET, 1, 32'h604);
        fetch(32'h540, RET, 1);                     // pop
        look(32'h540, RET, 0, 0);                   // empty

        // 10. reset forgets everything learned
        reset = 1;
        repeat (2) @(negedge clk);
        reset = 0;
        look(32'h100, NOP, 0, 0);
        look(32'h104, NOP, 0, 0);

        pass = !fail;
        #20 $finish;
    end

endmodule
