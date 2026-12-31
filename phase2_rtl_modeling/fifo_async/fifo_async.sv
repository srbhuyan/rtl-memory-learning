// Asynchronous FIFO — safe for clock domain crossing (CDC)
// Gray-code pointers prevent metastability on the binary count comparison.
// Two-flop synchronizers on each pointer crossing.
// Key invariant: FIFO is FULL when (wptr_gray XOR rptr_gray_sync) MSB differs in top 2 bits;
//               EMPTY when wptr_gray_sync == rptr_gray.
`timescale 1ns/1ps

module fifo_async #(
    parameter int DEPTH = 16,   // must be power of 2
    parameter int WIDTH = 8
) (
    // Write side
    input  logic             wclk,
    input  logic             wrst_n,
    input  logic             wr_en,
    input  logic [WIDTH-1:0] wdata,
    output logic             full,
    output logic             afull,         // almost-full (1 slot remaining)
    // Read side
    input  logic             rclk,
    input  logic             rrst_n,
    input  logic             rd_en,
    output logic [WIDTH-1:0] rdata,
    output logic             empty,
    output logic             aempty          // almost-empty (1 entry remaining)
);

    localparam int PTR_W = $clog2(DEPTH) + 1;  // extra bit to distinguish full vs empty

    // ---- Storage ----------------------------------------------------------------
    logic [WIDTH-1:0] mem [0:DEPTH-1];

    // ---- Write domain -----------------------------------------------------------
    logic [PTR_W-1:0] wptr_bin = '0, wptr_gray = '0;
    logic [PTR_W-1:0] rptr_gray_s1_w, rptr_gray_sync_w; // rptr synced to wclk

    // Two-flop sync: rptr gray → wclk
    always_ff @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) {rptr_gray_sync_w, rptr_gray_s1_w} <= '0;
        else         {rptr_gray_sync_w, rptr_gray_s1_w} <= {rptr_gray_s1_w, rptr_gray};
    end

    always_ff @(posedge wclk or negedge wrst_n) begin
        if (!wrst_n) begin
            wptr_bin  <= '0;
            wptr_gray <= '0;
        end else if (wr_en && !full) begin
            mem[wptr_bin[PTR_W-2:0]] <= wdata;
            wptr_bin  <= wptr_bin + 1;
            wptr_gray <= (wptr_bin + 1) ^ ((wptr_bin + 1) >> 1);
        end
    end

    // Full: top two gray bits differ (wraps), lower bits match
    assign full  = (wptr_gray == {~rptr_gray_sync_w[PTR_W-1:PTR_W-2], rptr_gray_sync_w[PTR_W-3:0]});
    assign afull = (wptr_bin[PTR_W-2:0] == (DEPTH - 1)) && !full;

    // ---- Read domain ------------------------------------------------------------
    logic [PTR_W-1:0] rptr_bin = '0;
    logic [PTR_W-1:0] rptr_gray = '0;
    logic [PTR_W-1:0] wptr_gray_s1_r, wptr_gray_sync_r;

    // Two-flop sync: wptr gray → rclk
    always_ff @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) {wptr_gray_sync_r, wptr_gray_s1_r} <= '0;
        else         {wptr_gray_sync_r, wptr_gray_s1_r} <= {wptr_gray_s1_r, wptr_gray};
    end

    always_ff @(posedge rclk or negedge rrst_n) begin
        if (!rrst_n) begin
            rptr_bin  <= '0;
            rptr_gray <= '0;
        end else if (rd_en && !empty) begin
            rptr_bin  <= rptr_bin + 1;
            rptr_gray <= (rptr_bin + 1) ^ ((rptr_bin + 1) >> 1);
        end
    end

    assign rdata  = mem[rptr_bin[PTR_W-2:0]];
    assign empty  = (wptr_gray_sync_r == rptr_gray);
    assign aempty = (wptr_gray_sync_r == ((rptr_gray[PTR_W-1:1] << 1) | ~rptr_gray[0]));

endmodule
