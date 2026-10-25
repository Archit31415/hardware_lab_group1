// ============================================================================
// uart_ctrl.v
// MMIO UART controller: 8N1 transmitter + receiver with a parameterized
// baud divider (CLKS_PER_BIT = 868 for 100 MHz / 115200 baud; override to a
// small value such as 4 for fast simulation).
//
//   UART_TX_DATA (W) : write [7:0] starts a transmission (ignored while busy)
//   UART_STATUS  (R) : bit 0 tx_busy, bit 1 rx_valid
//   UART_RX_DATA (R) : [7:0] last received byte; reading clears rx_valid
// ============================================================================
`timescale 1ns / 1ps

module uart_ctrl #(
    parameter CLKS_PER_BIT = 868
) (
    input  wire        clk,
    input  wire        reset,
    // Bus side
    input  wire        tx_we,
    input  wire [7:0]  tx_wdata,
    input  wire        rx_re,          // read of UART_RX_DATA (clears rx_valid)
    output wire [31:0] status,
    output wire [31:0] rx_data,
    // Pins
    input  wire        uart_rx,
    output wire        uart_tx
);

    wire       tx_busy;
    wire       rx_strobe;
    wire [7:0] rx_byte;
    reg        rx_valid;
    reg  [7:0] rx_hold;

    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk     (clk),
        .reset   (reset),
        .start   (tx_we && !tx_busy),
        .data    (tx_wdata),
        .busy    (tx_busy),
        .tx      (uart_tx)
    );

    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk     (clk),
        .reset   (reset),
        .rx      (uart_rx),
        .strobe  (rx_strobe),
        .data    (rx_byte)
    );

    always @(posedge clk) begin
        if (reset) begin
            rx_valid <= 1'b0;
            rx_hold  <= 8'd0;
        end else begin
            if (rx_strobe) begin
                rx_valid <= 1'b1;          // a new byte wins over a same-cycle read
                rx_hold  <= rx_byte;
            end else if (rx_re) begin
                rx_valid <= 1'b0;
            end
        end
    end

    assign status  = {30'd0, rx_valid, tx_busy};
    assign rx_data = {24'd0, rx_hold};

endmodule

// ----------------------------------------------------------------------------
// uart_tx: start bit (0), 8 data bits LSB first, stop bit (1)
// ----------------------------------------------------------------------------
module uart_tx #(
    parameter CLKS_PER_BIT = 868
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       start,
    input  wire [7:0] data,
    output reg        busy,
    output reg        tx
);

    localparam CW = 16;                // supports CLKS_PER_BIT up to 65536

    reg [CW-1:0] clk_cnt;
    reg [3:0]    bit_idx;      // 0 = start, 1..8 = data, 9 = stop
    reg [9:0]    shreg;        // {stop, data[7:0], start}

    always @(posedge clk) begin
        if (reset) begin
            busy    <= 1'b0;
            tx      <= 1'b1;
            clk_cnt <= {CW{1'b0}};
            bit_idx <= 4'd0;
            shreg   <= 10'h3FF;
        end else if (!busy) begin
            tx <= 1'b1;
            if (start) begin
                busy    <= 1'b1;
                shreg   <= {1'b1, data, 1'b0};
                tx      <= 1'b0;                 // start bit begins now
                clk_cnt <= {CW{1'b0}};
                bit_idx <= 4'd0;
            end
        end else begin
            if (clk_cnt == CLKS_PER_BIT - 1) begin
                clk_cnt <= {CW{1'b0}};
                if (bit_idx == 4'd9) begin
                    busy <= 1'b0;
                    tx   <= 1'b1;
                end else begin
                    bit_idx <= bit_idx + 4'd1;
                    tx      <= shreg[bit_idx + 4'd1];
                end
            end else begin
                clk_cnt <= clk_cnt + 1'b1;
            end
        end
    end

endmodule

// ----------------------------------------------------------------------------
// uart_rx: 2-FF synchronizer, start-bit validation at mid-bit, mid-bit
// sampling of 8 data bits, stop-bit check (framing errors are dropped).
// ----------------------------------------------------------------------------
module uart_rx #(
    parameter CLKS_PER_BIT = 868
) (
    input  wire       clk,
    input  wire       reset,
    input  wire       rx,
    output reg        strobe,       // 1-cycle pulse: data valid
    output reg  [7:0] data
);

    localparam CW = 16;                // supports CLKS_PER_BIT up to 65536

    localparam [1:0] S_IDLE  = 2'd0,
                     S_START = 2'd1,
                     S_DATA  = 2'd2,
                     S_STOP  = 2'd3;

    (* ASYNC_REG = "TRUE" *) reg rx_meta, rx_sync;

    reg [1:0]    state;
    reg [CW-1:0] clk_cnt;
    reg [2:0]    bit_idx;
    reg [7:0]    shreg;

    always @(posedge clk) begin
        if (reset) begin
            rx_meta <= 1'b1;
            rx_sync <= 1'b1;
        end else begin
            rx_meta <= rx;
            rx_sync <= rx_meta;
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            state   <= S_IDLE;
            clk_cnt <= {CW{1'b0}};
            bit_idx <= 3'd0;
            shreg   <= 8'd0;
            strobe  <= 1'b0;
            data    <= 8'd0;
        end else begin
            strobe <= 1'b0;
            case (state)
                S_IDLE: begin
                    clk_cnt <= {CW{1'b0}};
                    if (!rx_sync)
                        state <= S_START;
                end

                S_START: begin                     // wait to the middle of the start bit
                    if (clk_cnt == (CLKS_PER_BIT - 1) / 2) begin
                        clk_cnt <= {CW{1'b0}};
                        bit_idx <= 3'd0;
                        state   <= rx_sync ? S_IDLE : S_DATA;   // glitch rejection
                    end else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end

                S_DATA: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= {CW{1'b0}};
                        shreg   <= {rx_sync, shreg[7:1]};
                        if (bit_idx == 3'd7)
                            state <= S_STOP;
                        else
                            bit_idx <= bit_idx + 3'd1;
                    end else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end

                S_STOP: begin
                    if (clk_cnt == CLKS_PER_BIT - 1) begin
                        clk_cnt <= {CW{1'b0}};
                        state   <= S_IDLE;
                        if (rx_sync) begin
                            strobe <= 1'b1;
                            data   <= shreg;
                        end
                    end else begin
                        clk_cnt <= clk_cnt + 1'b1;
                    end
                end
            endcase
        end
    end

endmodule
