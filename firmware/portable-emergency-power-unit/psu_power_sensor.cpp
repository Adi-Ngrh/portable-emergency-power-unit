/*
 * Arduino core functions used:
 *   millis()
 *   Serial.printf()
 */

#include <Arduino.h>
#include <stdint.h>
#include <stddef.h>
#include <Wire.h>
#include "psu_board.h"
#include "psu_power_sensor.h"

/* INA226 registers */
#define INA226_REG_CONFIG     0x00
#define INA226_REG_BUS        0x02
#define INA226_REG_POWER      0x03
#define INA226_REG_CURRENT    0x04
#define INA226_REG_CAL        0x05

/* INA226 settings */
#define INA226_CONFIG_VALUE   0x4527   /* 16 avg, 1.1 ms conversion, continuous shunt+bus */
#define INA226_CAL_VALUE      5120U    /* 0.00512 / (1 mA LSB * 1 mOhm external shunt) */
#define INA226_BUS_LSB_UV     1250L    /* 1.25 mV/bit */
#define INA226_CURRENT_LSB_UA 1000L    /* 1 mA/bit */
#define INA226_POWER_LSB_UW   25000L   /* 25 x current LSB */

/* read once per conversion cycle: 16 x (1.1 + 1.1) ms = 35.2 ms */
#define POWER_SENSOR_READ_INTERVAL_MS  36UL

/* time of the last read, one per sensor */
static uint32_t g_power_last_ms[PSU_POWER_SENSOR_COUNT];

/**
 * @brief I2C bus of a sensor.
 * @param sensor PSU_POWER_SENSOR_A1 or PSU_POWER_SENSOR_A2.
 * @return Wire for Sensor A1, Wire1 for Sensor A2.
 */
static TwoWire *ina226_bus(uint8_t sensor)
{
    if (sensor == PSU_POWER_SENSOR_A2) {
        return &Wire1;
    }
    return &Wire;
}

/**
 * @brief Write one 16-bit INA226 register.
 * @param sensor Sensor number.
 * @param reg    Register address.
 * @param value  Value to write.
 * @return true if the INA226 acknowledged.
 */
static bool ina226_write(uint8_t sensor, uint8_t reg, uint16_t value)
{
    TwoWire *bus = ina226_bus(sensor);

    bus->beginTransmission((uint8_t)INA226_ADDR);
    bus->write(reg);
    bus->write((uint8_t)(value >> 8));
    bus->write((uint8_t)(value & 0xFF));
    return bus->endTransmission() == 0;
}

/**
 * @brief Read one 16-bit INA226 register.
 * @param sensor     Sensor number.
 * @param reg        Register address.
 * @param[out] value Value read.
 * @return true if the read succeeded.
 */
static bool ina226_read(uint8_t sensor, uint8_t reg, uint16_t *value)
{
    TwoWire *bus = ina226_bus(sensor);
    uint8_t  msb;
    uint8_t  lsb;

    bus->beginTransmission((uint8_t)INA226_ADDR);
    bus->write(reg);
    if (bus->endTransmission(false) != 0) {
        return false;
    }
    if (bus->requestFrom((uint8_t)INA226_ADDR, (size_t)2, true) != 2) {
        return false;
    }

    /* two statements, so the byte order is guaranteed */
    msb    = (uint8_t)bus->read();
    lsb    = (uint8_t)bus->read();
    *value = (uint16_t)((msb << 8) | lsb);
    return true;
}

/**
 * @brief Start the sensor's I2C bus, configure and calibrate its INA226.
 * @param sensor PSU_POWER_SENSOR_A1 or PSU_POWER_SENSOR_A2.
 * @return true if the INA226 responds and keeps its configuration.
 */
bool psu_power_sensor_init(uint8_t sensor)
{
    bool     ok = true;
    uint16_t readback;

    /* I2C bus of this sensor */
    if (sensor == PSU_POWER_SENSOR_A2) {
        Wire1.begin(SDA2_PIN, SCL2_PIN, (uint32_t)I2C_CLOCK_HZ);
    }
    else {
        Wire.begin(SDA_PIN, SCL_PIN, (uint32_t)I2C_CLOCK_HZ);
    }

    if (!ina226_write(sensor, (uint8_t)INA226_REG_CONFIG, (uint16_t)INA226_CONFIG_VALUE)) {
        ok = false;
    }
    if (!ina226_write(sensor, (uint8_t)INA226_REG_CAL, (uint16_t)INA226_CAL_VALUE)) {
        ok = false;
    }

    /* read config back to verify */
    if (!ina226_read(sensor, (uint8_t)INA226_REG_CONFIG, &readback)) {
        ok = false;
    }
    else if (readback != INA226_CONFIG_VALUE) {
        ok = false;
    }

    /* DEBUG: init result per sensor, remove after the INA226 test */
    if (ok) {
        Serial.printf("DEBUG INA226 A%u: init OK\n", (unsigned)(sensor + 1));
    }
    else {
        Serial.printf("DEBUG INA226 A%u: init FAILED (no answer at 0x40 or config not kept)\n", (unsigned)(sensor + 1));
    }

    /* first read waits one conversion cycle */
    g_power_last_ms[sensor] = millis();

    return ok;
}

/**
 * @brief Read voltage, current and power of one sensor once per conversion cycle.
 * @param sensor       PSU_POWER_SENSOR_A1 or PSU_POWER_SENSOR_A2.
 * @param[out] reading Power reading, updated when a new read is done.
 */
void psu_power_read(uint8_t sensor, psu_power_reading_t *reading)
{
    uint32_t now_ms = millis();
    uint16_t raw_bus;
    uint16_t raw_current;
    uint16_t raw_power;

    reading->valid = false;

    /* wait for the next conversion cycle */
    if ((uint32_t)(now_ms - g_power_last_ms[sensor]) < POWER_SENSOR_READ_INTERVAL_MS) {
        return;
    }
    g_power_last_ms[sensor] = now_ms;

    if (!ina226_read(sensor, (uint8_t)INA226_REG_BUS, &raw_bus) ||
        !ina226_read(sensor, (uint8_t)INA226_REG_CURRENT, &raw_current) ||
        !ina226_read(sensor, (uint8_t)INA226_REG_POWER, &raw_power)) {
        reading->error = true;
        return;
    }

    /* raw to mV, mA, mW (current register is signed) */
    reading->voltage_mv = (int32_t)raw_bus * INA226_BUS_LSB_UV / 1000L;
    reading->current_ma = (int32_t)(int16_t)raw_current * INA226_CURRENT_LSB_UA / 1000L;
    reading->power_mw   = (int32_t)raw_power * INA226_POWER_LSB_UW / 1000L;
    reading->valid      = true;
    reading->error      = false;
}
