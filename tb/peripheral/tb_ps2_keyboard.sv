// ============================================================
// Module  : tb_ps2_keyboard
// Purpose : Testbench for PS/2 keyboard receiver
//           Drives a simulated PS/2 device (start/8 data/parity/stop
//           frame) and checks scan-code capture, kbd_ready latch/clear,
//           frame-error rejection (start/parity/stop), ps2_clk glitch
//           filtering, timeout resync after a spurious clock edge, and
//           reset behavior.
// ============================================================

module tb_ps2_keyboard;

    // --- Signals ---
    logic       clk_100mhz;
    logic       rst;
    logic       ps2_clk;
    logic       ps2_data;
    logic       kbd_read_en;
    logic [7:0] button_code;
    logic       kbd_ready;
    int         error_count;
    logic [10:0] frame;

    // Receiver parameters, shortened from the hardware defaults to keep
    // the simulation fast. Real PS/2 clock is 10-16.7 kHz (30-50 us half
    // period); the ratios between the three values are what matter:
    //   FILTER_CYCLES  <  PS2_HALF          (real edges pass the filter)
    //   bit period     <  TIMEOUT_CYCLES    (a live frame never times out)
    localparam int FILTER_CYCLES  = 100;    // 1 us
    localparam int TIMEOUT_CYCLES = 2_000;  // 20 us
    localparam int PS2_HALF       = 300;    // 3 us -> 6 us bit period

    // --- Instantiate ps2_keyboard ---
    ps2_keyboard #(
        .FILTER_CYCLES  (FILTER_CYCLES),
        .TIMEOUT_CYCLES (TIMEOUT_CYCLES)
    ) dut (
        .clk_100mhz  (clk_100mhz),
        .rst         (rst),

        .ps2_clk     (ps2_clk),
        .ps2_data    (ps2_data),

        .kbd_read_en (kbd_read_en),
        .button_code (button_code),
        .kbd_ready   (kbd_ready)
    );

    // --- Clock generator ---
    initial clk_100mhz = 0;
    always #5 clk_100mhz = ~clk_100mhz;

    // --- Checkers ---
    task automatic check_bit(input logic actual, input logic expected, input string name);
        if (actual !== expected) begin
            error_count++;
            $display("FAIL: %s expected %0b, got %0b", name, expected, actual);
        end else
            $display("PASS: %s = %0b", name, actual);
    endtask

    task automatic check_byte(input logic [7:0] actual, input logic [7:0] expected, input string name);
        if (actual !== expected) begin
            error_count++;
            $display("FAIL: %s expected 0x%02h, got 0x%02h", name, expected, actual);
        end else
            $display("PASS: %s = 0x%02h", name, actual);
    endtask

    // --- PS/2 device model ---
    // Data changes while the clock is high; the host samples on the falling edge.
    task automatic send_bit(input logic value);
        ps2_data = value;
        repeat (PS2_HALF) @(posedge clk_100mhz);
        ps2_clk = 1'b0;
        repeat (PS2_HALF) @(posedge clk_100mhz);
        ps2_clk = 1'b1;
    endtask

    // Raw 11-bit frame, bit 0 sent first: {stop, parity, data[7:0], start}
    task automatic send_frame(input logic [10:0] frame);
        for (int i = 0; i < 11; i++) send_bit(frame[i]);
        ps2_data = 1'b1;
        repeat (PS2_HALF) @(posedge clk_100mhz);
    endtask

    function automatic logic [10:0] good_frame(input logic [7:0] code);
        return {1'b1, ~^code, code, 1'b0};  // odd parity
    endfunction

    task automatic send_scan_code(input logic [7:0] code);
        send_frame(good_frame(code));
    endtask

    // One-cycle read strobe, as soc_top issues on an MMIO load
    task automatic read_pulse();
        kbd_read_en = 1'b1;
        @(posedge clk_100mhz); #1;
        kbd_read_en = 1'b0;
    endtask

    // --- Test cases ---
    initial begin
        $dumpfile("sim_ps2_keyboard.vcd");
        $dumpvars(0, tb_ps2_keyboard);

        error_count = 0;
        rst         = 0;      // active LOW
        ps2_clk     = 1'b1;   // idle HIGH
        ps2_data    = 1'b1;   // idle HIGH
        kbd_read_en = 0;

        repeat (4) @(posedge clk_100mhz);
        rst = 1;
        @(posedge clk_100mhz); #1;

        // --- Test 1: Reset state ---
        check_bit (kbd_ready,   1'b0,  "kbd_ready after reset");
        check_byte(button_code, 8'h00, "button_code after reset");

        // --- Test 2: kbd_ready stays low part-way through a frame ---
        frame = good_frame(8'h1C);
        for (int i = 0; i < 6; i++) send_bit(frame[i]);
        check_bit(kbd_ready, 1'b0, "kbd_ready low mid-frame");
        for (int i = 6; i < 11; i++) send_bit(frame[i]);
        ps2_data = 1'b1;
        repeat (PS2_HALF) @(posedge clk_100mhz); #1;

        // --- Test 3: Complete frame 0x1C ('A' make code) is captured ---
        check_bit (kbd_ready,   1'b1,  "kbd_ready after valid frame");
        check_byte(button_code, 8'h1C, "button_code after valid frame");

        // --- Test 4: kbd_read_en clears kbd_ready, code is held ---
        read_pulse();
        check_bit (kbd_ready,   1'b0,  "kbd_ready cleared by kbd_read_en");
        check_byte(button_code, 8'h1C, "button_code held after read");

        // --- Test 5: Second frame (break prefix 0xF0) ---
        send_scan_code(8'hF0);
        check_bit (kbd_ready,   1'b1,  "kbd_ready after 0xF0 frame");
        check_byte(button_code, 8'hF0, "button_code = 0xF0");
        read_pulse();

        // --- Test 6: Bad parity frame is dropped ---
        send_frame({1'b1, ^8'h32, 8'h32, 1'b0});
        check_bit (kbd_ready,   1'b0,  "bad-parity frame rejected");
        check_byte(button_code, 8'hF0, "button_code unchanged after bad parity");

        // --- Test 7: Bad stop bit frame is dropped ---
        send_frame({1'b0, ~^8'h32, 8'h32, 1'b0});
        ps2_data = 1'b1;
        check_bit(kbd_ready, 1'b0, "bad-stop frame rejected");

        // Receiver must still be aligned: a good frame right after works
        send_scan_code(8'h32);
        check_bit (kbd_ready,   1'b1,  "good frame after rejected frames");
        check_byte(button_code, 8'h32, "button_code = 0x32 after rejected frames");
        read_pulse();

        // --- Test 8: Short ps2_clk glitch (< FILTER_CYCLES) is ignored ---
        ps2_clk = 1'b0;
        repeat (FILTER_CYCLES / 4) @(posedge clk_100mhz);
        ps2_clk = 1'b1;
        repeat (PS2_HALF) @(posedge clk_100mhz);
        send_scan_code(8'h21);   // sent immediately, no idle gap
        check_bit (kbd_ready,   1'b1,  "frame after short glitch received");
        check_byte(button_code, 8'h21, "button_code = 0x21 after short glitch");
        read_pulse();

        // --- Test 9: Spurious edge that passes the filter -> timeout resync ---
        // A low pulse long enough to look like a real clock edge shifts the
        // bit counter by one. After TIMEOUT_CYCLES with no further edges
        // the receiver must abandon the partial frame and re-align.
        ps2_data = 1'b0;                 // looks like a start bit
        ps2_clk  = 1'b0;
        repeat (PS2_HALF) @(posedge clk_100mhz);
        ps2_clk  = 1'b1;
        ps2_data = 1'b1;
        repeat (TIMEOUT_CYCLES + 100) @(posedge clk_100mhz);
        send_scan_code(8'h2B);
        check_bit (kbd_ready,   1'b1,  "frame after timeout resync received");
        check_byte(button_code, 8'h2B, "button_code = 0x2B after timeout resync");
        read_pulse();

        // --- Test 10: A new frame landing on the same cycle as a read wins ---
        // Hold read_en high across the whole frame and drop it right after
        // the capture edge: the capture must still set kbd_ready.
        fork
            send_scan_code(8'h4D);
            begin
                kbd_read_en = 1'b1;
                for (int t = 0; t < 12 * 2 * PS2_HALF && kbd_ready !== 1'b1; t++) begin
                    @(posedge clk_100mhz);
                    #1;  // sample after the edge's register updates
                end
                kbd_read_en = 1'b0;
            end
        join
        check_bit (kbd_ready,   1'b1,  "capture wins over simultaneous read");
        check_byte(button_code, 8'h4D, "button_code = 0x4D");
        read_pulse();

        // --- Test 11: Reset mid-frame discards the partial frame ---
        frame = good_frame(8'h55);
        for (int i = 0; i < 5; i++) send_bit(frame[i]);
        rst = 0;
        @(posedge clk_100mhz); #1;
        check_bit (kbd_ready,   1'b0,  "kbd_ready cleared by reset");
        check_byte(button_code, 8'h00, "button_code cleared by reset");
        rst = 1;
        ps2_data = 1'b1;
        repeat (PS2_HALF) @(posedge clk_100mhz);
        send_scan_code(8'h1A);
        check_bit (kbd_ready,   1'b1,  "frame after mid-frame reset received");
        check_byte(button_code, 8'h1A, "button_code = 0x1A after mid-frame reset");

        if (error_count != 0) begin
            $display("PS/2 keyboard regression failed with %0d error(s).", error_count);
            $fatal(1);
        end
        $display("All PS/2 keyboard tests completed.");
        $finish;
    end

endmodule
