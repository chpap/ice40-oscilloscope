`default_nettype none
// 640x480 @ 60 Hz VGA timing, 25 MHz pixel clock.
// Parameters match the Olimex ice40-io-video demo (and the DE10-Lite reference).
module vga_timing #(
    parameter H_PIXELS = 640, H_FP = 16, H_PULSE = 96, H_BP = 48, H_POL = 1'b0,
    parameter V_PIXELS = 480, V_FP = 10, V_PULSE = 2,  V_BP = 33, V_POL = 1'b0
) (
    input  wire       clk,
    input  wire       rst,
    output reg  [9:0] hcount,
    output reg  [9:0] vcount,
    output wire       de,          // visible area
    output wire       hsync,
    output wire       vsync,
    output wire       frame_start  // one pulse at the first blanking line after the visible area
);
    localparam H_FRAME = H_PIXELS + H_FP + H_PULSE + H_BP; // 800
    localparam V_FRAME = V_PIXELS + V_FP + V_PULSE + V_BP; // 525

    always @(posedge clk) begin
        if (rst) begin
            hcount <= 0;
            vcount <= 0;
        end else if (hcount == H_FRAME - 1) begin
            hcount <= 0;
            vcount <= (vcount == V_FRAME - 1) ? 10'd0 : vcount + 10'd1;
        end else begin
            hcount <= hcount + 10'd1;
        end
    end

    assign de    = (hcount < H_PIXELS) && (vcount < V_PIXELS);
    assign hsync = (hcount >= H_PIXELS + H_FP && hcount < H_PIXELS + H_FP + H_PULSE) ? H_POL : ~H_POL;
    assign vsync = (vcount >= V_PIXELS + V_FP && vcount < V_PIXELS + V_FP + V_PULSE) ? V_POL : ~V_POL;
    assign frame_start = (hcount == 0) && (vcount == V_PIXELS);
endmodule
