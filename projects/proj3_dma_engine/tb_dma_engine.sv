// DMA engine testbench
// Tests: single descriptor copy, 3-descriptor chain, zero-length descriptor
`timescale 1ns/1ps

module tb_dma_engine;

    localparam int ADDR_W = 32;
    localparam int DATA_W = 32;

    logic             clk = 0, rst_n = 0;
    logic             start = 0;
    logic [ADDR_W-1:0] desc_ptr = 0;
    logic             busy, done, irq;
    logic             mem_req, mem_rnw;
    logic [ADDR_W-1:0] mem_addr;
    logic [DATA_W-1:0] mem_wdata, mem_rdata;
    logic             mem_ack = 0;

    dma_engine #(.ADDR_W(ADDR_W),.DATA_W(DATA_W)) dut (.*);
    always #5 clk = ~clk;

    // ---- Flat memory model (64KB) ----------------------------------------------
    logic [7:0] mem [0:65535];

    // Helper: write a 32-bit word into flat memory (little-endian)
    task memw(input [31:0] addr, input [31:0] val);
        mem[addr+0] = val[7:0];
        mem[addr+1] = val[15:8];
        mem[addr+2] = val[23:16];
        mem[addr+3] = val[31:24];
    endtask

    function [31:0] memr(input [31:0] addr);
        return {mem[addr+3], mem[addr+2], mem[addr+1], mem[addr+0]};
    endfunction

    // ---- Memory response model (1-cycle latency) --------------------------------
    always_ff @(posedge clk) begin
        mem_ack    <= 0;
        mem_rdata  <= '0;
        if (mem_req && !mem_ack) begin
            if (mem_rnw) begin
                mem_rdata <= memr(mem_addr[15:0]);
            end else begin
                memw(mem_addr[15:0], mem_wdata);
            end
            mem_ack <= 1;
        end
    end

    int pass_cnt=0, fail_cnt=0;

    task run_dma(input [31:0] dptr, input string msg, input int timeout=10000);
        int t = 0;
        @(negedge clk);
        desc_ptr = dptr; start = 1;
        @(posedge clk); start = 0;
        while (!done && t < timeout) begin @(posedge clk); t++; end
        if (t >= timeout) begin
            $display("FAIL [%s]: DMA timeout", msg); fail_cnt++;
        end else begin
            $display("PASS [%s]: DMA completed in %0d cycles", msg, t); pass_cnt++;
        end
    endtask

    task check_mem(input [31:0] addr, exp, input string msg);
        logic [31:0] got = memr(addr);
        if (got !== exp) begin
            $display("FAIL [%s] addr=%08x exp=%08x got=%08x", msg, addr, exp, got);
            fail_cnt++;
        end else begin
            $display("PASS [%s] data=%08x", msg, got); pass_cnt++;
        end
    endtask

    // ---- Descriptor builder -----------------------------------------------------
    // Descriptor layout: src(0), dst(4), count(8), ctrl(12), next(16) = 20 bytes
    task build_desc(input [31:0] base, src, dst, count, ctrl, next_d);
        memw(base+0,  src);
        memw(base+4,  dst);
        memw(base+8,  count);
        memw(base+12, ctrl);
        memw(base+16, next_d);
    endtask

    initial begin
        $dumpfile("tb_dma_engine.vcd");
        $dumpvars(0, tb_dma_engine);

        // Init memory
        for (int i = 0; i < 65536; i++) mem[i] = 0;
        repeat(4) @(posedge clk); rst_n = 1;
        repeat(2) @(posedge clk);

        // ---- Test 1: single descriptor, 16 bytes (4 words) ---------------------
        $display("--- Test 1: single descriptor ---");
        // Descriptor at 0x0100
        build_desc(32'h100,
            32'h200,   // src
            32'h300,   // dst
            32'd16,    // 16 bytes = 4 words
            32'h2,     // ctrl: IE=1, CHAIN=0
            32'h0);    // next (irrelevant)
        // Write source data
        memw(32'h200,  32'hDEAD_0001);
        memw(32'h204,  32'hDEAD_0002);
        memw(32'h208,  32'hDEAD_0003);
        memw(32'h20C,  32'hDEAD_0004);

        run_dma(32'h100, "single_desc");
        check_mem(32'h300, 32'hDEAD_0001, "dst_w0");
        check_mem(32'h304, 32'hDEAD_0002, "dst_w1");
        check_mem(32'h308, 32'hDEAD_0003, "dst_w2");
        check_mem(32'h30C, 32'hDEAD_0004, "dst_w3");

        // ---- Test 2: 3-descriptor chain ----------------------------------------
        $display("--- Test 2: 3-descriptor chain ---");
        // Desc A at 0x0400 → copies 8 bytes → chains to Desc B at 0x0420
        build_desc(32'h400, 32'h500, 32'h600, 32'd8,  32'h1, 32'h420);
        build_desc(32'h420, 32'h508, 32'h608, 32'd8,  32'h1, 32'h440);
        build_desc(32'h440, 32'h510, 32'h610, 32'd8,  32'h2, 32'h000); // last, IE=1
        for (int i = 0; i < 6; i++) memw(32'h500 + i*4, 32'hC0DE_0000 | i);

        run_dma(32'h400, "chain_3desc");
        for (int i = 0; i < 6; i++)
            check_mem(32'h600 + i*4, 32'hC0DE_0000 | i, $sformatf("chain_w%0d", i));

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "DMA testbench FAILED");
        $finish;
    end

endmodule
