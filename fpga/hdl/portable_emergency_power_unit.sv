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

    // relays and indicators
    output logic relay_en,    // high = relay 1 closed (charging system), drives the relay driver transistor
    output logic relay2_en,   // high = relay 2 closed (PSU charging port), drives the relay driver transistor
    output logic buzzer,      // high in CRITICAL, drives the buzzer driver transistor
    output logic status_led,  // on-board LED, high in NORMAL

    // Sensor B1 (INA219, charging system path), Sensor B2 (INA219, PSU charging port path), DS18B20 B
    inout  wire  ina219_1_scl,  // Sensor B1 I2C clock pin (open-drain)
    inout  wire  ina219_1_sda,  // Sensor B1 I2C data pin (open-drain)
    inout  wire  ina219_2_scl,  // Sensor B2 I2C clock pin (open-drain)
    inout  wire  ina219_2_sda,  // Sensor B2 I2C data pin (open-drain)
    inout  wire  ds18b20_dq     // DS18B20 temperature sensor data pin (needs external 4.7k pull-up to 3.3V)
);

    // current resolution shared by both ina219_reader instances and the FEE (microampere per bit), all must use the same value
    localparam INA219_CURRENT_LSB_UA = 1000;

    // internal nets: INA219 reader 1 -> FEE
    logic [15:0] bus_voltage_mv;
    logic signed [15:0] current;      // 1 LSB = INA219_CURRENT_LSB_UA microampere
    logic measurement_valid;
    logic measurement_error;

    // internal nets: INA219 reader 2 -> FEE
    logic [15:0] charge_voltage_mv;
    logic signed [15:0] charge_current;  // 1 LSB = INA219_CURRENT_LSB_UA microampere
    logic charge_measurement_valid;
    logic charge_measurement_error;

    // internal nets: DS18B20 reader -> FEE
    logic signed [15:0] temperature;  // 1 LSB = 1/16 °C
    logic temperature_valid;
    logic temperature_error;

    // internal nets: FEE -> FSM
    logic critical_fault;
    logic shutdown_fault;
    logic [2:0] fee_fault_code;
    logic sensors_ok;
    logic charger_present;
    logic battery_full;
    logic charge_current_low;
    logic charge_overcurrent;

    // internal nets: ESP32 link <-> FSM
    logic mcu_alive;
    logic [1:0] mcu_cmd;
    logic mcu_charge_stop;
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
        .relay2_en         (relay2_en),         // FSM -> ESP32

        .mcu_cmd           (mcu_cmd),
        .mcu_charge_stop   (mcu_charge_stop),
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

    // ==================== INA219 reader 1 instance (Sensor B1, I2C bus 1) ====================
    ina219_reader #(
    .CLK_FREQ_HZ    (CLK_FREQ_HZ),
    .CURRENT_LSB_UA (INA219_CURRENT_LSB_UA)
    ) u_ina219_1 (
        .clk               (clk),
        .reset_n           (reset_n),
        .scl               (ina219_1_scl),
        .sda               (ina219_1_sda),

        .bus_voltage_mv    (bus_voltage_mv),
        .current           (current),
        .measurement_valid (measurement_valid),
        .measurement_error (measurement_error)
    );

    // ==================== INA219 reader 2 instance (Sensor B2, I2C bus 2) ====================
    ina219_reader #(
    .CLK_FREQ_HZ    (CLK_FREQ_HZ),
    .CURRENT_LSB_UA (INA219_CURRENT_LSB_UA)
    ) u_ina219_2 (
        .clk               (clk),
        .reset_n           (reset_n),
        .scl               (ina219_2_scl),
        .sda               (ina219_2_sda),

        .bus_voltage_mv    (charge_voltage_mv),
        .current           (charge_current),
        .measurement_valid (charge_measurement_valid),
        .measurement_error (charge_measurement_error)
    );

    // ==================== FEE (fault event engine) instance ====================
    fault_event_engine #(
    .CLK_FREQ_HZ    (CLK_FREQ_HZ),
    .CURRENT_LSB_UA (INA219_CURRENT_LSB_UA)
    ) u_fee (
        .clk                      (clk),
        .reset_n                  (reset_n),
        .bus_voltage_mv           (bus_voltage_mv),           // INA219 reader 1 -> FEE
        .current                  (current),                  // INA219 reader 1 -> FEE
        .measurement_valid        (measurement_valid),        // INA219 reader 1 -> FEE
        .measurement_error        (measurement_error),        // INA219 reader 1 -> FEE
        .charge_voltage_mv        (charge_voltage_mv),        // INA219 reader 2 -> FEE
        .charge_current           (charge_current),           // INA219 reader 2 -> FEE
        .charge_measurement_valid (charge_measurement_valid), // INA219 reader 2 -> FEE
        .charge_measurement_error (charge_measurement_error), // INA219 reader 2 -> FEE
        .temperature              (temperature),              // DS18B20 reader -> FEE
        .temperature_valid        (temperature_valid),        // DS18B20 reader -> FEE
        .temperature_error        (temperature_error),        // DS18B20 reader -> FEE

        .critical_fault           (critical_fault),
        .shutdown_fault           (shutdown_fault),
        .fault_code               (fee_fault_code),
        .sensors_ok               (sensors_ok),
        .charger_present          (charger_present),
        .battery_full             (battery_full),
        .charge_current_low       (charge_current_low),
        .charge_overcurrent       (charge_overcurrent)
    );

    // ==================== FSM (power-state machine) instance ====================
    power_state_machine #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ)
    ) u_fsm (
        .clk                (clk),
        .reset_n            (reset_n),
        .mcu_alive          (mcu_alive),          // ESP32 link -> FSM
        .mcu_cmd            (mcu_cmd),            // ESP32 link -> FSM
        .mcu_charge_stop    (mcu_charge_stop),    // ESP32 link -> FSM
        .sensors_ok         (sensors_ok),         // FEE -> FSM
        .critical_fault     (critical_fault),     // FEE -> FSM
        .shutdown_fault     (shutdown_fault),     // FEE -> FSM
        .fee_fault_code     (fee_fault_code),     // FEE -> FSM
        .charger_present    (charger_present),    // FEE -> FSM
        .battery_full       (battery_full),       // FEE -> FSM
        .charge_current_low (charge_current_low), // FEE -> FSM
        .charge_overcurrent (charge_overcurrent), // FEE -> FSM

        .state_code         (state_code),
        .fault_code         (fault_code),
        .relay_en           (relay_en),
        .relay2_en          (relay2_en),
        .buzzer             (buzzer),
        .status_led         (status_led)
    );

endmodule
