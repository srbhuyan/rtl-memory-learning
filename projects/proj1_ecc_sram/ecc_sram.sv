// ECC-protected SRAM — wraps a 72-bit wide SRAM with SECDED encode/decode
// On write: encode 64-bit data → 72-bit codeword → store
// On read:  load 72-bit codeword → decode → 64-bit data + error flags
// Error injection: inject_en + inject_mask flips bits in the stored codeword
//                  to simulate hardware faults for verification
`timescale 1ns/1ps

module ecc_sram #(
    parameter int DEPTH = 256
) (
    input  logic             clk,
    input  logic             ce_n,
    input  logic             we_n,
    input  logic [$clog2(DEPTH)-1:0] addr,
    input  logic [63:0]      din,
    output logic [63:0]      dout,
    output logic             sec,         // single error corrected this read
    output logic             ded,         // double error detected this read
    // Fault injection (simulation only)
    input  logic             inject_en,
    input  logic [71:0]      inject_mask  // bits to flip in codeword
);

    logic [71:0] codeword_in, codeword_stored, codeword_read;

    // ---- Encode on write -------------------------------------------------------
    ecc_encode u_enc (.data_in(din), .codeword(codeword_in));

    // ---- SRAM (72-bit wide) ----------------------------------------------------
    sram_sp #(.DEPTH(DEPTH), .WIDTH(72), .N_BYTES(9)) u_sram (
        .clk   (clk),
        .ce_n  (ce_n),
        .we_n  (we_n),
        .ben_n ('0),     // all bytes always written together
        .addr  (addr),
        .din   (codeword_in),
        .dout  (codeword_stored)
    );

    // ---- Fault injection -------------------------------------------------------
    assign codeword_read = inject_en ? (codeword_stored ^ inject_mask) : codeword_stored;

    // ---- Decode on read --------------------------------------------------------
    ecc_decode u_dec (.codeword(codeword_read), .data_out(dout), .sec(sec), .ded(ded));

endmodule
