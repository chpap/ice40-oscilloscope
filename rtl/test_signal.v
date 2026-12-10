`default_nettype none
// Internal test waveform (select with the USE_ADC=0 parameter on top).
// Triangle with a small square wave on top, 8-bit unsigned, one sample per clock.
module test_signal #(
    parameter [15:0] INC_TRI = 16'd77,    // ~117 kHz at 100 MHz
    parameter [15:0] INC_SQ  = 16'd615    // ~938 kHz ripple
) (
    input  wire       clk,
    output reg  [7:0] sample
);
    reg [15:0] phase  = 0;
    reg [15:0] phase2 = 0;
    wire [7:0] tri_w = phase[15] ? ~phase[14:7] : phase[14:7];

    always @(posedge clk) begin
        phase  <= phase  + INC_TRI;
        phase2 <= phase2 + INC_SQ;
        sample <= {1'b0, tri_w[7:1]} + 8'd48 + (phase2[15] ? 8'd24 : 8'd0);
    end
endmodule
