`timescale 1ns / 1ps

// fault event engine: compares the FPGA's own sensor readings against the limits and reports the active faults
module fault_event_engine #(
    parameter CLK_FREQ_HZ,
    parameter OVERTEMP_SET_C   = 60,  // overtemperature trips at or above this temperature (°C)
    parameter OVERTEMP_CLEAR_C = 55,  // overtemperature releases below this temperature (°C), must be lower than OVERTEMP_SET_C
    parameter OVERTEMP_READING_COUNT = 3,  // consecutive readings above the limit before overtemperature is reported (1 to 255)
    parameter OVERVOLTAGE_SET_MV    = 14_800,  // overvoltage trips at or above this bus voltage (mV), above the 14.6 V LiFePO4 charging voltage
    parameter OVERVOLTAGE_CLEAR_MV  = 14_400,  // overvoltage releases below this bus voltage (mV), must be lower than OVERVOLTAGE_SET_MV
    parameter UNDERVOLTAGE_SET_MV   = 11_600,  // undervoltage trips at or below this bus voltage (mV), battery empty (4 x 2.9 V)
    parameter UNDERVOLTAGE_CLEAR_MV = 12_000,  // undervoltage releases above this bus voltage (mV), must be higher than UNDERVOLTAGE_SET_MV
    parameter OVERCURRENT_SET_MA    = 20_000,  // overcurrent trips at or above this current in either direction (mA), GUESS: confirm with the team
    parameter OVERCURRENT_CLEAR_MA  = 18_000,  // overcurrent releases below this current (mA), must be lower than OVERCURRENT_SET_MA
    parameter CURRENT_LSB_UA        = 1000,    // current resolution of ina226_reader (microampere per bit), must match ina226_reader
    parameter INA226_READING_COUNT  = 3,       // consecutive INA226 readings beyond a limit before a voltage/current fault is reported (1 to 255)
    parameter SENSOR_FAILURE_MS     = 1        // a reader error must last this long before it counts as a sensor failure
)(
    input logic clk,
    input logic reset_n,

    // INA226 reader (Sensor B)
    input logic [15:0] bus_voltage,         // unsigned, 1 LSB = 1.25 mV
    input logic signed [15:0] current,      // signed, 1 LSB = CURRENT_LSB_UA microampere
    input logic measurement_valid,          // high for 1 clock when new bus_voltage and current values arrive
    input logic measurement_error,          // high while the INA226 reader reports a problem (no answer, wrong data, timeout)

    // DS18B20 reader (DS18B20 B)
    input logic signed [15:0] temperature,  // signed, 1 LSB = 1/16 °C
    input logic temperature_valid,          // high for 1 clock when a new temperature reading arrives
    input logic temperature_error,          // high while the temperature reader reports a problem (no response, CRC error)

    // fault outputs
    output logic critical_fault,            // overcurrent, overvoltage or sensor failure is active
    output logic shutdown_fault,            // undervoltage or overtemperature is active
    output logic [2:0] fault_code,          // highest active fault, only meaningful while one of the two above is high
    output logic sensors_ok                 // both sensors gave a good reading since reset and no sensor failure is active
);

// fault codes sent to the ESP32 (top bit 0 = CRITICAL level, 1 = SHUTDOWN level), the FSM adds MCU lost and MCU trip
localparam logic [2:0] FAULT_OVERCURRENT     = 3'b000;
localparam logic [2:0] FAULT_OVERVOLTAGE     = 3'b001;
localparam logic [2:0] FAULT_SENSOR_FAILURE  = 3'b010;
localparam logic [2:0] FAULT_UNDERVOLTAGE    = 3'b100;
localparam logic [2:0] FAULT_OVERTEMPERATURE = 3'b101;

// overtemperature threshold (converted from °C to DS18B20 format, 1 LSB = 1/16 °C)
localparam logic signed [15:0] overtemperature_set_level   = OVERTEMP_SET_C * 16;
localparam logic signed [15:0] overtemperature_clear_level = OVERTEMP_CLEAR_C * 16;

// voltage thresholds (converted from mV to INA226 bus voltage format, 1 LSB = 1.25 mV, so code = mV * 4 / 5)
localparam logic [15:0] overvoltage_set_level    = OVERVOLTAGE_SET_MV * 4 / 5;
localparam logic [15:0] overvoltage_clear_level  = OVERVOLTAGE_CLEAR_MV * 4 / 5;
localparam logic [15:0] undervoltage_set_level   = UNDERVOLTAGE_SET_MV * 4 / 5;
localparam logic [15:0] undervoltage_clear_level = UNDERVOLTAGE_CLEAR_MV * 4 / 5;

// current thresholds (converted from mA to INA226 current format, 1 LSB = CURRENT_LSB_UA microampere)
localparam logic signed [15:0] overcurrent_set_level   = OVERCURRENT_SET_MA * 1000 / CURRENT_LSB_UA;
localparam logic signed [15:0] overcurrent_clear_level = OVERCURRENT_CLEAR_MA * 1000 / CURRENT_LSB_UA;

// sensor failure debounce in clock cycles
localparam logic [31:0] sensor_failure_threshold = SENSOR_FAILURE_MS * (CLK_FREQ_HZ / 1_000);

// comparator results
logic overtemperature_over_limit;   // result of comparing temperature against the threshold
logic overtemperature_result_ready; // high for 1 clock right after overtemperature_over_limit is updated
logic overvoltage_over_limit;       // result of comparing bus_voltage against the overvoltage threshold
logic undervoltage_under_limit;     // result of comparing bus_voltage against the undervoltage threshold
logic overcurrent_over_limit;       // result of comparing current against the overcurrent threshold
logic ina226_result_ready;          // high for 1 clock right after the three results above are updated

// debounce counters and confirmed faults
logic [7:0]  overcurrent_counter;     // counts readings, not clock cycles
logic [7:0]  overvoltage_counter;     // counts readings, not clock cycles
logic [7:0]  undervoltage_counter;    // counts readings, not clock cycles
logic [7:0]  overtemperature_counter; // counts readings, not clock cycles
logic [31:0] sensor_failure_counter;  // counts clock cycles
logic overcurrent_valid;
logic overvoltage_valid;
logic undervoltage_valid;
logic overtemperature_valid;
logic sensor_failure_valid;

// good reading seen since reset, used by sensors_ok
logic measurement_seen;
logic temperature_seen;

// next values of the outputs
logic [2:0] fault_code_next;





// overtemperature comparator with hysteresis (no synchronizer needed, input is on the same clock)
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        overtemperature_over_limit <= 1'b0;
        overtemperature_result_ready <= 1'b0;
    end
    else begin
        // tells the debounce logic that a new comparison result is available on the next clock
        overtemperature_result_ready <= temperature_valid;

        if (temperature_valid) begin
            if (temperature >= overtemperature_set_level) begin
                overtemperature_over_limit <= 1'b1;
            end
            else if (temperature < overtemperature_clear_level) begin
                overtemperature_over_limit <= 1'b0;
            end
            // between clear level and set level: keep previous value (hysteresis)
        end
    end
end





// voltage and current comparators with hysteresis (no synchronizer needed, inputs are on the same clock)
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        overvoltage_over_limit <= 1'b0;
        undervoltage_under_limit <= 1'b0;
        overcurrent_over_limit <= 1'b0;
        ina226_result_ready <= 1'b0;
    end
    else begin
        // tells the debounce logic that new comparison results are available on the next clock
        ina226_result_ready <= measurement_valid;

        if (measurement_valid) begin
            // overvoltage: trip at or above set level, release below clear level
            if (bus_voltage >= overvoltage_set_level) begin
                overvoltage_over_limit <= 1'b1;
            end
            else if (bus_voltage < overvoltage_clear_level) begin
                overvoltage_over_limit <= 1'b0;
            end

            // undervoltage: trip at or below set level, release above clear level
            if (bus_voltage <= undervoltage_set_level) begin
                undervoltage_under_limit <= 1'b1;
            end
            else if (bus_voltage > undervoltage_clear_level) begin
                undervoltage_under_limit <= 1'b0;
            end

            // overcurrent: the sign of current depends on its direction, so both directions are checked
            if (current >= overcurrent_set_level || current <= -overcurrent_set_level) begin
                overcurrent_over_limit <= 1'b1;
            end
            else if (current < overcurrent_clear_level && current > -overcurrent_clear_level) begin
                overcurrent_over_limit <= 1'b0;
            end
            // between clear level and set level: keep previous values (hysteresis)
        end
    end
end





// debounce logic
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        overcurrent_counter <= 8'd0;
        overcurrent_valid <= 1'b0;
        overvoltage_counter <= 8'd0;
        overvoltage_valid <= 1'b0;
        undervoltage_counter <= 8'd0;
        undervoltage_valid <= 1'b0;
        overtemperature_counter <= 8'd0;
        overtemperature_valid <= 1'b0;
        sensor_failure_counter <= 32'd0;
        sensor_failure_valid <= 1'b0;
    end else begin
        // overcurrent (valid after INA226_READING_COUNT consecutive readings above the limit)
        if (ina226_result_ready) begin
            if (overcurrent_over_limit) begin
                if (overcurrent_counter < INA226_READING_COUNT) begin
                    overcurrent_counter <= overcurrent_counter + 1'b1;
                end
            end else begin
                overcurrent_counter <= 8'd0;
            end
        end

        if (overcurrent_counter >= INA226_READING_COUNT) begin
            overcurrent_valid <= 1'b1;
        end else begin
            overcurrent_valid <= 1'b0;
        end

        // overvoltage (valid after INA226_READING_COUNT consecutive readings above the limit)
        if (ina226_result_ready) begin
            if (overvoltage_over_limit) begin
                if (overvoltage_counter < INA226_READING_COUNT) begin
                    overvoltage_counter <= overvoltage_counter + 1'b1;
                end
            end else begin
                overvoltage_counter <= 8'd0;
            end
        end

        if (overvoltage_counter >= INA226_READING_COUNT) begin
            overvoltage_valid <= 1'b1;
        end else begin
            overvoltage_valid <= 1'b0;
        end

        // undervoltage (valid after INA226_READING_COUNT consecutive readings below the limit)
        if (ina226_result_ready) begin
            if (undervoltage_under_limit) begin
                if (undervoltage_counter < INA226_READING_COUNT) begin
                    undervoltage_counter <= undervoltage_counter + 1'b1;
                end
            end else begin
                undervoltage_counter <= 8'd0;
            end
        end

        if (undervoltage_counter >= INA226_READING_COUNT) begin
            undervoltage_valid <= 1'b1;
        end else begin
            undervoltage_valid <= 1'b0;
        end

        // overtemperature (valid after OVERTEMP_READING_COUNT consecutive readings above the limit)
        if (overtemperature_result_ready) begin
            if (overtemperature_over_limit) begin
                if (overtemperature_counter < OVERTEMP_READING_COUNT) begin
                    overtemperature_counter <= overtemperature_counter + 1'b1;
                end
            end else begin
                overtemperature_counter <= 8'd0;
            end
        end

        if (overtemperature_counter >= OVERTEMP_READING_COUNT) begin
            overtemperature_valid <= 1'b1;
        end else begin
            overtemperature_valid <= 1'b0;
        end

        // sensor failure: temperature reader error or INA226 reader error lasting SENSOR_FAILURE_MS
        if (temperature_error || measurement_error) begin
            if (sensor_failure_counter >= sensor_failure_threshold) begin
                sensor_failure_valid <= 1'b1;
            end else begin
                sensor_failure_counter <= sensor_failure_counter + 1'b1;
                sensor_failure_valid <= 1'b0;
            end
        end else begin
            sensor_failure_counter <= 32'd0;
            sensor_failure_valid <= 1'b0;
        end
    end
end





// good reading seen since reset (the FSM boots only after both sensors answered once)
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        measurement_seen <= 1'b0;
        temperature_seen <= 1'b0;
    end
    else begin
        if (measurement_valid) begin
            measurement_seen <= 1'b1;
        end
        if (temperature_valid) begin
            temperature_seen <= 1'b1;
        end
    end
end





// priority encoder: CRITICAL-level faults first, then SHUTDOWN-level faults
always_comb begin
    if (overcurrent_valid) begin
        fault_code_next = FAULT_OVERCURRENT;
    end
    else if (overvoltage_valid) begin
        fault_code_next = FAULT_OVERVOLTAGE;
    end
    else if (sensor_failure_valid) begin
        fault_code_next = FAULT_SENSOR_FAILURE;
    end
    else if (undervoltage_valid) begin
        fault_code_next = FAULT_UNDERVOLTAGE;
    end
    else if (overtemperature_valid) begin
        fault_code_next = FAULT_OVERTEMPERATURE;
    end
    else begin
        fault_code_next = FAULT_OVERCURRENT;  // no fault, the value is not used then
    end
end





// output registers
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        critical_fault <= 1'b0;
        shutdown_fault <= 1'b0;
        fault_code <= FAULT_OVERCURRENT;
        sensors_ok <= 1'b0;
    end else begin
        critical_fault <= overcurrent_valid || overvoltage_valid || sensor_failure_valid;
        shutdown_fault <= undervoltage_valid || overtemperature_valid;
        fault_code <= fault_code_next;
        sensors_ok <= measurement_seen && temperature_seen && !sensor_failure_valid;
    end
end

endmodule
