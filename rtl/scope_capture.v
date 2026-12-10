`default_nettype none
// Triggered capture into a ping-pong sample buffer (block RAM).
//
// Write side runs in the sample clock domain (100 MHz), read side in the
// pixel clock domain (25 MHz). One bank is filled with 640 samples after a
// rising-edge trigger while the other bank is displayed; banks swap at the
// start of vertical blanking so the picture never tears.
module scope_capture #(
    parameter N_SAMPLES = 640,
    parameter AUTO_BITS = 25          // auto-trigger after 2^25 sample clocks (~335 ms at 100 MHz)
) (
    // sample clock domain
    input  wire       s_clk,
    input  wire       s_rst,
    input  wire [7:0] sample,
    input  wire       sample_en,      // decimated sample strobe (timebase)
    input  wire       run,            // 0 = hold the current trace (synchronised inside)
    input  wire [7:0] trig_level,
    output reg        triggered = 1'b0, // last capture started from a real trigger (not auto)
    // pixel clock domain
    input  wire       p_clk,
    input  wire       frame_start,    // one p_clk pulse at start of vertical blanking
    input  wire [9:0] rd_addr,
    output reg  [7:0] rd_data
);
    localparam ARM = 2'd0, FILL = 2'd1, DONE = 2'd2;

    // ---- crossings into the sample domain ----
    reg       fs_toggle = 1'b0;                 // p_clk: toggles every frame
    always @(posedge p_clk) if (frame_start) fs_toggle <= ~fs_toggle;
    reg [2:0] fs_sync = 0;
    reg [1:0] run_sync = 0;
    always @(posedge s_clk) begin
        fs_sync  <= {fs_sync[1:0], fs_toggle};
        run_sync <= {run_sync[0], run};
    end
    wire s_frame = fs_sync[2] ^ fs_sync[1];
    wire s_run   = run_sync[1];

    // ---- buffer ----
    reg [7:0] mem [0:2047];
    reg [1:0] state = ARM;
    reg       wr_bank = 1'b0;
    reg       disp_bank_s = 1'b1;               // s_clk domain
    reg [9:0] wr_idx = 0;
    reg [7:0] prev = 0;
    reg [AUTO_BITS-1:0] auto_cnt = 0;

    wire trig_edge = (prev < trig_level) && (sample >= trig_level);
    wire we        = (state == FILL) && sample_en;

    always @(posedge s_clk)
        if (we) mem[{wr_bank, wr_idx}] <= sample;

    // disp_bank only changes during vertical blanking, so a plain 2-FF
    // synchroniser is enough on the read side.
    reg [1:0] disp_bank_p = 2'b11;
    always @(posedge p_clk) begin
        disp_bank_p <= {disp_bank_p[0], disp_bank_s};
        rd_data     <= mem[{disp_bank_p[1], rd_addr}];
    end

    always @(posedge s_clk) begin
        if (sample_en) prev <= sample;
        if (s_rst) begin
            state    <= ARM;
            wr_idx   <= 0;
            auto_cnt <= 0;
        end else case (state)
            ARM: begin
                wr_idx <= 0;
                if (s_run) begin
                    auto_cnt <= auto_cnt + 1'b1;
                    if (sample_en && trig_edge) begin
                        state <= FILL; triggered <= 1'b1; auto_cnt <= 0;
                    end else if (&auto_cnt) begin
                        state <= FILL; triggered <= 1'b0; auto_cnt <= 0;
                    end
                end
            end
            FILL: if (sample_en) begin
                if (wr_idx == N_SAMPLES - 1) state <= DONE;
                wr_idx <= wr_idx + 10'd1;
            end
            DONE: if (s_frame) begin
                disp_bank_s <= wr_bank;
                wr_bank     <= ~wr_bank;
                state       <= ARM;
            end
            default: state <= ARM;
        endcase
    end
endmodule
