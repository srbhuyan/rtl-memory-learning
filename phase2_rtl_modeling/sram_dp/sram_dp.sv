// Synchronous True Dual-Port SRAM with read-write bypass
// Port A and Port B are fully independent with separate clocks.
// Bypass: if both ports target the same address simultaneously (portA write + portB read),
//         the NEW data is forwarded to portB's output without waiting a cycle.
//         This prevents the "read-old-data" hazard common in dual-port designs.
`timescale 1ns/1ps

module sram_dp #(
    parameter int DEPTH   = 1024,
    parameter int WIDTH   = 32,
    parameter int N_BYTES = WIDTH / 8,
    // "BYPASS" | "NO_BYPASS" | "X_ON_CONFLICT" (use X_ON_CONFLICT to surface RTL bugs in TB)
    parameter     CONFLICT_MODE = "BYPASS"
) (
    // Port A
    input  logic                     clk_a,
    input  logic                     ce_a,
    input  logic                     we_a,
    input  logic [N_BYTES-1:0]       ben_a,   // byte-enable, active-high
    input  logic [$clog2(DEPTH)-1:0] addr_a,
    input  logic [WIDTH-1:0]         din_a,
    output logic [WIDTH-1:0]         dout_a,
    // Port B
    input  logic                     clk_b,
    input  logic                     ce_b,
    input  logic                     we_b,
    input  logic [N_BYTES-1:0]       ben_b,
    input  logic [$clog2(DEPTH)-1:0] addr_b,
    input  logic [WIDTH-1:0]         din_b,
    output logic [WIDTH-1:0]         dout_b
);

    logic [WIDTH-1:0] mem [0:DEPTH-1];

    // ---- Port A ----------------------------------------------------------------
    always_ff @(posedge clk_a) begin
        if (ce_a) begin
            if (we_a) begin
                for (int b = 0; b < N_BYTES; b++)
                    if (ben_a[b]) mem[addr_a][b*8 +: 8] <= din_a[b*8 +: 8];
            end else begin
                dout_a <= mem[addr_a];
            end
        end
    end

    // ---- Port B ----------------------------------------------------------------
    always_ff @(posedge clk_b) begin
        if (ce_b) begin
            if (we_b) begin
                for (int b = 0; b < N_BYTES; b++)
                    if (ben_b[b]) mem[addr_b][b*8 +: 8] <= din_b[b*8 +: 8];
            end else begin
                // Conflict detection: portA is writing to the same address this cycle
                if ((CONFLICT_MODE == "BYPASS") && ce_a && we_a && (addr_a == addr_b)) begin
                    // Forward portA write data byte-by-byte (respecting portA byte enables)
                    for (int b = 0; b < N_BYTES; b++) begin
                        if (ben_a[b])
                            dout_b[b*8 +: 8] <= din_a[b*8 +: 8];
                        else
                            dout_b[b*8 +: 8] <= mem[addr_b][b*8 +: 8];
                    end
                end else if ((CONFLICT_MODE == "X_ON_CONFLICT") && ce_a && we_a && (addr_a == addr_b)) begin
                    dout_b <= 'x;
                end else begin
                    dout_b <= mem[addr_b];
                end
            end
        end
    end

    initial begin
        for (int i = 0; i < DEPTH; i++) mem[i] = '0;
    end

endmodule
