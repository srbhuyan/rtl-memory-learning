// Synchronous single-port SRAM with byte enables
// Synthesizes to block RAM on FPGAs; use as behavioral model for ASIC macro verification
`timescale 1ns/1ps

module sram_sp #(
    parameter  int DEPTH   = 1024,       // number of words
    parameter  int WIDTH   = 32,         // bits per word
    parameter  int N_BYTES = WIDTH / 8   // byte-enable lanes (WIDTH must be byte-aligned)
) (
    input  logic                  clk,
    input  logic                  ce_n,   // chip enable, active-low
    input  logic                  we_n,   // write enable, active-low
    input  logic [N_BYTES-1:0]    ben_n,  // byte enables, active-low (1 lane per byte)
    input  logic [$clog2(DEPTH)-1:0] addr,
    input  logic [WIDTH-1:0]      din,
    output logic [WIDTH-1:0]      dout
);

    // Registered-output model: dout valid one cycle after read address
    logic [WIDTH-1:0] mem [0:DEPTH-1];

    always_ff @(posedge clk) begin
        if (!ce_n) begin
            if (!we_n) begin
                // Write: each byte lane independently
                for (int b = 0; b < N_BYTES; b++) begin
                    if (!ben_n[b])
                        mem[addr][b*8 +: 8] <= din[b*8 +: 8];
                end
            end else begin
                dout <= mem[addr];
            end
        end
    end

    // Simulation-only: initialise to 0 to prevent X-propagation on first read
    initial begin
        for (int i = 0; i < DEPTH; i++) mem[i] = '0;
    end

endmodule
