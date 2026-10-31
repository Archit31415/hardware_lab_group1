// ============================================================================
// ps2_kbd.v
// MMIO PS/2 keyboard receiver with scan-code set 2 -> ASCII translation and a
// receive FIFO. On the Nexys A7 a USB keyboard plugged into the USB HID host
// port (J5) is presented to the FPGA as a PS/2 device on PS2_CLK / PS2_DATA.
//
//   KBD_DATA   (R) : bit 8 valid, [7:0] ASCII code of the oldest key in the
//                    FIFO. Reading pops the FIFO when it is not empty.
//   KBD_STATUS (R) : bit 0 FIFO not empty, bit 1 FIFO overflow (sticky until
//                    reset), [15:8] last raw scan-code byte received (debug)
//
// Receiver: ps2_clk / ps2_data are 2-FF synchronized; ps2_clk is then
// glitch-filtered (FILTER_LEN equal samples) and the data line is sampled on
// each falling edge. A frame is start(0), 8 data bits LSB first, odd parity,
// stop(1); frames with a bad start / parity / stop bit are dropped. A frame
// that stalls for TIMEOUT cycles is abandoned (resynchronizes after noise).
//
// Translator (make codes only; F0 = break prefix, E0 = extended prefix):
//   a-z (upper case with Shift), 0-9 and the Shift symbols ! @ # $ % ^ & * ( )
//   - _ = + [ { ] } \ | ; : ' " , < . > / ? ` ~, Space, Enter (0x0A),
//   Backspace (0x08), Esc (0x1B), Tab (0x09), keypad 0-9 . + - * / Enter.
//   Left / right Shift are tracked; other keys produce no FIFO entry.
// ============================================================================
`timescale 1ns / 1ps

module ps2_kbd #(
    parameter FILTER_LEN = 8,          // ps2_clk glitch filter length (cycles)
    parameter TIMEOUT    = 20000,      // mid-frame timeout (200 us @ 100 MHz)
    parameter FIFO_AW    = 4           // 16-entry receive FIFO
) (
    input  wire        clk,
    input  wire        reset,
    // Bus side
    input  wire        rd_pop,         // read of KBD_DATA
    output wire [31:0] data_rdata,
    output wire [31:0] status_rdata,
    // Pins
    input  wire        ps2_clk,
    input  wire        ps2_data
);

    // ------------------------------------------------------------------------
    // Synchronizers and ps2_clk glitch filter
    // ------------------------------------------------------------------------
    (* ASYNC_REG = "TRUE" *) reg [1:0] clk_sync, dat_sync;
    reg [FILTER_LEN-1:0] clk_hist;
    reg                  clk_filt, clk_filt_q;

    always @(posedge clk) begin
        clk_sync <= {clk_sync[0], ps2_clk};
        dat_sync <= {dat_sync[0], ps2_data};
    end

    always @(posedge clk) begin
        if (reset) begin
            clk_hist   <= {FILTER_LEN{1'b1}};
            clk_filt   <= 1'b1;
            clk_filt_q <= 1'b1;
        end else begin
            clk_hist   <= {clk_hist[FILTER_LEN-2:0], clk_sync[1]};
            if (&clk_hist)
                clk_filt <= 1'b1;
            else if (~|clk_hist)
                clk_filt <= 1'b0;
            clk_filt_q <= clk_filt;
        end
    end

    wire fall = clk_filt_q && !clk_filt;

    // ------------------------------------------------------------------------
    // Frame receiver
    // ------------------------------------------------------------------------
    reg [3:0]  bit_cnt;
    reg [9:0]  frame;                  // start, d0..d7, parity
    reg [15:0] idle_cnt;
    reg        byte_strobe;
    reg [7:0]  byte_data;

    always @(posedge clk) begin
        if (reset) begin
            bit_cnt     <= 4'd0;
            frame       <= 10'd0;
            idle_cnt    <= 16'd0;
            byte_strobe <= 1'b0;
            byte_data   <= 8'd0;
        end else begin
            byte_strobe <= 1'b0;
            if (fall) begin
                idle_cnt <= 16'd0;
                if (bit_cnt == 4'd10) begin
                    // stop bit: check start = 0, odd parity, stop = 1
                    bit_cnt <= 4'd0;
                    if (!frame[0] && dat_sync[1] && (^frame[9:1])) begin
                        byte_strobe <= 1'b1;
                        byte_data   <= frame[8:1];
                    end
                end else begin
                    frame[bit_cnt] <= dat_sync[1];
                    bit_cnt        <= bit_cnt + 4'd1;
                end
            end else if (bit_cnt != 4'd0) begin
                if (idle_cnt == TIMEOUT)
                    bit_cnt <= 4'd0;
                else
                    idle_cnt <= idle_cnt + 16'd1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Scan code set 2 -> ASCII
    // ------------------------------------------------------------------------
    function [7:0] to_ascii;
        input [7:0] code;
        input       shift;
        input       ext;
        begin
            to_ascii = 8'd0;
            if (ext) begin
                case (code)
                    8'h4A: to_ascii = "/";       // keypad /
                    8'h5A: to_ascii = 8'h0A;     // keypad Enter
                    default: to_ascii = 8'd0;    // arrows, Home, ... ignored
                endcase
            end else begin
                case (code)
                    8'h1C: to_ascii = shift ? "A" : "a";
                    8'h32: to_ascii = shift ? "B" : "b";
                    8'h21: to_ascii = shift ? "C" : "c";
                    8'h23: to_ascii = shift ? "D" : "d";
                    8'h24: to_ascii = shift ? "E" : "e";
                    8'h2B: to_ascii = shift ? "F" : "f";
                    8'h34: to_ascii = shift ? "G" : "g";
                    8'h33: to_ascii = shift ? "H" : "h";
                    8'h43: to_ascii = shift ? "I" : "i";
                    8'h3B: to_ascii = shift ? "J" : "j";
                    8'h42: to_ascii = shift ? "K" : "k";
                    8'h4B: to_ascii = shift ? "L" : "l";
                    8'h3A: to_ascii = shift ? "M" : "m";
                    8'h31: to_ascii = shift ? "N" : "n";
                    8'h44: to_ascii = shift ? "O" : "o";
                    8'h4D: to_ascii = shift ? "P" : "p";
                    8'h15: to_ascii = shift ? "Q" : "q";
                    8'h2D: to_ascii = shift ? "R" : "r";
                    8'h1B: to_ascii = shift ? "S" : "s";
                    8'h2C: to_ascii = shift ? "T" : "t";
                    8'h3C: to_ascii = shift ? "U" : "u";
                    8'h2A: to_ascii = shift ? "V" : "v";
                    8'h1D: to_ascii = shift ? "W" : "w";
                    8'h22: to_ascii = shift ? "X" : "x";
                    8'h35: to_ascii = shift ? "Y" : "y";
                    8'h1A: to_ascii = shift ? "Z" : "z";
                    8'h45: to_ascii = shift ? ")" : "0";
                    8'h16: to_ascii = shift ? "!" : "1";
                    8'h1E: to_ascii = shift ? "@" : "2";
                    8'h26: to_ascii = shift ? "#" : "3";
                    8'h25: to_ascii = shift ? "$" : "4";
                    8'h2E: to_ascii = shift ? "%" : "5";
                    8'h36: to_ascii = shift ? "^" : "6";
                    8'h3D: to_ascii = shift ? "&" : "7";
                    8'h3E: to_ascii = shift ? "*" : "8";
                    8'h46: to_ascii = shift ? "(" : "9";
                    8'h4E: to_ascii = shift ? "_" : "-";
                    8'h55: to_ascii = shift ? "+" : "=";
                    8'h54: to_ascii = shift ? "{" : "[";
                    8'h5B: to_ascii = shift ? "}" : "]";
                    8'h5D: to_ascii = shift ? "|" : "\\";
                    8'h4C: to_ascii = shift ? ":" : ";";
                    8'h52: to_ascii = shift ? 8'h22 : "'";
                    8'h41: to_ascii = shift ? "<" : ",";
                    8'h49: to_ascii = shift ? ">" : ".";
                    8'h4A: to_ascii = shift ? "?" : "/";
                    8'h0E: to_ascii = shift ? "~" : "`";
                    8'h29: to_ascii = " ";
                    8'h5A: to_ascii = 8'h0A;     // Enter
                    8'h66: to_ascii = 8'h08;     // Backspace
                    8'h76: to_ascii = 8'h1B;     // Esc
                    8'h0D: to_ascii = 8'h09;     // Tab
                    8'h70: to_ascii = "0";       // keypad
                    8'h69: to_ascii = "1";
                    8'h72: to_ascii = "2";
                    8'h7A: to_ascii = "3";
                    8'h6B: to_ascii = "4";
                    8'h73: to_ascii = "5";
                    8'h74: to_ascii = "6";
                    8'h6C: to_ascii = "7";
                    8'h75: to_ascii = "8";
                    8'h7D: to_ascii = "9";
                    8'h71: to_ascii = ".";
                    8'h79: to_ascii = "+";
                    8'h7B: to_ascii = "-";
                    8'h7C: to_ascii = "*";
                    default: to_ascii = 8'd0;
                endcase
            end
        end
    endfunction

    reg        brk, ext, lshift, rshift;
    reg [7:0]  last_code;
    reg        key_push;
    reg [7:0]  key_ascii;

    wire [7:0] xlat = to_ascii(byte_data, lshift | rshift, ext);

    always @(posedge clk) begin
        if (reset) begin
            brk       <= 1'b0;
            ext       <= 1'b0;
            lshift    <= 1'b0;
            rshift    <= 1'b0;
            last_code <= 8'd0;
            key_push  <= 1'b0;
            key_ascii <= 8'd0;
        end else begin
            key_push <= 1'b0;
            if (byte_strobe) begin
                last_code <= byte_data;
                if (byte_data == 8'hE0) begin
                    ext <= 1'b1;
                end else if (byte_data == 8'hF0) begin
                    brk <= 1'b1;
                end else begin
                    if (!ext && byte_data == 8'h12)
                        lshift <= !brk;
                    else if (!ext && byte_data == 8'h59)
                        rshift <= !brk;
                    else if (!brk && xlat != 8'd0) begin
                        key_push  <= 1'b1;
                        key_ascii <= xlat;
                    end
                    brk <= 1'b0;
                    ext <= 1'b0;
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Receive FIFO
    // ------------------------------------------------------------------------
    localparam DEPTH = 1 << FIFO_AW;

    reg [7:0]       fifo [0:DEPTH-1];
    reg [FIFO_AW:0] wr_ptr, rd_ptr;
    reg             overflow;

    wire empty = (wr_ptr == rd_ptr);
    wire full  = (wr_ptr[FIFO_AW] != rd_ptr[FIFO_AW]) &&
                 (wr_ptr[FIFO_AW-1:0] == rd_ptr[FIFO_AW-1:0]);

    always @(posedge clk) begin
        if (key_push && !full)
            fifo[wr_ptr[FIFO_AW-1:0]] <= key_ascii;
    end

    always @(posedge clk) begin
        if (reset) begin
            wr_ptr   <= {(FIFO_AW+1){1'b0}};
            rd_ptr   <= {(FIFO_AW+1){1'b0}};
            overflow <= 1'b0;
        end else begin
            if (key_push) begin
                if (full)
                    overflow <= 1'b1;
                else
                    wr_ptr <= wr_ptr + 1'b1;
            end
            if (rd_pop && !empty)
                rd_ptr <= rd_ptr + 1'b1;
        end
    end

    assign data_rdata   = {23'd0, !empty, empty ? 8'd0 : fifo[rd_ptr[FIFO_AW-1:0]]};
    assign status_rdata = {16'd0, last_code, 6'd0, overflow, !empty};

endmodule
