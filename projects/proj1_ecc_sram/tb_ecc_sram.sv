// ECC SRAM testbench — tests encode/decode correctness + single/double error injection
`timescale 1ns/1ps

module tb_ecc_sram;

    localparam int DEPTH = 64;

    logic        clk = 0, ce_n = 1, we_n = 1;
    logic [$clog2(DEPTH)-1:0] addr = 0;
    logic [63:0] din = 0, dout;
    logic        sec, ded;
    logic        inject_en = 0;
    logic [71:0] inject_mask = '0;

    ecc_sram #(.DEPTH(DEPTH)) dut (.*);
    always #5 clk = ~clk;

    int pass_cnt=0, fail_cnt=0;

    task write64(input [$clog2(DEPTH)-1:0] a, input [63:0] d);
        @(negedge clk); ce_n=0; we_n=0; addr=a; din=d;
        @(posedge clk); #1; ce_n=1; we_n=1;
    endtask

    task read64(input [$clog2(DEPTH)-1:0] a);
        @(negedge clk); ce_n=0; we_n=1; addr=a;
        @(posedge clk); #1; ce_n=1;
    endtask

    task check_data(input [63:0] exp, input logic exp_sec, exp_ded, input string msg);
        @(negedge clk);  // let dout settle
        if (dout !== exp || sec !== exp_sec || ded !== exp_ded) begin
            $display("FAIL [%s] data exp=%016x got=%016x sec=%b/%b ded=%b/%b",
                msg, exp, dout, exp_sec, sec, exp_ded, ded);
            fail_cnt++;
        end else begin
            $display("PASS [%s]", msg);
            pass_cnt++;
        end
    endtask

    initial begin
        $dumpfile("tb_ecc_sram.vcd");
        $dumpvars(0, tb_ecc_sram);

        @(posedge clk);

        // --- Test 1: clean write/read (no errors)
        $display("--- Test 1: clean read/write ---");
        for (int i = 0; i < 8; i++)
            write64(i, 64'hDEAD_BEEF_0000_0000 | i);
        for (int i = 0; i < 8; i++) begin
            read64(i);
            check_data(64'hDEAD_BEEF_0000_0000 | i, 0, 0, $sformatf("clean_rd[%0d]", i));
        end

        // --- Test 2: single-bit error injection → SEC should correct it
        $display("--- Test 2: single-bit error (SEC) ---");
        write64(10, 64'hCAFE_CAFE_CAFE_CAFE);
        inject_en   = 1;
        inject_mask = 72'h1;   // flip bit 0 of codeword (a parity bit)
        read64(10);
        check_data(64'hCAFE_CAFE_CAFE_CAFE, 1, 0, "sec_parity_bit");
        inject_en = 0;

        // Flip a data bit
        inject_en   = 1;
        inject_mask = 72'h4;   // bit 2 (position 3 in codeword = data bit)
        read64(10);
        check_data(64'hCAFE_CAFE_CAFE_CAFE, 1, 0, "sec_data_bit");
        inject_en = 0;

        // --- Test 3: double-bit error → DED flag, data uncorrectable
        $display("--- Test 3: double-bit error (DED) ---");
        write64(20, 64'hAAAA_BBBB_CCCC_DDDD);
        inject_en   = 1;
        inject_mask = 72'h3;   // flip bits 0 and 1
        read64(20);
        @(negedge clk);
        if (!ded) begin $display("FAIL: DED not asserted on double error"); fail_cnt++; end
        else begin $display("PASS: DED correctly detected"); pass_cnt++; end
        inject_en = 0;

        // --- Test 4: all-zeros and all-ones data
        $display("--- Test 4: boundary data values ---");
        write64(30, 64'h0); read64(30); check_data(64'h0, 0, 0, "all_zeros");
        write64(31, 64'hFFFF_FFFF_FFFF_FFFF); read64(31); check_data(64'hFFFF_FFFF_FFFF_FFFF, 0, 0, "all_ones");

        $display("\n=== Result: %0d PASS, %0d FAIL ===", pass_cnt, fail_cnt);
        if (fail_cnt != 0) $fatal(1, "ECC testbench FAILED");
        $finish;
    end

endmodule
