// Self-checking testbench for direct-mapped write-back cache
// Tests: read hit, write hit, read miss (clean), read miss (dirty evict), write miss (allocate)
`timescale 1ns/1ps

module tb_cache_dm;

    localparam int ADDR_W  = 16;
    localparam int DATA_W  = 32;
    localparam int LINE_W  = 128;
    localparam int N_SETS  = 16;
    localparam int OFFSET_W = $clog2(LINE_W/8);     // 4
    localparam int INDEX_W  = $clog2(N_SETS);        // 4

    logic             clk = 0, rst_n = 0;
    logic             cpu_req = 0, cpu_rnw = 1;
    logic [ADDR_W-1:0] cpu_addr = 0;
    logic [DATA_W-1:0] cpu_wdata = 0;
    logic [DATA_W-1:0] cpu_rdata;
    logic             cpu_valid, cpu_stall;
    logic             mem_req, mem_rnw;
    logic [ADDR_W-1:0] mem_addr;
    logic [LINE_W-1:0] mem_wdata;
    logic [LINE_W-1:0] mem_rdata = '0;
    logic             mem_valid = 0, mem_ready = 0;

    cache_dm #(.ADDR_W(ADDR_W), .DATA_W(DATA_W), .LINE_W(LINE_W), .N_SETS(N_SETS)) dut (.*);

    always #5 clk = ~clk;

    int pass_cnt = 0, fail_cnt = 0;

    // ---- Simple main memory model (512 bytes) ----------------------------------
    logic [7:0] main_mem [0:65535];

    initial for (int i = 0; i < 65536; i++) main_mem[i] = i[7:0];

    // ---- Memory response task --------------------------------------------------
    // Runs in background, responds to mem_req
    always @(posedge clk) begin
        mem_valid <= 0;
        mem_ready <= 0;
        if (mem_req) begin
            repeat(3) @(posedge clk);  // 3-cycle memory latency
            mem_ready <= 1;
            if (mem_rnw) begin
                // Load line from main_mem
                for (int b = 0; b < LINE_W/8; b++)
                    mem_rdata[b*8 +: 8] <= main_mem[mem_addr + b];
            end else begin
                // Store line to main_mem
                for (int b = 0; b < LINE_W/8; b++)
                    main_mem[mem_addr + b] <= mem_wdata[b*8 +: 8];
            end
            @(posedge clk);
            mem_valid <= 1;
            mem_ready <= 1;
            @(posedge clk);
            mem_valid <= 0;
            mem_ready <= 0;
        end
    end

    // ---- CPU transaction -------------------------------------------------------
    task cpu_read(input [ADDR_W-1:0] a, output [DATA_W-1:0] d);
        @(negedge clk);
        cpu_req = 1; cpu_rnw = 1; cpu_addr = a;
        @(posedge clk);
        cpu_req = 0;
        while (!cpu_valid) @(posedge clk);
        d = cpu_rdata;
        @(negedge clk);
    endtask

    task cpu_write(input [ADDR_W-1:0] a, input [DATA_W-1:0] d);
        @(negedge clk);
        cpu_req = 1; cpu_rnw = 0; cpu_addr = a; cpu_wdata = d;
        @(posedge clk);
        cpu_req = 0;
        while (!cpu_valid) @(posedge clk);
        @(negedge clk);
    endtask

    task check_read(input [ADDR_W-1:0] a, input [DATA_W-1:0] exp, input string msg);
        logic [DATA_W-1:0] got;
        cpu_read(a, got);
        if (got !== exp) begin
            $display("FAIL [%s] addr=%04x expected=%08x got=%08x", msg, a, exp, got);
            fail_cnt++;
        end else begin
            $display("PASS [%s] data=%08x", msg, got);
            pass_cnt++;
        end
    endtask

    // ---- Tests -----------------------------------------------------------------
    initial begin
        $dumpfile("tb_cache_dm.vcd");
        $dumpvars(0, tb_cache_dm);

        @(posedge clk); rst_n = 1;
        repeat(2) @(posedge clk);

        // Test 1: Read miss → fill → hit on second access
        $display("--- Test 1: read miss + fill ---");
        check_read(16'h0000, 32'h03020100, "first_read_miss");
        check_read(16'h0000, 32'h03020100, "second_read_hit");

        // Test 2: Write hit — modify then read back
        $display("--- Test 2: write hit ---");
        cpu_write(16'h0000, 32'hDEAD_BEEF);
        check_read(16'h0000, 32'hDEAD_BEEF, "write_hit_readback");

        // Test 3: Conflict miss — same index, different tag forces eviction
        // Address 0x1000 maps to same set index as 0x0000 (index bits overlap)
        $display("--- Test 3: conflict miss + dirty eviction ---");
        check_read(16'h1000, 32'h03020100, "conflict_miss_evict");

        // Test 4: Write miss → allocate → verify
        $display("--- Test 4: write miss + allocate ---");
        cpu_write(16'h0100, 32'hCAFE_0001);
        check_read(16'h0100, 32'hCAFE_0001, "write_alloc_readback");

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "Testbench FAILED");
        $finish;
    end

endmodule
