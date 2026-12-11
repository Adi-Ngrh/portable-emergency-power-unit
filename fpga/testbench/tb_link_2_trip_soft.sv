/*
 * Group A case 2: ESP32 TRIP soft, then RESET
 *
 * Expected:
 *   - TRIP soft: the FPGA goes to SHUTDOWN with fault code 110 (ESP32 trip), relay 1 opens, the buzzer stays off.
 *   - Frames without a command: the FPGA stays in SHUTDOWN, waiting for RESET.
 *   - RESET: the FPGA goes through OFF to BOOT (relay 1 closes), then NORMAL after the soft-start.
 */

`timescale 1ns / 1ps

module tb_link_2_trip_soft;

// board clock 27 MHz, the same as the Tang Nano 4K on-board oscillator
localparam integer CLK_FREQ_HZ   = 27_000_000;
localparam real    CLK_PERIOD_NS = 1_000_000_000.0 / CLK_FREQ_HZ;

// UART bit time of the ESP32 at 115200 baud (8.68 us), the FPGA's own bit time is 234 clocks (8.67 us)
localparam real BIT_NS = 1_000_000_000.0 / 115_200;

// the ESP32 sends one frame every 10 ms
localparam integer FRAME_PERIOD_NS = 10_000_000;

// soft-start shortened from 500 ms for the simulation, long enough for one FPGA frame (every 10 ms) to report BOOT
localparam integer SOFT_START_MS = 20;

// one millisecond in simulation time units
localparam integer MS = 1_000_000;

// longest time the test may take, a signal change that never comes ends the test as FAIL
localparam integer TIMEOUT_MS = 200;

// frame headers and codes, must match mcu_link.sv and fsm.sv
localparam logic [7:0] FPGA_HEADER    = 8'hA5;
localparam logic [7:0] MCU_HEADER     = 8'h5A;
localparam logic [1:0] CMD_NONE       = 2'b00;
localparam logic [1:0] CMD_TRIP_SOFT  = 2'b01;
localparam logic [1:0] CMD_RESET      = 2'b11;
localparam logic [2:0] STATE_BOOT     = 3'b001;
localparam logic [2:0] STATE_NORMAL   = 3'b010;
localparam logic [2:0] STATE_SHUTDOWN = 3'b011;
localparam logic [2:0] FAULT_MCU_TRIP = 3'b110;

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

// pull-ups on the open-drain lines like on the board, no sensor is attached in group A
pullup (ina219_1_scl);
pullup (ina219_1_sda);
pullup (ina219_2_scl);
pullup (ina219_2_sda);
pullup (ds18b20_dq);

// ESP32 model settings, changed by the test
logic       esp32_sending = 1'b0;  // 1 = send a frame every 10 ms, like the firmware once its self-test passed
logic [1:0] esp32_cmd     = CMD_NONE;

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

// soft-start of the FSM shortened for the simulation, fsm.sv itself is not changed
defparam dut.u_fsm.SOFT_START_MS = SOFT_START_MS;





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
    // reset, ESP32 frames from the start, wait until NORMAL (status LED on)
    reset_n = 1'b0;
    #(10 * CLK_PERIOD_NS);
    reset_n = 1'b1;
    esp32_sending = 1'b1;
    @(posedge status_led);

    // TRIP soft: SHUTDOWN with fault code 110 (ESP32 trip), relay 1 opens
    esp32_cmd = CMD_TRIP_SOFT;
    @(negedge relay_en);
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_SHUTDOWN, "TRIP soft: FPGA frame says SHUTDOWN");
    check(fpga_fault === FAULT_MCU_TRIP, "SHUTDOWN: fault code 110 (ESP32 trip)");
    check(relay_en === 1'b0, "SHUTDOWN: relay 1 open");
    check(buzzer === 1'b0, "SHUTDOWN: buzzer off");

    // the ESP32 stops the trip once SHUTDOWN is confirmed: a frame without command must not change SHUTDOWN
    esp32_cmd = CMD_NONE;
    wait (dut.u_mcu_link.mcu_cmd === CMD_NONE);
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_SHUTDOWN, "no command: still SHUTDOWN, waiting for RESET");
    check(relay_en === 1'b0, "still SHUTDOWN: relay 1 open");

    // RESET: OFF, then BOOT at once (ESP32 frames and sensors OK), relay 1 closes again
    esp32_cmd = CMD_RESET;
    @(posedge relay_en);
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_BOOT, "RESET: FPGA left SHUTDOWN, FPGA frame says BOOT");

    // the ESP32 stops RESET once the FPGA left SHUTDOWN, NORMAL after the soft-start
    esp32_cmd = CMD_NONE;
    @(posedge status_led);
    wait_fpga_frame_after($realtime);
    check(fpga_state === STATE_NORMAL, "after the soft-start: FPGA frame says NORMAL");
    check(relay_en === 1'b1, "NORMAL: relay 1 closed");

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
