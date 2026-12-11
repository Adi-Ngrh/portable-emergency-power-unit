`timescale 1ns / 1ps

// DS18B20 model for the testbenches: 1-Wire slave with the commands ds18b20_reader.sv uses
module ds18b20_model #(
    parameter logic [63:0] ID = 64'h28_00_00_00_00_00_00_00  // 64-bit ROM ID in the order the reader sends it (family code 28 first)
)(
    inout  wire                dq,
    input  logic               connected,   // 1 = on the line, 0 = disconnected (never pulls the line low)
    input  logic signed [15:0] temperature  // temperature the sensor measures, 1 LSB = 1/16 degC (use 0.5 degC steps, the reader sets 9-bit)
);

// ROM and function commands, same as ds18b20_reader.sv
localparam logic [7:0] CMD_SKIP_ROM         = 8'hCC;
localparam logic [7:0] CMD_MATCH_ROM        = 8'h55;
localparam logic [7:0] CMD_CONVERT_T        = 8'h44;
localparam logic [7:0] CMD_READ_SCRATCHPAD  = 8'hBE;
localparam logic [7:0] CMD_WRITE_SCRATCHPAD = 8'h4E;

// 1-Wire timing of the sensor in ns, inside the datasheet limits
localparam integer SAMPLE_NS        = 30_000;   // reads the master's bit 30 us after the falling edge (datasheet 15 to 60 us)
localparam integer READ_0_LOW_NS    = 30_000;   // holds the line low 30 us to send a 0 (the master samples before 15 us)
localparam integer RESET_MIN_LOW_NS = 450_000;  // a low pulse at least this long is a reset (the master sends 480 us)
localparam integer PRESENCE_WAIT_NS = 30_000;   // presence pulse starts 30 us after the reset ends (datasheet 15 to 60 us)
localparam integer PRESENCE_LOW_NS  = 120_000;  // presence pulse length (datasheet 60 to 240 us)

logic               drive_low            = 1'b0;        // 1 = the sensor pulls the line low
logic signed [15:0] temperature_register = 16'sh0550;   // power-on value of a real DS18B20 (+85 degC)
logic [7:0]         alarm_high           = 8'h4B;       // TH, power-on value
logic [7:0]         alarm_low            = 8'h46;       // TL, power-on value
logic [7:0]         config_register      = 8'h7F;       // power-on value (12-bit)

assign dq = drive_low ? 1'b0 : 1'bz;





// CRC-8 of one more byte (polynomial x^8 + x^5 + x^4 + 1, LSB first), the same CRC the reader checks
function automatic logic [7:0] crc8_add(input logic [7:0] crc_in, input logic [7:0] data);
    logic [7:0] crc;

    crc = crc_in;
    for (int i = 0; i < 8; i++) begin
        if ((crc[0] ^ data[i]) == 1'b1) begin
            crc = {1'b0, crc[7:1]} ^ 8'h8C;
        end
        else begin
            crc = {1'b0, crc[7:1]};
        end
    end
    return crc;
endfunction





// one time slot or reset from the master: sends send_bit if sending, returns the master's bit and whether it was a reset
task automatic slot(input logic sending, input logic send_bit, output logic master_bit, output logic was_reset);
    realtime fall_ns;

    @(negedge dq);
    fall_ns = $realtime;
    if (connected && sending && send_bit == 1'b0) begin
        drive_low = 1'b1;
        #(READ_0_LOW_NS);
        drive_low = 1'b0;
    end
    else begin
        #(SAMPLE_NS);
    end
    master_bit = dq;

    // the low pulse ends when the line goes high again, a long one is a reset and gets a presence pulse
    if (dq === 1'b0) begin
        @(posedge dq);
    end
    was_reset = ($realtime - fall_ns >= RESET_MIN_LOW_NS);
    if (was_reset && connected) begin
        #(PRESENCE_WAIT_NS);
        drive_low = 1'b1;
        #(PRESENCE_LOW_NS);
        drive_low = 1'b0;
    end
endtask

// receive one byte from the master, LSB first, stops early on a reset
task automatic receive_byte(output logic [7:0] value, output logic got_reset);
    logic master_bit;

    value     = 8'h00;
    got_reset = 1'b0;
    for (int i = 0; i < 8 && !got_reset; i++) begin
        slot(1'b0, 1'b1, master_bit, got_reset);
        value[i] = master_bit;
    end
endtask

// send one byte to the master, LSB first, stops early on a reset
task automatic send_byte(input logic [7:0] value, output logic got_reset);
    logic master_bit;

    got_reset = 1'b0;
    for (int i = 0; i < 8 && !got_reset; i++) begin
        slot(1'b1, value[i], master_bit, got_reset);
    end
endtask





// one transaction after a reset: ROM command, then a function command if this sensor is selected, stops early on a reset
task automatic transaction(output logic got_reset);
    logic [7:0]  command;
    logic [7:0]  id_byte;
    logic [63:0] id_left;
    logic        selected;
    logic [7:0]  value;
    logic [7:0]  scratchpad [0:8];
    logic [7:0]  crc;

    // ROM command: Skip ROM selects every sensor, Match ROM only the sensor whose ID follows
    receive_byte(command, got_reset);
    selected = 1'b0;
    if (!got_reset && command == CMD_SKIP_ROM) begin
        selected = 1'b1;
    end
    else if (!got_reset && command == CMD_MATCH_ROM) begin
        selected = 1'b1;
        id_left  = ID;
        for (int i = 0; i < 8 && !got_reset; i++) begin
            receive_byte(id_byte, got_reset);
            if (id_byte != id_left[63:56]) begin
                selected = 1'b0;
            end
            id_left = {id_left[55:0], 8'd0};
        end
    end

    // function command, only for a selected sensor
    if (selected && !got_reset) begin
        receive_byte(command, got_reset);
    end
    if (selected && !got_reset) begin
        if (command == CMD_WRITE_SCRATCHPAD) begin
            receive_byte(alarm_high, got_reset);
            if (!got_reset) begin
                receive_byte(alarm_low, got_reset);
            end
            if (!got_reset) begin
                receive_byte(value, got_reset);
            end
            if (!got_reset) begin
                config_register = {1'b0, value[6:5], 5'b11111};  // on a real DS18B20 bit 7 reads 0 and bits 4..0 read 1
            end
        end
        else if (command == CMD_CONVERT_T) begin
            temperature_register = temperature;  // the model converts at once, the reader waits its conversion time anyway
        end
        else if (command == CMD_READ_SCRATCHPAD) begin
            scratchpad[0] = temperature_register[7:0];
            scratchpad[1] = temperature_register[15:8];
            scratchpad[2] = alarm_high;
            scratchpad[3] = alarm_low;
            scratchpad[4] = config_register;
            scratchpad[5] = 8'hFF;  // reserved
            scratchpad[6] = 8'h0C;  // reserved
            scratchpad[7] = 8'h10;  // reserved
            crc = 8'h00;
            for (int i = 0; i < 8; i++) begin
                crc = crc8_add(crc, scratchpad[i]);
            end
            scratchpad[8] = crc;
            for (int i = 0; i < 9 && !got_reset; i++) begin
                send_byte(scratchpad[i], got_reset);
            end
        end
    end
endtask





// sensor behaviour: wait for a reset, then handle one transaction, again and again
initial begin
    logic master_bit;
    logic got_reset;

    got_reset = 1'b0;
    forever begin
        if (got_reset && connected) begin
            transaction(got_reset);
        end
        else begin
            slot(1'b0, 1'b1, master_bit, got_reset);
        end
    end
end

endmodule
