// Synchronous ROM — infers LUT or BRAM depending on synthesizer
// Loaded from $readmemh at elaboration; content is immutable after that
`timescale 1ns/1ps

module rom_sync #(
    parameter int DEPTH    = 256,
    parameter int WIDTH    = 32,
    parameter     HEX_FILE = ""   // path to .hex init file; empty → all zeros
) (
    input  logic                     clk,
    input  logic                     en,
    input  logic [$clog2(DEPTH)-1:0] addr,
    output logic [WIDTH-1:0]         dout
);

    logic [WIDTH-1:0] mem [0:DEPTH-1];

    initial begin
        for (int i = 0; i < DEPTH; i++) mem[i] = '0;
        if (HEX_FILE != "")
            $readmemh(HEX_FILE, mem);
    end

    always_ff @(posedge clk) begin
        if (en)
            dout <= mem[addr];
    end

endmodule
