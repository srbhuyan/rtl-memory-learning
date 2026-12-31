// Single cache with MESI coherence protocol (snooping bus)
//
// MESI state machine per cache line:
//   M (Modified)  — only copy, dirty. Must write back before another core reads.
//   E (Exclusive) — only copy, clean. Can silently transition to M on write.
//   S (Shared)    — may exist in other caches, clean. Must broadcast before write.
//   I (Invalid)   — line not present.
//
// Bus interface uses a split-transaction model:
//   - bus_req  : this cache wants the bus
//   - bus_grant: arbitrator grants the bus
//   - bus_cmd  : command driven when this cache owns the bus
//   - bus_snoop_cmd/addr: command another cache is driving (snoop input)
//   - bus_snoop_data: data returned by another cache (writeback on intervention)
`timescale 1ns/1ps

module mesi_cache #(
    parameter int ADDR_W   = 16,
    parameter int DATA_W   = 32,
    parameter int LINE_W   = 64,
    parameter int N_SETS   = 8,
    parameter int CORE_ID  = 0,
    parameter int OFFSET_W = $clog2(LINE_W/8),
    parameter int INDEX_W  = $clog2(N_SETS),
    parameter int TAG_W    = ADDR_W - INDEX_W - OFFSET_W,
    parameter int WORDS_PER_LINE = LINE_W / DATA_W
) (
    input  logic             clk,
    input  logic             rst_n,

    // CPU interface
    input  logic             cpu_req,
    input  logic             cpu_rnw,
    input  logic [ADDR_W-1:0] cpu_addr,
    input  logic [DATA_W-1:0] cpu_wdata,
    output logic [DATA_W-1:0] cpu_rdata,
    output logic             cpu_valid,
    output logic             cpu_stall,

    // Bus interface
    output logic             bus_req,
    input  logic             bus_grant,
    // Commands: 0=NONE, 1=BusRd, 2=BusRdX (read-exclusive for write), 3=BusWB (writeback)
    output logic [1:0]       bus_cmd,
    output logic [ADDR_W-1:0] bus_addr,
    output logic [LINE_W-1:0] bus_wdata,   // used for BusWB

    // Snoop inputs (driven by another cache or memory)
    input  logic [1:0]       snoop_cmd,
    input  logic [ADDR_W-1:0] snoop_addr,
    input  logic [LINE_W-1:0] snoop_data,
    input  logic             snoop_data_valid,

    // Memory fill (from main memory when no cache has the data)
    input  logic [LINE_W-1:0] mem_fill_data,
    input  logic             mem_fill_valid
);

    localparam int BusNone = 0, BusRd = 1, BusRdX = 2, BusWB = 3;

    typedef enum logic [1:0] {I=0, S=1, E=2, M=3} mesi_t;

    // ---- Cache storage ---------------------------------------------------------
    logic [TAG_W-1:0]  tag  [0:N_SETS-1];
    mesi_t             mesi [0:N_SETS-1];
    logic [LINE_W-1:0] data [0:N_SETS-1];

    // ---- Address breakdown -----------------------------------------------------
    wire [TAG_W-1:0]   req_tag   = cpu_addr[ADDR_W-1 : INDEX_W+OFFSET_W];
    wire [INDEX_W-1:0] req_index = cpu_addr[INDEX_W+OFFSET_W-1 : OFFSET_W];
    wire [$clog2(WORDS_PER_LINE)-1:0] word_sel = cpu_addr[OFFSET_W-1 : $clog2(DATA_W/8)];

    wire hit = (mesi[req_index] != I) && (tag[req_index] == req_tag);
    wire can_write = (mesi[req_index] == M) || (mesi[req_index] == E);

    // ---- FSM -------------------------------------------------------------------
    typedef enum logic [3:0] {
        S_IDLE, S_CHECK,
        S_BUS_WAIT,    // waiting for bus grant
        S_BUS_RD,      // issued BusRd, waiting for fill
        S_BUS_RDX,     // issued BusRdX (upgrade/write), waiting for fill
        S_UPGRADE,     // S→M upgrade: already have data, just need bus to invalidate
        S_FILL,        // loading data from snoop_data or mem_fill
        S_WRITEBACK    // M→I: writing back dirty line before eviction
    } state_t;

    state_t state;

    logic              c_rnw;
    logic [ADDR_W-1:0] c_addr;
    logic [DATA_W-1:0] c_wdata;
    logic [TAG_W-1:0]  c_tag;
    logic [INDEX_W-1:0] c_index;
    logic [$clog2(WORDS_PER_LINE)-1:0] c_word_sel;

    // ---- Snoop handler (combinational — responds to other caches' bus transactions)
    // Runs independently of the CPU-request FSM
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int i = 0; i < N_SETS; i++) mesi[i] <= I;
        end else if (snoop_cmd != BusNone) begin
            // Find if this cache holds the snooped line
            automatic logic [TAG_W-1:0]   s_tag   = snoop_addr[ADDR_W-1 : INDEX_W+OFFSET_W];
            automatic logic [INDEX_W-1:0] s_index = snoop_addr[INDEX_W+OFFSET_W-1 : OFFSET_W];
            if ((mesi[s_index] != I) && (tag[s_index] == s_tag)) begin
                case (snoop_cmd)
                    BusRd: begin
                        // Another cache wants a read copy: downgrade M/E → S
                        if (mesi[s_index] == M) begin
                            // Intervention: we supply the data (bus_wdata driven in state machine)
                            // For simplicity, mark as S (data was supplied to bus)
                            mesi[s_index] <= S;
                        end else if (mesi[s_index] == E) begin
                            mesi[s_index] <= S;
                        end
                        // S stays S
                    end
                    BusRdX: begin
                        // Another cache wants exclusive write: invalidate
                        if (mesi[s_index] == M) begin
                            // Writeback is handled by the state machine
                        end
                        mesi[s_index] <= I;
                    end
                    default: ;
                endcase
            end
        end
    end

    // ---- CPU-request FSM -------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            cpu_valid <= 0; cpu_stall <= 0;
            bus_req   <= 0; bus_cmd   <= BusNone;
        end else begin
            cpu_valid <= 0;
            bus_cmd   <= BusNone;
            bus_req   <= 0;

            case (state)
                S_IDLE: begin
                    if (cpu_req) begin
                        c_rnw      <= cpu_rnw;
                        c_addr     <= cpu_addr;
                        c_wdata    <= cpu_wdata;
                        c_tag      <= req_tag;
                        c_index    <= req_index;
                        c_word_sel <= word_sel;
                        cpu_stall  <= 1;
                        state      <= S_CHECK;
                    end
                end

                S_CHECK: begin
                    if (c_rnw) begin
                        // Read
                        if (hit) begin
                            cpu_rdata <= data[c_index][c_word_sel*DATA_W +: DATA_W];
                            cpu_valid <= 1; cpu_stall <= 0; state <= S_IDLE;
                        end else begin
                            bus_req <= 1; state <= S_BUS_WAIT;
                        end
                    end else begin
                        // Write
                        if (hit && can_write) begin
                            // M or E: write directly
                            data[c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                            mesi[c_index] <= M;
                            cpu_valid <= 1; cpu_stall <= 0; state <= S_IDLE;
                        end else if (hit && mesi[c_index] == S) begin
                            // S→M upgrade: need BusRdX to invalidate other sharers
                            bus_req <= 1; state <= S_UPGRADE;
                        end else begin
                            // Write miss: BusRdX to fetch + invalidate
                            bus_req <= 1; state <= S_BUS_WAIT;
                        end
                    end
                end

                S_BUS_WAIT: begin
                    bus_req <= 1;
                    if (bus_grant) begin
                        if (c_rnw) begin
                            bus_cmd  <= BusRd;
                            bus_addr <= c_addr;
                            state    <= S_BUS_RD;
                        end else begin
                            bus_cmd  <= BusRdX;
                            bus_addr <= c_addr;
                            state    <= S_BUS_RDX;
                        end
                    end
                end

                S_UPGRADE: begin
                    bus_req <= 1;
                    if (bus_grant) begin
                        bus_cmd  <= BusRdX;
                        bus_addr <= c_addr;
                        // We already have the data; just upgrade state
                        mesi[c_index] <= M;
                        data[c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                        cpu_valid <= 1; cpu_stall <= 0; state <= S_IDLE;
                    end
                end

                S_BUS_RD: begin
                    // Wait for another cache (intervention) or main memory to supply line
                    if (snoop_data_valid || mem_fill_valid) begin
                        automatic logic [LINE_W-1:0] fill = snoop_data_valid ? snoop_data : mem_fill_data;
                        data[c_index] <= fill;
                        tag[c_index]  <= c_tag;
                        // If another cache supplied via intervention: S state (they went to S too)
                        // If memory supplied: E (we are the only copy)
                        mesi[c_index] <= snoop_data_valid ? S : E;
                        cpu_rdata <= fill[c_word_sel*DATA_W +: DATA_W];
                        cpu_valid <= 1; cpu_stall <= 0; state <= S_IDLE;
                    end
                end

                S_BUS_RDX: begin
                    if (snoop_data_valid || mem_fill_valid) begin
                        automatic logic [LINE_W-1:0] fill = snoop_data_valid ? snoop_data : mem_fill_data;
                        data[c_index]  <= fill;
                        tag[c_index]   <= c_tag;
                        mesi[c_index]  <= M;    // exclusive write — always M after RdX
                        data[c_index][c_word_sel*DATA_W +: DATA_W] <= c_wdata;
                        cpu_valid <= 1; cpu_stall <= 0; state <= S_IDLE;
                    end
                end

                default: state <= S_IDLE;
            endcase
        end
    end

    // Bus writeback data: if we have M-state data being snooped, put it on bus
    always_comb begin
        bus_wdata = '0;
        begin
            automatic logic [TAG_W-1:0]   s_tag   = snoop_addr[ADDR_W-1 : INDEX_W+OFFSET_W];
            automatic logic [INDEX_W-1:0] s_index = snoop_addr[INDEX_W+OFFSET_W-1 : OFFSET_W];
            if (snoop_cmd != BusNone && mesi[s_index] == M && tag[s_index] == s_tag)
                bus_wdata = data[s_index];
        end
    end

endmodule
