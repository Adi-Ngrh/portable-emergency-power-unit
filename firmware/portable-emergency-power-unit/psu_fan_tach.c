/*
 * Arduino core functions used:
 *   millis()
 *   pinMode()
 *   digitalRead()
 */

#include <Arduino.h>
#include "psu_board.h"
#include "psu_fan_tach.h"

#define FAN_TACH_WINDOW_MS   1000UL   /* pulses are counted over this window */
#define FAN_TACH_MIN_PULSES  10U      /* ASSUMPTION: fewer pulses per window = fan stopped */

/* fan tach watch state */
static bool     g_tach_level_prev = false;  /* pin level on the last update */
static uint16_t g_tach_pulses     = 0;      /* rising edges in the current window */
static uint32_t g_tach_window_ms  = 0;      /* time the current window started */
static bool     g_tach_failure    = false;  /* result of the last full window */

/**
 * @brief Set up the fan tach input (open collector, so the internal pull-up is used).
 */
void psu_fan_tach_init(void)
{
    pinMode((uint8_t)FAN_TACH_PIN, (uint8_t)INPUT_PULLUP);

    g_tach_level_prev = (digitalRead((uint8_t)FAN_TACH_PIN) == HIGH);
    g_tach_pulses     = 0;
    g_tach_window_ms  = millis();
    g_tach_failure    = false;
}

/**
 * @brief Count tach pulses (called every 1 ms) and decide once per window if the fan stopped.
 * @param fan_powered true while the main system is on, the fan can only spin then.
 * @return true if the fan gave too few pulses in the last full window.
 */
bool psu_fan_tach_update(bool fan_powered)
{
    uint32_t now_ms = millis();
    bool     level  = (digitalRead((uint8_t)FAN_TACH_PIN) == HIGH);

    /* fan off on purpose: no failure, start a fresh window when it comes back */
    if (!fan_powered) {
        g_tach_pulses     = 0;
        g_tach_window_ms  = now_ms;
        g_tach_failure    = false;
        g_tach_level_prev = level;
        return false;
    }

    /* a rising edge is one pulse */
    if (level && !g_tach_level_prev) {
        g_tach_pulses++;
    }
    g_tach_level_prev = level;

    /* end of the window (wrap-safe elapsed time) */
    if ((uint32_t)(now_ms - g_tach_window_ms) >= FAN_TACH_WINDOW_MS) {
        g_tach_failure   = (g_tach_pulses < FAN_TACH_MIN_PULSES);
        g_tach_pulses    = 0;
        g_tach_window_ms = now_ms;
    }

    return g_tach_failure;
}
