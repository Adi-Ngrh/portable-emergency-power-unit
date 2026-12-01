`timescale 1ns / 1ps

// power-state machine: the FPGA is the primary protection and the only one that drives the relays
module power_state_machine #(
    parameter CLK_FREQ_HZ,
    parameter SOFT_START_MS  = 500,    // time in BOOT with relay 1 closed before NORMAL
    parameter CHARGE_DONE_MS = 10_000  // relay 2 opens after the charge current stays low this long
)(
    input  logic clk,
    input  logic reset_n,

    // from mcu_link
    input  logic mcu_alive,          // a valid ESP32 frame arrived within the link timeout
    input  logic [1:0] mcu_cmd,      // command from the ESP32
    input  logic mcu_charge_stop,    // ESP32 asks to stop charging

    // from fault_event_engine
    input  logic sensors_ok,         // installed sensors answered and no sensor failure
    input  logic critical_fault,     // overcurrent, overvoltage or sensor failure
    input  logic shutdown_fault,     // undervoltage or overtemperature
    input  logic [2:0] fee_fault_code,  // highest active FEE fault
    input  logic charger_present,    // charger voltage on the PSU charging port
    input  logic battery_full,       // battery at or above the recharge voltage
    input  logic charge_current_low, // charge current below the charge-done level
    input  logic charge_overcurrent, // charge current too high

    // to mcu_link
    output logic [2:0] state_code,   // current state, sent to the ESP32
    output logic [2:0] fault_code,   // cause of SHUTDOWN or CRITICAL, sent to the ESP32

    // pins
    output logic relay_en,           // high = relay 1 closed (charging system on)
    output logic relay2_en,          // high = relay 2 closed (PSU charging port connected)
    output logic buzzer,             // high in CRITICAL
    output logic status_led          // high in NORMAL
);

// states, the value is the STATE code sent to the ESP32
typedef enum logic [2:0]
{
    STATE_OFF      = 3'b000,
    STATE_BOOT     = 3'b001,
    STATE_NORMAL   = 3'b010,
    STATE_SHUTDOWN = 3'b011,
    STATE_CRITICAL = 3'b100
} state_e;

// commands from the ESP32
localparam logic [1:0] CMD_TRIP_SOFT = 2'b01;  // go to SHUTDOWN
localparam logic [1:0] CMD_TRIP_HARD = 2'b10;  // go to CRITICAL
localparam logic [1:0] CMD_RESET     = 2'b11;  // leave SHUTDOWN if the own sensors are clear

// fault codes added by the FSM (the FEE codes are in fee.sv)
localparam logic [2:0] FAULT_MCU_LOST = 3'b011;  // ESP32 frames lost
localparam logic [2:0] FAULT_MCU_TRIP = 3'b110;  // the ESP32 asked for the trip (spare code, ASSUMPTION)

// soft-start and charge-done times in clock cycles
localparam logic [31:0] soft_start_cycles  = SOFT_START_MS * (CLK_FREQ_HZ / 1_000);
localparam logic [31:0] charge_done_cycles = CHARGE_DONE_MS * (CLK_FREQ_HZ / 1_000);

state_e current_state;
state_e next_state;
logic [2:0] fault_code_next;
logic [31:0] soft_start_counter;  // clock cycles spent in BOOT
logic running;                    // BOOT, NORMAL or SHUTDOWN: the states where faults are checked and charging is allowed
logic [31:0] charge_done_counter; // clock cycles with relay 2 closed and the charge current low
logic charge_stop_latched;        // charge overcurrent or ESP32 stop, cleared when the charger is unplugged

assign running = (current_state == STATE_BOOT || current_state == STATE_NORMAL || current_state == STATE_SHUTDOWN);





// soft-start timer, counts only in BOOT
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        soft_start_counter <= 32'd0;
    end
    else if (current_state == STATE_BOOT) begin
        if (soft_start_counter < soft_start_cycles) begin
            soft_start_counter <= soft_start_counter + 1'b1;
        end
    end
    else begin
        soft_start_counter <= 32'd0;
    end
end





// next state and fault code
always_comb begin
    // default assignment
    next_state = current_state;
    fault_code_next = fault_code;

    // state evaluation
    case (current_state)

        // STATE_OFF: relay open, boot when the ESP32 frames arrive and the own sensors are OK
        STATE_OFF: begin
            if (sensors_ok && mcu_alive) begin
                next_state = STATE_BOOT;
            end
        end

        // STATE_BOOT: relay closed, NORMAL after the soft-start time
        STATE_BOOT: begin
            if (soft_start_counter >= soft_start_cycles) begin
                next_state = STATE_NORMAL;
            end
        end

        // STATE_NORMAL: relay closed, leaves only through the fault checks below
        STATE_NORMAL: begin
        end

        // STATE_SHUTDOWN: relay open, back to OFF on RESET from the ESP32 if the own sensors are clear
        STATE_SHUTDOWN: begin
            if (mcu_cmd == CMD_RESET && !shutdown_fault) begin
                next_state = STATE_OFF;
            end
        end

        // STATE_CRITICAL: relay open, final until the power switch is turned off and on again
        STATE_CRITICAL: begin
        end

        default: begin
            next_state = STATE_OFF;
        end
    endcase

    // fault checks, highest priority first: CRITICAL-level from BOOT, NORMAL, SHUTDOWN; SHUTDOWN-level from BOOT, NORMAL
    if (running && critical_fault) begin
        next_state = STATE_CRITICAL;
        fault_code_next = fee_fault_code;
    end
    else if (running && !mcu_alive) begin
        next_state = STATE_CRITICAL;
        fault_code_next = FAULT_MCU_LOST;
    end
    else if (running && mcu_cmd == CMD_TRIP_HARD) begin
        next_state = STATE_CRITICAL;
        fault_code_next = FAULT_MCU_TRIP;
    end
    else if ((current_state == STATE_BOOT || current_state == STATE_NORMAL) && shutdown_fault) begin
        next_state = STATE_SHUTDOWN;
        fault_code_next = fee_fault_code;
    end
    else if ((current_state == STATE_BOOT || current_state == STATE_NORMAL) && mcu_cmd == CMD_TRIP_SOFT) begin
        next_state = STATE_SHUTDOWN;
        fault_code_next = FAULT_MCU_TRIP;
    end
end





// state, fault code and pins update on clock edge or reset (the relay opens in the same clock as the state change)
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        current_state <= STATE_OFF;
        fault_code <= 3'b000;
        relay_en <= 1'b0;
        buzzer <= 1'b0;
        status_led <= 1'b0;
    end else begin
        current_state <= next_state;
        fault_code <= fault_code_next;
        relay_en <= (next_state == STATE_BOOT || next_state == STATE_NORMAL);
        buzzer <= (next_state == STATE_CRITICAL);
        status_led <= (next_state == STATE_NORMAL);
    end
end

assign state_code = current_state;





// relay 2: closes when a charger is plugged in and the battery is not full, opens when charging is done or not allowed
always_ff @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        relay2_en <= 1'b0;
        charge_done_counter <= 32'd0;
        charge_stop_latched <= 1'b0;
    end
    else begin
        // charge stop stays until the charger is unplugged (port voltage gone with relay 2 open)
        if (charge_overcurrent || mcu_charge_stop) begin
            charge_stop_latched <= 1'b1;
        end
        else if (!relay2_en && !charger_present) begin
            charge_stop_latched <= 1'b0;
        end

        // charge-done timer
        if (relay2_en && charge_current_low) begin
            if (charge_done_counter < charge_done_cycles) begin
                charge_done_counter <= charge_done_counter + 1'b1;
            end
        end
        else begin
            charge_done_counter <= 32'd0;
        end

        // relay 2
        if (!running || charge_stop_latched || charge_overcurrent || mcu_charge_stop) begin
            relay2_en <= 1'b0;
        end
        else if (relay2_en && charge_done_counter >= charge_done_cycles) begin
            relay2_en <= 1'b0;
        end
        else if (!relay2_en && charger_present && !battery_full) begin
            relay2_en <= 1'b1;
        end
    end
end

endmodule
