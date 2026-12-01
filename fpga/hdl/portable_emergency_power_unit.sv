`timescale 1ns / 1ps

// top level: ESP32 link, sensor readers, FEE and FSM wired together internally
module portable_emergency_power_unit #(
    parameter CLK_FREQ_HZ = 27_000_000   // 27 MHz on-board oscillator (tang nano 4k)
)(
    input  logic clk,
    input  logic reset_n,

    // ESP32 link (UART)
    input  logic uart_rx,     // from ESP32 GPIO13 (UART2 TX)
    output logic uart_tx,     // to ESP32 GPIO35 (UART2 RX)

    // relay and indicators
    output logic relay_en,    // high = relay closed, drives the relay driver transistor
    output logic buzzer,      // high in CRITICAL, drives the buzzer driver transistor
    output logic status_led,  // on-board LED, high in NORMAL

    // Sensor B (INA226) and DS18B20 B
    inout  wire  ina226_scl,  // INA226 voltage/current sensor I2C clock pin (open-drain)
    inout  wire  ina226_sda,  // INA226 voltage/current sensor I2C data pin (open-drain)
    inout  wire  ds18b20_dq   // DS18B20 temperature sensor data pin (needs external 4.7k pull-up to 3.3V)
);

    // current resolution shared by ina226_reader and the FEE (microampere per bit), both must use the same value
    localparam INA226_CURRENT_LSB_UA = 1000;

    // internal nets: INA226 reader -> FEE
    logic [15:0] bus_voltage;         // 1 LSB = 1.25 mV
    logic signed [15:0] current;      // 1 LSB = INA226_CURRENT_LSB_UA microampere
    logic measurement_valid;
    logic measurement_error;

    // internal nets: DS18B20 reader -> FEE
    logic signed [15:0] temperature;  // 1 LSB = 1/16 °C
    logic temperature_valid;
    logic temperature_error;

    // internal nets: FEE -> FSM
    logic critical_fault;
    logic shutdown_fault;
    logic [2:0] fee_fault_code;
    logic sensors_ok;

    // internal nets: ESP32 link <-> FSM
    logic mcu_alive;
    logic [1:0] mcu_cmd;
    logic [2:0] state_code;
    logic [2:0] fault_code;

    // ==================== ESP32 link instance (UART frames every 10 ms, both directions) ====================
    mcu_link #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ)
    ) u_mcu_link (
        .clk               (clk),
        .reset_n           (reset_n),
        .uart_rx           (uart_rx),
        .uart_tx           (uart_tx),
        .state_code        (state_code),        // FSM -> ESP32
        .fault_code        (fault_code),        // FSM -> ESP32

        .mcu_cmd           (mcu_cmd),
        .mcu_alive         (mcu_alive)
    );

    // ==================== DS18B20 temperature reader instance ====================
    ds18b20_reader #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ)
    ) u_ds18b20 (
        .clk               (clk),
        .reset_n           (reset_n),
        .dq                (ds18b20_dq),

        .temperature       (temperature),
        .temperature_valid (temperature_valid),
        .temperature_error (temperature_error)
    );

    // ==================== INA226 voltage/current reader instance ====================
    ina226_reader #(
    .CLK_FREQ_HZ    (CLK_FREQ_HZ),
    .CURRENT_LSB_UA (INA226_CURRENT_LSB_UA)
    ) u_ina226 (
        .clk               (clk),
        .reset_n           (reset_n),
        .scl               (ina226_scl),
        .sda               (ina226_sda),

        .bus_voltage       (bus_voltage),
        .current           (current),
        .measurement_valid (measurement_valid),
        .measurement_error (measurement_error)
    );

    // ==================== FEE (fault event engine) instance ====================
    fault_event_engine #(
    .CLK_FREQ_HZ    (CLK_FREQ_HZ),
    .CURRENT_LSB_UA (INA226_CURRENT_LSB_UA)
    ) u_fee (
        .clk                   (clk),
        .reset_n               (reset_n),
        .bus_voltage           (bus_voltage),       // INA226 reader -> FEE
        .current               (current),           // INA226 reader -> FEE
        .measurement_valid     (measurement_valid), // INA226 reader -> FEE
        .measurement_error     (measurement_error), // INA226 reader -> FEE
        .temperature           (temperature),       // DS18B20 reader -> FEE
        .temperature_valid     (temperature_valid), // DS18B20 reader -> FEE
        .temperature_error     (temperature_error), // DS18B20 reader -> FEE

        .critical_fault        (critical_fault),
        .shutdown_fault        (shutdown_fault),
        .fault_code            (fee_fault_code),
        .sensors_ok            (sensors_ok)
    );

    // ==================== FSM (power-state machine) instance ====================
    power_state_machine #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ)
    ) u_fsm (
        .clk               (clk),
        .reset_n           (reset_n),
        .mcu_alive         (mcu_alive),         // ESP32 link -> FSM
        .mcu_cmd           (mcu_cmd),           // ESP32 link -> FSM
        .sensors_ok        (sensors_ok),        // FEE -> FSM
        .critical_fault    (critical_fault),    // FEE -> FSM
        .shutdown_fault    (shutdown_fault),    // FEE -> FSM
        .fee_fault_code    (fee_fault_code),    // FEE -> FSM

        .state_code        (state_code),
        .fault_code        (fault_code),
        .relay_en          (relay_en),
        .buzzer            (buzzer),
        .status_led        (status_led)
    );

endmodule
