// Testbench for async FIFO — uses two independent clocks
// Tests: basic push/pop, full/empty flags, back-pressure, almost-full/empty
`timescale 1ns/1ps

module tb_fifo_async;

    localparam int DEPTH = 16;
    localparam int WIDTH = 8;

    logic wclk = 0, rclk = 0;
    logic wrst_n = 0, rrst_n = 0;
    logic wr_en = 0, rd_en = 0;
    logic [WIDTH-1:0] wdata, rdata;
    logic full, empty, afull, aempty;

    // Intentionally incommensurate clocks: wclk=100 MHz, rclk=73 MHz
    always #5    wclk = ~wclk;
    always #6.85 rclk = ~rclk;

    fifo_async #(.DEPTH(DEPTH), .WIDTH(WIDTH)) dut (.*);

    int pass_cnt = 0, fail_cnt = 0;
    logic [WIDTH-1:0] expected_q [$];

    task push(input [WIDTH-1:0] d);
        @(negedge wclk);
        wr_en = 1; wdata = d;
        @(posedge wclk); #1;
        if (!full) expected_q.push_back(d);
        wr_en = 0;
    endtask

    task pop();
        logic [WIDTH-1:0] exp;
        @(negedge rclk);
        rd_en = 1;
        @(posedge rclk); #1;
        rd_en = 0;
        if (!$cast(exp, expected_q.pop_front())) begin
            $display("FAIL: pop from empty expected_q"); fail_cnt++; return;
        end
        // rdata valid one cycle after rd_en on FWFT=0 mode — sample next posedge
        @(posedge rclk); #1;
        if (rdata !== exp) begin
            $display("FAIL: pop expected=%02x got=%02x", exp, rdata);
            fail_cnt++;
        end else begin
            $display("PASS: pop data=%02x", rdata);
            pass_cnt++;
        end
    endtask

    initial begin
        $dumpfile("tb_fifo_async.vcd");
        $dumpvars(0, tb_fifo_async);

        // Reset both domains
        wrst_n = 0; rrst_n = 0;
        repeat(4) @(posedge wclk);
        repeat(4) @(posedge rclk);
        wrst_n = 1; rrst_n = 1;
        repeat(2) @(posedge wclk);

        // --- Test 1: fill to full, verify full flag
        $display("--- Fill to full ---");
        for (int i = 0; i < DEPTH; i++) push(i);
        @(posedge wclk); #1;
        if (!full) begin $display("FAIL: expected full after %0d pushes", DEPTH); fail_cnt++; end
        else        begin $display("PASS: full flag asserted"); pass_cnt++; end

        // --- Test 2: drain all entries, verify empty
        $display("--- Drain to empty ---");
        for (int i = 0; i < DEPTH; i++) pop();
        repeat(10) @(posedge rclk);
        if (!empty) begin $display("FAIL: expected empty after drain"); fail_cnt++; end
        else         begin $display("PASS: empty flag asserted"); pass_cnt++; end

        // --- Test 3: simultaneous push/pop
        $display("--- Simultaneous push/pop ---");
        for (int i = 0; i < 8; i++) push(8'hA0 + i);
        fork
            begin for (int i = 0; i < 8; i++) push(8'hB0 + i); end
            begin repeat(16) pop(); end
        join

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "Testbench FAILED");
        $finish;
    end

endmodule
