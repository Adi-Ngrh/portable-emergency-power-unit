/*
 * Group B case 9: undervoltage on Sensor B1, then RESET
 *
 * Expected:
 *   - Sensor B1 measures 11.9 V (limit 12.0 V): after 3 readings in a row the FPGA goes to SHUTDOWN with fault code 100, relay 1 opens.
 *   - Battery at 12.9 V (release is above 13.0 V): RESET is refused, the FPGA stays SHUTDOWN.
 *   - Battery at 13.1 V: RESET is accepted, the FPGA goes to BOOT (relay 1 closes), then NORMAL after the soft-start.
 */

`timescale 1ns / 1ps

module tb_sensor_9_undervoltage;

// board clock 27 MHz, the same as the Tang Nano 4K on-board oscillator
localparam integer CLK_FREQ_HZ   = 27_000_000;
localparam real    CLK_PERIOD_NS = 1_000_000_000.0 / CLK_FREQ_HZ;

// UART bit time of the ESP32 at 115200 baud (8.68 us), the FPGA's own bit time is 234 clocks (8.67 us)
localparam real BIT_NS = 1_000_000_000.0 / 115_200;

// the ESP32 sends one frame every 10 ms
localparam integer FRAME_PERIOD_NS = 10_000_000;

// soft-start shortened from 500 ms for the simulation, long enough for one FPGA frame (every 10 ms) to report BOOT
localparam integer SOFT_START_MS = 20;

// DS18B20 conversion wait shortened from 94 ms for the simulation, the sensor models convert at once
localparam integer CONVERSION_TIME_MS = 1;

// IDs of the two DS18B20 B models (test values), the reader gets the same ones
localparam logic [63:0] DS18B20_1_ID = 64'h28_A1_00_00_00_00_00_01;
localparam logic [63:0] DS18B20_2_ID = 64'h28_A2_00_00_00_00_00_02;

// one millisecond in simulation time units
localparam integer MS = 1_000_000;

// longest time the test may take, a signal change that never comes ends the test as FAIL
localparam integer TIMEOUT_MS = 400;

// frame headers and codes, must match mcu_link.sv, fsm.sv and fee.sv
localparam logic [7:0] FPGA_HEADER    = 8'hA5;
localparam logic [7:0] MCU_HEADER     = 8'h5A;
localparam logic [1:0] CMD_NONE       = 2'b00;
localparam logic [1:0] CMD_RESET      = 2'b11;
localparam logic [2:0] STATE_BOOT     = 3'b001;
localparam logic [2:0] STATE_NORMAL   = 3'b010;
localparam logic [2:0] STATE_SHUTDOWN = 3'b011;
localparam logic [2:0] FAULT_UNDERVOLTAGE    = 3'b100;

// DUT pins
logic clk;
logic reset_n;
logic uart_rx;
logic uart_tx;
logic relay_en;
logic relay2_en;
logic buzzer;
logic status_led;
wire  ina219_1_scl;
wire  ina219_1_sda;
wire  ina219_2_scl;
wire  ina219_2_sda;
wire  ds18b20_dq;

// pull-ups on the open-drain lines like on the board
pullup (ina219_1_scl);
pullup (ina219_1_sda);
pullup (ina219_2_scl);
pullup (ina219_2_sda);
pullup (ds18b20_dq);

// ESP32 model settings, changed by the test
logic       esp32_sending = 1'b0;  // 1 = send a frame every 10 ms, like the firmware once its self-test passed
logic [1:0] esp32_cmd     = CMD_NONE;

// what the sensor models measure, changed by the test
logic               b1_answer      = 1'b1;       // Sensor B1 answers on I2C bus 1
logic [15:0]        b1_voltage_mv  = 16'd13000;  // Sensor B1 bus voltage = battery voltage
logic signed [15:0] b1_current_ma  = 16'sd5000;  // Sensor B1 current (charging system load)
logic               b2_answer      = 1'b1;       // Sensor B2 answers on I2C bus 2
logic [15:0]        b2_voltage_mv  = 16'd0;      // Sensor B2 bus voltage = charging port voltage, 0 = no charger
logic signed [15:0] b2_current_ma  = 16'sd0;     // Sensor B2 current, positive = into the battery
logic               t1_connected   = 1'b1;       // DS18B20 B1 on the 1-Wire line
logic signed [15:0] t1_temperature = 16'sd480;   // DS18B20 B1 temperature, 1 LSB = 1/16 degC (480 = 30 degC)
logic               t2_connected   = 1'b1;       // DS18B20 B2 on the 1-Wire line
logic signed [15:0] t2_temperature = 16'sd320;   // DS18B20 B2 temperature, 1 LSB = 1/16 degC (320 = 20 degC)

// triggered at the end of each ESP32 frame
event esp32_frame_sent;

// fields of the last valid FPGA frame
logic [2:0] fpga_state;
logic [2:0] fpga_fault;
realtime    fpga_frame_start_ns;  // time the start bit of that frame began

// triggered when a valid FPGA frame has been received
event fpga_frame_received;

// failed checks, for the result line
int error_count = 0;





// device under test
portable_emergency_power_unit #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ)
) dut (
    .clk          (clk),
    .reset_n      (reset_n),
    .uart_rx      (uart_rx),
    .uart_tx      (uart_tx),
    .relay_en     (relay_en),
    .relay2_en    (relay2_en),
    .buzzer       (buzzer),
    .status_led   (status_led),
    .ina219_1_scl (ina219_1_scl),
    .ina219_1_sda (ina219_1_sda),
    .ina219_2_scl (ina219_2_scl),
    .ina219_2_sda (ina219_2_sda),
    .ds18b20_dq   (ds18b20_dq)
);

// shorter waits for the simulation, the RTL files keep their own values
defparam dut.u_fsm.SOFT_START_MS = SOFT_START_MS;
defparam dut.u_ds18b20.CONVERSION_TIME_MS = CONVERSION_TIME_MS;

// all FPGA sensors attached in group B (fee.sv keeps 0 for the board until they are wired)
defparam dut.u_fee.INA219_1_INSTALLED = 1;
defparam dut.u_fee.INA219_2_INSTALLED = 1;
defparam dut.u_fee.DS18B20_INSTALLED  = 1;

// IDs of the DS18B20 B models for the reader (ds18b20_reader.sv keeps its placeholders)
defparam dut.u_ds18b20.SENSOR_1_ID = DS18B20_1_ID;
defparam dut.u_ds18b20.SENSOR_2_ID = DS18B20_2_ID;

// Sensor B1 (INA219 on I2C bus 1, charging system path)
ina219_model u_sensor_b1 (
    .scl        (ina219_1_scl),
    .sda        (ina219_1_sda),
    .answer     (b1_answer),
    .voltage_mv (b1_voltage_mv),
    .current_ma (b1_current_ma)
);

// Sensor B2 (INA219 on I2C bus 2, PSU charging port path)
ina219_model u_sensor_b2 (
    .scl        (ina219_2_scl),
    .sda        (ina219_2_sda),
    .answer     (b2_answer),
    .voltage_mv (b2_voltage_mv),
    .current_ma (b2_current_ma)
);

// DS18B20 B1 and B2 on the same 1-Wire line
ds18b20_model #(
    .ID (DS18B20_1_ID)
) u_ds18b20_b1 (
    .dq          (ds18b20_dq),
    .connected   (t1_connected),
    .temperature (t1_temperature)
);

ds18b20_model #(
    .ID (DS18B20_2_ID)
) u_ds18b20_b2 (
    .dq          (ds18b20_dq),
    .connected   (t2_connected),
    .temperature (t2_temperature)
);





// clock
initial clk = 1'b0;
always #(CLK_PERIOD_NS / 2) clk = ~clk;





// print one check and count it if it failed
task automatic check(input logic ok, input string msg);
    if (ok === 1'b1) begin
        $display("[%0.3f ms] PASS: %s", $realtime / MS, msg);
    end
    else begin
        $display("[%0.3f ms] FAIL: %s", $realtime / MS, msg);
        error_count++;
    end
endtask

// end the test if a signal change it waits for never comes
initial begin
    #(TIMEOUT_MS * MS);
    check(1'b0, "timeout: an expected signal change never came");
    $display("RESULT: FAIL, %0d check(s) failed", error_count);
    $finish;
end





// send one byte to the FPGA: start bit, 8 data bits LSB first, stop bit
task automatic esp32_send_byte(input logic [7:0] value);
    uart_rx = 1'b0;
    #(BIT_NS);
    for (int i = 0; i < 8; i++) begin
        uart_rx = value[i];
        #(BIT_NS);
    end
    uart_rx = 1'b1;
    #(BIT_NS);
endtask

// ESP32 model: header, data (CHARGE_STOP = 0, CMD), checksum, a new frame every 10 ms while esp32_sending is 1
initial begin
    logic [7:0] data;

    uart_rx = 1'b1;
    forever begin
        wait (esp32_sending === 1'b1);
        data = {6'b000000, esp32_cmd};
        fork
            #(FRAME_PERIOD_NS);
            begin
                esp32_send_byte(MCU_HEADER);
                esp32_send_byte(data);
                esp32_send_byte(MCU_HEADER ^ data);
                -> esp32_frame_sent;
            end
        join
    end
end





// read one FPGA byte after its start bit began: sample each bit in its middle
task automatic fpga_read_byte(output logic [7:0] value);
    #(BIT_NS / 2);
    for (int i = 0; i < 8; i++) begin
        #(BIT_NS);
        value[i] = uart_tx;
    end
    #(BIT_NS);
endtask

// FPGA frame receiver: keeps the fields of the last frame, the FPGA must never send a bad frame
initial begin
    logic [7:0] header;
    logic [7:0] data;
    logic [7:0] checksum;
    realtime    start_ns;

    forever begin
        @(negedge uart_tx);
        start_ns = $realtime;
        fpga_read_byte(header);
        @(negedge uart_tx);
        fpga_read_byte(data);
        @(negedge uart_tx);
        fpga_read_byte(checksum);
        if (header == FPGA_HEADER && checksum == (FPGA_HEADER ^ data)) begin
            fpga_state  = data[7:5];
            fpga_fault  = data[4:2];
            fpga_frame_start_ns = start_ns;
            -> fpga_frame_received;
        end
        else begin
            check(1'b0, "FPGA sent a frame with a wrong header or checksum");
        end
    end
end

// wait for the first FPGA frame that started after time t, so its fields show the FPGA after t
task automatic wait_fpga_frame_after(input realtime t);
    @(fpga_frame_received);
    while (fpga_frame_start_ns <= t) begin
        @(fpga_frame_received);
    end
endtask

// end of the test: the next FPGA frame and the pins must show no change, so the last change is visible and settled
task automatic check_stable();
    logic [2:0] last_state;
    logic [3:0] last_pins;

    last_state = fpga_state;
    last_pins  = {relay_en, relay2_en, buzzer, status_led};
    wait_fpga_frame_after($realtime);
    check(fpga_state === last_state && {relay_en, relay2_en, buzzer, status_led} === last_pins,
          "stable: next FPGA frame and the pins show no change");
endtask





// test sequence
initial begin
    // reset, ESP32 frames from the start, the sensors answer: wait until NORMAL (status LED on)
    reset_n = 1'b0;
    #(10 * CLK_PERIOD_NS);
    reset_n = 1'b1;
    esp32_sending = 1'b1;
    @(posedge status_led);

    // Sensor B1 measures 11.9 V (limit 12.0 V): SHUTDOWN after 3 readings in a row, relay 1 opens
    b1_voltage_mv = 16'd11900;
    @(negedge relay_en);
    check(dut.u_fee.undervoltage_counter == 3, "relay 1 opened after 3 readings under the limit");
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_SHUTDOWN, "undervoltage: FPGA frame says SHUTDOWN");
    check(fpga_fault === FAULT_UNDERVOLTAGE, "SHUTDOWN: fault code 100 (undervoltage)");
    check(buzzer === 1'b0, "SHUTDOWN: buzzer off");

    // battery at 12.9 V, below the 13.0 V release: RESET is refused
    b1_voltage_mv = 16'd12900;
    wait (dut.bus_voltage_mv == 16'd12900);
    esp32_cmd = CMD_RESET;
    wait (dut.u_mcu_link.mcu_cmd === CMD_RESET);
    check(dut.u_fee.shutdown_fault === 1'b1, "12.9 V: undervoltage still active (release is above 13.0 V)");
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_SHUTDOWN, "RESET at 12.9 V: refused, FPGA frame still says SHUTDOWN");
    check(relay_en === 1'b0, "still SHUTDOWN: relay 1 open");

    // the ESP32 stops asking, the battery charges to 13.1 V: undervoltage released
    esp32_cmd = CMD_NONE;
    b1_voltage_mv = 16'd13100;
    wait (dut.u_fee.shutdown_fault === 1'b0);

    // RESET again: accepted, OFF -> BOOT, relay 1 closes
    esp32_cmd = CMD_RESET;
    @(posedge relay_en);
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_BOOT, "RESET at 13.1 V: accepted, FPGA frame says BOOT");

    // the ESP32 stops RESET once the FPGA left SHUTDOWN, NORMAL after the soft-start
    esp32_cmd = CMD_NONE;
    @(posedge status_led);
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_NORMAL, "after the soft-start: FPGA frame says NORMAL");

    // no more meaningful change: one more FPGA frame with the same state, then the test ends
    check_stable();

    if (error_count == 0) begin
        $display("RESULT: PASS");
    end
    else begin
        $display("RESULT: FAIL, %0d check(s) failed", error_count);
    end
    $finish;
end

endmodule
