/*
 * Arduino core functions used:
 *   millis()
 *   Serial.printf()
 */

#include <Arduino.h>
#include <stdint.h>
#include <OneWire.h>
#include <DallasTemperature.h>
#include "psu_board.h"
#include "psu_temperature_sensor.h"

/* DS18B20 settings */
#define DS18B20_ADDR_BYTES       8              /* ROM address length */
#define DS18B20_RESOLUTION_BITS  12             /* 0.0625 degC per bit */
#define DS18B20_CONVERSION_MS    750UL          /* tCONV max at 12-bit */
#define DS18B20_POWER_ON_RAW     (85L * 128L)   /* 85 degC power-on value, library raw units */

/* 1-Wire bus object from OneWire.h */
static OneWire g_one_wire((uint8_t)DS18B20_PIN);

/* DS18B20 driver object from DallasTemperature.h */
static DallasTemperature g_temp_sensor(&g_one_wire);

/* DS18B20 state */
static uint8_t  g_temp_addr[DS18B20_COUNT][DS18B20_ADDR_BYTES];   /* ROM address of each sensor */
static bool     g_temp_converting = false;
static uint32_t g_temp_request_ms = 0;

/**
 * @brief Find the DS18B20 sensors and set 12-bit, non-blocking conversions.
 * @return true if exactly DS18B20_COUNT sensors are found.
 */
bool psu_temperature_sensor_init(void)
{
    bool    ok = true;
    uint8_t i;

    /* exactly DS18B20_COUNT sensors on the bus */
    g_temp_sensor.begin();
    if (g_temp_sensor.getDeviceCount() != DS18B20_COUNT) {
        ok = false;
    }
    for (i = 0; i < DS18B20_COUNT; i++) {
        if (!g_temp_sensor.getAddress(g_temp_addr[i], i)) {
            ok = false;
        }
        else {
            /* DEBUG: ID in the RTL parameter format (SENSOR_1_ID / SENSOR_2_ID in ds18b20_reader.sv), remove after use */
            Serial.printf("DEBUG DS18B20 %u ID: 64'h%02X_%02X_%02X_%02X_%02X_%02X_%02X_%02X\n", (unsigned)(i + 1),
                          g_temp_addr[i][0], g_temp_addr[i][1], g_temp_addr[i][2], g_temp_addr[i][3],
                          g_temp_addr[i][4], g_temp_addr[i][5], g_temp_addr[i][6], g_temp_addr[i][7]);
        }
    }

    /* 12-bit, non-blocking conversions */
    g_temp_sensor.setResolution((uint8_t)DS18B20_RESOLUTION_BITS);
    g_temp_sensor.setWaitForConversion(false);
    g_temp_converting = false;

    return ok;
}

/**
 * @brief Non-blocking read of the DS18B20 sensors, gives the higher temperature.
 * @param[out] reading Temperature reading, updated when a conversion finishes.
 */
void psu_temperature_read(psu_temperature_reading_t *reading)
{
    uint32_t now_ms = millis();
    int32_t  raw;
    int32_t  highest_raw = 0;
    uint8_t  i;

    reading->valid = false;

    /* start a conversion on every sensor at once */
    if (!g_temp_converting) {
        g_temp_sensor.requestTemperatures();
        g_temp_request_ms = now_ms;
        g_temp_converting = true;
        return;
    }

    /* wait until the conversion is done */
    if ((uint32_t)(now_ms - g_temp_request_ms) < DS18B20_CONVERSION_MS) {
        return;
    }
    g_temp_converting = false;

    for (i = 0; i < DS18B20_COUNT; i++) {
        raw = g_temp_sensor.getTemp(g_temp_addr[i]);

        /* disconnected, CRC error, or power-on value (85 degC still ends in shutdown) */
        if (raw == DEVICE_DISCONNECTED_RAW || raw == DS18B20_POWER_ON_RAW) {
            reading->error = true;
            return;
        }

        /* keep the higher temperature */
        if (i == 0 || raw > highest_raw) {
            highest_raw = raw;
        }
    }

    reading->temperature = (int16_t)(highest_raw / 8);   /* 1/128 degC to 1/16 degC */
    reading->valid       = true;
    reading->error       = false;
}
