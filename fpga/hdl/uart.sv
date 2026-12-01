`timescale 1ns / 1ps

// UART for the ESP32 link (used by mcu_link.sv): transmitter and receiver, 8N1, LSB first, line idles high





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





// UART receiver: 8 data bits, no parity, 1 stop bit, LSB first, line idles high
module uart_rx #(
    parameter CLK_FREQ_HZ,
    parameter BAUD_RATE = 115_200  // bits per second, must match the ESP32
)(
    input  logic clk,
    input  logic reset_n,

    // serial input pin
    input  logic rx,

    // received byte
    output logic [7:0] data,
    output logic data_valid  // high for 1 clock when a byte with a correct stop bit arrives
);

// clock cycles per bit, bits are sampled in their middle
localparam integer CYCLES_PER_BIT = CLK_FREQ_HZ / BAUD_RATE;
localparam integer HALF_BIT_CYCLES = CYCLES_PER_BIT / 2;

// receiver states
typedef enum logic [1:0]
{
    RX_IDLE  = 2'd0,  // waiting for the line to go low (start bit)
    RX_START = 2'd1,  // waiting until the middle of the start bit
    RX_DATA  = 2'd2,  // sampling the 8 data bits
    RX_STOP  = 2'd3   // sampling the stop bit
} rx_state_e;

// synchronizer registers (reset to 1 because the idle line is high)
logic rx_raw, rx_sync;

rx_state_e rx_state;
logic [15:0] cycle_counter; // clock cycles since the last sample point
logic [2:0] bit_index;      // which data bit is being sampled
logic [7:0] shift_reg;      // data bits received so far





// 2-stage synchronizer for the input pin
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        rx_raw <= 1'b1;
        rx_sync <= 1'b1;
    end
    else begin
        rx_raw <= rx;
        rx_sync <= rx_raw;
    end
end





// receive block
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        rx_state <= RX_IDLE;
        cycle_counter <= 16'd0;
        bit_index <= 3'd0;
        shift_reg <= 8'd0;
        data <= 8'd0;
        data_valid <= 1'b0;
    end
    else begin
        // default value for 1-clock pulse
        data_valid <= 1'b0;

        case (rx_state)
            RX_IDLE: begin
                cycle_counter <= 16'd0;
                if (rx_sync == 1'b0) begin
                    rx_state <= RX_START;
                end
            end

            RX_START: begin
                if (cycle_counter == HALF_BIT_CYCLES - 1) begin
                    cycle_counter <= 16'd0;
                    bit_index <= 3'd0;
                    if (rx_sync == 1'b0) begin
                        rx_state <= RX_DATA;
                    end
                    else begin
                        rx_state <= RX_IDLE;  // too short to be a start bit (noise)
                    end
                end
                else begin
                    cycle_counter <= cycle_counter + 1'b1;
                end
            end

            RX_DATA: begin
                if (cycle_counter == CYCLES_PER_BIT - 1) begin
                    cycle_counter <= 16'd0;
                    shift_reg <= {rx_sync, shift_reg[7:1]};  // bits arrive LSB first
                    if (bit_index == 3'd7) begin
                        rx_state <= RX_STOP;
                    end
                    else begin
                        bit_index <= bit_index + 1'b1;
                    end
                end
                else begin
                    cycle_counter <= cycle_counter + 1'b1;
                end
            end

            RX_STOP: begin
                if (cycle_counter == CYCLES_PER_BIT - 1) begin
                    if (rx_sync == 1'b1) begin
                        data <= shift_reg;
                        data_valid <= 1'b1;
                    end
                    // stop bit low: framing error, the byte is dropped
                    rx_state <= RX_IDLE;
                end
                else begin
                    cycle_counter <= cycle_counter + 1'b1;
                end
            end

            default: begin
                rx_state <= RX_IDLE;
            end
        endcase
    end
end

endmodule
