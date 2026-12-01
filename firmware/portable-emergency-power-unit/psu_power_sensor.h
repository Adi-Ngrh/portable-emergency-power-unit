#ifndef PSU_POWER_SENSOR_H
#define PSU_POWER_SENSOR_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* power sensors, one INA226 on each I2C bus */
#define PSU_POWER_SENSOR_A1     0   /* charging system path (relay 1), bus voltage = battery voltage */
#define PSU_POWER_SENSOR_A2     1   /* PSU charging port path (relay 2) */
#define PSU_POWER_SENSOR_COUNT  2

/* power reading from one INA226 */
typedef struct
{
    int32_t voltage_mv;  /* bus voltage, mV */
    int32_t current_ma;  /* shunt current, mA, sign set by shunt orientation */
    int32_t power_mw;    /* power, mW */
    bool    valid;       /* new reading this update */
    bool    error;       /* last read failed */
} psu_power_reading_t;

bool psu_power_sensor_init(uint8_t sensor);
void psu_power_read(uint8_t sensor, psu_power_reading_t *reading);

#ifdef __cplusplus
}
#endif

#endif
