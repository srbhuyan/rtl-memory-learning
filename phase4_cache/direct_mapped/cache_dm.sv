// Direct-mapped write-back cache
//
// Address breakdown (byte addresses):
//   [ADDR_W-1 : ADDR_W-TAG_W]  = tag
//   [ADDR_W-TAG_W-1 : OFFSET_W] = index
//   [OFFSET_W-1 : 0]            = byte offset within line
//
// Write policy: write-back + write-allocate
//   On a write miss: allocate a line (fetch from memory), then write.
//   On a write hit: update the line and set dirty bit.
//   On eviction: if dirty, write line back to memory before filling.
`timescale 1ns/1ps

module cache_dm #(
    parameter int ADDR_W    = 32,
    parameter int DATA_W    = 32,     // CPU data width
    parameter int LINE_W    = 128,    // cache line width in bits
    parameter int N_SETS    = 64,     // must be power of 2
    // Derived
    parameter int OFFSET_W  = $clog2(LINE_W / 8),   // byte offset bits within line
    parameter int INDEX_W   = $clog2(N_SETS),
    parameter int TAG_W     = ADDR_W - INDEX_W - OFFSET_W,
    parameter int LINE_BYTES = LINE_W / 8,
    parameter int WORDS_PER_LINE = LINE_W / DATA_W
) (
    input  logic             clk,
    input  logic             rst_n,

    // CPU interface (word-granularity, blocking)
    input  logic             cpu_req,
    input  logic             cpu_rnw,       // 1=read, 0=write
    input  logic [ADDR_W-1:0] cpu_addr,
    input  logic [DATA_W-1:0] cpu_wdata,
    output logic [DATA_W-1:0] cpu_rdata,
    output logic             cpu_valid,     // response valid this cycle
    output logic             cpu_stall,     // 1 = CPU must wait

    // Memory interface (line-granularity)
    output logic             mem_req,
    output logic             mem_rnw,
    output logic [ADDR_W-1:0] mem_addr,
    output logic [LINE_W-1:0] mem_wdata,
    input  logic [LINE_W-1:0] mem_rdata,
    input  logic             mem_valid,     // memory response ready
    input  logic             mem_ready      // memory can accept request
);

    // ---- Address fields --------------------------------------------------------
    wire [TAG_W-1:0]   req_tag   = cpu_addr[ADDR_W-1 : INDEX_W+OFFSET_W];
    wire [INDEX_W-1:0] req_index = cpu_addr[INDEX_W+OFFSET_W-1 : OFFSET_W];
    wire [OFFSET_W-1:0] req_off  = cpu_addr[OFFSET_W-1 : 0];
    // Word select within the line
    wire [$clog2(WORDS_PER_LINE)-1:0] word_sel = req_off[OFFSET_W-1 : $clog2(DATA_W/8)];

    // ---- Cache arrays ----------------------------------------------------------
    logic [TAG_W-1:0]  tag_array  [0:N_SETS-1];
    logic              valid_array[0:N_SETS-1];
    logic              dirty_array[0:N_SETS-1];
    logic [LINE_W-1:0] data_array [0:N_SETS-1];

    // ---- Hit detection ---------------------------------------------------------
    logic hit;
    assign hit = valid_array[req_index] && (tag_array[req_index] == req_tag);

    // ---- FSM -------------------------------------------------------------------
    typedef enum logic [2:0] {
        S_IDLE,
        S_COMPARE,    // check hit/miss
        S_WRITEBACK,  // evict dirty line to memory
        S_FILL,       // fetch new line from memory
        S_UPDATE      // write CPU data into newly filled line (write-allocate)
    } state_t;

    state_t state;

    // Captured request
    logic             c_rnw;
    logic [ADDR_W-1:0] c_addr;
    logic [DATA_W-1:0] c_wdata;
    logic [TAG_W-1:0]  c_tag;
    logic [INDEX_W-1:0] c_index;
    logic [$clog2(WORDS_PER_LINE)-1:0] c_word_sel;

    // ---- Main FSM --------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state <= S_IDLE;
            for (int i = 0; i < N_SETS; i++) begin
                valid_array[i] <= 0;
                dirty_array[i] <= 0;
            end
            cpu_valid <= 0;
            cpu_stall <= 0;
            mem_req   <= 0;
        end else begin
            cpu_valid <= 0;
            mem_req   <= 0;

            case (state)
                S_IDLE: begin
                    if (cpu_req) begin
                        // Capture request
                        c_rnw      <= cpu_rnw;
                        c_addr     <= cpu_addr;
                        c_wdata    <= cpu_wdata;
                        c_tag      <= req_tag;
                        c_index    <= req_index;
                        c_word_sel <= word_sel;
                        cpu_stall  <= 1;
                        state      <= S_COMPARE;
                    end
                end

                S_COMPARE: begin
                    if (hit) begin
                        if (c_rnw) begin
                            // Read hit
                            cpu_rdata <= data_array[c_index][c_word_sel*DATA_W +: DATA_W];
                            cpu_valid <= 1;
                            cpu_stall <= 0;
                            state     <= S_IDLE;
                        end else begin
                            // Write hit: update word in line, mark dirty
                            data_array[c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                            dirty_array[c_index] <= 1;
                            cpu_valid <= 1;
                            cpu_stall <= 0;
                            state     <= S_IDLE;
                        end
                    end else begin
                        // Miss — need to bring in new line
                        if (dirty_array[c_index] && valid_array[c_index]) begin
                            // Must writeback the evicted dirty line first
                            mem_req   <= 1;
                            mem_rnw   <= 0;
                            mem_addr  <= {tag_array[c_index], c_index, {OFFSET_W{1'b0}}};
                            mem_wdata <= data_array[c_index];
                            state     <= S_WRITEBACK;
                        end else begin
                            // Clean miss — go straight to fill
                            mem_req  <= 1;
                            mem_rnw  <= 1;
                            mem_addr <= {c_tag, c_index, {OFFSET_W{1'b0}}};
                            state    <= S_FILL;
                        end
                    end
                end

                S_WRITEBACK: begin
                    if (mem_ready) begin
                        // Writeback accepted; now fetch new line
                        mem_req  <= 1;
                        mem_rnw  <= 1;
                        mem_addr <= {c_tag, c_index, {OFFSET_W{1'b0}}};
                        dirty_array[c_index] <= 0;
                        state    <= S_FILL;
                    end else begin
                        mem_req <= 1; // keep asserting until accepted
                    end
                end

                S_FILL: begin
                    if (mem_valid) begin
                        data_array[c_index]  <= mem_rdata;
                        tag_array[c_index]   <= c_tag;
                        valid_array[c_index] <= 1;
                        dirty_array[c_index] <= 0;
                        state <= c_rnw ? S_COMPARE : S_UPDATE;
                    end
                end

                S_UPDATE: begin
                    // Write-allocate: now apply the CPU write to the filled line
                    data_array[c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                    dirty_array[c_index] <= 1;
                    cpu_valid <= 1;
                    cpu_stall <= 0;
                    state     <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
