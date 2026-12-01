#ifndef PSU_FEE_H
#define PSU_FEE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* MCU fault code, shown as E<code> (MCU only, the FPGA has its own codes in psu_fpga_link.h) */
typedef enum
{
    FEE_CODE_NONE            = 0x0,
    FEE_CODE_OVERCURRENT     = 0x1,   /* TRIP hard */
    FEE_CODE_OVERVOLTAGE     = 0x2,   /* TRIP hard */
    FEE_CODE_OVERTEMPERATURE = 0x3,   /* TRIP soft */
    FEE_CODE_UNDERVOLTAGE    = 0x4,   /* TRIP soft */
    FEE_CODE_SENSOR_FAILURE  = 0x5,   /* WARNING */
    FEE_CODE_BATTERY_LOW     = 0x6,   /* WARNING */
    FEE_CODE_FAN_FAILURE     = 0x7,   /* WARNING */
    FEE_CODE_FPGA_TIMEOUT    = 0x8,   /* set by the FSM, not the FEE: no FPGA frames, CRITICAL */
    FEE_CODE_CHARGE_OVERCURRENT = 0x9  /* WARNING, the FPGA is asked to open relay 2 until the charger is unplugged */
} psu_fee_code_t;

/* FEE inputs */
typedef struct
{
    int32_t voltage_mv;             /* Sensor A1 bus voltage = battery voltage, mV */
    int32_t current_ma;             /* Sensor A1 current, mA, sign depends on direction */
    bool    power_valid;            /* new Sensor A1 reading this update */
    bool    power_error;            /* Sensor A1 read problem */
    int32_t charge_voltage_mv;      /* Sensor A2 bus voltage = PSU charging port voltage, mV */
    int32_t charge_current_ma;      /* Sensor A2 current, mA, positive = into the battery */
    bool    charge_valid;           /* new Sensor A2 reading this update */
    bool    charge_error;           /* Sensor A2 read problem */
    int16_t temperature;            /* DS18B20 A, 1 LSB = 1/16 degC */
    bool    temperature_valid;      /* new reading this update */
    bool    temperature_error;      /* DS18B20 A read problem */
    bool    fan_failure;            /* from the fan tach */
} psu_fee_inputs_t;

/* FEE outputs */
typedef struct
{
    bool           trip_hard;       /* overcurrent or overvoltage: ask the FPGA for CRITICAL */
    bool           trip_soft;       /* undervoltage or overtemperature: ask the FPGA for SHUTDOWN */
    bool           warning;         /* sensor failure, battery low or fan failure */
    bool           recovery_clear;  /* undervoltage and overtemperature released and the sensors work */
    bool           charge_stop;     /* charge overcurrent seen, stays until the charger is unplugged: ask the FPGA to open relay 2 */
    psu_fee_code_t fault_code;      /* highest active fault */
} psu_fee_outputs_t;

/* debounce tracker for one signal */
typedef struct
{
    bool     active;    /* signal high on last update */
    uint32_t start_ms;  /* time signal went high */
    bool     valid;     /* high for the whole window */
} psu_fee_debounce_t;

/* FEE state */
typedef struct
{
    psu_fee_debounce_t sensor_failure;

    bool               overvoltage_over_limit;      /* comparator result */
    uint8_t            overvoltage_count;           /* consecutive readings over the limit */
    bool               overvoltage_valid;           /* overvoltage confirmed */

    bool               undervoltage_under_limit;    /* comparator result */
    uint8_t            undervoltage_count;          /* consecutive readings under the limit */
    bool               undervoltage_valid;          /* undervoltage confirmed */

    bool               battery_low_under_limit;     /* comparator result */
    uint8_t            battery_low_count;           /* consecutive readings under the limit */
    bool               battery_low_valid;           /* battery low confirmed */

    bool               overcurrent_over_limit;      /* comparator result */
    uint8_t            overcurrent_count;           /* consecutive readings over the limit */
    bool               overcurrent_valid;           /* overcurrent confirmed */

    bool               overtemperature_over_limit;  /* comparator result */
    uint8_t            overtemperature_count;       /* consecutive hot readings */
    bool               overtemperature_valid;       /* overtemperature confirmed */

    uint8_t            charge_overcurrent_count;    /* consecutive charge readings over the limit */
    bool               charge_stop_latched;         /* charge overcurrent seen, cleared when the charger is unplugged */

    psu_fee_outputs_t  out;
} psu_fee_t;

void psu_fee_init(psu_fee_t *fee);
void psu_fee_update(psu_fee_t *fee, const psu_fee_inputs_t *in);

#ifdef __cplusplus
}
#endif

#endif
