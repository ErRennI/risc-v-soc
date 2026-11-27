// ============================================================
// Module  : tb_vga_core
// Purpose : Testbench for the tile lookup and glyph/color
//           rendering logic in rtl/peripheral/vga_core.sv.
//           Exercises vga_address_translator (pixel->tile index)
//           and vga_pixel_gen (font bit + color palette -> RGB)
//           directly, since both are pure combinational logic.
// ============================================================

module tb_vga_core;

    int error_count;

    task automatic check_word(input logic [31:0] actual, input logic [31:0] expected, input string name);
        begin
            if (actual !== expected) begin
                error_count = error_count + 1;
                $display("FAIL: %s expected %0d, got %0d", name, expected, actual);
            end else begin
                $display("PASS: %s = %0d", name, actual);
            end
        end
    endtask

    task automatic check_nibble(input logic [3:0] actual, input logic [3:0] expected, input string name);
        begin
            if (actual !== expected) begin
                error_count = error_count + 1;
                $display("FAIL: %s expected 0x%01h, got 0x%01h", name, expected, actual);
            end else begin
                $display("PASS: %s = 0x%01h", name, actual);
            end
        end
    endtask

    // ============================================================
    // vga_address_translator: pixel coordinates -> tile VRAM index
    // 80 columns x 60 rows of 8x8 tiles.
    // ============================================================
    logic [9:0]  at_pixel_x, at_pixel_y;
    logic [12:0] at_vga_read_addr;

    vga_address_translator u_addr_translator (
        .pixel_x      (at_pixel_x),
        .pixel_y      (at_pixel_y),
        .vga_read_addr(at_vga_read_addr)
    );

    // ============================================================
    // vga_pixel_gen: font bit + color nibble -> RGB nibbles
    // ============================================================
    logic       pg_video_on;
    logic [9:0] pg_pixel_x, pg_pixel_y;
    logic [7:0] pg_char_code;
    logic [7:0] pg_font_word;
    logic [3:0] pg_char_color;
    logic [3:0] pg_vga_r, pg_vga_g, pg_vga_b;

    vga_pixel_gen u_pixel_gen (
        .video_on  (pg_video_on),
        .pixel_x   (pg_pixel_x),
        .pixel_y   (pg_pixel_y),
        .char_code (pg_char_code),
        .font_word (pg_font_word),
        .char_color(pg_char_color),
        .vga_r     (pg_vga_r),
        .vga_g     (pg_vga_g),
        .vga_b     (pg_vga_b)
    );

    // ============================================================
    // vga_core: full pipeline. A behavioral VRAM with the same one-cycle
    // registered read latency as vga_vram_ctrl feeds the core; every
    // pixel of the first two tile rows is compared against a reference
    // built from the coordinates the core presented two cycles earlier
    // (VRAM read + font ROM read).
    // ============================================================
    logic        clk_25mhz = 1'b0;
    logic        core_rst;
    logic [12:0] core_read_addr;
    logic [ 7:0] core_char_code;
    logic [ 3:0] core_char_color;
    logic        core_hsync, core_vsync;
    logic [ 3:0] core_r, core_g, core_b;
    logic [11:0] tb_vram [0:4799];   // {color, code}

    always #20 clk_25mhz = ~clk_25mhz;

    always_ff @(posedge clk_25mhz) begin
        core_char_color <= tb_vram[core_read_addr][11:8];
        core_char_code  <= tb_vram[core_read_addr][7:0];
    end

    vga_core u_core (
        .clk_25mhz    (clk_25mhz),
        .rst          (core_rst),
        .vga_read_addr(core_read_addr),
        .char_code    (core_char_code),
        .char_color   (core_char_color),
        .char_attrib  (4'h0),
        .hsync        (core_hsync),
        .vsync        (core_vsync),
        .vga_r        (core_r),
        .vga_g        (core_g),
        .vga_b        (core_b)
    );

    function automatic logic [11:0] palette(input logic [3:0] c);
        case (c)
            4'h0: return 12'h000; 4'h1: return 12'h00A; 4'h2: return 12'h0A0; 4'h3: return 12'h0AA;
            4'h4: return 12'hA00; 4'h5: return 12'hA0A; 4'h6: return 12'hA50; 4'h7: return 12'hAAA;
            4'h8: return 12'h555; 4'h9: return 12'h55F; 4'hA: return 12'h5F5; 4'hB: return 12'h5FF;
            4'hC: return 12'hF55; 4'hD: return 12'hF5F; 4'hE: return 12'hFF5; default: return 12'hFFF;
        endcase
    endfunction

    task automatic run_pipeline_check();
        logic [9:0]  x_d0, x_d1, x_d2, y_d0, y_d1, y_d2;
        logic [11:0] tile, expected;
        logic [7:0]  glyph_row;
        int          lit_pixels, pipe_errors, sync_errors;
        logic        exp_hsync;
        begin
            // Distinct glyph + nonzero color in every tile of the first two rows
            for (int t = 0; t < 4800; t++)
                tb_vram[t] = (t < 160) ? {4'(1 + t % 15), 8'(8'h41 + t % 26)} : 12'h020;

            core_rst = 1'b0;
            repeat (2) @(posedge clk_25mhz);
            #1 core_rst = 1'b1;

            x_d0 = 'x; x_d1 = 'x; x_d2 = 'x; y_d0 = 'x; y_d1 = 'x; y_d2 = 'x;
            lit_pixels = 0; pipe_errors = 0; sync_errors = 0;

            // 16 full lines = 2 tile rows (incl. blanking)
            for (int c = 0; c < 16 * 800; c++) begin
                @(posedge clk_25mhz); #1;
                // RGB now shows the pixel the sync counter was at 2 edges ago
                x_d2 = x_d1; y_d2 = y_d1;
                x_d1 = x_d0; y_d1 = y_d0;
                x_d0 = u_core.pixel_x; y_d0 = u_core.pixel_y;
                if (c < 3) begin
                    // pipeline still filling
                end else begin
                if (x_d2 < 640 && y_d2 < 480) begin
                    tile      = tb_vram[(y_d2 / 8) * 80 + x_d2 / 8];
                    glyph_row = u_core.u_font_rom.mem[{tile[7:0], y_d2[2:0]}];
                    expected  = glyph_row[7 - x_d2[2:0]] ? palette(tile[11:8]) : 12'h000;
                end else
                    expected = 12'h000;

                // hsync must line up with the pixel RGB is showing (656..751 low)
                exp_hsync = !(x_d2 >= 656 && x_d2 < 752);
                if (core_hsync !== exp_hsync) begin
                    if (sync_errors < 5)
                        $display("FAIL: hsync at pixel x=%0d expected %0b, got %0b", x_d2, exp_hsync, core_hsync);
                    sync_errors++;
                end

                if (expected != 0) lit_pixels++;
                if ({core_r, core_g, core_b} !== expected) begin
                    if (pipe_errors < 5)
                        $display("FAIL: pixel (%0d,%0d) expected RGB 0x%03h, got 0x%03h",
                                 x_d2, y_d2, expected, {core_r, core_g, core_b});
                    pipe_errors++;
                end
                end
            end

            if (lit_pixels == 0) begin
                error_count++;
                $display("FAIL: pipeline check saw no lit glyph pixels (font ROM not loaded?)");
            end else if (pipe_errors != 0) begin
                error_count++;
                $display("FAIL: vga_core pipeline: %0d mismatching pixels", pipe_errors);
            end else
                $display("PASS: vga_core pipeline: 2 tile rows pixel-exact (%0d lit pixels)", lit_pixels);

            // vsync: counter enters row 490 -> output goes low 2 pixel clocks later
            while (!(u_core.pixel_y == 490 && u_core.pixel_x == 0)) begin
                @(posedge clk_25mhz); #1;
            end
            if (core_vsync !== 1'b1) sync_errors++;
            @(posedge clk_25mhz); #1;
            if (core_vsync !== 1'b1) sync_errors++;
            @(posedge clk_25mhz); #1;
            if (core_vsync !== 1'b0) sync_errors++;

            if (sync_errors != 0) begin
                error_count++;
                $display("FAIL: vga_core hsync/vsync not aligned with RGB (%0d errors)", sync_errors);
            end else
                $display("PASS: vga_core hsync/vsync aligned with RGB (2-cycle pipeline)");
        end
    endtask

    initial begin
        $dumpfile("sim_vga_core.vcd");
        $dumpvars(0, tb_vga_core);

        error_count = 0;

        // --- Test 1: Address translator — origin tile ---
        at_pixel_x = 10'd0;
        at_pixel_y = 10'd0;
        #1;
        check_word(at_vga_read_addr, 13'd0, "tile addr at (0,0)");

        // --- Test 2: Still inside tile 0 (last pixel column before tile 1) ---
        at_pixel_x = 10'd7;
        at_pixel_y = 10'd0;
        #1;
        check_word(at_vga_read_addr, 13'd0, "tile addr at (7,0) still tile 0");

        // --- Test 3: First pixel of the next tile column ---
        at_pixel_x = 10'd8;
        at_pixel_y = 10'd0;
        #1;
        check_word(at_vga_read_addr, 13'd1, "tile addr at (8,0) = tile 1");

        // --- Test 4: First pixel of the second tile row (row stride = 80) ---
        at_pixel_x = 10'd0;
        at_pixel_y = 10'd8;
        #1;
        check_word(at_vga_read_addr, 13'd80, "tile addr at (0,8) = tile 80");

        // --- Test 5: Arbitrary mid-tile pixel (column 100 -> tile 12, row 16 -> tile row 2) ---
        at_pixel_x = 10'd100;  // tile_x = 100/8 = 12
        at_pixel_y = 10'd16;   // tile_y = 16/8 = 2
        #1;
        check_word(at_vga_read_addr, 13'(2 * 80 + 12), "tile addr at (100,16) = tile 172");

        // --- Test 6: Last visible pixel (639,479) -> last tile (79,59) -> index 4799 ---
        at_pixel_x = 10'd639;
        at_pixel_y = 10'd479;
        #1;
        check_word(at_vga_read_addr, 13'd4799, "tile addr at (639,479) = last tile 4799");

        // --- Test 7: Pixel generator — video off forces black regardless of font/color ---
        pg_video_on   = 1'b0;
        pg_pixel_x    = 10'd0;
        pg_pixel_y    = 10'd0;
        pg_char_code  = 8'h41;
        pg_font_word  = 8'hFF;
        pg_char_color = 4'hF;
        #1;
        check_nibble(pg_vga_r, 4'h0, "vga_r black when video_on=0");
        check_nibble(pg_vga_g, 4'h0, "vga_g black when video_on=0");
        check_nibble(pg_vga_b, 4'h0, "vga_b black when video_on=0");

        // --- Test 8: video_on=1, font bit clear -> black regardless of color ---
        pg_video_on   = 1'b1;
        pg_pixel_x    = 10'd0;   // bit_addr = 0 -> tests font_word[7]
        pg_font_word  = 8'b0000_0000;
        pg_char_color = 4'hF;    // white, but should not show through
        #1;
        check_nibble(pg_vga_r, 4'h0, "vga_r black when font bit clear");
        check_nibble(pg_vga_g, 4'h0, "vga_g black when font bit clear");
        check_nibble(pg_vga_b, 4'h0, "vga_b black when font bit clear");

        // --- Test 9: video_on=1, font bit set at bit_addr=0 (font_word[7]), color=white ---
        pg_font_word  = 8'b1000_0000;
        pg_char_color = 4'hF;  // White -> r=g=b=0xF
        #1;
        check_nibble(pg_vga_r, 4'hF, "vga_r white glyph pixel");
        check_nibble(pg_vga_g, 4'hF, "vga_g white glyph pixel");
        check_nibble(pg_vga_b, 4'hF, "vga_b white glyph pixel");

        // --- Test 10: color palette — dark red (0x4) -> r=0xA g=0x0 b=0x0 ---
        pg_char_color = 4'h4;
        #1;
        check_nibble(pg_vga_r, 4'hA, "vga_r dark red glyph pixel");
        check_nibble(pg_vga_g, 4'h0, "vga_g dark red glyph pixel");
        check_nibble(pg_vga_b, 4'h0, "vga_b dark red glyph pixel");

        // --- Test 11: color palette — light cyan (0xB) -> r=0x5 g=0xF b=0xF ---
        pg_char_color = 4'hB;
        #1;
        check_nibble(pg_vga_r, 4'h5, "vga_r light cyan glyph pixel");
        check_nibble(pg_vga_g, 4'hF, "vga_g light cyan glyph pixel");
        check_nibble(pg_vga_b, 4'hF, "vga_b light cyan glyph pixel");

        // --- Test 12: bit_addr indexing — pixel_x[2:0]=3 selects font_word[4] ---
        pg_pixel_x    = 10'd3;
        pg_font_word  = 8'b0001_0000;  // bit 4 set
        pg_char_color = 4'hF;
        #1;
        check_nibble(pg_vga_r, 4'hF, "vga_r bit_addr=3 selects font_word[4] set");

        pg_pixel_x = 10'd2;  // bit_addr=2 -> font_word[5], which is 0 here
        #1;
        check_nibble(pg_vga_r, 4'h0, "vga_r bit_addr=2 selects font_word[5] clear");

        // --- Test 13: full vga_core pipeline (VRAM -> font ROM -> RGB) ---
        run_pipeline_check();

        if (error_count != 0) begin
            $display("VGA core regression failed with %0d error(s).", error_count);
            $fatal(1);
        end

        $display("All VGA core tests completed.");
        $finish;
    end

endmodule
