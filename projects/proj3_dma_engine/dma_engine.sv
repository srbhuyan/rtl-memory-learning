// Descriptor-chain DMA engine
//
// Operation:
//   1. Software writes the address of the first descriptor to desc_ptr and pulses start.
//   2. The DMA fetches the descriptor from memory (5 words: src, dst, length, ctrl, next_desc).
//   3. It performs a burst copy: reads from src, writes to dst, length bytes.
//   4. If ctrl[0] (CHAIN) is set, it loads the next descriptor from next_desc and repeats.
//   5. When a descriptor with CHAIN=0 is processed, it asserts done and raises an interrupt.
//
// Descriptor format (each field is 32 bits, 5 words total = 20 bytes):
//   Word 0: src_addr
//   Word 1: dst_addr
//   Word 2: byte_count (number of bytes to copy, must be word-aligned)
//   Word 3: ctrl   [0]=CHAIN (fetch next descriptor after this one)
//                  [1]=IE    (interrupt on completion of this descriptor)
//   Word 4: next_desc_addr (meaningful only when CHAIN=1)
//
// Memory interface: simple 32-bit word-granularity request/grant bus
`timescale 1ns/1ps

module dma_engine #(
    parameter int ADDR_W = 32,
    parameter int DATA_W = 32
) (
    input  logic             clk,
    input  logic             rst_n,

    // Control/status registers (CSR)
    input  logic             start,
    input  logic [ADDR_W-1:0] desc_ptr,     // physical address of first descriptor
    output logic             busy,
    output logic             done,
    output logic             irq,            // interrupt: fires when IE desc completes

    // Memory bus (master)
    output logic             mem_req,
    output logic             mem_rnw,        // 1=read, 0=write
    output logic [ADDR_W-1:0] mem_addr,
    output logic [DATA_W-1:0] mem_wdata,
    input  logic [DATA_W-1:0] mem_rdata,
    input  logic             mem_ack         // granted + data valid (read) or write accepted
);

    // ---- Descriptor fields (latched after fetch) --------------------------------
    logic [ADDR_W-1:0] d_src, d_dst, d_next;
    logic [31:0]       d_count, d_ctrl;
    wire               d_chain = d_ctrl[0];
    wire               d_ie    = d_ctrl[1];

    // ---- FSM -------------------------------------------------------------------
    typedef enum logic [3:0] {
        S_IDLE,
        S_FETCH0, S_FETCH1, S_FETCH2, S_FETCH3, S_FETCH4,  // load 5 descriptor words
        S_READ,          // read one word from source
        S_WRITE,         // write that word to destination
        S_CHAIN_CHECK,   // decide: chain to next descriptor or finish
        S_DONE
    } state_t;

    state_t       state;
    logic [ADDR_W-1:0] fetch_addr;    // current descriptor fetch address
    logic [ADDR_W-1:0] src_ptr, dst_ptr;
    logic [31:0]       remaining;
    logic [DATA_W-1:0] rd_buf;        // buffer between read and write

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state   <= S_IDLE;
            busy    <= 0; done  <= 0; irq <= 0;
            mem_req <= 0;
        end else begin
            mem_req <= 0;
            done    <= 0;
            irq     <= 0;

            case (state)
                S_IDLE: begin
                    busy <= 0;
                    if (start) begin
                        fetch_addr <= desc_ptr;
                        busy       <= 1;
                        state      <= S_FETCH0;
                    end
                end

                // ---- Descriptor fetch: 5 sequential word reads -----------------
                S_FETCH0: begin
                    mem_req  <= 1; mem_rnw  <= 1;
                    mem_addr <= fetch_addr;
                    if (mem_ack) begin d_src  <= mem_rdata; fetch_addr <= fetch_addr + 4; state <= S_FETCH1; end
                end
                S_FETCH1: begin
                    mem_req  <= 1; mem_rnw  <= 1;
                    mem_addr <= fetch_addr;
                    if (mem_ack) begin d_dst  <= mem_rdata; fetch_addr <= fetch_addr + 4; state <= S_FETCH2; end
                end
                S_FETCH2: begin
                    mem_req  <= 1; mem_rnw  <= 1;
                    mem_addr <= fetch_addr;
                    if (mem_ack) begin d_count <= mem_rdata; fetch_addr <= fetch_addr + 4; state <= S_FETCH3; end
                end
                S_FETCH3: begin
                    mem_req  <= 1; mem_rnw  <= 1;
                    mem_addr <= fetch_addr;
                    if (mem_ack) begin d_ctrl  <= mem_rdata; fetch_addr <= fetch_addr + 4; state <= S_FETCH4; end
                end
                S_FETCH4: begin
                    mem_req  <= 1; mem_rnw  <= 1;
                    mem_addr <= fetch_addr;
                    if (mem_ack) begin
                        d_next    <= mem_rdata;
                        src_ptr   <= d_src;
                        dst_ptr   <= d_dst;
                        remaining <= d_count;
                        state     <= (d_count == 0) ? S_CHAIN_CHECK : S_READ;
                    end
                end

                // ---- Data copy loop --------------------------------------------
                S_READ: begin
                    mem_req  <= 1; mem_rnw  <= 1;
                    mem_addr <= src_ptr;
                    if (mem_ack) begin
                        rd_buf  <= mem_rdata;
                        src_ptr <= src_ptr + 4;
                        state   <= S_WRITE;
                    end
                end

                S_WRITE: begin
                    mem_req   <= 1; mem_rnw  <= 0;
                    mem_addr  <= dst_ptr;
                    mem_wdata <= rd_buf;
                    if (mem_ack) begin
                        dst_ptr   <= dst_ptr + 4;
                        remaining <= remaining - 4;
                        if (remaining <= 4)
                            state <= S_CHAIN_CHECK;
                        else
                            state <= S_READ;
                    end
                end

                // ---- Descriptor done: chain or finish ---------------------------
                S_CHAIN_CHECK: begin
                    if (d_ie) irq <= 1;
                    if (d_chain) begin
                        fetch_addr <= d_next;
                        state      <= S_FETCH0;
                    end else begin
                        state <= S_DONE;
                    end
                end

                S_DONE: begin
                    done  <= 1;
                    busy  <= 0;
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
