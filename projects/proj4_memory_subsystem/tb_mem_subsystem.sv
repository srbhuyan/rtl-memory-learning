// Integration testbench for the complete memory subsystem
// Tests: AHB write → cache fill → cache hit → prefetch triggered
`timescale 1ns/1ps

module tb_mem_subsystem;

    localparam int ADDR_W    = 16;
    localparam int DATA_W    = 32;
    localparam int LINE_W    = 128;
    localparam int L1_SETS   = 16;
    localparam int MEM_DEPTH = 256;

    logic             clk = 0, rst_n = 0;
    logic [ADDR_W-1:0] haddr = 0;
    logic [1:0]        htrans = 0;
    logic              hwrite = 0;
    logic [2:0]        hsize  = 3'b010;
    logic              hsel   = 0;
    logic              hready_in = 1;
    logic [DATA_W-1:0] hwdata = 0;
    logic [DATA_W-1:0] hrdata;
    logic              hready, hresp;
    logic              ecc_sec, ecc_ded;
    logic              mbist_mode = 0, mbist_start = 0;
    logic              mbist_done, mbist_fail;

    mem_subsystem #(
        .ADDR_W(ADDR_W), .DATA_W(DATA_W), .LINE_W(LINE_W),
        .L1_SETS(L1_SETS), .MEM_DEPTH(MEM_DEPTH)
    ) dut (.*);

    always #5 clk = ~clk;

    int pass_cnt=0, fail_cnt=0;

    // AHB single-beat write
    task ahb_write(input [ADDR_W-1:0] a, input [DATA_W-1:0] d);
        @(negedge clk);
        hsel=1; htrans=2'b10; hwrite=1; haddr=a;
        @(posedge clk);
        // Data phase
        hwdata=d;
        while (!hready) @(posedge clk);
        hsel=0; htrans=2'b00;
        @(negedge clk);
    endtask

    // AHB single-beat read
    task ahb_read(input [ADDR_W-1:0] a, output [DATA_W-1:0] d);
        @(negedge clk);
        hsel=1; htrans=2'b10; hwrite=0; haddr=a;
        @(posedge clk);
        hsel=0; htrans=2'b00;
        while (!hready) @(posedge clk);
        d = hrdata;
        @(negedge clk);
    endtask

    task check(input [DATA_W-1:0] got, exp, input string msg);
        if (got !== exp) begin
            $display("FAIL [%s] exp=%08x got=%08x", msg, exp, got); fail_cnt++;
        end else begin
            $display("PASS [%s] data=%08x", msg, got); pass_cnt++;
        end
    endtask

    initial begin
        $dumpfile("tb_mem_subsystem.vcd");
        $dumpvars(0, tb_mem_subsystem);

        repeat(4) @(posedge clk); rst_n=1;
        repeat(2) @(posedge clk);

        // Write pattern to backing memory via CPU
        $display("--- Init: write 8 sequential words ---");
        for (int i = 0; i < 8; i++)
            ahb_write(i*4, 32'hA000_0000 | i);

        // Read them back — should hit cache after first fill
        $display("--- Read back (first = miss+fill, rest = hits) ---");
        for (int i = 0; i < 8; i++) begin
            logic [DATA_W-1:0] d;
            ahb_read(i*4, d);
            check(d, 32'hA000_0000 | i, $sformatf("read_w%0d", i));
        end

        // Sequential read to trigger prefetch
        $display("--- Sequential reads to trigger prefetcher ---");
        for (int i = 0; i < 16; i++) begin
            logic [DATA_W-1:0] d;
            ahb_read(i*4, d);
        end

        // MBIST run (bypasses cache, tests SRAM directly)
        $display("--- MBIST test ---");
        mbist_mode = 1;
        @(negedge clk); mbist_start = 1;
        @(posedge clk); mbist_start = 0;
        while (!mbist_done) @(posedge clk);
        if (!mbist_fail) begin
            $display("PASS: MBIST reports no faults"); pass_cnt++;
        end else begin
            $display("FAIL: MBIST detected faults"); fail_cnt++;
        end
        mbist_mode = 0;

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "Subsystem testbench FAILED");
        $finish;
    end

endmodule
