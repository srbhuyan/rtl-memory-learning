// 2-core MESI coherence testbench
// Exercises: read-read sharing, write invalidation, M→S intervention, upgrade (S→M)
`timescale 1ns/1ps

module tb_mesi_2core;

    localparam int ADDR_W = 16;
    localparam int DATA_W = 32;
    localparam int LINE_W = 64;
    localparam int N_SETS = 8;

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    // ---- Core 0 signals --------------------------------------------------------
    logic             c0_req=0, c0_rnw=1;
    logic [ADDR_W-1:0] c0_addr=0;
    logic [DATA_W-1:0] c0_wdata=0, c0_rdata;
    logic             c0_valid, c0_stall;
    logic             c0_bus_req;
    logic [1:0]       c0_bus_cmd;
    logic [ADDR_W-1:0] c0_bus_addr;
    logic [LINE_W-1:0] c0_bus_wdata;

    // ---- Core 1 signals --------------------------------------------------------
    logic             c1_req=0, c1_rnw=1;
    logic [ADDR_W-1:0] c1_addr=0;
    logic [DATA_W-1:0] c1_wdata=0, c1_rdata;
    logic             c1_valid, c1_stall;
    logic             c1_bus_req;
    logic [1:0]       c1_bus_cmd;
    logic [ADDR_W-1:0] c1_bus_addr;
    logic [LINE_W-1:0] c1_bus_wdata;

    // ---- Simple bus arbiter (round-robin, 1 cycle grant) -----------------------
    logic c0_grant=0, c1_grant=0;
    logic bus_turn = 0;  // 0=prefer c0, 1=prefer c1

    always_ff @(posedge clk) begin
        c0_grant <= 0; c1_grant <= 0;
        if (c0_bus_req && !c1_bus_req)      c0_grant <= 1;
        else if (c1_bus_req && !c0_bus_req) c1_grant <= 1;
        else if (c0_bus_req && c1_bus_req) begin
            if (!bus_turn) begin c0_grant <= 1; bus_turn <= 1; end
            else           begin c1_grant <= 1; bus_turn <= 0; end
        end
    end

    // ---- Shared bus (winner drives) --------------------------------------------
    logic [1:0]        bus_cmd;
    logic [ADDR_W-1:0] bus_addr;
    logic [LINE_W-1:0] bus_wdata_out;
    assign bus_cmd      = c0_grant ? c0_bus_cmd  : c1_grant ? c1_bus_cmd  : '0;
    assign bus_addr     = c0_grant ? c0_bus_addr : c1_grant ? c1_bus_addr : '0;
    assign bus_wdata_out = c0_grant ? c0_bus_wdata: c1_grant ? c1_bus_wdata: '0;

    // ---- Main memory (simple 64KB) ---------------------------------------------
    logic [7:0] main_mem [0:65535];
    initial begin
        for (int i = 0; i < 65536; i++) main_mem[i] = i[7:0];
    end

    // Memory fill logic
    logic [LINE_W-1:0] mem_fill = '0;
    logic mem_fill_valid = 0;
    always_ff @(posedge clk) begin
        mem_fill_valid <= 0;
        if (bus_cmd == 1 || bus_cmd == 2) begin // BusRd or BusRdX
            repeat(2) @(posedge clk);
            for (int b = 0; b < LINE_W/8; b++)
                mem_fill[b*8+:8] <= main_mem[bus_addr + b];
            @(posedge clk);
            mem_fill_valid <= 1;
            @(posedge clk);
            mem_fill_valid <= 0;
        end
    end

    // ---- Snoop: each cache sees the other's bus activity -----------------------
    // c0 snoops c1's bus transactions and vice versa
    logic [1:0]        c0_snoop_cmd, c1_snoop_cmd;
    logic [ADDR_W-1:0] c0_snoop_addr, c1_snoop_addr;
    logic [LINE_W-1:0] c0_snoop_data, c1_snoop_data;
    logic              c0_snoop_valid, c1_snoop_valid;

    assign c0_snoop_cmd   = c1_grant ? c1_bus_cmd   : '0;
    assign c0_snoop_addr  = c1_bus_addr;
    assign c0_snoop_data  = c1_bus_wdata;
    assign c0_snoop_valid = c1_grant && (c1_bus_cmd == 3); // BusWB
    assign c1_snoop_cmd   = c0_grant ? c0_bus_cmd   : '0;
    assign c1_snoop_addr  = c0_bus_addr;
    assign c1_snoop_data  = c0_bus_wdata;
    assign c1_snoop_valid = c0_grant && (c0_bus_cmd == 3);

    // ---- DUT instances ---------------------------------------------------------
    mesi_cache #(.ADDR_W(ADDR_W),.DATA_W(DATA_W),.LINE_W(LINE_W),.N_SETS(N_SETS),.CORE_ID(0)) core0 (
        .clk(clk), .rst_n(rst_n),
        .cpu_req(c0_req), .cpu_rnw(c0_rnw), .cpu_addr(c0_addr),
        .cpu_wdata(c0_wdata), .cpu_rdata(c0_rdata),
        .cpu_valid(c0_valid), .cpu_stall(c0_stall),
        .bus_req(c0_bus_req), .bus_grant(c0_grant),
        .bus_cmd(c0_bus_cmd), .bus_addr(c0_bus_addr), .bus_wdata(c0_bus_wdata),
        .snoop_cmd(c0_snoop_cmd), .snoop_addr(c0_snoop_addr),
        .snoop_data(c0_snoop_data), .snoop_data_valid(c0_snoop_valid),
        .mem_fill_data(mem_fill), .mem_fill_valid(mem_fill_valid)
    );

    mesi_cache #(.ADDR_W(ADDR_W),.DATA_W(DATA_W),.LINE_W(LINE_W),.N_SETS(N_SETS),.CORE_ID(1)) core1 (
        .clk(clk), .rst_n(rst_n),
        .cpu_req(c1_req), .cpu_rnw(c1_rnw), .cpu_addr(c1_addr),
        .cpu_wdata(c1_wdata), .cpu_rdata(c1_rdata),
        .cpu_valid(c1_valid), .cpu_stall(c1_stall),
        .bus_req(c1_bus_req), .bus_grant(c1_grant),
        .bus_cmd(c1_bus_cmd), .bus_addr(c1_bus_addr), .bus_wdata(c1_bus_wdata),
        .snoop_cmd(c1_snoop_cmd), .snoop_addr(c1_snoop_addr),
        .snoop_data(c1_snoop_data), .snoop_data_valid(c1_snoop_valid),
        .mem_fill_data(mem_fill), .mem_fill_valid(mem_fill_valid)
    );

    // ---- Helpers ---------------------------------------------------------------
    int pass_cnt=0, fail_cnt=0;

    task c0_read(input [ADDR_W-1:0] a, output [DATA_W-1:0] d);
        @(negedge clk); c0_req=1; c0_rnw=1; c0_addr=a;
        @(posedge clk); c0_req=0;
        while (!c0_valid) @(posedge clk);
        d = c0_rdata;
        @(negedge clk);
    endtask

    task c1_read(input [ADDR_W-1:0] a, output [DATA_W-1:0] d);
        @(negedge clk); c1_req=1; c1_rnw=1; c1_addr=a;
        @(posedge clk); c1_req=0;
        while (!c1_valid) @(posedge clk);
        d = c1_rdata;
        @(negedge clk);
    endtask

    task c0_write(input [ADDR_W-1:0] a, input [DATA_W-1:0] d);
        @(negedge clk); c0_req=1; c0_rnw=0; c0_addr=a; c0_wdata=d;
        @(posedge clk); c0_req=0;
        while (!c0_valid) @(posedge clk);
        @(negedge clk);
    endtask

    task check(input [DATA_W-1:0] got, exp, input string msg);
        if (got !== exp) begin $display("FAIL [%s] exp=%08x got=%08x", msg, exp, got); fail_cnt++; end
        else             begin $display("PASS [%s] data=%08x", msg, got); pass_cnt++; end
    endtask

    // ---- Tests -----------------------------------------------------------------
    initial begin
        $dumpfile("tb_mesi_2core.vcd");
        $dumpvars(0, tb_mesi_2core);

        repeat(4) @(posedge clk); rst_n = 1;
        repeat(2) @(posedge clk);

        // Test 1: Both cores read same address → both get S state
        $display("--- Test 1: read-read sharing (I→E→S) ---");
        begin
            logic [DATA_W-1:0] d0, d1;
            c0_read(16'h0000, d0);
            c1_read(16'h0000, d1);
            check(d0, d1, "both_cores_same_data");
        end

        // Test 2: Core 0 writes → invalidates core1's S copy
        $display("--- Test 2: write invalidation (S→M, other→I) ---");
        c0_write(16'h0000, 32'hDEAD_C0DE);
        begin
            logic [DATA_W-1:0] d;
            c1_read(16'h0000, d);  // must fetch new value from core0 (intervention)
            check(d, 32'hDEAD_C0DE, "c1_sees_c0_write");
        end

        // Test 3: Core 1 upgrades (S→M)
        $display("--- Test 3: upgrade S→M ---");
        begin
            logic [DATA_W-1:0] d;
            c1_read(16'h0010, d);   // c1 gets E
            c0_read(16'h0010, d);   // c0 reads → both go to S
            c0_write(16'h0010, 32'hCAFE_0010);  // upgrade c0: S→M, invalidate c1
            c1_read(16'h0010, d);
            check(d, 32'hCAFE_0010, "upgrade_sm");
        end

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "MESI testbench FAILED");
        $finish;
    end

endmodule
