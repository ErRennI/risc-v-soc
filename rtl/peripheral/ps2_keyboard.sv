// ============================================================
// Module  : ps2_keyboard
// Purpose : PS/2 keyboard receiver (device-to-host only).
//           Receives 11-bit frames: start(0), 8 data bits LSB first,
//           odd parity, stop(1). Data is sampled on the falling edge
//           of ps2_clk.
//
//           Robustness:
//           - ps2_clk / ps2_data go through 2-FF synchronizers.
//           - ps2_clk must hold a new level for FILTER_CYCLES before the
//             change is accepted, so ringing/noise on the slow open-
//             collector line can't create extra edges.
//           - A partial frame is abandoned after TIMEOUT_CYCLES without a
//             clock edge, so one bad edge can't leave the bit counter
//             permanently out of step with the keyboard.
//           - Frames with a bad start, parity or stop bit are dropped.
//
//           kbd_ready latches when a good frame arrives and clears on
//           kbd_read_en. A capture in the same cycle as a read wins.
// ============================================================

module ps2_keyboard #(
    // 100 cycles @ 100 MHz = 1 us. PS/2 clock half period is 30-50 us.
    parameter int FILTER_CYCLES  = 100,
    // 20000 cycles @ 100 MHz = 200 us, > 2x the slowest bit period (100 us).
    parameter int TIMEOUT_CYCLES = 20_000
) (
    input logic clk_100mhz,
    input logic rst,  // active LOW

    //physical pins from the keyboard
    input logic ps2_clk,
    input logic ps2_data,

    input  logic       kbd_read_en,
    output logic [7:0] button_code,
    output logic       kbd_ready
);

    // --- Synchronizers ---
    logic [1:0] ps2_clk_sync, ps2_data_sync;

    always_ff @(posedge clk_100mhz or negedge rst) begin
        if (!rst) begin
            ps2_clk_sync  <= 2'b11;
            ps2_data_sync <= 2'b11;
        end else begin
            ps2_clk_sync  <= {ps2_clk_sync[0], ps2_clk};
            ps2_data_sync <= {ps2_data_sync[0], ps2_data};
        end
    end

    logic clk_s, data_s;
    assign clk_s  = ps2_clk_sync[1];
    assign data_s = ps2_data_sync[1];

    // --- Glitch filter on ps2_clk ---
    localparam int FW = $clog2(FILTER_CYCLES + 1);
    logic          clk_filt;
    logic [FW-1:0] filt_cnt;
    logic          filt_change;  // filtered clock flips this cycle
    logic          falling_edge;

    assign filt_change  = (clk_s != clk_filt) && (filt_cnt == FW'(FILTER_CYCLES - 1));
    assign falling_edge = filt_change && clk_filt;  // 1 -> 0

    always_ff @(posedge clk_100mhz or negedge rst) begin
        if (!rst) begin
            clk_filt <= 1'b1;
            filt_cnt <= '0;
        end else if (clk_s == clk_filt) begin
            filt_cnt <= '0;
        end else if (filt_change) begin
            clk_filt <= clk_s;
            filt_cnt <= '0;
        end else begin
            filt_cnt <= filt_cnt + 1'b1;
        end
    end

    // --- Frame receiver ---
    localparam int TW = $clog2(TIMEOUT_CYCLES + 1);
    logic [   3:0] bit_cnt_reg;
    logic [   9:0] shift_reg;  // start, data[7:0], parity (bit 0 = start)
    logic [TW-1:0] timeout_cnt;
    logic [   7:0] scan_code_reg;
    logic          kbd_ready_reg;

    logic frame_ok;
    // On the stop-bit edge: shift_reg holds start/data/parity, data_s is stop.
    assign frame_ok = (shift_reg[0] == 1'b0) &&  // start
                      (^shift_reg[9:1] == 1'b1) &&  // odd parity over data+parity
                      (data_s == 1'b1);  // stop

    always_ff @(posedge clk_100mhz or negedge rst) begin
        if (!rst) begin
            bit_cnt_reg   <= 4'd0;
            shift_reg     <= 10'd0;
            timeout_cnt   <= '0;
            scan_code_reg <= 8'd0;
            kbd_ready_reg <= 1'b0;
        end else begin
            if (kbd_read_en) kbd_ready_reg <= 1'b0;

            if (falling_edge) begin
                timeout_cnt <= '0;
                if (bit_cnt_reg == 4'd10) begin
                    bit_cnt_reg <= 4'd0;
                    if (frame_ok) begin
                        scan_code_reg <= shift_reg[8:1];
                        kbd_ready_reg <= 1'b1;
                    end
                end else if (bit_cnt_reg == 4'd0 && data_s == 1'b1) begin
                    // Not a start bit: stay idle and wait for one.
                end else begin
                    shift_reg   <= {data_s, shift_reg[9:1]};
                    bit_cnt_reg <= bit_cnt_reg + 1'b1;
                end
            end else if (bit_cnt_reg != 4'd0) begin
                // Mid-frame: give up if the clock stops.
                if (timeout_cnt == TW'(TIMEOUT_CYCLES - 1)) begin
                    bit_cnt_reg <= 4'd0;
                    timeout_cnt <= '0;
                end else begin
                    timeout_cnt <= timeout_cnt + 1'b1;
                end
            end
        end
    end

    assign button_code = scan_code_reg;
    assign kbd_ready   = kbd_ready_reg;

endmodule
