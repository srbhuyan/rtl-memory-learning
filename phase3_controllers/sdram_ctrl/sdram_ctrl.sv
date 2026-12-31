// SDR SDRAM Controller — educational implementation
// Models a 16Mx16 SDR SDRAM (e.g. ISSI IS42S16160G)
// Supported commands: INIT sequence, ACTIVATE, READ, WRITE, PRECHARGE, AUTO-REFRESH
// Timing constants are for CL=2, tRCD=2, tRP=2, tRAS=5 at 100 MHz (10 ns per cycle)
// All timing expressed in clock cycles for readability.
`timescale 1ns/1ps

module sdram_ctrl #(
    parameter int ROW_W    = 13,
    parameter int COL_W    = 9,
    parameter int BANK_W   = 2,
    parameter int DATA_W   = 16,
    // Timing (cycles at 100 MHz / 10 ns)
    parameter int tRC      = 7,   // row cycle: tRAS + tRP
    parameter int tRAS_MIN = 5,
    parameter int tRP      = 2,   // precharge-to-activate
    parameter int tRCD     = 2,   // activate-to-read/write
    parameter int CL       = 2,   // CAS latency
    parameter int tREFI    = 780, // refresh interval (~7.8 µs / 10 ns)
    parameter int tRFC     = 7,   // refresh cycle time
    parameter int INIT_CYC = 10000 // 100 µs / 10 ns
) (
    input  logic             clk,
    input  logic             rst_n,

    // User interface (simple request/grant)
    input  logic             req,
    input  logic             rnw,          // 1=read, 0=write
    input  logic [BANK_W-1:0] req_bank,
    input  logic [ROW_W-1:0]  req_row,
    input  logic [COL_W-1:0]  req_col,
    input  logic [DATA_W-1:0] wdata,
    output logic [DATA_W-1:0] rdata,
    output logic              rdata_valid,
    output logic              ready,       // 1 = controller can accept new req

    // SDRAM pins
    output logic             sdram_clk,
    output logic             sdram_cke,
    output logic             sdram_cs_n,
    output logic             sdram_ras_n,
    output logic             sdram_cas_n,
    output logic             sdram_we_n,
    output logic [BANK_W-1:0] sdram_ba,
    output logic [ROW_W-1:0]  sdram_addr,
    inout  wire  [DATA_W-1:0] sdram_dq,
    output logic [DATA_W/8-1:0] sdram_dqm
);

    // ---- SDRAM command encoding: {cs_n, ras_n, cas_n, we_n} --------------------
    localparam logic [3:0]
        CMD_NOP       = 4'b0111,
        CMD_ACTIVE    = 4'b0011,
        CMD_READ      = 4'b0101,
        CMD_WRITE     = 4'b0100,
        CMD_PRECHARGE = 4'b0010,
        CMD_REFRESH   = 4'b0001,
        CMD_MRS       = 4'b0000; // mode register set

    // Mode register value: CL=2, burst length=1, sequential, no test mode
    localparam logic [12:0] MRS_VAL = {3'b000, 1'b0, 2'b00, 3'b010, 1'b0, 3'b001};

    // ---- FSM states -------------------------------------------------------------
    typedef enum logic [4:0] {
        S_INIT_WAIT,    // power-on 100 µs
        S_INIT_PRE,     // precharge all
        S_INIT_REF1,    // 1st auto-refresh
        S_INIT_REF2,    // 2nd auto-refresh
        S_INIT_MRS,     // mode register set
        S_IDLE,
        S_REFRESH,
        S_ACTIVATE,
        S_RCD_WAIT,     // tRCD delay after ACTIVATE
        S_READ,
        S_CL_WAIT,      // CAS latency wait
        S_READ_DATA,
        S_WRITE,
        S_WRITE_DATA,
        S_PRECHARGE,
        S_RP_WAIT       // tRP delay after PRECHARGE
    } state_t;

    state_t state, next_state;

    logic [15:0] timer;
    logic        timer_done;
    logic [15:0] timer_load;
    logic        timer_en;

    logic [15:0] ref_timer;   // counts cycles between refreshes
    logic        ref_req;

    // ---- Timer ------------------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)       timer <= '0;
        else if (timer_en) timer <= timer_load;
        else if (timer > 0) timer <= timer - 1;
    end
    assign timer_done = (timer == 0);

    // ---- Refresh counter --------------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ref_timer <= tREFI;
            ref_req   <= 0;
        end else begin
            if (ref_timer == 0) begin
                ref_req   <= 1;
                ref_timer <= tREFI;
            end else begin
                ref_timer <= ref_timer - 1;
                if (state == S_REFRESH) ref_req <= 0;
            end
        end
    end

    // ---- Captured request -------------------------------------------------------
    logic [BANK_W-1:0] c_bank;
    logic [ROW_W-1:0]  c_row;
    logic [COL_W-1:0]  c_col;
    logic [DATA_W-1:0] c_wdata;
    logic              c_rnw;

    always_ff @(posedge clk) begin
        if (state == S_IDLE && req && !ref_req) begin
            c_bank  <= req_bank;
            c_row   <= req_row;
            c_col   <= req_col;
            c_wdata <= wdata;
            c_rnw   <= rnw;
        end
    end

    // ---- Tri-state DQ -----------------------------------------------------------
    logic [DATA_W-1:0] dq_out;
    logic              dq_oe;
    assign sdram_dq = dq_oe ? dq_out : 'z;

    // ---- Command output ---------------------------------------------------------
    logic [3:0] cmd;
    assign {sdram_cs_n, sdram_ras_n, sdram_cas_n, sdram_we_n} = cmd;
    assign sdram_clk = clk;
    assign sdram_cke = 1'b1;
    assign sdram_dqm = '0;

    // ---- FSM next-state + output ------------------------------------------------
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) state <= S_INIT_WAIT;
        else        state <= next_state;
    end

    always_comb begin
        next_state  = state;
        cmd         = CMD_NOP;
        sdram_ba    = '0;
        sdram_addr  = '0;
        timer_en    = 0;
        timer_load  = '0;
        dq_oe       = 0;
        dq_out      = '0;
        ready       = 0;
        rdata_valid = 0;

        case (state)
            S_INIT_WAIT: begin
                if (timer_done) begin next_state = S_INIT_PRE; timer_en = 1; timer_load = tRP - 1; cmd = CMD_PRECHARGE; sdram_addr[10] = 1; end
                else if (timer == INIT_CYC) begin timer_en = 1; timer_load = INIT_CYC; end
            end

            S_INIT_PRE: if (timer_done) begin
                next_state = S_INIT_REF1; timer_en = 1; timer_load = tRFC - 1; cmd = CMD_REFRESH;
            end

            S_INIT_REF1: if (timer_done) begin
                next_state = S_INIT_REF2; timer_en = 1; timer_load = tRFC - 1; cmd = CMD_REFRESH;
            end

            S_INIT_REF2: if (timer_done) begin
                next_state = S_INIT_MRS; cmd = CMD_MRS;
                sdram_ba = '0; sdram_addr = MRS_VAL;
                timer_en = 1; timer_load = 2;
            end

            S_INIT_MRS: if (timer_done) next_state = S_IDLE;

            S_IDLE: begin
                ready = 1;
                if (ref_req) begin
                    next_state = S_REFRESH; cmd = CMD_REFRESH;
                    timer_en = 1; timer_load = tRFC - 1;
                end else if (req) begin
                    next_state = S_ACTIVATE; cmd = CMD_ACTIVE;
                    sdram_ba = req_bank; sdram_addr = req_row;
                    timer_en = 1; timer_load = tRCD - 1;
                end
            end

            S_REFRESH: if (timer_done) next_state = S_IDLE;

            S_ACTIVATE: if (timer_done) begin
                next_state = c_rnw ? S_READ : S_WRITE;
            end

            S_READ: begin
                cmd = CMD_READ; sdram_ba = c_bank;
                sdram_addr = {{(ROW_W - COL_W - 1){1'b0}}, 1'b0, c_col}; // A10=0 no auto-precharge
                timer_en = 1; timer_load = CL - 1;
                next_state = S_CL_WAIT;
            end

            S_CL_WAIT: if (timer_done) next_state = S_READ_DATA;

            S_READ_DATA: begin
                rdata_valid = 1;
                rdata       = sdram_dq;
                next_state  = S_PRECHARGE;
                cmd = CMD_PRECHARGE; sdram_addr[10] = 1;
                timer_en = 1; timer_load = tRP - 1;
            end

            S_WRITE: begin
                cmd = CMD_WRITE; sdram_ba = c_bank;
                sdram_addr = {{(ROW_W - COL_W - 1){1'b0}}, 1'b0, c_col};
                next_state = S_WRITE_DATA;
            end

            S_WRITE_DATA: begin
                dq_oe = 1; dq_out = c_wdata;
                cmd = CMD_PRECHARGE; sdram_addr[10] = 1;
                timer_en = 1; timer_load = tRP - 1;
                next_state = S_RP_WAIT;
            end

            S_PRECHARGE: if (timer_done) next_state = S_IDLE;
            S_RP_WAIT:   if (timer_done) next_state = S_IDLE;

            default: next_state = S_IDLE;
        endcase
    end

endmodule
