// Memory Built-In Self-Test (MBIST) — March C- algorithm
//
// March C- sequence (N = number of words):
//   M0: ↑ { w0 }           write 0 to all, ascending
//   M1: ↑ { r0, w1 }       read 0, write 1, ascending
//   M2: ↑ { r1, w0 }       read 1, write 0, ascending
//   M3: ↓ { r0, w1 }       read 0, write 1, descending
//   M4: ↓ { r1, w0 }       read 1, write 0, descending
//   M5: ↓ { r0 }           read 0 from all, descending
//
// Detects: SAF (stuck-at fault), TF (transition fault), AF (addressing fault),
//          CF (coupling fault) — the most common fault models.
//
// This engine takes control of the SRAM during test.
// Outputs: done=1 when test completes. fail=1 if any read mismatch.
`timescale 1ns/1ps

module mbist_engine #(
    parameter int MEM_DEPTH = 1024,
    parameter int MEM_WIDTH = 32,
    parameter int ADDR_W    = $clog2(MEM_DEPTH)
) (
    input  logic             clk,
    input  logic             rst_n,
    input  logic             start,          // pulse to begin MBIST

    // SRAM control (bypasses normal logic during test)
    output logic             mbist_ce_n,
    output logic             mbist_we_n,
    output logic [ADDR_W-1:0] mbist_addr,
    output logic [MEM_WIDTH-1:0] mbist_wdata,
    input  logic [MEM_WIDTH-1:0] mbist_rdata,

    output logic             done,
    output logic             fail,
    output logic [ADDR_W-1:0] fail_addr,     // first failing address
    output logic [MEM_WIDTH-1:0] fail_expected,
    output logic [MEM_WIDTH-1:0] fail_got
);

    typedef enum logic [3:0] {
        S_IDLE,
        // March elements
        S_M0_W0,   // ↑ write 0
        S_M1_R,    // ↑ read 0
        S_M1_W1,   // ↑ write 1
        S_M2_R,    // ↑ read 1
        S_M2_W0,   // ↑ write 0
        S_M3_R,    // ↓ read 0
        S_M3_W1,   // ↓ write 1
        S_M4_R,    // ↓ read 1
        S_M4_W0,   // ↓ write 0
        S_M5_R,    // ↓ read 0
        S_DONE
    } state_t;

    state_t       state;
    logic [ADDR_W:0] addr_r;    // extra bit for boundary detection
    logic            dir_up;    // 1=ascending, 0=descending
    logic [MEM_WIDTH-1:0] expected;

    wire [ADDR_W-1:0] cur_addr = addr_r[ADDR_W-1:0];
    wire addr_at_end = dir_up  ? (addr_r == MEM_DEPTH - 1)
                                : (addr_r == 0);

    task automatic bump_addr();
        if (dir_up) addr_r <= addr_r + 1;
        else        addr_r <= addr_r - 1;
    endtask

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state    <= S_IDLE;
            done     <= 0; fail <= 0;
            mbist_ce_n <= 1; mbist_we_n <= 1;
        end else begin
            mbist_ce_n <= 1;
            mbist_we_n <= 1;

            case (state)
                S_IDLE: begin
                    done  <= 0; fail  <= 0;
                    if (start) begin
                        addr_r  <= '0;
                        dir_up  <= 1;
                        state   <= S_M0_W0;
                    end
                end

                // M0: ↑ write 0 to all addresses
                S_M0_W0: begin
                    mbist_ce_n  <= 0;
                    mbist_we_n  <= 0;
                    mbist_addr  <= cur_addr;
                    mbist_wdata <= '0;
                    if (addr_at_end) begin addr_r <= '0; dir_up <= 1; state <= S_M1_R; end
                    else bump_addr();
                end

                // M1: ↑ read 0
                S_M1_R: begin
                    mbist_ce_n <= 0; mbist_we_n <= 1;
                    mbist_addr <= cur_addr;
                    expected   <= '0;
                    state      <= S_M1_W1;
                end
                S_M1_W1: begin
                    // Check previous read result
                    if (!fail && (mbist_rdata !== expected)) begin
                        fail         <= 1;
                        fail_addr    <= cur_addr;
                        fail_expected <= expected;
                        fail_got     <= mbist_rdata;
                    end
                    mbist_ce_n  <= 0; mbist_we_n <= 0;
                    mbist_addr  <= cur_addr;
                    mbist_wdata <= '1;
                    if (addr_at_end) begin addr_r <= '0; dir_up <= 1; state <= S_M2_R; end
                    else begin bump_addr(); state <= S_M1_R; end
                end

                // M2: ↑ read 1
                S_M2_R: begin
                    mbist_ce_n <= 0; mbist_we_n <= 1;
                    mbist_addr <= cur_addr;
                    expected   <= '1;
                    state      <= S_M2_W0;
                end
                S_M2_W0: begin
                    if (!fail && (mbist_rdata !== expected)) begin
                        fail <= 1; fail_addr <= cur_addr;
                        fail_expected <= expected; fail_got <= mbist_rdata;
                    end
                    mbist_ce_n  <= 0; mbist_we_n <= 0;
                    mbist_addr  <= cur_addr;
                    mbist_wdata <= '0;
                    if (addr_at_end) begin
                        addr_r <= MEM_DEPTH - 1; dir_up <= 0; state <= S_M3_R;
                    end else begin bump_addr(); state <= S_M2_R; end
                end

                // M3: ↓ read 0
                S_M3_R: begin
                    mbist_ce_n <= 0; mbist_we_n <= 1;
                    mbist_addr <= cur_addr;
                    expected   <= '0;
                    state      <= S_M3_W1;
                end
                S_M3_W1: begin
                    if (!fail && (mbist_rdata !== expected)) begin
                        fail <= 1; fail_addr <= cur_addr;
                        fail_expected <= expected; fail_got <= mbist_rdata;
                    end
                    mbist_ce_n  <= 0; mbist_we_n <= 0;
                    mbist_addr  <= cur_addr;
                    mbist_wdata <= '1;
                    if (addr_at_end) begin
                        addr_r <= MEM_DEPTH - 1; dir_up <= 0; state <= S_M4_R;
                    end else begin bump_addr(); state <= S_M3_R; end
                end

                // M4: ↓ read 1
                S_M4_R: begin
                    mbist_ce_n <= 0; mbist_we_n <= 1;
                    mbist_addr <= cur_addr;
                    expected   <= '1;
                    state      <= S_M4_W0;
                end
                S_M4_W0: begin
                    if (!fail && (mbist_rdata !== expected)) begin
                        fail <= 1; fail_addr <= cur_addr;
                        fail_expected <= expected; fail_got <= mbist_rdata;
                    end
                    mbist_ce_n  <= 0; mbist_we_n <= 0;
                    mbist_addr  <= cur_addr;
                    mbist_wdata <= '0;
                    if (addr_at_end) begin
                        addr_r <= MEM_DEPTH - 1; dir_up <= 0; state <= S_M5_R;
                    end else begin bump_addr(); state <= S_M4_R; end
                end

                // M5: ↓ read 0
                S_M5_R: begin
                    mbist_ce_n <= 0; mbist_we_n <= 1;
                    mbist_addr <= cur_addr;
                    expected   <= '0;
                    if (addr_at_end) state <= S_DONE;
                    else begin
                        // Check the read we just issued (registered output: 1 cycle lag)
                        if (!fail && cur_addr < MEM_DEPTH - 1 && (mbist_rdata !== '0)) begin
                            fail <= 1; fail_addr <= cur_addr + 1;
                            fail_expected <= '0; fail_got <= mbist_rdata;
                        end
                        bump_addr();
                    end
                end

                S_DONE: begin
                    done <= 1;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
