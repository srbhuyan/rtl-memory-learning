// Self-checking testbench for sram_sp
// Tests: sequential write/read, byte-enable masking, boundary addresses
`timescale 1ns/1ps

module tb_sram_sp;

    // ------------------------------------------------------------------ DUT params
    localparam int DEPTH   = 64;
    localparam int WIDTH   = 32;
    localparam int N_BYTES = WIDTH / 8;
    localparam int ALEN    = $clog2(DEPTH);

    // ------------------------------------------------------------------ signals
    logic                 clk   = 0;
    logic                 ce_n  = 1;
    logic                 we_n  = 1;
    logic [N_BYTES-1:0]   ben_n = '0;
    logic [ALEN-1:0]      addr  = '0;
    logic [WIDTH-1:0]     din   = '0;
    logic [WIDTH-1:0]     dout;

    // ------------------------------------------------------------------ DUT
    sram_sp #(.DEPTH(DEPTH), .WIDTH(WIDTH)) dut (.*);

    always #5 clk = ~clk;   // 100 MHz

    // ------------------------------------------------------------------ tasks
    int pass_cnt = 0, fail_cnt = 0;

    task write_word(input [ALEN-1:0] a, input [WIDTH-1:0] d, input [N_BYTES-1:0] ben = '0);
        @(negedge clk);
        ce_n  = 0; we_n = 0;
        addr  = a; din  = d; ben_n = ben;
        @(posedge clk); #1;
        ce_n  = 1; we_n = 1;
    endtask

    task read_word(input [ALEN-1:0] a);
        @(negedge clk);
        ce_n = 0; we_n = 1;
        addr = a;
        @(posedge clk); #1;  // dout valid this edge
        ce_n = 1;
    endtask

    task check(input [WIDTH-1:0] expected, input string msg);
        // dout is registered — read_word already waited one cycle
        if (dout !== expected) begin
            $display("FAIL [%s] expected=%08x got=%08x", msg, expected, dout);
            fail_cnt++;
        end else begin
            $display("PASS [%s] data=%08x", msg, dout);
            pass_cnt++;
        end
    endtask

    // ------------------------------------------------------------------ test
    initial begin
        $dumpfile("tb_sram_sp.vcd");
        $dumpvars(0, tb_sram_sp);

        // --- Test 1: full-word write/read across all addresses
        for (int i = 0; i < DEPTH; i++)
            write_word(i, i * 32'hDEAD_0001);

        for (int i = 0; i < DEPTH; i++) begin
            read_word(i);
            @(negedge clk); // extra cycle so dout settles
            check(i * 32'hDEAD_0001, $sformatf("seq_rd[%0d]", i));
        end

        // --- Test 2: byte-enable — write only byte 1 of address 0
        write_word(0, 32'hFFFF_FFFF);        // fill word
        write_word(0, 32'h00AA_0000, 4'b1101); // ben_n=1101 → only byte[1] enabled (active-low)
        read_word(0);
        @(negedge clk);
        check(32'hFFAA_FFFF, "byte_enable_b1");

        // --- Test 3: boundary address
        write_word(DEPTH-1, 32'hCAFE_BABE);
        read_word(DEPTH-1);
        @(negedge clk);
        check(32'hCAFE_BABE, "boundary_addr");

        // ------------------------------------------------------------------ report
        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "Testbench FAILED");
        $finish;
    end

endmodule
