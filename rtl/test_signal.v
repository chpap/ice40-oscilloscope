`default_nettype none
// Internal signal source used until a real ADC is wired in.
// Produces a triangle wave with a small square wave on top, 8-bit unsigned, one sample per clock.
module test_signal (
    input  wire       clk,
    output reg  [7:0] sample
);
    reg [15:0] phase  = 0;
    reg [15:0] phase2 = 0;
    wire [7:0] tri_w = phase[15] ? ~phase[14:7] : phase[14:7];

    always @(posedge clk) begin
        phase  <= phase  + 16'd307;   // ~117 kHz at 25 MHz, ~3 periods per screen at full rate
        phase2 <= phase2 + 16'd2459;  // ~938 kHz ripple
        sample <= {1'b0, tri_w[7:1]} + 8'd48 + (phase2[15] ? 8'd24 : 8'd0);
    end
endmodule
