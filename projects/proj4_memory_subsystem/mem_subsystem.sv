// Capstone Project: Complete Memory Subsystem
//
// Integrates:
//   - 2-way set-associative write-back L1 cache (cache_2way)
//   - AHB-lite CPU interface
//   - ECC-protected SRAM as "main memory" (ecc_sram)
//   - Prefetch engine monitoring L1 misses
//   - MBIST controller (takes over SRAM during test mode)
//
// Block diagram:
//
//   CPU (AHB-lite master)
//        │
//   [AHB→Cache adapter]
//        │
//   [L1 cache_2way] ←── prefetch_engine (watches miss stream)
//        │  miss/writeback
//   [mem_arbiter] ←── prefetch requests
//        │
//   [ecc_sram] (with SEC/DED error reporting)
//        │
//   [MBIST engine] (optional test-mode override)
//
// This is the integration shell. Each submodule is instantiated and wired.
// Your exercise: extend it with an error-logging FIFO and a scrub controller.
`timescale 1ns/1ps

module mem_subsystem #(
    parameter int ADDR_W    = 16,
    parameter int DATA_W    = 32,
    parameter int LINE_W    = 128,
    parameter int L1_SETS   = 32,
    parameter int MEM_DEPTH = 1024
) (
    input  logic             clk,
    input  logic             rst_n,

    // AHB-lite CPU port
    input  logic [ADDR_W-1:0] haddr,
    input  logic [1:0]        htrans,
    input  logic              hwrite,
    input  logic [2:0]        hsize,
    input  logic              hsel,
    input  logic              hready_in,
    input  logic [DATA_W-1:0] hwdata,
    output logic [DATA_W-1:0] hrdata,
    output logic              hready,
    output logic              hresp,

    // ECC error reporting
    output logic              ecc_sec,    // single error corrected
    output logic              ecc_ded,    // double error detected

    // MBIST control
    input  logic              mbist_mode, // 1 = hand SRAM to MBIST engine
    input  logic              mbist_start,
    output logic              mbist_done,
    output logic              mbist_fail
);

    // ---- AHB → cache CPU interface adapter ------------------------------------
    // Convert AHB pipeline to single-cycle req/stall interface
    logic              cpu_req, cpu_rnw;
    logic [ADDR_W-1:0] cpu_addr;
    logic [DATA_W-1:0] cpu_wdata, cpu_rdata;
    logic              cpu_valid, cpu_stall;

    // Address phase register
    logic              ahb_active;
    logic [ADDR_W-1:0] ahb_addr_r;
    logic              ahb_write_r;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) ahb_active <= 0;
        else if (hready_in) begin
            ahb_active  <= hsel && (htrans == 2'b10);
            ahb_addr_r  <= haddr;
            ahb_write_r <= hwrite;
        end
    end

    assign cpu_req   = ahb_active && !cpu_stall;
    assign cpu_rnw   = !ahb_write_r;
    assign cpu_addr  = ahb_addr_r;
    assign cpu_wdata = hwdata;
    assign hrdata    = cpu_rdata;
    assign hready    = cpu_valid || !ahb_active;
    assign hresp     = 1'b0;

    // ---- L1 cache ↔ main memory bus -------------------------------------------
    logic              l1_mem_req, l1_mem_rnw;
    logic [ADDR_W-1:0] l1_mem_addr;
    logic [LINE_W-1:0] l1_mem_wdata, l1_mem_rdata;
    logic              l1_mem_valid, l1_mem_ready;

    // ---- Prefetch engine ↔ main memory bus ------------------------------------
    logic              pf_req;
    logic [ADDR_W-1:0] pf_addr;
    logic              pf_ack;
    logic              pf_active;

    // Monitor L1 misses to drive prefetcher
    logic demand_valid;
    assign demand_valid = l1_mem_req && l1_mem_rnw;  // L1 reads from memory = cache miss

    // ---- L1 cache instance ----------------------------------------------------
    cache_2way #(
        .ADDR_W(ADDR_W), .DATA_W(DATA_W), .LINE_W(LINE_W), .N_SETS(L1_SETS)
    ) u_l1 (
        .clk(clk), .rst_n(rst_n),
        .cpu_req(cpu_req), .cpu_rnw(cpu_rnw), .cpu_addr(cpu_addr),
        .cpu_wdata(cpu_wdata), .cpu_rdata(cpu_rdata),
        .cpu_valid(cpu_valid), .cpu_stall(cpu_stall),
        .mem_req(l1_mem_req), .mem_rnw(l1_mem_rnw),
        .mem_addr(l1_mem_addr), .mem_wdata(l1_mem_wdata),
        .mem_rdata(l1_mem_rdata), .mem_valid(l1_mem_valid), .mem_ready(l1_mem_ready)
    );

    // ---- Prefetch engine instance ---------------------------------------------
    prefetch_engine #(
        .ADDR_W(ADDR_W), .LINE_W(LINE_W), .N_CONF(2), .DEPTH_AHEAD(2)
    ) u_pf (
        .clk(clk), .rst_n(rst_n),
        .demand_valid(demand_valid), .demand_addr(l1_mem_addr),
        .pf_req(pf_req), .pf_addr(pf_addr), .pf_ack(pf_ack),
        .pf_active(pf_active)
    );

    // ---- Simple memory arbiter: L1 demand > prefetch > MBIST -----------------
    // (round-robin or priority — this implementation uses fixed priority)
    logic [ADDR_W-1:0] arb_addr;
    logic [LINE_W-1:0] arb_wdata;
    logic              arb_rnw, arb_req;
    logic              is_pf_turn;   // current grant goes to prefetcher

    always_comb begin
        arb_req   = 0; arb_rnw = 1; arb_addr = '0; arb_wdata = '0;
        pf_ack    = 0;
        is_pf_turn = 0;
        if (l1_mem_req) begin
            arb_req   = 1;
            arb_rnw   = l1_mem_rnw;
            arb_addr  = l1_mem_addr;
            arb_wdata = l1_mem_wdata;
        end else if (pf_req) begin
            arb_req    = 1;
            arb_rnw    = 1;
            arb_addr   = pf_addr;
            is_pf_turn = 1;
        end
    end

    // ---- ECC SRAM (64-bit data) — for simplicity, use 32-bit here -----------
    // In a real design you'd have a 64-bit data bus to get the full SECDED benefit.
    // This shows the integration pattern; swap ecc_sram for a wider version.
    logic [$clog2(MEM_DEPTH)-1:0] sram_addr;
    logic [LINE_W/8-1:0]          sram_ben;
    logic                         sram_ce, sram_we;
    logic [LINE_W-1:0]            sram_dout;

    // Simple SRAM latency model: 2-cycle response
    logic [1:0] mem_lat_cnt;
    logic       mem_pending;
    logic       mem_is_write;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_lat_cnt <= 0; mem_pending <= 0;
            l1_mem_valid <= 0; l1_mem_ready <= 0;
        end else begin
            l1_mem_valid <= 0;
            l1_mem_ready <= 0;
            if (arb_req && !mem_pending) begin
                mem_pending  <= 1;
                mem_is_write <= !arb_rnw;
                mem_lat_cnt  <= 2;
                sram_addr    <= arb_addr[$clog2(MEM_DEPTH)+$clog2(LINE_W/8)-1 : $clog2(LINE_W/8)];
            end
            if (mem_pending) begin
                if (mem_lat_cnt > 0) mem_lat_cnt <= mem_lat_cnt - 1;
                else begin
                    mem_pending  <= 0;
                    if (is_pf_turn)
                        pf_ack <= 1;
                    else begin
                        l1_mem_valid <= 1;
                        l1_mem_ready <= 1;
                    end
                end
            end else begin
                pf_ack <= 0;
            end
        end
    end

    // ---- Backing SRAM (line-wide, non-ECC for now — proj extension: add ECC) --
    sram_sp #(
        .DEPTH(MEM_DEPTH),
        .WIDTH(LINE_W),
        .N_BYTES(LINE_W/8)
    ) u_mem (
        .clk  (clk),
        .ce_n (~arb_req),
        .we_n (arb_rnw),
        .ben_n('0),
        .addr (arb_addr[$clog2(MEM_DEPTH)+$clog2(LINE_W/8)-1 : $clog2(LINE_W/8)]),
        .din  (arb_wdata),
        .dout (l1_mem_rdata)
    );

    // ECC stubs — wire in ecc_sram here when you extend the project
    assign ecc_sec = 1'b0;
    assign ecc_ded = 1'b0;

    // ---- MBIST (wired to backing SRAM when mbist_mode=1) ----------------------
    logic              mbist_ce_n, mbist_we_n;
    logic [$clog2(MEM_DEPTH)-1:0] mbist_addr_w;
    logic [LINE_W-1:0] mbist_wdata_w, mbist_rdata_w;

    mbist_engine #(.MEM_DEPTH(MEM_DEPTH), .MEM_WIDTH(LINE_W)) u_mbist (
        .clk        (clk),
        .rst_n      (rst_n),
        .start      (mbist_start && mbist_mode),
        .mbist_ce_n (mbist_ce_n),
        .mbist_we_n (mbist_we_n),
        .mbist_addr (mbist_addr_w),
        .mbist_wdata(mbist_wdata_w),
        .mbist_rdata(mbist_rdata_w),
        .done       (mbist_done),
        .fail       (mbist_fail),
        .fail_addr  (),
        .fail_expected(),
        .fail_got   ()
    );

    // In mbist_mode, MBIST owns the SRAM
    // (In production: add mux on SRAM inputs; simplified here as a note)
    assign mbist_rdata_w = '0;  // TODO: wire to SRAM dout when mbist_mode=1

endmodule
