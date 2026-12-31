// DRAM bank interleaver — address mapper
//
// Remaps a linear byte address to {rank, bank, row, col} so that
// consecutive cache lines map to DIFFERENT banks. This hides tRP/tRAS
// (precharge + activate latency) because consecutive accesses target
// already-open rows in different banks.
//
// Mapping (cacheline-interleaved, most common in practice):
//   [ byte_offset | col_low | bank | rank | row | col_high ]
//   vs. naive: [ byte_offset | col | row | bank | rank ]
//
// In naive mapping, sequential lines share the same bank → each line
// must wait for PRECHARGE + ACTIVATE of the same bank.
// In interleaved mapping, N_BANKS consecutive lines each go to a unique bank.
`timescale 1ns/1ps

module bank_interleaver #(
    parameter int ADDR_W      = 32,
    parameter int COL_W       = 10,   // SDRAM column address bits
    parameter int ROW_W       = 15,   // SDRAM row address bits
    parameter int BANK_W      = 3,    // log2(number of banks)
    parameter int RANK_W      = 1,    // log2(number of ranks)
    parameter int LINE_BYTES  = 64,   // cache line size in bytes
    parameter int BUS_BYTES   = 8     // DRAM bus width in bytes (burst unit)
) (
    input  logic [ADDR_W-1:0]  linear_addr,

    output logic [RANK_W-1:0]  rank,
    output logic [BANK_W-1:0]  bank,
    output logic [ROW_W-1:0]   row,
    output logic [COL_W-1:0]   col,
    output logic [ADDR_W-1:0]  dram_addr  // reconstructed DRAM physical address
);

    // Bit widths
    localparam int BUS_OFF_W  = $clog2(BUS_BYTES);    // offset within one DRAM transfer
    localparam int LINE_OFF_W = $clog2(LINE_BYTES);    // offset within cache line

    // ---- Interleaved mapping ---------------------------------------------------
    // Strip byte offset within bus transfer (not sent to DRAM)
    wire [ADDR_W-BUS_OFF_W-1:0] word_addr = linear_addr[ADDR_W-1:BUS_OFF_W];

    // col_low: bits within a cache line after bus offset
    localparam int COL_LOW_W = LINE_OFF_W - BUS_OFF_W;

    wire [COL_LOW_W-1:0] col_low = word_addr[COL_LOW_W-1:0];
    wire [BANK_W-1:0]    bank_bits = word_addr[COL_LOW_W + BANK_W - 1 : COL_LOW_W];
    wire [RANK_W-1:0]    rank_bits = word_addr[COL_LOW_W + BANK_W + RANK_W - 1 : COL_LOW_W + BANK_W];

    localparam int UPPER_START = COL_LOW_W + BANK_W + RANK_W;
    // Remaining upper bits split into row + col_high
    localparam int UPPER_W = ADDR_W - BUS_OFF_W - UPPER_START;
    localparam int COL_HIGH_W = COL_W - COL_LOW_W;

    wire [UPPER_W-1:0]   upper     = word_addr[ADDR_W-BUS_OFF_W-1 : UPPER_START];
    wire [COL_HIGH_W-1:0] col_high = upper[COL_HIGH_W-1:0];
    wire [ROW_W-1:0]      row_bits = upper[UPPER_W-1:COL_HIGH_W];

    // ---- Outputs ---------------------------------------------------------------
    assign rank     = rank_bits;
    assign bank     = bank_bits;
    assign row      = row_bits;
    assign col      = {col_high, col_low};
    assign dram_addr = {row_bits, rank_bits, bank_bits, col_high, col_low, {BUS_OFF_W{1'b0}}};

endmodule
