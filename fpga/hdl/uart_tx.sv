`timescale 1ns / 1ps

// UART transmitter: 8 data bits, no parity, 1 stop bit, LSB first, line idles high
module uart_tx #(
    parameter CLK_FREQ_HZ,
    parameter BAUD_RATE = 115_200  // bits per second, must match the ESP32
)(
    input  logic clk,
    input  logic reset_n,

    // byte to send
    input  logic [7:0] data,
    input  logic start,  // high for 1 clock to send data, ignored while busy
    output logic busy,   // high while a byte is being sent

    // serial output pin
    output logic tx
);

// clock cycles per bit (27 MHz / 115200 = 234, 0.2 % off, well inside the UART tolerance)
localparam integer CYCLES_PER_BIT = CLK_FREQ_HZ / BAUD_RATE;

// start bit, 8 data bits and stop bit are sent from bit 0 upward
logic [9:0] frame_bits;
logic [3:0] bit_index;      // which of the 10 bits is on the line
logic [15:0] cycle_counter; // clock cycles since the current bit started





// transmit block
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        frame_bits <= 10'h3FF;
        bit_index <= 4'd0;
        cycle_counter <= 16'd0;
        busy <= 1'b0;
        tx <= 1'b1;
    end
    else if (!busy) begin
        tx <= 1'b1;
        if (start) begin
            frame_bits <= {1'b1, data, 1'b0};  // stop bit, data, start bit
            bit_index <= 4'd0;
            cycle_counter <= 16'd0;
            busy <= 1'b1;
        end
    end
    else begin
        tx <= frame_bits[bit_index];
        if (cycle_counter == CYCLES_PER_BIT - 1) begin
            cycle_counter <= 16'd0;
            if (bit_index == 4'd9) begin
                busy <= 1'b0;
            end
            else begin
                bit_index <= bit_index + 1'b1;
            end
        end
        else begin
            cycle_counter <= cycle_counter + 1'b1;
        end
    end
end

endmodule
