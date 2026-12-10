`default_nettype none
// VGA oscilloscope for the Olimex iCE40HX8K-EVB with the iCE40-IO add-on.
//
// Board conventions (clock, buttons, LEDs, VGA pins, build flow) follow the
// Olimex demos in OLIMEX/iCE40HX8K-EVB (demo/ice40hx8k-evb, demo/ice40-io-video).
// Screen layout (64x48 px graticule, green trace on black, dim grid) follows
// ricsrdocasro/FPGA-Oscilloscope.
//
// Signal input: ADC08100 on the Olimex iCE40-ADC module (100 MS/s, 8 bit),
// plugged into the EVB's 34-pin bus. Set USE_ADC = 0 to use the internal test
// waveform instead.
//
//   BUT1 : next timebase (100 MS/s divided by 1, 2, 4 ... 32768, then wraps)
//   BUT2 : run / hold
//   LED1 : on when the trace is locked to a real trigger (off = auto-trigger)
//   LED2 : on while running
module top #(
    parameter USE_ADC = 1
) (
    input  wire       CLK100MHz,
    input  wire       BUT1,
    input  wire       BUT2,
    output wire       LED1,
    output wire       LED2,
    output reg  [2:0] vga_r,
    output reg  [2:0] vga_g,
    output reg  [2:0] vga_b,
    output reg        vga_hs,
    output reg        vga_vs,
    output wire       adc_clk,
    output wire       adc_oe_n,
    input  wire [7:0] adc_d
);
    // ---- Clock: 100 MHz / 4 = 25 MHz pixel clock, as in the Olimex VGA demo ----
    reg [1:0] clk_div = 0;
    always @(posedge CLK100MHz) clk_div <= clk_div + 2'd1;
    wire clk = clk_div[1];

    // ---- Power-on reset ----
    reg [7:0] rst_cnt = 0;
    wire rst = ~rst_cnt[7];
    always @(posedge clk) if (rst) rst_cnt <= rst_cnt + 8'd1;

    // ---- Buttons ----
    wire but1_p, but2_p;
    button u_but1 (.clk(clk), .btn_n(BUT1), .pressed(but1_p));
    button u_but2 (.clk(clk), .btn_n(BUT2), .pressed(but2_p));

    reg [3:0] timebase = 0;
    reg       run = 1'b1;
    always @(posedge clk) begin
        if (but1_p) timebase <= timebase + 4'd1;
        if (but2_p) run <= ~run;
    end

    // ---- Sample clock domain: 100 MHz straight from the oscillator ----
    wire s_clk = CLK100MHz;
    reg [1:0] s_rst_sync = 2'b11;
    always @(posedge s_clk) s_rst_sync <= {s_rst_sync[0], rst};
    wire s_rst = s_rst_sync[1];

    wire [7:0] adc_sample, test_sample;
    adc08100 u_adc (
        .clk(s_clk), .adc_clk(adc_clk), .adc_oe_n(adc_oe_n),
        .adc_d(adc_d), .sample(adc_sample)
    );
    test_signal u_sig (.clk(s_clk), .sample(test_sample));
    wire [7:0] sample = USE_ADC ? adc_sample : test_sample;

    // Timebase: keep one sample every 2^timebase clocks. timebase changes
    // rarely, so a 2-FF synchroniser per bit is fine (worst case one odd capture).
    reg [3:0] tb_s1 = 0, tb_s = 0;
    always @(posedge s_clk) begin tb_s1 <= timebase; tb_s <= tb_s1; end
    reg [14:0] dec_cnt = 0;
    always @(posedge s_clk) dec_cnt <= dec_cnt + 15'd1;
    wire [14:0] dec_mask = (15'd1 << tb_s) - 15'd1;
    reg sample_en = 1'b0;
    reg [7:0] sample_d = 0;
    always @(posedge s_clk) begin
        sample_en <= (dec_cnt & dec_mask) == 15'd0;
        sample_d  <= sample;
    end

    // ---- VGA timing ----
    wire [9:0] hcount, vcount;
    wire de, hs, vs, frame_start;
    vga_timing u_vga (
        .clk(clk), .rst(rst), .hcount(hcount), .vcount(vcount),
        .de(de), .hsync(hs), .vsync(vs), .frame_start(frame_start)
    );

    // ---- Capture ----
    wire [7:0] rd_data;
    wire       triggered;
    scope_capture u_cap (
        .s_clk(s_clk), .s_rst(s_rst), .sample(sample_d), .sample_en(sample_en),
        .run(run), .trig_level(8'd128), .triggered(triggered),
        .p_clk(clk), .frame_start(frame_start),
        .rd_addr(hcount), .rd_data(rd_data)
    );

    assign LED1 = triggered;
    assign LED2 = run;

    // ---- Render (2-stage pipeline: RAM read, then compare) ----
    // stage 1: RAM output valid for column x
    reg [9:0] x1, y1;
    reg       de1, hs1, vs1;
    always @(posedge clk) begin
        x1 <= hcount; y1 <= vcount; de1 <= de; hs1 <= hs; vs1 <= vs;
    end

    // Map 8-bit sample to screen row: 0 -> 479, 255 -> 1  (y = 479 - s*15/8)
    wire [11:0] s15   = {rd_data, 4'b0} - {4'b0, rd_data};
    wire [9:0]  y_cur = 10'd479 - s15[11:3];

    // Connect consecutive samples with a vertical segment so steep edges stay visible.
    reg  [9:0] y_last;                 // y of previous column
    always @(posedge clk) if (de1) y_last <= y_cur;
    wire [9:0] y_lo = (x1 == 0) ? y_cur : ((y_last < y_cur) ? y_last : y_cur);
    wire [9:0] y_hi = (x1 == 0) ? y_cur : ((y_last < y_cur) ? y_cur : y_last);
    wire trace = (y1 + 10'd1 >= y_lo) && (y1 <= y_hi + 10'd1);   // 1 px thickening

    // Graticule every 64 px horizontally / 48 px vertically, dotted, plus solid centre axes.
    wire grid_v = (x1[5:0] == 0) || (x1 == 639);
    wire grid_h = (y1 % 48 == 0) || (y1 == 479);
    wire grid   = ((grid_v && y1[1:0] == 0) || (grid_h && x1[1:0] == 0));
    wire axis   = (x1 == 320) || (y1 == 240);

    always @(posedge clk) begin
        vga_hs <= hs1;
        vga_vs <= vs1;
        if (!de1)       {vga_r, vga_g, vga_b} <= 9'o000;
        else if (trace) {vga_r, vga_g, vga_b} <= run ? 9'o070 : 9'o770;  // green, yellow when held
        else if (axis)  {vga_r, vga_g, vga_b} <= 9'o222;
        else if (grid)  {vga_r, vga_g, vga_b} <= 9'o111;
        else            {vga_r, vga_g, vga_b} <= 9'o000;
    end
endmodule
