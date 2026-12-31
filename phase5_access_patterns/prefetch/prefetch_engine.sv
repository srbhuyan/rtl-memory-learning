// Sequential stream prefetcher
//
// Detects when the CPU makes N_CONF consecutive accesses to linearly increasing
// cache-line addresses (same stride). Once the pattern is confirmed, it
// automatically issues prefetch requests for the next DEPTH_AHEAD lines
// before the CPU asks for them.
//
// Design: one stream detector/tracker. A production prefetcher would have
// multiple stream buffers (typically 4-8) to handle multiple active streams.
`timescale 1ns/1ps

module prefetch_engine #(
    parameter int ADDR_W      = 32,
    parameter int LINE_W      = 128,
    parameter int N_CONF      = 2,     // consecutive hits needed to trigger prefetch
    parameter int DEPTH_AHEAD = 4      // how many lines ahead to prefetch
) (
    input  logic             clk,
    input  logic             rst_n,

    // CPU demand-fetch interface (from cache miss handler)
    input  logic             demand_valid,  // CPU missed on this line address
    input  logic [ADDR_W-1:0] demand_addr,  // must be line-aligned

    // Prefetch request to memory / lower cache level
    output logic             pf_req,
    output logic [ADDR_W-1:0] pf_addr,
    input  logic             pf_ack,       // request accepted by memory
    output logic             pf_active     // prefetcher is busy
);

    localparam int LINE_BYTES = LINE_W / 8;

    // ---- Stream state machine ---------------------------------------------------
    typedef enum logic [1:0] {
        S_IDLE,     // no stream detected
        S_TRAIN,    // observing accesses to confirm pattern
        S_PREFETCH  // issuing prefetch requests
    } state_t;

    state_t       state;
    logic [ADDR_W-1:0] last_addr;     // last demand address
    logic [ADDR_W-1:0] stream_addr;   // next expected demand address
    logic [ADDR_W-1:0] pf_next;       // next address to prefetch
    logic [$clog2(N_CONF+1)-1:0] conf_cnt;    // consecutive-hit counter
    logic [$clog2(DEPTH_AHEAD+1)-1:0] pf_cnt;  // remaining prefetches to issue

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_IDLE;
            last_addr   <= '0;
            stream_addr <= '0;
            pf_next     <= '0;
            conf_cnt    <= '0;
            pf_cnt      <= '0;
            pf_req      <= 0;
            pf_addr     <= '0;
        end else begin
            pf_req <= 0;

            case (state)
                S_IDLE: begin
                    if (demand_valid) begin
                        last_addr <= demand_addr;
                        conf_cnt  <= 0;
                        state     <= S_TRAIN;
                    end
                end

                S_TRAIN: begin
                    if (demand_valid) begin
                        if (demand_addr == last_addr + LINE_BYTES) begin
                            // Sequential step detected
                            conf_cnt    <= conf_cnt + 1;
                            last_addr   <= demand_addr;
                            stream_addr <= demand_addr + LINE_BYTES;
                            if (conf_cnt == N_CONF - 1) begin
                                // Confidence threshold met — start prefetching
                                pf_next <= demand_addr + LINE_BYTES;
                                pf_cnt  <= DEPTH_AHEAD;
                                state   <= S_PREFETCH;
                            end
                        end else begin
                            // Stride broken — retrain
                            last_addr <= demand_addr;
                            conf_cnt  <= 0;
                        end
                    end
                end

                S_PREFETCH: begin
                    if (demand_valid) begin
                        // Track the stream as CPU continues
                        if (demand_addr == stream_addr) begin
                            stream_addr <= stream_addr + LINE_BYTES;
                            // Issue one more ahead
                            pf_next <= pf_next + LINE_BYTES;
                        end else begin
                            // CPU deviated — go back to training
                            last_addr <= demand_addr;
                            conf_cnt  <= 0;
                            state     <= S_TRAIN;
                        end
                    end

                    if (pf_cnt > 0) begin
                        pf_req  <= 1;
                        pf_addr <= pf_next;
                        if (pf_ack) begin
                            pf_next <= pf_next + LINE_BYTES;
                            pf_cnt  <= pf_cnt - 1;
                        end
                    end else if (!demand_valid) begin
                        state <= S_IDLE;
                    end
                end
            endcase
        end
    end

    assign pf_active = (state == S_PREFETCH);

endmodule
