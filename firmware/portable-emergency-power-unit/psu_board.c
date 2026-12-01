#include "psu_board.h"
#include "psu_power_sensor.h"
#include "psu_temperature_sensor.h"

/**
 * @brief MCU self-test: start Sensor A and DS18B20 A.
 * @return true if every sensor responds.
 */
bool psu_board_init(void)
{
    bool ok = true;

    /* power sensor (also starts the I2C bus) */
    if (!psu_power_sensor_init()) {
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
