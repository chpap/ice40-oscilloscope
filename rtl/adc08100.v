`default_nettype none
// Interface to the ADC08100 on the Olimex iCE40-ADC module (34-pin EVB bus).
//
// * The FPGA forwards its clock to the ADC through a DDR output cell, so the
//   ADC clock has a fixed phase relative to clk.
// * ADC08100: samples on CLK falling edge, data valid tOD = 5.9 ns typ /
//   8.5 ns max after CLK rising edge, hold 4.4 ns, 2.5 cycles latency.
//   The module adds a 74ALVC244 buffer (~1-3 ns).
//   At 100 MHz the data is stable around the FPGA's *falling* edge, so the
//   input cells capture on negedge by default (SAMPLE_NEGEDGE = 1). If the
//   trace shows sparkle/bit errors on hardware, flip this parameter.
// * The module's 74ALVC244 output enable (SEL1 jumper, bus pin 23) is active
//   low; it is driven low here so the module drives the data bus.
module adc08100 #(
    parameter SAMPLE_NEGEDGE = 1
) (
    input  wire       clk,         // 20..100 MHz
    output wire       adc_clk,     // to ADC_CLK pin
    output wire       adc_oe_n,    // to SEL1/OE pin
    input  wire [7:0] adc_d,       // from ADC_D[7:0] pins
    output reg  [7:0] sample       // straight binary, registered on clk rising edge
);
    assign adc_oe_n = 1'b0;

    // Clock forwarding: pin = 1 in the first half of clk, 0 in the second.
    SB_IO #(
        .PIN_TYPE(6'b0100_01)      // DDR output, plain input (unused)
    ) u_clk_io (
        .PACKAGE_PIN(adc_clk),
        .OUTPUT_CLK(clk),
        .CLOCK_ENABLE(1'b1),
        .D_OUT_0(1'b1),
        .D_OUT_1(1'b0)
    );

    // Data capture in the IO cells.
    wire [7:0] d_io;
    genvar i;
    generate for (i = 0; i < 8; i = i + 1) begin : g_d
        SB_IO #(
            .PIN_TYPE(6'b0000_00),  // no output, registered input
            .NEG_TRIGGER(SAMPLE_NEGEDGE ? 1'b1 : 1'b0)
        ) u_d_io (
            .PACKAGE_PIN(adc_d[i]),
            .INPUT_CLK(clk),
            .CLOCK_ENABLE(1'b1),
            .D_IN_0(d_io[i])
        );
    end endgenerate

    always @(posedge clk) sample <= d_io;
endmodule
