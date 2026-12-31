// SECDED (Single-Error Correct, Double-Error Detect) for 64-bit data
//
// Uses an extended Hamming code: 64 data bits + 7 parity bits + 1 overall parity bit = 72 bits
// Parity bit positions: 1,2,4,8,16,32,64 (powers of 2 in 1-indexed codeword)
// Overall parity bit (p0) covers all 72 bits — detects double errors (but can't correct them).
//
// Encoding:
//   - Insert data bits at non-power-of-2 positions in a 72-bit codeword
//   - Each parity bit pi covers all positions with bit i set in their index
//
// Decoding:
//   - Recompute syndrome S = XOR of positions of all 1-bits in the received codeword
//   - If S=0 and p0 OK → no error
//   - If S!=0 and p0 fails → single-bit error at position S → flip it
//   - If S!=0 and p0 OK → double-bit error (uncorrectable) → flag ded
`timescale 1ns/1ps

// ---- Encoder ------------------------------------------------------------------
module ecc_encode (
    input  logic [63:0] data_in,
    output logic [71:0] codeword   // [71:8]=data bits in codeword order, [7:1]=parity, [0]=overall
);
    // Map 64 data bits to non-power-of-2 positions in a 72-bit codeword (1-indexed)
    // Positions: 3,5,6,7,9,10,11,12,13,14,15,17..31,33..63,65..71 (skipping 1,2,4,8,16,32,64)
    logic [71:0] cw;  // 1-indexed → stored as [70:0] with cw[i] = position i+1

    // Fill data bits into non-parity positions
    function automatic [70:0] place_data(input [63:0] d);
        int di = 0;
        for (int pos = 1; pos <= 72; pos++) begin
            // Skip if pos is a power of 2 (parity positions) or pos=72 (overall parity)
            if ((pos & (pos-1)) != 0 && pos != 72) begin
                place_data[pos-1] = d[di];
                di++;
            end else begin
                place_data[pos-1] = 0;
            end
        end
    endfunction

    always_comb begin
        cw = {1'b0, place_data(data_in)};

        // Compute each Hamming parity bit (even parity)
        for (int p = 0; p < 7; p++) begin
            automatic int pbit_pos = (1 << p);  // 1,2,4,8,16,32,64
            cw[pbit_pos-1] = 0;
            for (int pos = 1; pos <= 71; pos++) begin
                if ((pos & pbit_pos) != 0 && pos != pbit_pos)
                    cw[pbit_pos-1] ^= cw[pos-1];
            end
        end

        // Overall parity bit (position 72, index 71) = XOR of all other bits
        cw[71] = ^cw[70:0];

        codeword = cw;
    end
endmodule

// ---- Decoder ------------------------------------------------------------------
module ecc_decode (
    input  logic [71:0] codeword,
    output logic [63:0] data_out,
    output logic        sec,       // single error corrected
    output logic        ded        // double error detected (uncorrectable)
);
    logic [71:0] corrected;
    logic [6:0]  syndrome;
    logic        p0_ok;

    always_comb begin
        // Recompute syndrome
        syndrome = '0;
        for (int p = 0; p < 7; p++) begin
            automatic int pbit_pos = (1 << p);
            for (int pos = 1; pos <= 71; pos++) begin
                if ((pos & pbit_pos) != 0)
                    syndrome[p] ^= codeword[pos-1];
            end
        end

        // Overall parity check
        p0_ok = (^codeword == 0);

        sec = 0; ded = 0;
        corrected = codeword;

        if (syndrome != 0) begin
            if (!p0_ok) begin
                // Single-bit error: flip bit at position syndrome
                sec = 1;
                corrected[syndrome-1] = ~codeword[syndrome-1];
            end else begin
                // Double-bit error: syndrome != 0 but overall parity is fine
                ded = 1;
            end
        end

        // Extract data from corrected codeword (non-power-of-2 positions)
        begin
            int di = 0;
            for (int pos = 1; pos <= 71; pos++) begin
                if ((pos & (pos-1)) != 0) begin  // not a power of 2
                    data_out[di] = corrected[pos-1];
                    di++;
                end
            end
        end
    end
endmodule
