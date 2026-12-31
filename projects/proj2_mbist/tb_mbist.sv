// MBIST testbench — tests fault-free memory and injects stuck-at faults
`timescale 1ns/1ps

module tb_mbist;

    localparam int MEM_DEPTH = 64;
    localparam int MEM_WIDTH = 32;
    localparam int ADDR_W    = $clog2(MEM_DEPTH);

    logic              clk = 0, rst_n = 0, start = 0;
    logic              mbist_ce_n, mbist_we_n;
    logic [ADDR_W-1:0] mbist_addr;
    logic [MEM_WIDTH-1:0] mbist_wdata, mbist_rdata;
    logic              done, fail;
    logic [ADDR_W-1:0] fail_addr;
    logic [MEM_WIDTH-1:0] fail_expected, fail_got;

    // SRAM under test
    logic [MEM_WIDTH-1:0] sram [0:MEM_DEPTH-1];
    logic [MEM_WIDTH-1:0] stuck_mask  = '0;    // bits stuck at 0 (AND mask)
    logic [MEM_WIDTH-1:0] stuck_force = '0;    // bits stuck at 1 (OR mask)

    // SRAM model with optional stuck-at fault injection
    always_ff @(posedge clk) begin
        if (!mbist_ce_n) begin
            if (!mbist_we_n) sram[mbist_addr] <= (mbist_wdata & ~stuck_mask) | stuck_force;
            else mbist_rdata <= (sram[mbist_addr] & ~stuck_mask) | stuck_force;
        end
    end

    mbist_engine #(.MEM_DEPTH(MEM_DEPTH),.MEM_WIDTH(MEM_WIDTH)) dut (.*);

    always #5 clk = ~clk;

    int pass_cnt=0, fail_cnt=0;

    task run_mbist(input string msg, input bit expect_fail);
        @(negedge clk); start = 1;
        @(posedge clk); start = 0;
        while (!done) @(posedge clk);
        @(posedge clk);
        if (expect_fail && !fail) begin
            $display("FAIL [%s]: expected MBIST failure but got PASS", msg); fail_cnt++;
        end else if (!expect_fail && fail) begin
            $display("FAIL [%s]: unexpected MBIST failure at addr=%0d exp=%08x got=%08x",
                msg, fail_addr, fail_expected, fail_got); fail_cnt++;
        end else begin
            $display("PASS [%s]: fail=%b (expected %b)", msg, fail, expect_fail); pass_cnt++;
        end
    endtask

    initial begin
        $dumpfile("tb_mbist.vcd");
        $dumpvars(0, tb_mbist);

        repeat(4) @(posedge clk); rst_n = 1;
        repeat(2) @(posedge clk);

        // --- Test 1: fault-free SRAM → should pass
        $display("--- Test 1: fault-free SRAM ---");
        run_mbist("fault_free", 0);

        // --- Test 2: stuck-at-1 fault on bit 0 of address 10
        $display("--- Test 2: stuck-at-1 on bit 0 ---");
        stuck_force = 32'h0000_0001;
        run_mbist("sa1_bit0", 1);
        stuck_force = '0;

        // --- Test 3: stuck-at-0 fault on bit 15 of address 20
        $display("--- Test 3: stuck-at-0 on bit 15 ---");
        stuck_mask = 32'h0000_8000;
        run_mbist("sa0_bit15", 1);
        stuck_mask = '0;

        // --- Test 4: fault-free again after injection cleared
        $display("--- Test 4: clean again after clearing faults ---");
        run_mbist("clean_after_inject", 0);

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "MBIST testbench FAILED");
        $finish;
    end

endmodule
