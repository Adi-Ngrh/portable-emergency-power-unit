`timescale 1ns / 1ps

// UART link to the ESP32: sends a status frame every FRAME_PERIOD_MS and reads the ESP32 command frames
module mcu_link #(
    parameter CLK_FREQ_HZ,
    parameter BAUD_RATE       = 115_200,  // bits per second, must match the ESP32
    parameter FRAME_PERIOD_MS = 10,       // one frame to the ESP32 every 10 ms, in every state
    parameter LINK_TIMEOUT_MS = 50        // no valid ESP32 frame for this long = ESP32 lost
)(
    input  logic clk,
    input  logic reset_n,

    // UART pins
    input  logic uart_rx,
    output logic uart_tx,

    // status sent to the ESP32
    input  logic [2:0] state_code,
    input  logic [2:0] fault_code,
    input  logic relay2_en,      // relay 2 (PSU charging port) state

    // command received from the ESP32
    output logic [1:0] mcu_cmd,  // last valid command, 00 (none) while the ESP32 is lost
    output logic mcu_charge_stop,  // ESP32 asks to stop charging (open relay 2), 0 while the ESP32 is lost
    output logic mcu_alive       // a valid ESP32 frame arrived within LINK_TIMEOUT_MS
);

// frame layout: header, data, header XOR data
localparam logic [7:0] FPGA_HEADER = 8'hA5;  // first byte of every FPGA -> ESP32 frame
localparam logic [7:0] MCU_HEADER  = 8'h5A;  // first byte of every ESP32 -> FPGA frame
localparam logic [1:0] CMD_NONE    = 2'b00;

// timing in clock cycles
localparam integer FRAME_PERIOD_CYCLES = FRAME_PERIOD_MS * (CLK_FREQ_HZ / 1_000);
localparam integer LINK_TIMEOUT_CYCLES = LINK_TIMEOUT_MS * (CLK_FREQ_HZ / 1_000);

// transmit sequence states
typedef enum logic [1:0]
{
    TX_IDLE      = 2'd0,  // waiting for the next frame time
    TX_START     = 2'd1,  // giving the current byte to uart_tx
    TX_WAIT_BUSY = 2'd2,  // waiting for uart_tx to take the byte
    TX_WAIT_DONE = 2'd3   // waiting for uart_tx to finish the byte
} tx_state_e;

// receive parser states
typedef enum logic [1:0]
{
    RX_WAIT_HEADER  = 2'd0,  // waiting for MCU_HEADER
    RX_WAIT_COMMAND = 2'd1,  // waiting for the command byte
    RX_WAIT_CHECK   = 2'd2   // waiting for the checksum byte
} rx_state_e;

// signals to and from the UART modules
logic [7:0] tx_byte;
logic tx_start;
logic tx_busy;
logic [7:0] rx_byte;
logic rx_byte_valid;

// transmit registers
tx_state_e tx_state;
logic [31:0] frame_counter;    // clock cycles since the last frame started
logic [7:0] tx_data_byte;      // state, fault code and relay 2 state of the frame being sent
logic [1:0] tx_byte_index;     // 0 = header, 1 = data, 2 = checksum

// receive registers
rx_state_e rx_state;
logic [7:0] rx_command_byte;   // command byte of the frame being received
logic [31:0] link_counter;     // clock cycles since the last valid frame, stops at LINK_TIMEOUT_CYCLES
logic frame_seen;              // at least one valid frame since reset





// UART transmitter instance
uart_tx #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .BAUD_RATE   (BAUD_RATE)
) u_uart_tx (
    .clk     (clk),
    .reset_n (reset_n),
    .data    (tx_byte),
    .start   (tx_start),
    .busy    (tx_busy),
    .tx      (uart_tx)
);

// UART receiver instance
uart_rx #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .BAUD_RATE   (BAUD_RATE)
) u_uart_rx (
    .clk        (clk),
    .reset_n    (reset_n),
    .rx         (uart_rx),
    .data       (rx_byte),
    .data_valid (rx_byte_valid)
);





// byte to send: header, data, then header XOR data
always_comb begin
    case (tx_byte_index)
        2'd0:    tx_byte = FPGA_HEADER;
        2'd1:    tx_byte = tx_data_byte;
        default: tx_byte = FPGA_HEADER ^ tx_data_byte;
    endcase
end





// transmit block: one 3-byte frame every FRAME_PERIOD_MS
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        tx_state <= TX_IDLE;
        frame_counter <= 32'd0;
        tx_data_byte <= 8'd0;
        tx_byte_index <= 2'd0;
        tx_start <= 1'b0;
    end
    else begin
        // default value for 1-clock pulse
        tx_start <= 1'b0;

        if (frame_counter == FRAME_PERIOD_CYCLES - 1) begin
            frame_counter <= 32'd0;
        end
        else begin
            frame_counter <= frame_counter + 1'b1;
        end

        case (tx_state)
            TX_IDLE: begin
                if (frame_counter == FRAME_PERIOD_CYCLES - 1) begin
                    tx_data_byte <= {state_code, fault_code, relay2_en, 1'b0};  // taken once per frame
                    tx_byte_index <= 2'd0;
                    tx_state <= TX_START;
                end
            end

            TX_START: begin
                tx_start <= 1'b1;
                tx_state <= TX_WAIT_BUSY;
            end

            TX_WAIT_BUSY: begin
                if (tx_busy) begin
                    tx_state <= TX_WAIT_DONE;
                end
            end

            TX_WAIT_DONE: begin
                if (!tx_busy) begin
                    if (tx_byte_index == 2'd2) begin
                        tx_state <= TX_IDLE;
                    end
                    else begin
                        tx_byte_index <= tx_byte_index + 1'b1;
                        tx_state <= TX_START;
                    end
                end
            end

            default: begin
                tx_state <= TX_IDLE;
            end
        endcase
    end
end





// receive block: checks each ESP32 frame, a dropped byte that equals MCU_HEADER starts a new frame (resync)
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        rx_state <= RX_WAIT_HEADER;
        rx_command_byte <= 8'd0;
        link_counter <= 32'd0;
        frame_seen <= 1'b0;
        mcu_cmd <= CMD_NONE;
        mcu_charge_stop <= 1'b0;
        mcu_alive <= 1'b0;
    end
    else begin
        // time since the last valid frame, the command is forgotten when the ESP32 is lost
        if (link_counter < LINK_TIMEOUT_CYCLES) begin
            link_counter <= link_counter + 1'b1;
        end
        else begin
            mcu_cmd <= CMD_NONE;
            mcu_charge_stop <= 1'b0;
        end

        if (frame_seen && link_counter < LINK_TIMEOUT_CYCLES) begin
            mcu_alive <= 1'b1;
        end
        else begin
            mcu_alive <= 1'b0;
        end

        if (rx_byte_valid) begin
            case (rx_state)
                RX_WAIT_HEADER: begin
                    if (rx_byte == MCU_HEADER) begin
                        rx_state <= RX_WAIT_COMMAND;
                    end
                end

                RX_WAIT_COMMAND: begin
                    if (rx_byte[7:3] == 5'd0) begin
                        rx_command_byte <= rx_byte;
                        rx_state <= RX_WAIT_CHECK;
                    end
                    else if (rx_byte == MCU_HEADER) begin
                        rx_state <= RX_WAIT_COMMAND;
                    end
                    else begin
                        rx_state <= RX_WAIT_HEADER;
                    end
                end

                RX_WAIT_CHECK: begin
                    if (rx_byte == (MCU_HEADER ^ rx_command_byte)) begin
                        mcu_cmd <= rx_command_byte[1:0];
                        mcu_charge_stop <= rx_command_byte[2];
                        frame_seen <= 1'b1;
                        link_counter <= 32'd0;
                        rx_state <= RX_WAIT_HEADER;
                    end
                    else if (rx_byte == MCU_HEADER) begin
                        rx_state <= RX_WAIT_COMMAND;
                    end
                    else begin
                        rx_state <= RX_WAIT_HEADER;
                    end
                end

                default: begin
                    rx_state <= RX_WAIT_HEADER;
                end
            endcase
        end
    end
end

endmodule
