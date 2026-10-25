// ============================================================================
// gpio_ctrl.v
// GPIO_LED (R/W) drives led[15:0]; GPIO_SW (R) returns sw[15:0] through a
// 2-FF synchronizer.
// ============================================================================
`timescale 1ns / 1ps

module gpio_ctrl (
    input  wire        clk,
    input  wire        reset,
    input  wire        led_we,
    input  wire [31:0] wdata,
    output wire [31:0] led_rdata,
    output wire [31:0] sw_rdata,
    input  wire [15:0] sw,
    output wire [15:0] led
);

    reg [15:0] led_reg;
    (* ASYNC_REG = "TRUE" *) reg [15:0] sw_meta, sw_sync;

    always @(posedge clk) begin
        if (reset)
            led_reg <= 16'd0;
        else if (led_we)
            led_reg <= wdata[15:0];
    end

    always @(posedge clk) begin
        sw_meta <= sw;
        sw_sync <= sw_meta;
    end

    assign led       = led_reg;
    assign led_rdata = {16'd0, led_reg};
    assign sw_rdata  = {16'd0, sw_sync};

endmodule
