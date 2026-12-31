// Parameterized synchronous FIFO — single clock domain
// Circular buffer with binary read/write pointers.
// FWFT (First-Word-Fall-Through): rdata is valid without an rd_en pulse.
`timescale 1ns/1ps

module fifo_sync #(
    parameter int DEPTH = 16,   // power of 2
    parameter int WIDTH = 8,
    parameter bit FWFT  = 1     // 1 = first-word-fall-through, 0 = standard
) (
    input  logic             clk,
    input  logic             rst_n,
    input  logic             wr_en,
    input  logic [WIDTH-1:0] wdata,
    input  logic             rd_en,
    output logic [WIDTH-1:0] rdata,
    output logic             full,
    output logic             empty,
    output logic [$clog2(DEPTH):0] fill_level
);

    localparam int PTR_W = $clog2(DEPTH);

    logic [WIDTH-1:0]  mem [0:DEPTH-1];
    logic [PTR_W:0]    wptr, rptr;   // extra bit for full/empty distinction

    wire do_write = wr_en && !full;
    wire do_read  = rd_en && !empty;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr <= '0;
            rptr <= '0;
        end else begin
            if (do_write) begin
                mem[wptr[PTR_W-1:0]] <= wdata;
                wptr <= wptr + 1;
            end
            if (do_read)
                rptr <= rptr + 1;
        end
    end

    assign full       = (wptr[PTR_W] != rptr[PTR_W]) && (wptr[PTR_W-1:0] == rptr[PTR_W-1:0]);
    assign empty      = (wptr == rptr);
    assign fill_level = wptr - rptr;

    generate
        if (FWFT)
            assign rdata = mem[rptr[PTR_W-1:0]];
        else begin
            always_ff @(posedge clk)
                if (do_read) rdata <= mem[rptr[PTR_W-1:0]];
        end
    endgenerate

endmodule
