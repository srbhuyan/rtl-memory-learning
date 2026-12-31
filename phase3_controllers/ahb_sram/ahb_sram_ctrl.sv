// AHB-lite slave: bridges an AHB-lite master to a synchronous SRAM macro
// Implements: single-beat read/write, OKAY response, HRESP=0 always
// AHB-lite timing: address phase → data phase (registered pipeline)
//
// HTRANS encoding: 2'b00=IDLE, 2'b10=NONSEQ (others treated as IDLE here)
`timescale 1ns/1ps

module ahb_sram_ctrl #(
    parameter int MEM_DEPTH = 1024,
    parameter int DATA_W    = 32,
    parameter int ADDR_W    = 32
) (
    input  logic             hclk,
    input  logic             hresetn,
    // AHB-lite slave interface
    input  logic [ADDR_W-1:0] haddr,
    input  logic [2:0]        hburst,   // unused — only single-beat supported
    input  logic [2:0]        hsize,    // 000=byte, 001=halfword, 010=word
    input  logic [1:0]        htrans,   // 00=IDLE, 10=NONSEQ
    input  logic              hwrite,
    input  logic              hsel,
    input  logic              hready_in,
    input  logic [DATA_W-1:0] hwdata,
    output logic [DATA_W-1:0] hrdata,
    output logic              hready,
    output logic              hresp
);

    localparam int N_BYTES  = DATA_W / 8;
    localparam int MEM_AW   = $clog2(MEM_DEPTH);

    // ---- Address-phase capture (registered) ------------------------------------
    logic                 reg_sel, reg_write;
    logic [2:0]           reg_size;
    logic [MEM_AW-1:0]    reg_addr;

    always_ff @(posedge hclk or negedge hresetn) begin
        if (!hresetn) begin
            reg_sel   <= 0;
            reg_write <= 0;
            reg_size  <= 0;
            reg_addr  <= 0;
        end else if (hready_in) begin
            reg_sel   <= hsel && (htrans == 2'b10);
            reg_write <= hwrite;
            reg_size  <= hsize;
            // Word-align: strip byte offset, map to word address
            reg_addr  <= haddr[MEM_AW+1:2];
        end
    end

    // ---- Byte-enable generation from hsize + byte offset -----------------------
    logic [N_BYTES-1:0] ben;
    always_comb begin
        ben = '0;
        case (reg_size)
            3'b000: ben = N_BYTES'(1) << reg_addr[1:0];        // byte
            3'b001: ben = N_BYTES'(3) << {reg_addr[1], 1'b0};  // halfword
            default: ben = '1;                                   // word
        endcase
    end

    // ---- SRAM instance ---------------------------------------------------------
    logic [DATA_W-1:0] sram_dout;
    logic [MEM_AW-1:0] sram_addr;
    logic              sram_ce, sram_we;
    logic [N_BYTES-1:0] sram_ben;
    logic [DATA_W-1:0] sram_din;

    assign sram_ce   = reg_sel;
    assign sram_we   = reg_sel && reg_write;
    assign sram_addr = reg_addr;
    assign sram_ben  = ben;
    assign sram_din  = hwdata;

    sram_sp #(.DEPTH(MEM_DEPTH), .WIDTH(DATA_W)) u_sram (
        .clk   (hclk),
        .ce_n  (~sram_ce),
        .we_n  (~sram_we),
        .ben_n (~sram_ben),
        .addr  (sram_addr),
        .din   (sram_din),
        .dout  (sram_dout)
    );

    // ---- AHB response ----------------------------------------------------------
    // Single-cycle latency: hready always 1 (no wait states beyond pipeline)
    assign hready = 1'b1;
    assign hresp  = 1'b0;      // always OKAY
    assign hrdata = sram_dout;

endmodule
