// ============================================================
// Module  : tb_imem
// Purpose : Testbench for instruction memory module
//           Tests reading instructions loaded from .mem file
// ============================================================

module tb_imem;

    int error_count = 0;

    // --- Signals ---
    logic clk;

    logic [31:0] addr;
    logic [31:0] data;
    logic [31:0] data_addr;
    logic [31:0] data_read_data;

    // --- Instantiate imem ---
    imem #(
        .MEM_DEPTH (4),
        .MEM_FILE  ("sw/tests/test_imem.mem")
    ) dut (
        .clk            (clk),
        .addr           (addr),
        .data           (data),
        .data_addr      (data_addr),
        .data_read_data (data_read_data),
        .write_en       (1'b0),
        .write_addr     (13'b0),
        .write_data     (32'b0)
    );

    // --- Clock generator ---
    initial clk = 0;
    always #5 clk = ~clk;

    // --- Test cases ---
        initial begin
            $dumpfile("sim_imem.vcd");
            $dumpvars(0, tb_imem);

            addr = 32'b0;
            data_addr = 32'b0;
            @(posedge clk);
            #1;

            // --- Test 1: Read instruction at address 0x00 ---
            addr = 32'h00000000;
            @(posedge clk);
            #1;

            if (data == 32'h00500093)
                $display("PASS: addr 0x00 = 0x00500093");
            else
                begin error_count++; $display("FAIL: addr 0x00 expected 0x00500093, got %0h", data); end

            // --- Test 2: Read instruction at address 0x04 ---
            addr = 32'h00000004;
            @(posedge clk);
            #1;

            if (data == 32'h00A00113)
                $display("PASS: addr 0x04 = 0x00A00113");
            else
                begin error_count++; $display("FAIL: addr 0x04 expected 0x00A00113, got %0h", data); end

            // --- Test 3: Read instruction at address 0x08 ---
            addr = 32'h00000008;
            @(posedge clk);
            #1;
            
            if (data == 32'h002081B3)
                $display("PASS: addr 0x08 = 0x002081B3");
            else
                begin error_count++; $display("FAIL: addr 0x08 expected 0x002081B3, got %0h", data); end
            
            $display("All imem tests completed.");
            if (error_count != 0) begin
                $display("%0d check(s) FAILED", error_count);
                $fatal(1);
            end
            $finish;
        end

endmodule
