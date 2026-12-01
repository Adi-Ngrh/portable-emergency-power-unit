/*
 * Arduino core functions used:
 *   millis()
 */

#include <Arduino.h>
#include "psu_fee.h"

/* ==================== FAULT LIMITS (tweak here, keep the shared ones equal to fee.sv) ==================== */

/* battery voltage, LiFePO4 4 cells: 13.5 V full at rest, up to 14.6 V while charging, BMS cuts off near 11.6 V */
#define FEE_OVERVOLTAGE_SET_MV      14800L  /* trip at or above (mV), above the 14.6 V charging voltage */
#define FEE_OVERVOLTAGE_CLEAR_MV    14400L  /* release below (mV) */
#define FEE_UNDERVOLTAGE_SET_MV     12000L  /* trip at or below (mV), opens relay 1 well before the BMS cuts off, ASSUMPTION */
#define FEE_UNDERVOLTAGE_CLEAR_MV   13000L  /* release above (mV), only reachable by charging, also the recovery margin, ASSUMPTION */
#define FEE_BATTERY_LOW_SET_MV      12800L  /* warn at or below (mV), ASSUMPTION, MCU only */
#define FEE_BATTERY_LOW_CLEAR_MV    13000L  /* release above (mV), ASSUMPTION, MCU only */

/* current, checked in both directions (charging and discharging) */
#define FEE_OVERCURRENT_SET_MA      20000L  /* trip at or above (mA), GUESS: confirm with the team */
#define FEE_OVERCURRENT_CLEAR_MA    18000L  /* release below (mA) */

/* PSU charging port (Sensor A2), keep equal to fee.sv */
#define FEE_CHARGE_OVERCURRENT_MA   10000L  /* charge stop at or above this charge current (mA), ASSUMPTION */
#define FEE_CHARGER_DETECT_MV       13000L  /* charger counts as unplugged below this port voltage (mV), ASSUMPTION */

/* readings beyond a voltage/current limit needed to trip (one reading every ~40 ms) */
#define FEE_POWER_READING_COUNT     3U

/* overtemperature (1 LSB = 1/16 degC) */
#define FEE_OVERTEMP_SET_C          60   /* trip at or above (degC) */
#define FEE_OVERTEMP_CLEAR_C        55   /* release below (degC), also the recovery margin */
#define FEE_OVERTEMP_READING_COUNT  3U   /* readings needed to trip */

/* ==================== OTHER SETTINGS ==================== */

/* a read error must last this long to count as a sensor failure */
#define FEE_SENSOR_FAILURE_DEBOUNCE_MS  1UL

/* overtemperature limits in sensor format */
#define FEE_OVERTEMP_SET_LEVEL      ((int16_t)(FEE_OVERTEMP_SET_C * 16))
#define FEE_OVERTEMP_CLEAR_LEVEL    ((int16_t)(FEE_OVERTEMP_CLEAR_C * 16))

/**
 * @brief Clear a debounce tracker.
 * @param d Debounce tracker.
 */
static void fee_debounce_reset(psu_fee_debounce_t *d)
{
    d->active   = false;
    d->start_ms = 0;
    d->valid    = false;
}

/**
 * @brief Debounce one fault signal.
 * @param d         Debounce tracker.
 * @param raw       Current signal level.
 * @param now_ms    Current time in ms.
 * @param window_ms Time the signal must stay high.
 * @return true once the signal has stayed high for window_ms.
 */
static bool fee_debounce_update(psu_fee_debounce_t *d, bool raw, uint32_t now_ms, uint32_t window_ms)
{
    if (!raw) {
        d->active = false;
        d->valid  = false;
        return false;
    }

    if (!d->active) {
        d->active   = true;
        d->start_ms = now_ms;
    }

    /* wrap-safe elapsed time */
    if ((uint32_t)(now_ms - d->start_ms) >= window_ms) {
        d->valid = true;
    }

    return d->valid;
}

/**
 * @brief Count consecutive readings beyond a limit.
 * @param[in,out] count Consecutive readings so far.
 * @param beyond        This reading is beyond the limit.
 * @param needed        Readings needed to confirm the fault.
 */
static void fee_count_reading(uint8_t *count, bool beyond, uint8_t needed)
{
    if (beyond) {
        if (*count < needed) {
            (*count)++;
        }
    }
    else {
        *count = 0;
    }
}

/**
 * @brief Pick the fault code of the highest active fault (trips first, then warnings).
 * @param fee            FEE instance.
 * @param sensor_failure Sensor failure confirmed.
 * @param fan_failure    Fan failure reported by the tach.
 */
static void fee_priority_encoder(psu_fee_t *fee, bool sensor_failure, bool fan_failure)
{
    if (fee->overcurrent_valid) {
        fee->out.fault_code = FEE_CODE_OVERCURRENT;
    }
    else if (fee->overvoltage_valid) {
        fee->out.fault_code = FEE_CODE_OVERVOLTAGE;
    }
    else if (fee->overtemperature_valid) {
        fee->out.fault_code = FEE_CODE_OVERTEMPERATURE;
    }
    else if (fee->undervoltage_valid) {
        fee->out.fault_code = FEE_CODE_UNDERVOLTAGE;
    }
    else if (fee->charge_stop_latched) {
        fee->out.fault_code = FEE_CODE_CHARGE_OVERCURRENT;
    }
    else if (sensor_failure) {
        fee->out.fault_code = FEE_CODE_SENSOR_FAILURE;
    }
    else if (fee->battery_low_valid) {
        fee->out.fault_code = FEE_CODE_BATTERY_LOW;
    }
    else if (fan_failure) {
        fee->out.fault_code = FEE_CODE_FAN_FAILURE;
    }
    else {
        fee->out.fault_code = FEE_CODE_NONE;
    }
}

/**
 * @brief Reset the FEE.
 * @param fee FEE instance.
 */
void psu_fee_init(psu_fee_t *fee)
{
    fee_debounce_reset(&fee->sensor_failure);

    fee->overvoltage_over_limit     = false;
    fee->overvoltage_count          = 0;
    fee->overvoltage_valid          = false;

    fee->undervoltage_under_limit   = false;
    fee->undervoltage_count         = 0;
    fee->undervoltage_valid         = false;

    fee->battery_low_under_limit    = false;
    fee->battery_low_count          = 0;
    fee->battery_low_valid          = false;

    fee->overcurrent_over_limit     = false;
    fee->overcurrent_count          = 0;
    fee->overcurrent_valid          = false;

    fee->overtemperature_over_limit = false;
    fee->overtemperature_count      = 0;
    fee->overtemperature_valid      = false;

    fee->charge_overcurrent_count   = 0;
    fee->charge_stop_latched        = false;

    fee->out.trip_hard      = false;
    fee->out.trip_soft      = false;
    fee->out.warning        = false;
    fee->out.recovery_clear = false;
    fee->out.charge_stop    = false;
    fee->out.fault_code     = FEE_CODE_NONE;
}

/**
 * @brief Run one FEE update: sensor failure, voltage, current, overtemperature, classify, encode.
 * @param fee FEE instance.
 * @param in  FEE inputs.
 */
void psu_fee_update(psu_fee_t *fee, const psu_fee_inputs_t *in)
{
    uint32_t now_ms = millis();
    int32_t  current_size;
    bool     sensor_failure;

    /* a read error that lasts counts as a sensor failure */
    sensor_failure = fee_debounce_update(&fee->sensor_failure,
                                         in->power_error || in->charge_error || in->temperature_error,
                                         now_ms, FEE_SENSOR_FAILURE_DEBOUNCE_MS);

    /* voltage and current: hysteresis, then N consecutive readings beyond the limit */
    if (in->power_valid) {
        /* overvoltage: trip at or above the set level, release below the clear level */
        if (in->voltage_mv >= FEE_OVERVOLTAGE_SET_MV) {
            fee->overvoltage_over_limit = true;
        }
        else if (in->voltage_mv < FEE_OVERVOLTAGE_CLEAR_MV) {
            fee->overvoltage_over_limit = false;
        }
        fee_count_reading(&fee->overvoltage_count, fee->overvoltage_over_limit, FEE_POWER_READING_COUNT);

        /* undervoltage: trip at or below the set level, release above the clear level */
        if (in->voltage_mv <= FEE_UNDERVOLTAGE_SET_MV) {
            fee->undervoltage_under_limit = true;
        }
        else if (in->voltage_mv > FEE_UNDERVOLTAGE_CLEAR_MV) {
            fee->undervoltage_under_limit = false;
        }
        fee_count_reading(&fee->undervoltage_count, fee->undervoltage_under_limit, FEE_POWER_READING_COUNT);

        /* battery low: same idea, higher limits, only a warning */
        if (in->voltage_mv <= FEE_BATTERY_LOW_SET_MV) {
            fee->battery_low_under_limit = true;
        }
        else if (in->voltage_mv > FEE_BATTERY_LOW_CLEAR_MV) {
            fee->battery_low_under_limit = false;
        }
        fee_count_reading(&fee->battery_low_count, fee->battery_low_under_limit, FEE_POWER_READING_COUNT);

        /* overcurrent: the sign of the current depends on its direction, so use its size */
        current_size = in->current_ma;
        if (current_size < 0) {
            current_size = -current_size;
        }

        if (current_size >= FEE_OVERCURRENT_SET_MA) {
            fee->overcurrent_over_limit = true;
        }
        else if (current_size < FEE_OVERCURRENT_CLEAR_MA) {
            fee->overcurrent_over_limit = false;
        }
        fee_count_reading(&fee->overcurrent_count, fee->overcurrent_over_limit, FEE_POWER_READING_COUNT);
    }
    fee->overvoltage_valid  = (fee->overvoltage_count >= FEE_POWER_READING_COUNT);
    fee->undervoltage_valid = (fee->undervoltage_count >= FEE_POWER_READING_COUNT);
    fee->battery_low_valid  = (fee->battery_low_count >= FEE_POWER_READING_COUNT);
    fee->overcurrent_valid  = (fee->overcurrent_count >= FEE_POWER_READING_COUNT);

    /* overtemperature: hysteresis, then N consecutive hot readings */
    if (in->temperature_valid) {
        if (in->temperature >= FEE_OVERTEMP_SET_LEVEL) {
            fee->overtemperature_over_limit = true;
        }
        else if (in->temperature < FEE_OVERTEMP_CLEAR_LEVEL) {
            fee->overtemperature_over_limit = false;
        }
        fee_count_reading(&fee->overtemperature_count, fee->overtemperature_over_limit, FEE_OVERTEMP_READING_COUNT);
    }
    fee->overtemperature_valid = (fee->overtemperature_count >= FEE_OVERTEMP_READING_COUNT);

    /* charge overcurrent: N consecutive readings, then charge stop until the charger is unplugged */
    if (in->charge_valid) {
        fee_count_reading(&fee->charge_overcurrent_count, in->charge_current_ma >= FEE_CHARGE_OVERCURRENT_MA,
                          FEE_POWER_READING_COUNT);
        if (fee->charge_overcurrent_count >= FEE_POWER_READING_COUNT) {
            fee->charge_stop_latched = true;
        }
        else if (in->charge_voltage_mv < FEE_CHARGER_DETECT_MV) {
            fee->charge_stop_latched = false;
        }
    }
    fee->out.charge_stop = fee->charge_stop_latched;

    /* fault classes */
    fee->out.trip_hard = fee->overcurrent_valid || fee->overvoltage_valid;
    fee->out.trip_soft = fee->undervoltage_valid || fee->overtemperature_valid;
    fee->out.warning   = sensor_failure || fee->battery_low_valid || in->fan_failure || fee->charge_stop_latched;

    /* recovery guard: the release levels are the margin, and the readings must be trustworthy */
    fee->out.recovery_clear = !fee->undervoltage_under_limit && !fee->overtemperature_over_limit && !sensor_failure;

    fee_priority_encoder(fee, sensor_failure, in->fan_failure);
}
