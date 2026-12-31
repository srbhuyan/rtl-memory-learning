// 2-way set-associative write-back cache with pseudo-LRU replacement
//
// Pseudo-LRU with 1 bit per set:
//   After an access to way 0 → lru_bit = 1 (evict way 1 next)
//   After an access to way 1 → lru_bit = 0 (evict way 0 next)
//
// This is "true LRU" for 2 ways; pseudo-LRU matters for 4+ ways.
`timescale 1ns/1ps

module cache_2way #(
    parameter int ADDR_W    = 32,
    parameter int DATA_W    = 32,
    parameter int LINE_W    = 128,
    parameter int N_SETS    = 64,
    parameter int OFFSET_W  = $clog2(LINE_W / 8),
    parameter int INDEX_W   = $clog2(N_SETS),
    parameter int TAG_W     = ADDR_W - INDEX_W - OFFSET_W,
    parameter int WORDS_PER_LINE = LINE_W / DATA_W
) (
    input  logic              clk,
    input  logic              rst_n,
    // CPU side
    input  logic              cpu_req,
    input  logic              cpu_rnw,
    input  logic [ADDR_W-1:0] cpu_addr,
    input  logic [DATA_W-1:0] cpu_wdata,
    output logic [DATA_W-1:0] cpu_rdata,
    output logic              cpu_valid,
    output logic              cpu_stall,
    // Memory side
    output logic              mem_req,
    output logic              mem_rnw,
    output logic [ADDR_W-1:0] mem_addr,
    output logic [LINE_W-1:0] mem_wdata,
    input  logic [LINE_W-1:0] mem_rdata,
    input  logic              mem_valid,
    input  logic              mem_ready
);

    // ---- Per-way arrays --------------------------------------------------------
    logic [TAG_W-1:0]   tag  [0:1][0:N_SETS-1];
    logic               vld  [0:1][0:N_SETS-1];
    logic               dirt [0:1][0:N_SETS-1];
    logic [LINE_W-1:0]  data [0:1][0:N_SETS-1];
    logic               lru  [0:N_SETS-1];       // 0 → evict way0, 1 → evict way1

    // ---- Address breakdown -----------------------------------------------------
    wire [TAG_W-1:0]   req_tag   = cpu_addr[ADDR_W-1 : INDEX_W+OFFSET_W];
    wire [INDEX_W-1:0] req_index = cpu_addr[INDEX_W+OFFSET_W-1 : OFFSET_W];
    wire [$clog2(WORDS_PER_LINE)-1:0] word_sel = cpu_addr[OFFSET_W-1 : $clog2(DATA_W/8)];

    // ---- Hit detect ------------------------------------------------------------
    logic hit0, hit1, hit;
    logic hit_way;
    always_comb begin
        hit0    = vld[0][req_index] && (tag[0][req_index] == req_tag);
        hit1    = vld[1][req_index] && (tag[1][req_index] == req_tag);
        hit     = hit0 || hit1;
        hit_way = hit1;   // which way hit
    end

    // ---- Victim selection (pseudo-LRU) -----------------------------------------
    wire victim_way = lru[req_index];  // evict the way we haven't touched recently

    // ---- FSM -------------------------------------------------------------------
    typedef enum logic [2:0] {S_IDLE, S_COMPARE, S_WRITEBACK, S_FILL, S_UPDATE} state_t;
    state_t state;

    logic              c_rnw;
    logic [ADDR_W-1:0] c_addr;
    logic [DATA_W-1:0] c_wdata;
    logic [TAG_W-1:0]  c_tag;
    logic [INDEX_W-1:0] c_index;
    logic [$clog2(WORDS_PER_LINE)-1:0] c_word_sel;
    logic              c_hit_way;
    logic              c_victim;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            for (int i = 0; i < N_SETS; i++) begin
                vld[0][i] <= 0; vld[1][i] <= 0;
                dirt[0][i] <= 0; dirt[1][i] <= 0;
                lru[i] <= 0;
            end
            cpu_valid <= 0; cpu_stall <= 0; mem_req <= 0;
        end else begin
            cpu_valid <= 0;
            mem_req   <= 0;

            case (state)
                S_IDLE: begin
                    if (cpu_req) begin
                        c_rnw      <= cpu_rnw;
                        c_addr     <= cpu_addr;
                        c_wdata    <= cpu_wdata;
                        c_tag      <= req_tag;
                        c_index    <= req_index;
                        c_word_sel <= word_sel;
                        c_hit_way  <= hit_way;
                        c_victim   <= victim_way;
                        cpu_stall  <= 1;
                        state      <= S_COMPARE;
                    end
                end

                S_COMPARE: begin
                    if (hit) begin
                        // Update LRU: mark the accessed way as "recently used"
                        lru[c_index] <= ~c_hit_way;
                        if (c_rnw) begin
                            cpu_rdata <= data[c_hit_way][c_index][c_word_sel*DATA_W +: DATA_W];
                            cpu_valid <= 1; cpu_stall <= 0;
                            state     <= S_IDLE;
                        end else begin
                            data[c_hit_way][c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                            dirt[c_hit_way][c_index] <= 1;
                            cpu_valid <= 1; cpu_stall <= 0;
                            state     <= S_IDLE;
                        end
                    end else begin
                        // Miss: need to evict victim if dirty
                        if (vld[c_victim][c_index] && dirt[c_victim][c_index]) begin
                            mem_req   <= 1;
                            mem_rnw   <= 0;
                            mem_addr  <= {tag[c_victim][c_index], c_index, {OFFSET_W{1'b0}}};
                            mem_wdata <= data[c_victim][c_index];
                            state     <= S_WRITEBACK;
                        end else begin
                            mem_req  <= 1;
                            mem_rnw  <= 1;
                            mem_addr <= {c_tag, c_index, {OFFSET_W{1'b0}}};
                            state    <= S_FILL;
                        end
                    end
                end

                S_WRITEBACK: begin
                    if (mem_ready) begin
                        dirt[c_victim][c_index] <= 0;
                        mem_req  <= 1;
                        mem_rnw  <= 1;
                        mem_addr <= {c_tag, c_index, {OFFSET_W{1'b0}}};
                        state    <= S_FILL;
                    end else mem_req <= 1;
                end

                S_FILL: begin
                    if (mem_valid) begin
                        data[c_victim][c_index]  <= mem_rdata;
                        tag[c_victim][c_index]   <= c_tag;
                        vld[c_victim][c_index]   <= 1;
                        dirt[c_victim][c_index]  <= 0;
                        lru[c_index]             <= ~c_victim; // mark victim as recently used
                        state <= c_rnw ? S_COMPARE : S_UPDATE;
                        // Re-evaluate hit_way after fill
                        c_hit_way <= c_victim;
                    end
                end

                S_UPDATE: begin
                    data[c_victim][c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                    dirt[c_victim][c_index] <= 1;
                    cpu_valid <= 1; cpu_stall <= 0;
                    state     <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
