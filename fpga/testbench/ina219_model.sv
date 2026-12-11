`timescale 1ns / 1ps

// INA219 model for the testbenches: I2C slave with the four registers ina219_reader.sv uses
module ina219_model #(
    parameter logic [6:0] ADDRESS = 7'h40  // 7-bit I2C address, the modules have no address pads
)(
    inout  wire                scl,
    inout  wire                sda,
    input  logic               answer,      // 1 = the sensor answers, 0 = it never acknowledges (disconnected)
    input  logic [15:0]        voltage_mv,  // bus voltage the sensor measures, mV
    input  logic signed [15:0] current_ma   // current the sensor reports, mA (1 mA per bit with the reader's calibration)
);

// register addresses, same as ina219_reader.sv
localparam logic [7:0] REG_CONFIGURATION = 8'h00;
localparam logic [7:0] REG_BUS_VOLTAGE   = 8'h02;
localparam logic [7:0] REG_CURRENT       = 8'h04;
localparam logic [7:0] REG_CALIBRATION   = 8'h05;

// what the model is doing on the bus
typedef enum logic [1:0]
{
    BUS_IDLE    = 2'd0,  // not addressed, waiting for a start condition
    BUS_ADDRESS = 2'd1,  // receiving the address byte
    BUS_WRITE   = 2'd2,  // receiving bytes from the master (pointer, then register value)
    BUS_READ    = 2'd3   // sending the selected register to the master
} bus_state_e;

bus_state_e  bus_state            = BUS_IDLE;
logic [3:0]  bit_count            = 4'd0;      // clock pulses of the current byte, the 9th is the acknowledge
logic [7:0]  shift_in             = 8'd0;      // bits received so far, first bit at the top
logic [1:0]  byte_count           = 2'd0;      // bytes received since the address (0 = pointer, 1 = high byte, 2 = low byte)
logic [7:0]  write_high_byte      = 8'd0;      // high byte of a register write
logic [15:0] read_value           = 16'd0;     // register value being sent
logic [7:0]  out_byte             = 8'd0;      // byte being sent, top bit first
logic        master_ack           = 1'b0;      // 1 = the master acknowledged the byte just sent and wants another one
logic        sda_low              = 1'b0;      // 1 = the model pulls SDA low (acknowledge or a 0 data bit)
logic [7:0]  pointer              = 8'd0;      // register selected by the last pointer byte
logic [15:0] config_register      = 16'h399F;  // power-on value of the INA219
logic [15:0] calibration_register = 16'h0000;  // power-on value of the INA219

assign sda = sda_low ? 1'b0 : 1'bz;





// value of a register, the bus voltage register holds the voltage in 4 mV steps in bits 15..3
function automatic logic [15:0] register_value(input logic [7:0] address);
    if (address == REG_CONFIGURATION) begin
        return config_register;
    end
    else if (address == REG_BUS_VOLTAGE) begin
        return (voltage_mv / 16'd4) * 16'd8;
    end
    else if (address == REG_CURRENT) begin
        return current_ma;
    end
    else if (address == REG_CALIBRATION) begin
        return calibration_register;
    end
    else begin
        return 16'h0000;
    end
endfunction





// start condition (also a repeated start): SDA falls while SCL is high
always @(negedge sda) begin
    if (scl === 1'b1) begin
        bus_state = BUS_ADDRESS;
        bit_count = 4'd0;
        sda_low   = 1'b0;
    end
end

// stop condition: SDA rises while SCL is high
always @(posedge sda) begin
    if (scl === 1'b1) begin
        bus_state = BUS_IDLE;
        sda_low   = 1'b0;
    end
end





// rising SCL: the master samples SDA, so the model reads the master's bit or the master's acknowledge
always @(posedge scl) begin
    if (bus_state != BUS_IDLE) begin
        if (bit_count < 4'd8) begin
            shift_in = {shift_in[6:0], sda};
        end
        else if (bus_state == BUS_READ) begin
            master_ack = (sda == 1'b0);
        end
        bit_count = bit_count + 4'd1;
    end
end





// falling SCL: the only moment the model changes SDA
always @(negedge scl) begin
    if (bus_state == BUS_ADDRESS) begin
        if (bit_count == 4'd8) begin
            // address byte complete: acknowledge only this address, and only while the sensor answers
            if (answer && shift_in[7:1] == ADDRESS) begin
                sda_low = 1'b1;
            end
            else begin
                bus_state = BUS_IDLE;
            end
        end
        else if (bit_count == 4'd9) begin
            bit_count  = 4'd0;
            byte_count = 2'd0;
            if (shift_in[0] == 1'b1) begin
                // read: send the selected register, high byte first, starting with its top bit
                bus_state  = BUS_READ;
                read_value = register_value(pointer);
                out_byte   = read_value[15:8];
                sda_low    = (out_byte[7] == 1'b0);
            end
            else begin
                bus_state = BUS_WRITE;
                sda_low   = 1'b0;
            end
        end
    end
    else if (bus_state == BUS_WRITE) begin
        if (bit_count == 4'd8) begin
            // byte complete: acknowledge it and store it
            sda_low = 1'b1;
            if (byte_count == 2'd0) begin
                pointer = shift_in;
            end
            else if (byte_count == 2'd1) begin
                write_high_byte = shift_in;
            end
            else if (byte_count == 2'd2) begin
                if (pointer == REG_CONFIGURATION) begin
                    config_register = {write_high_byte, shift_in};
                end
                else if (pointer == REG_CALIBRATION) begin
                    calibration_register = {write_high_byte, shift_in[7:1], 1'b0};  // bit 0 always reads back 0 on a real INA219
                end
            end
            if (byte_count < 2'd3) begin
                byte_count = byte_count + 2'd1;
            end
        end
        else if (bit_count == 4'd9) begin
            sda_low   = 1'b0;
            bit_count = 4'd0;
        end
    end
    else if (bus_state == BUS_READ) begin
        if (bit_count >= 4'd1 && bit_count <= 4'd7) begin
            // next bit of the byte, top bit first
            sda_low = (out_byte[7 - bit_count] == 1'b0);
        end
        else if (bit_count == 4'd8) begin
            // release SDA so the master can acknowledge
            sda_low = 1'b0;
        end
        else if (bit_count == 4'd9) begin
            bit_count = 4'd0;
            if (master_ack) begin
                out_byte = read_value[7:0];
                sda_low  = (out_byte[7] == 1'b0);
            end
            else begin
                bus_state = BUS_IDLE;
            end
        end
    end
end

endmodule
