#include "psu_board.h"
#include "psu_power_sensor.h"
#include "psu_temperature_sensor.h"

/**
 * @brief MCU self-test: start Sensor A1, Sensor A2 and DS18B20 A.
 * @return true if every sensor responds.
 */
bool psu_board_init(void)
{
    bool ok = true;

    /* power sensors (each also starts its I2C bus) */
    if (!psu_power_sensor_init(PSU_POWER_SENSOR_A1)) {
        ok = false;
    }
    if (!psu_power_sensor_init(PSU_POWER_SENSOR_A2)) {
        ok = false;
    }

    /* temperature sensor, skipped until it is soldered */
    if (DS18B20_INSTALLED) {
        if (!psu_temperature_sensor_init()) {
            ok = false;
        }
    }

    return ok;
}
