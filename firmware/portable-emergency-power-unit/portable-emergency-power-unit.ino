/*
 * Arduino core functions used:
 *   millis()
 *   Serial.begin()
 *   Serial.println()
 */

#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <freertos/queue.h>
#include "psu_fsm.h"
#include "psu_fee.h"
#include "psu_board.h"
#include "psu_power_sensor.h"
#include "psu_temperature_sensor.h"
#include "psu_display.h"
#include "psu_event_log.h"
#include "psu_fpga_link.h"
#include "psu_fan_tach.h"
#include "psu_battery.h"

/* ==================== TASK SETTINGS ==================== */

/* all tasks on the app core, core 0 is left for Wi-Fi */
#define TASK_CORE                  1

/* stack sizes are in bytes on the ESP32 */
#define CONTROL_TASK_STACK_BYTES   4096
#define SENSOR_TASK_STACK_BYTES    4096
#define DISPLAY_TASK_STACK_BYTES   4096

/* higher number runs first, so FSM and FEE never wait for slow I/O */
#define CONTROL_TASK_PRIORITY      3
#define SENSOR_TASK_PRIORITY       2
#define DISPLAY_TASK_PRIORITY      1

/* task timing */
#define CONTROL_TASK_PERIOD_MS     1     /* one FSM/FEE/link update per tick */
#define SENSOR_TASK_PERIOD_MS      10    /* drivers pace themselves (power 36 ms, temperature 750 ms) */
#define DISPLAY_WAIT_MS            100   /* longest wait for a reading, screen keeps updating */

/* queue lengths */
#define CONTROL_READINGS_QUEUE_LEN 4     /* control takes one every 1 ms, sensor sends one every ~10 ms */
#define DISPLAY_READINGS_QUEUE_LEN 32    /* holds readings while a slow redraw runs */

/* ==================== MESSAGES BETWEEN TASKS ==================== */

/* sensor readings, sensor task -> control task and display task */
typedef struct
{
    psu_power_reading_t       power;        /* Sensor A1, charging system path */
    psu_power_reading_t       charge;       /* Sensor A2, PSU charging port path */
    psu_temperature_reading_t temperature;
} psu_sensor_readings_t;

/* status and event log, control task -> display task */
typedef struct
{
    psu_display_status_t status;
    psu_event_log_t      log;
} psu_status_report_t;

/* ==================== QUEUES ==================== */

/* self-test result (true = every sensor responded), sensor task -> control task, handle type from FreeRTOS queue.h */
static QueueHandle_t g_self_test_queue = NULL;

/* readings queue for the control task, handle type from FreeRTOS queue.h */
static QueueHandle_t g_control_readings_queue = NULL;

/* readings queue for the display task, handle type from FreeRTOS queue.h */
static QueueHandle_t g_display_readings_queue = NULL;

/* status report mailbox (newest only), handle type from FreeRTOS queue.h */
static QueueHandle_t g_status_report_queue = NULL;

/* ==================== TASK DECLARATIONS ==================== */

static void control_task(void *param);
static void control_update(void);
static void sensor_task(void *param);
static void display_task(void *param);

/* ==================== SETUP AND LOOP ==================== */

void setup()
{
    /* DEBUG: Serial Monitor at 115200, remove after the INA226 test */
    Serial.begin(115200);
    Serial.println("DEBUG: setup start");

    /* queues first, a task can run as soon as it is created */
    g_self_test_queue        = xQueueCreate(1, sizeof(bool));
    g_control_readings_queue = xQueueCreate(CONTROL_READINGS_QUEUE_LEN, sizeof(psu_sensor_readings_t));
    g_display_readings_queue = xQueueCreate(DISPLAY_READINGS_QUEUE_LEN, sizeof(psu_sensor_readings_t));
    g_status_report_queue    = xQueueCreate(1, sizeof(psu_status_report_t));

    xTaskCreatePinnedToCore(control_task, "control", CONTROL_TASK_STACK_BYTES, NULL,
                            CONTROL_TASK_PRIORITY, NULL, TASK_CORE);
    xTaskCreatePinnedToCore(sensor_task, "sensor", SENSOR_TASK_STACK_BYTES, NULL,
                            SENSOR_TASK_PRIORITY, NULL, TASK_CORE);
    xTaskCreatePinnedToCore(display_task, "display", DISPLAY_TASK_STACK_BYTES, NULL,
                            DISPLAY_TASK_PRIORITY, NULL, TASK_CORE);
}

void loop()
{
    /* Arduino loop task is not needed, delete it */
    vTaskDelete(NULL);
}

/* ==================== CONTROL TASK ==================== */

/* FSM instance struct from psu_fsm.h */
static psu_fsm_t g_fsm;

/* FEE instance struct from psu_fee.h */
static psu_fee_t g_fee;

/* FSM inputs struct from psu_fsm.h, starts zeroed */
static psu_fsm_inputs_t g_fsm_in;

/* FEE inputs struct from psu_fee.h, starts zeroed */
static psu_fee_inputs_t g_fee_in;

/* FPGA status from the link, struct from psu_fpga_link.h */
static psu_fpga_status_t g_fpga;

/* latest sensor readings at the control task, struct defined above, starts zeroed */
static psu_sensor_readings_t g_control_readings;

/* event log ring buffer struct from psu_event_log.h */
static psu_event_log_t g_event_log;

/* status shown on screen, struct from psu_display.h */
static psu_display_status_t g_display_status;

/* status and log sent to the display task, struct defined above */
static psu_status_report_t g_status_report;

/**
 * @brief Control task: runs the FPGA link, FEE and FSM every CONTROL_TASK_PERIOD_MS.
 * @param param Unused task argument.
 */
static void control_task(void *param)
{
    /* tick count type from FreeRTOS.h */
    TickType_t wake_tick;

    (void)param;

    psu_fsm_init(&g_fsm, millis());
    psu_fee_init(&g_fee);
    psu_event_log_init(&g_event_log);
    psu_display_status_init(&g_display_status);
    psu_fpga_link_init();

    if (FAN_TACH_INSTALLED) {
        psu_fan_tach_init();
    }

    wake_tick = xTaskGetTickCount();
    for (;;) {
        control_update();

        /* fixed period */
        xTaskDelayUntil(&wake_tick, pdMS_TO_TICKS(CONTROL_TASK_PERIOD_MS));
    }
}

/**
 * @brief One control update: sensor readings, FPGA link, FEE, FSM, event log, outputs to the display task.
 */
static void control_update(void)
{
    uint32_t now_ms = millis();
    bool     self_test_answer;
    bool     main_system_on;
    /* MCU fault shown on screen and logged, enum from psu_fee.h */
    psu_fee_code_t shown_fault;

    /* self-test result from the sensor task (comes once, at power-on) */
    g_fsm_in.self_test_passed = false;
    if (xQueueReceive(g_self_test_queue, &self_test_answer, 0) == pdTRUE) {
        if (self_test_answer) {
            g_fsm_in.self_test_passed = true;
        }
        else {
            psu_event_log_add(&g_event_log, now_ms, EVENT_LEVEL_CRITICAL, "SELF-TEST FAILED");
            psu_event_log_add(&g_event_log, now_ms, EVENT_LEVEL_CRITICAL, "TURN OFF POWER SWITCH");
        }
    }

    /* newest readings, without one nothing is new this update (error flags kept) */
    if (xQueueReceive(g_control_readings_queue, &g_control_readings, 0) != pdTRUE) {
        g_control_readings.power.valid       = false;
        g_control_readings.charge.valid      = false;
        g_control_readings.temperature.valid = false;
    }

    /* FPGA link: send the last command and charge stop, read the FPGA frames */
    psu_fpga_link_update(g_fsm.out.send_frames, g_fsm.out.cmd, g_fee.out.charge_stop, &g_fpga);

    /* the main system (and the fan) is on in NORMAL and WARNING */
    main_system_on = (g_fsm.state == FSM_STATE_NORMAL || g_fsm.state == FSM_STATE_WARNING);

    /* Sensor A1, Sensor A2, DS18B20 A and fan tach -> FEE */
    g_fee_in.voltage_mv        = g_control_readings.power.voltage_mv;
    g_fee_in.current_ma        = g_control_readings.power.current_ma;
    g_fee_in.power_valid       = g_control_readings.power.valid;
    g_fee_in.power_error       = g_control_readings.power.error;
    g_fee_in.charge_voltage_mv = g_control_readings.charge.voltage_mv;
    g_fee_in.charge_current_ma = g_control_readings.charge.current_ma;
    g_fee_in.charge_valid      = g_control_readings.charge.valid;
    g_fee_in.charge_error      = g_control_readings.charge.error;
    g_fee_in.temperature       = g_control_readings.temperature.temperature;
    g_fee_in.temperature_valid = g_control_readings.temperature.valid;
    g_fee_in.temperature_error = g_control_readings.temperature.error;
    g_fee_in.fan_failure       = false;
    if (FAN_TACH_INSTALLED) {
        g_fee_in.fan_failure = psu_fan_tach_update(main_system_on);
    }

    psu_fee_update(&g_fee, &g_fee_in);

    /* FPGA status and FEE -> FSM */
    g_fsm_in.now_ms            = now_ms;
    g_fsm_in.fpga_alive        = g_fpga.alive;
    g_fsm_in.fpga_lost         = g_fpga.lost;
    g_fsm_in.fpga_state        = g_fpga.state;
    g_fsm_in.trip_hard_request = g_fee.out.trip_hard;
    g_fsm_in.trip_soft_request = g_fee.out.trip_soft;
    g_fsm_in.warning_request   = g_fee.out.warning;
    g_fsm_in.recovery_clear    = g_fee.out.recovery_clear;

    psu_fsm_update(&g_fsm, &g_fsm_in);

    /* lost FPGA frames are shown as the MCU-only code FPGA_TIMEOUT */
    if (g_fsm.out.fpga_timeout) {
        shown_fault = FEE_CODE_FPGA_TIMEOUT;
    }
    else {
        shown_fault = g_fee.out.fault_code;
    }

    /* FPGA changes, then MCU changes -> event log (cause is logged before the state change) */
    psu_event_log_track_fpga(&g_event_log, now_ms, g_fpga.alive, g_fpga.state, g_fpga.fault);
    psu_event_log_track(&g_event_log, now_ms, g_fsm.state, shown_fault);

    /* status -> display, ports and fan stay OFF, Wi-Fi unknown until their code exists */
    g_display_status.state      = g_fsm.state;
    g_display_status.fault_code = shown_fault;
    g_display_status.fpga_alive = g_fpga.alive;
    g_display_status.fpga_state = g_fpga.state;
    g_display_status.fpga_fault = g_fpga.fault;

    /* OUTPUT relay badge: relay 1 is closed in FPGA BOOT and NORMAL, unknown while the FPGA is not answering */
    if (g_fpga.alive) {
        if (g_fpga.state == FPGA_STATE_BOOT || g_fpga.state == FPGA_STATE_NORMAL) {
            g_display_status.output = DISPLAY_SWITCH_ON;
        }
        else {
            g_display_status.output = DISPLAY_SWITCH_OFF;
        }
    }
    else {
        g_display_status.output = DISPLAY_SWITCH_UNKNOWN;
    }

    /* CHARGING relay badge: relay 2 state from the FPGA, unknown while the FPGA is not answering */
    if (g_fpga.alive) {
        if (g_fpga.relay2_closed) {
            g_display_status.charge = DISPLAY_SWITCH_ON;
        }
        else {
            g_display_status.charge = DISPLAY_SWITCH_OFF;
        }
    }
    else {
        g_display_status.charge = DISPLAY_SWITCH_UNKNOWN;
    }

    /* battery level from the Sensor A1 voltage, unknown on a read error */
    if (g_control_readings.power.error) {
        g_display_status.battery_percent = -1;
    }
    else if (g_control_readings.power.valid) {
        g_display_status.battery_percent = psu_battery_percent(g_control_readings.power.voltage_mv);
    }

    /* status and log -> display task */
    g_status_report.status = g_display_status;
    g_status_report.log    = g_event_log;
    xQueueOverwrite(g_status_report_queue, &g_status_report);
}

/* ==================== SENSOR TASK ==================== */

/* sensor readings, struct defined above, starts zeroed */
static psu_sensor_readings_t g_sensor_readings;

/**
 * @brief Sensor task: self-test once at power-on, then read the sensors if it passed.
 * @param param Unused task argument.
 */
static void sensor_task(void *param)
{
    bool self_test_ok;

    (void)param;

    /* self-test: the sensors are powered from the always-on side, so they can be checked at once */
    self_test_ok = psu_board_init();
    xQueueSend(g_self_test_queue, &self_test_ok, 0);

    /* DEBUG: self-test result, remove after the INA226 test */
    if (self_test_ok) {
        Serial.println("DEBUG SELF-TEST: all sensors OK");
    }
    else {
        Serial.println("DEBUG SELF-TEST: a sensor FAILED, no frames to the FPGA");
    }

    for (;;) {
        /* sensors only after a passed self-test, temperature only once the DS18B20 is soldered */
        if (self_test_ok) {
            psu_power_read(PSU_POWER_SENSOR_A1, &g_sensor_readings.power);
            psu_power_read(PSU_POWER_SENSOR_A2, &g_sensor_readings.charge);
            if (DS18B20_INSTALLED) {
                psu_temperature_read(&g_sensor_readings.temperature);
            }
        }

        /* readings -> control task and display task, never wait on a full queue */
        xQueueSend(g_control_readings_queue, &g_sensor_readings, 0);
        xQueueSend(g_display_readings_queue, &g_sensor_readings, 0);

        /* plain delay, so a slow read is not followed by a burst of catch-up loops */
        vTaskDelay(pdMS_TO_TICKS(SENSOR_TASK_PERIOD_MS));
    }
}

/* ==================== DISPLAY TASK ==================== */

/* display data struct from psu_display.h */
static psu_display_data_t g_display;

/* latest sensor readings at the display task, struct defined above, starts zeroed */
static psu_sensor_readings_t g_display_readings;

/* latest status and event log at the display task, struct defined above */
static psu_status_report_t g_display_report;

/**
 * @brief Display task: owns the screen, redraws at most one changed field per reading.
 * @param param Unused task argument.
 */
static void display_task(void *param)
{
    (void)param;

    /* shown until the first report from the control task */
    psu_display_status_init(&g_display_report.status);
    psu_event_log_init(&g_display_report.log);
    psu_display_init(&g_display);

    /* screen and static UI parts */
    psu_display_screen_init();
    psu_display_ui_draw_static();

    for (;;) {
        /* next reading, without one nothing is new (error flags kept) */
        if (xQueueReceive(g_display_readings_queue, &g_display_readings,
                          pdMS_TO_TICKS(DISPLAY_WAIT_MS)) != pdTRUE) {
            g_display_readings.power.valid       = false;
            g_display_readings.charge.valid      = false;
            g_display_readings.temperature.valid = false;
        }

        /* newest status and log, old ones kept if none yet */
        xQueuePeek(g_status_report_queue, &g_display_report, 0);

        /* readings -> display, then redraw at most one changed element */
        psu_display_update(&g_display, &g_display_readings.power, &g_display_readings.charge,
                           &g_display_readings.temperature,
                           &g_display_report.status, &g_display_report.log);
        psu_display_ui_draw_next(&g_display);
    }
}
