// ============================================================================
// tb_calc.v
// Self-checking testbench for the keyboard calculator (apps/calc.c) running
// on rv32im_soc_top.
//
// Every test line is typed either on an emulated PS/2 keyboard (make / break
// scan codes with Shift, as the Nexys A7 USB HID host sends them) or over the
// UART, followed by Enter. After the firmware prints its next prompt, the
// testbench checks:
//   - the "= <value>" result line on the UART (or that an "error:" line came)
//   - the raw 7-segment registers against the expected display text
//   - LED[14] (error flag)
//
// Plusargs: +HEX=<calc.hex>  +VCD
// ============================================================================
`timescale 1ns / 1ps

module tb_calc;

    localparam CPB    = 4;             // UART clocks per bit (fast simulation)
    localparam PS2_H  = 20;            // PS/2 half clock period (cycles)
    localparam LW     = 8 * 64;        // string width (64 characters)

    reg         clk      = 1'b0;
    reg         rst_n    = 1'b0;
    reg         uart_in  = 1'b1;
    reg         ps2_clk  = 1'b1;
    reg         ps2_data = 1'b1;
    wire        uart_tx;
    wire [15:0] led;
    wire [6:0]  seg;
    wire        dp;
    wire [7:0]  an;

    always #5 clk = ~clk;

    rv32im_soc_top #(
        .USE_RADIX4   (1),
        .USE_BPRED    (1),
        .CLKS_PER_BIT (CPB),
        .SEG7_REFRESH (2)
    ) dut (
        .clk      (clk),
        .rst_n    (rst_n),
        .uart_rx  (uart_in),
        .uart_tx  (uart_tx),
        .sw       (16'd0),
        .led      (led),
        .ps2_clk  (ps2_clk),
        .ps2_data (ps2_data),
        .seg      (seg),
        .dp       (dp),
        .an       (an)
    );

    // ------------------------------------------------------------------------
    // UART console: echo, prompt counting, result capture
    // ------------------------------------------------------------------------
    reg [LW-1:0] linebuf = 0;
    integer      linelen = 0;
    reg [LW-1:0] result  = 0;
    integer      prompts = 0;
    reg          got_err = 1'b0;
    reg          got_res = 1'b0;
    reg [7:0]    prev_ch = 8'd0;
    reg          want_echo = 1'b0;          // capture the next echoed input line
    reg [LW-1:0] echo_line = 0;
    integer      echo_len  = 0;
    reg [7:0]    rx_byte;
    integer      rx_i;

    initial begin
        forever begin
            @(negedge uart_tx);
            repeat (CPB / 2) @(posedge clk);
            if (uart_tx == 1'b0) begin
                for (rx_i = 0; rx_i < 8; rx_i = rx_i + 1) begin
                    repeat (CPB) @(posedge clk);
                    rx_byte[rx_i] = uart_tx;
                end
                repeat (CPB) @(posedge clk);
                $write("%c", rx_byte);
                if (rx_byte == 8'h0A) begin
                    if (want_echo) begin
                        echo_line = linebuf;
                        echo_len  = linelen;
                        want_echo = 1'b0;
                    end
                    if (linelen >= 2 && linebuf[8*(linelen-1) +: 8] == "=" &&
                        linebuf[8*(linelen-2) +: 8] == " ") begin
                        result  = linebuf & ~({LW{1'b1}} << (8 * (linelen - 2)));
                        got_res = 1'b1;
                    end
                    if (linelen >= 6 && linebuf[8*(linelen-1) +: 8] == "e" &&
                        linebuf[8*(linelen-6) +: 8] == ":")
                        got_err = 1'b1;                      // "error:"
                    linebuf = 0;
                    linelen = 0;
                end else begin
                    if (prev_ch == 8'h0A && rx_byte == ">")
                        prompts = prompts + 1;
                    linebuf = {linebuf[LW-9:0], rx_byte};
                    linelen = linelen + 1;
                end
                prev_ch = rx_byte;
            end
        end
    end

    // ------------------------------------------------------------------------
    // 7-segment font (must match apps/calc.c) and expected-display builder
    // ------------------------------------------------------------------------
    function [7:0] glyph;
        input [7:0] c;
        begin
            case (c)
                "0": glyph = 8'h3F;  "1": glyph = 8'h06;  "2": glyph = 8'h5B;
                "3": glyph = 8'h4F;  "4": glyph = 8'h66;  "5": glyph = 8'h6D;
                "6": glyph = 8'h7D;  "7": glyph = 8'h07;  "8": glyph = 8'h7F;
                "9": glyph = 8'h6F;
                "A": glyph = 8'h77;  "b": glyph = 8'h7C;  "C": glyph = 8'h39;
                "d": glyph = 8'h5E;  "E": glyph = 8'h79;  "F": glyph = 8'h71;
                "I": glyph = 8'h30;  "L": glyph = 8'h38;  "n": glyph = 8'h54;
                "O": glyph = 8'h3F;  "r": glyph = 8'h50;  "t": glyph = 8'h78;
                "V": glyph = 8'h3E;  "f": glyph = 8'h71;  "-": glyph = 8'h40;
                " ": glyph = 8'h00;
                default: glyph = 8'hEE;               // unexpected character
            endcase
        end
    endfunction

    function [63:0] seg_expect;
        input [LW-1:0] s;
        integer i, k;
        reg [7:0] c;
        begin
            seg_expect = 64'd0;
            i = 0;
            k = 0;
            while (i < 64 && k < 8 && s[8*i +: 8] != 8'd0) begin
                c = s[8*i +: 8];
                if (c == ".") begin
                    seg_expect[8*k +: 8] = glyph(s[8*(i+1) +: 8]) | 8'h80;
                    i = i + 2;
                end else begin
                    seg_expect[8*k +: 8] = glyph(c);
                    i = i + 1;
                end
                k = k + 1;
            end
        end
    endfunction

    // ------------------------------------------------------------------------
    // Keyboard and UART drivers
    // ------------------------------------------------------------------------
    task ps2_frame;
        input [7:0] b;
        input       bad_parity;
        integer i;
        reg [10:0] f;
        begin
            f = {1'b1, (~^b) ^ bad_parity, b, 1'b0};   // stop, odd parity, data, start
            for (i = 0; i < 11; i = i + 1) begin
                ps2_data = f[i];
                repeat (PS2_H) @(posedge clk);
                ps2_clk = 1'b0;
                repeat (PS2_H) @(posedge clk);
                ps2_clk = 1'b1;
            end
            ps2_data = 1'b1;
            repeat (4 * PS2_H) @(posedge clk);
        end
    endtask

    task ps2_byte;
        input [7:0] b;
        ps2_frame(b, 1'b0);
    endtask

    // ASCII -> {shift, scan code set 2}
    function [8:0] scan;
        input [7:0] c;
        begin
            case (c)
                "a": scan = 9'h01C; "b": scan = 9'h032; "c": scan = 9'h021;
                "d": scan = 9'h023; "e": scan = 9'h024; "f": scan = 9'h02B;
                "g": scan = 9'h034; "h": scan = 9'h033; "i": scan = 9'h043;
                "j": scan = 9'h03B; "k": scan = 9'h042; "l": scan = 9'h04B;
                "m": scan = 9'h03A; "n": scan = 9'h031; "o": scan = 9'h044;
                "p": scan = 9'h04D; "q": scan = 9'h015; "r": scan = 9'h02D;
                "s": scan = 9'h01B; "t": scan = 9'h02C; "u": scan = 9'h03C;
                "v": scan = 9'h02A; "w": scan = 9'h01D; "x": scan = 9'h022;
                "y": scan = 9'h035; "z": scan = 9'h01A;
                "0": scan = 9'h045; "1": scan = 9'h016; "2": scan = 9'h01E;
                "3": scan = 9'h026; "4": scan = 9'h025; "5": scan = 9'h02E;
                "6": scan = 9'h036; "7": scan = 9'h03D; "8": scan = 9'h03E;
                "9": scan = 9'h046;
                "!": scan = 9'h116; "%": scan = 9'h12E; "^": scan = 9'h136;
                "&": scan = 9'h13D; "*": scan = 9'h13E; "$": scan = 9'h125;
                "-": scan = 9'h04E; "+": scan = 9'h155; "|": scan = 9'h15D;
                "<": scan = 9'h141; ">": scan = 9'h149; ".": scan = 9'h049;
                "/": scan = 9'h04A; "~": scan = 9'h10E; " ": scan = 9'h029;
                8'h0A: scan = 9'h05A;
                default: scan = 9'h000;
            endcase
        end
    endfunction

    task ps2_key;
        input [7:0] c;
        reg [8:0] s;
        begin
            s = scan(c);
            if (s[7:0] == 8'h00) begin
                $display("[TB] no scan code for '%c'", c);
                $finish;
            end
            if (s[8]) ps2_byte(8'h12);            // left Shift make
            ps2_byte(s[7:0]);
            ps2_byte(8'hF0);
            ps2_byte(s[7:0]);
            if (s[8]) begin
                ps2_byte(8'hF0);
                ps2_byte(8'h12);
            end
        end
    endtask

    task uart_byte;
        input [7:0] b;
        integer i;
        begin
            uart_in = 1'b0;
            repeat (CPB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                uart_in = b[i];
                repeat (CPB) @(posedge clk);
            end
            uart_in = 1'b1;
            repeat (CPB) @(posedge clk);
            repeat (2000) @(posedge clk);         // typing gap (1-byte RX buffer)
        end
    endtask

    // ------------------------------------------------------------------------
    // Test runner
    // ------------------------------------------------------------------------
    integer errors = 0;
    integer checks = 0;
    integer n_ps2 = 0, n_uart = 0;

    // kind: 0 = result expected, 1 = error expected, 2 = command (display only)
    task calc;
        input          use_uart;
        input [LW-1:0] line;
        input integer  kind;
        input [LW-1:0] exp_res;
        input [LW-1:0] exp_seg;
        integer   len, i, p0, t;
        reg [63:0] seg_now, seg_exp;
        begin
            len = 0;
            while (len < 64 && line[8*len +: 8] != 8'd0)
                len = len + 1;
            got_err = 1'b0;
            got_res = 1'b0;
            want_echo = 1'b1;
            p0      = prompts;
            for (i = len - 1; i >= 0; i = i - 1) begin
                if (use_uart) uart_byte(line[8*i +: 8]);
                else          ps2_key(line[8*i +: 8]);
            end
            if (use_uart) begin
                uart_byte(8'h0D);                 // terminal Enter = CR LF
                uart_byte(8'h0A);
                n_uart = n_uart + 1;
            end else begin
                ps2_key(8'h0A);
                n_ps2 = n_ps2 + 1;
            end
            t = 0;
            while (prompts == p0 && t < 2000000) begin
                @(posedge clk);
                t = t + 1;
            end
            repeat (10) @(posedge clk);
            checks  = checks + 1;
            seg_now = {dut.u_seg7.hi_reg, dut.u_seg7.lo_reg};
            seg_exp = seg_expect(exp_seg);
            if (prompts == p0) begin
                $display("\n[TB] FAIL \"%0s\": no prompt (timeout)", line);
                errors = errors + 1;
            end else if (echo_len !== len + 2 ||
                         (echo_line & ~({LW{1'b1}} << (8 * len))) !== line) begin
                $display("\n[TB] FAIL \"%0s\": UART echo \"%0s\" (%0d chars) lost characters",
                         line, echo_line, echo_len - 2);
                errors = errors + 1;
            end else if (kind == 0 && (!got_res || result !== exp_res)) begin
                $display("\n[TB] FAIL \"%0s\": result \"%0s\", expected \"%0s\"", line, result, exp_res);
                errors = errors + 1;
            end else if (kind == 1 && !got_err) begin
                $display("\n[TB] FAIL \"%0s\": expected an error", line);
                errors = errors + 1;
            end else if (seg_now !== seg_exp) begin
                $display("\n[TB] FAIL \"%0s\": 7-seg %h, expected %h (\"%0s\")", line, seg_now, seg_exp, exp_seg);
                errors = errors + 1;
            end else if (led[14] !== (kind == 1)) begin
                $display("\n[TB] FAIL \"%0s\": error LED = %b", line, led[14]);
                errors = errors + 1;
            end
        end
    endtask

    // ------------------------------------------------------------------------
    // Display scan check: each anode is driven in turn with its pattern
    // ------------------------------------------------------------------------
    task check_scan;
        integer d, k;
        reg [63:0] all;
        begin
            all = {dut.u_seg7.hi_reg, dut.u_seg7.lo_reg};
            for (k = 0; k < 64; k = k + 1) begin
                @(posedge clk);
                #1;
                d = -1;
                case (an)
                    8'hFE: d = 0;  8'hFD: d = 1;  8'hFB: d = 2;  8'hF7: d = 3;
                    8'hEF: d = 4;  8'hDF: d = 5;  8'hBF: d = 6;  8'h7F: d = 7;
                    default: d = -1;
                endcase
                if (d < 0 || {~dp, ~seg} !== all[8*d +: 8]) begin
                    $display("[TB] FAIL display scan: an=%b seg=%b dp=%b", an, seg, dp);
                    errors = errors + 1;
                    k = 64;
                end
            end
            checks = checks + 1;
        end
    endtask

    // ------------------------------------------------------------------------
    // Main sequence
    // ------------------------------------------------------------------------
    reg [1023:0] hex_file;
    integer      t0;

    initial begin
        if (!$value$plusargs("HEX=%s", hex_file)) begin
            $display("[TB] ERROR: no program image, use +HEX=<file>");
            $finish;
        end
        if ($test$plusargs("VCD")) begin
            $dumpfile("tb_calc.vcd");
            $dumpvars(0, tb_calc);
        end
        #1;
        $readmemh(hex_file, dut.u_ibram.mem);
        repeat (4) @(posedge clk);
        rst_n = 1'b1;

        t0 = 0;
        while (prompts == 0 && t0 < 200000) begin
            @(posedge clk);
            t0 = t0 + 1;
        end
        if ({dut.u_seg7.hi_reg, dut.u_seg7.lo_reg} !== seg_expect("CALC Int")) begin
            $display("[TB] FAIL boot display");
            errors = errors + 1;
        end

        // ---- PS/2 receiver drops a frame with bad parity ("1" make code) -----
        ps2_frame(8'h16, 1'b1);
        repeat (200) @(posedge clk);
        checks = checks + 1;
        if (dut.u_kbd.wr_ptr !== 0 || dut.u_kbd.last_code !== 8'h00) begin
            $display("[TB] FAIL bad-parity PS/2 frame was accepted");
            errors = errors + 1;
        end

        // ---- integer mode, typed on the PS/2 keyboard ------------------------
        calc(0, "12+30",            0, "42",          "42");
        calc(0, "7*-6",             0, "-42",         "-42");
        calc(0, "100/7",            0, "14",          "14");
        calc(0, "-100%7",           0, "-2",          "-2");
        calc(0, "5/0",              0, "-1",          "-1");
        calc(0, "-2147483648/-1",   0, "-2147483648", "-2.1475E9");
        calc(0, "2**10",            0, "1024",        "1024");
        calc(0, "gcd 1071 462",     0, "21",          "21");
        calc(0, "10!",              0, "3628800",     "3628800");
        calc(0, "13!",              0, "0",           "OVErFLO");
        calc(0, "0xf0 | 0x0f",      0, "255",         "255");
        calc(0, "~0",               0, "-1",          "-1");
        calc(0, "1 << 20",          0, "1048576",     "1048576");
        calc(0, "-16 >> 2",         0, "-4",          "-4");
        calc(0, "-16 >>> 28",       0, "15",          "15");
        calc(0, "sqrt 1000",        0, "31",          "31");
        calc(0, "abs -5",           0, "5",           "5");
        calc(0, "neg 7",            0, "-7",          "-7");
        calc(0, "* 6",              0, "-42",         "-42");
        calc(0, "- 8",              0, "-50",         "-50");
        calc(0, "99999*99999",      0, "1409865409",  "OVErFLO");
        calc(0, "123456789",        0, "123456789",   "1.23457E8");
        calc(0, "hex",              2, "",            "75bCd15");
        calc(0, "-1",               0, "-1",          "FFFFFFFF");
        calc(0, "dec",              2, "",            "-1");
        calc(0, "1.5",              1, "",            "Err");
        calc(0, "5 $ 3",            1, "",            "Err");

        // ---- integer edge cases and FP32 mode, typed on the UART -------------
        calc(1, "-2147483648%-1",   0, "0",           "0");
        calc(1, "7 % 0",            0, "7",           "7");
        calc(1, "float",            2, "",            "FLOAt");
        calc(1, "1/3",              0, "0.3333333",   "0.3333333");
        calc(1, "-1.5*4",           0, "-6",          "-6");
        calc(1, "1/0",              0, "Inf",         "Inf");
        calc(1, "0/0",              0, "nAn",         "nAn");
        calc(1, "sqrt 2",           0, "1.414214",    "1.414214");
        calc(1, "2.5e3 + 0.5",      0, "2500.5",      "2500.5");
        calc(1, "1e20*1e20",        0, "Inf",         "Inf");
        calc(1, "1e-20*1e-20",      0, "0",           "0");
        calc(1, "inv 8",            0, "0.125",       "0.125");
        calc(1, "neg 2.5",          0, "-2.5",        "-2.5");
        calc(1, "2**-2",            0, "0.25",        "0.25");
        calc(1, "1.5**0.5",         1, "",            "Err");
        calc(1, "pi*2",             0, "6.283186",    "6.283186");
        calc(1, "0.00001234",       0, "0.00001234",  "1.234E-5");
        calc(1, "123456789",        0, "123456800",   "1.23457E8");
        calc(1, "5 & 3",            1, "",            "Err");
        calc(1, "hex",              2, "",            "4CEb79A3");
        calc(1, "dec",              2, "",            "1.23457E8");
        calc(1, "int",              2, "",            "Int");

        // ---- back to integer mode on the PS/2 keyboard -----------------------
        calc(0, "ans + 8",          0, "123456800",   "1.23457E8");
        calc(0, "sqrt -4",          1, "",            "Err");

        // ---- long input lines: every character must be echoed on the UART ----
        calc(0, "1000 +                              2345",   0, "3345",  "3345");
        calc(1, "7000 *                                  6",  0, "42000", "42000");
        calc(0, "10                                     + 5", 0, "15",    "15");

        check_scan;

        $display("");
        $display("--------------------------------------------------------------");
        $display("Calculator: %0d checks (%0d lines via PS/2, %0d via UART)", checks, n_ps2, n_uart);
        if (errors == 0)
            $display("*** CALCULATOR TESTS PASSED ***");
        else
            $display("*** %0d CALCULATOR TEST(S) FAILED ***", errors);
        $display("--------------------------------------------------------------");
        $finish;
    end

endmodule
