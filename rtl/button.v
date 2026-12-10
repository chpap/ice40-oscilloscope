`default_nettype none
// Synchronise and debounce an active-low push button; emits a one-cycle pulse on press.
module button #(
    parameter LOCKOUT_BITS = 18   // 2^18 / 25 MHz ~ 10 ms
) (
    input  wire clk,
    input  wire btn_n,
    output reg  pressed
);
    reg [1:0] sync = 2'b11;
    reg       state = 1'b0;               // 1 = held down
    reg [LOCKOUT_BITS-1:0] lock = 0;

    always @(posedge clk) begin
        sync    <= {sync[0], btn_n};
        pressed <= 1'b0;
        if (lock != 0) begin
            lock <= lock + 1'b1;
        end else if (state != ~sync[1]) begin
            state <= ~sync[1];
            lock  <= 1;
            if (~sync[1]) pressed <= 1'b1;
        end
    end
endmodule
