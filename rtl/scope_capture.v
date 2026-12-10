`default_nettype none
// Triggered capture into a ping-pong sample buffer (block RAM).
// One bank is filled with 640 samples after a rising-edge trigger while the
// other bank is displayed; banks swap at the start of vertical blanking so
// the picture never tears.
module scope_capture #(
    parameter N_SAMPLES = 640,
    parameter AUTO_BITS = 22          // auto-trigger after 2^22 clocks (~170 ms) without a trigger
) (
    input  wire       clk,
    input  wire       rst,
    input  wire [7:0] sample,
    input  wire       sample_en,      // decimated sample strobe (timebase)
    input  wire       run,            // 0 = hold the current trace
    input  wire [7:0] trig_level,
    input  wire       frame_start,
    input  wire [9:0] rd_addr,
    output reg  [7:0] rd_data,
    output reg        triggered       // last capture started from a real trigger (not auto)
);
    localparam ARM = 2'd0, FILL = 2'd1, DONE = 2'd2;

    reg [7:0] mem [0:2047];
    reg [1:0] state = ARM;
    reg       wr_bank = 1'b0;
    reg       disp_bank = 1'b1;
    reg [9:0] wr_idx = 0;
    reg [7:0] prev = 0;
    reg [AUTO_BITS-1:0] auto_cnt = 0;

    wire trig_edge = (prev < trig_level) && (sample >= trig_level);
    wire auto_trig = &auto_cnt;
    wire we        = (state == FILL) && sample_en;

    always @(posedge clk) begin
        if (we) mem[{wr_bank, wr_idx}] <= sample;
        rd_data <= mem[{disp_bank, rd_addr}];
    end

    always @(posedge clk) begin
        if (sample_en) prev <= sample;
        if (rst) begin
            state    <= ARM;
            wr_idx   <= 0;
            auto_cnt <= 0;
        end else case (state)
            ARM: begin
                wr_idx <= 0;
                if (run) begin
                    auto_cnt <= auto_cnt + 1'b1;
                    if (sample_en && trig_edge) begin
                        state <= FILL; triggered <= 1'b1; auto_cnt <= 0;
                    end else if (auto_trig) begin
                        state <= FILL; triggered <= 1'b0; auto_cnt <= 0;
                    end
                end
            end
            FILL: if (sample_en) begin
                if (wr_idx == N_SAMPLES - 1) state <= DONE;
                wr_idx <= wr_idx + 10'd1;
            end
            DONE: if (frame_start) begin
                disp_bank <= wr_bank;
                wr_bank   <= ~wr_bank;
                state     <= ARM;
            end
            default: state <= ARM;
        endcase
    end
endmodule
