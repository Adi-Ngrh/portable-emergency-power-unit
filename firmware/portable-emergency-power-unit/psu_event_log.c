#include <stdio.h>
#include <stddef.h>
#include "psu_event_log.h"

/**
 * @brief Clear the log.
 * @param[out] log Event log.
 */
void psu_event_log_init(psu_event_log_t *log)
{
    log->next            = 0;
    log->count           = 0;
    log->last_state      = FSM_STATE_OFF;
    log->last_fault      = FEE_CODE_NONE;
    log->last_fpga_alive = false;
    log->last_fpga_state = FPGA_STATE_OFF;
}

/**
 * @brief Add one event, the oldest is dropped when full.
 * @param[in,out] log Event log.
 * @param now_ms      Current uptime in ms.
 * @param level       Event class.
 * @param text        Event text, cut to EVENT_LOG_TEXT_LEN - 1 chars.
 */
void psu_event_log_add(psu_event_log_t *log, uint32_t now_ms,
                       psu_event_level_t level, const char *text)
{
    /* event struct from psu_event_log.h */
    psu_event_t *event = &log->entry[log->next];

    event->time_ms = now_ms;
    event->level   = level;
    snprintf(event->text, EVENT_LOG_TEXT_LEN, "%s", text);

    log->next = (uint8_t)((log->next + 1U) % EVENT_LOG_SIZE);
    if (log->count < EVENT_LOG_SIZE) {
        log->count++;
    }
}

/**
 * @brief Log MCU state changes and MCU fault code changes ("E3 OVERTEMP", "E3 OVERTEMP CLEARED").
 *        Entering CRITICAL also logs "TURN OFF POWER SWITCH".
 * @param[in,out] log Event log.
 * @param now_ms      Current uptime in ms.
 * @param state       Current FSM state.
 * @param fault       Current MCU fault code (highest active fault only).
 */
void psu_event_log_track(psu_event_log_t *log, uint32_t now_ms,
                         psu_fsm_state_t state, psu_fee_code_t fault)
{
    char text[EVENT_LOG_TEXT_LEN];

    if (fault != log->last_fault) {
        if (fault != FEE_CODE_NONE) {
            snprintf(text, sizeof(text), "E%u %s", (unsigned int)fault, psu_event_log_fault_name(fault));
            psu_event_log_add(log, now_ms, psu_event_log_fault_level(fault), text);
        }
        else {
            snprintf(text, sizeof(text), "E%u %s CLEARED",
                     (unsigned int)log->last_fault, psu_event_log_fault_name(log->last_fault));
            psu_event_log_add(log, now_ms, EVENT_LEVEL_CLEARED, text);
        }
        log->last_fault = fault;
    }

    if (state != log->last_state) {
        snprintf(text, sizeof(text), "STATE %s -> %s",
                 psu_event_log_state_name(log->last_state), psu_event_log_state_name(state));
        psu_event_log_add(log, now_ms, EVENT_LEVEL_INFO, text);
        log->last_state = state;

        /* CRITICAL is final, only the power switch restarts the unit */
        if (state == FSM_STATE_CRITICAL) {
            psu_event_log_add(log, now_ms, EVENT_LEVEL_CRITICAL, "TURN OFF POWER SWITCH");
        }
    }
}

/**
 * @brief Log FPGA link changes and the cause each time the FPGA enters SHUTDOWN or CRITICAL.
 * @param[in,out] log Event log.
 * @param now_ms      Current uptime in ms.
 * @param fpga_alive  Valid FPGA frame within the link timeout.
 * @param fpga_state  FPGA state from the last frame, ignored while the link is down.
 * @param fpga_fault  FPGA fault from the last frame, valid only in SHUTDOWN / CRITICAL.
 */
void psu_event_log_track_fpga(psu_event_log_t *log, uint32_t now_ms, bool fpga_alive,
                              psu_fpga_state_t fpga_state, psu_fpga_fault_t fpga_fault)
{
    char text[EVENT_LOG_TEXT_LEN];

    if (fpga_alive != log->last_fpga_alive) {
        if (fpga_alive) {
            psu_event_log_add(log, now_ms, EVENT_LEVEL_CLEARED, "FPGA LINK OK");
        }
        else {
            psu_event_log_add(log, now_ms, EVENT_LEVEL_CRITICAL, "FPGA LINK LOST");
        }
        log->last_fpga_alive = fpga_alive;
    }

    /* the frame content means nothing while the link is down */
    if (!fpga_alive) {
        return;
    }

    if (fpga_state != log->last_fpga_state) {
        if (fpga_state == FPGA_STATE_SHUTDOWN) {
            snprintf(text, sizeof(text), "FPGA SHUTDOWN: %s", psu_event_log_fpga_fault_name(fpga_fault));
            psu_event_log_add(log, now_ms, EVENT_LEVEL_SHUTDOWN, text);
        }
        else if (fpga_state == FPGA_STATE_CRITICAL) {
            snprintf(text, sizeof(text), "FPGA CRITICAL: %s", psu_event_log_fpga_fault_name(fpga_fault));
            psu_event_log_add(log, now_ms, EVENT_LEVEL_CRITICAL, text);
        }
        log->last_fpga_state = fpga_state;
    }
}

/**
 * @brief Get a stored event, newest first.
 * @param log   Event log.
 * @param index 0 = newest.
 * @return Event, or NULL if there is no event at that index.
 */
const psu_event_t *psu_event_log_get(const psu_event_log_t *log, uint8_t index)
{
    uint8_t slot;

    if (index >= log->count) {
        return NULL;
    }

    slot = (uint8_t)((log->next + EVENT_LOG_SIZE - 1U - index) % EVENT_LOG_SIZE);
    return &log->entry[slot];
}

/**
 * @brief Short name of an MCU FSM state.
 * @param state FSM state.
 * @return State name, "----" if unknown.
 */
const char *psu_event_log_state_name(psu_fsm_state_t state)
{
    switch (state) {
    case FSM_STATE_OFF:      return "OFF";
    case FSM_STATE_BOOT:     return "BOOT";
    case FSM_STATE_NORMAL:   return "NORMAL";
    case FSM_STATE_WARNING:  return "WARNING";
    case FSM_STATE_CRITICAL: return "CRITICAL";
    case FSM_STATE_SHUTDOWN: return "SHUTDOWN";
    case FSM_STATE_RECOVERY: return "RECOVERY";
    default:                 return "----";
    }
}

/**
 * @brief Short name of an FPGA state.
 * @param state FPGA state.
 * @return State name, "----" if unknown.
 */
const char *psu_event_log_fpga_state_name(psu_fpga_state_t state)
{
    switch (state) {
    case FPGA_STATE_OFF:      return "OFF";
    case FPGA_STATE_BOOT:     return "BOOT";
    case FPGA_STATE_NORMAL:   return "NORMAL";
    case FPGA_STATE_SHUTDOWN: return "SHUTDOWN";
    case FPGA_STATE_CRITICAL: return "CRITICAL";
    default:                  return "----";
    }
}

/**
 * @brief Short name of an MCU fault code.
 * @param code Fault code.
 * @return Fault name, "UNKNOWN" if not a fault code.
 */
const char *psu_event_log_fault_name(psu_fee_code_t code)
{
    switch (code) {
    case FEE_CODE_OVERCURRENT:     return "OVERCURRENT";
    case FEE_CODE_OVERVOLTAGE:     return "OVERVOLTAGE";
    case FEE_CODE_OVERTEMPERATURE: return "OVERTEMP";
    case FEE_CODE_UNDERVOLTAGE:    return "UNDERVOLTAGE";
    case FEE_CODE_SENSOR_FAILURE:  return "SENSOR FAIL";
    case FEE_CODE_BATTERY_LOW:     return "BATTERY LOW";
    case FEE_CODE_FAN_FAILURE:     return "FAN FAIL";
    case FEE_CODE_FPGA_TIMEOUT:    return "PROTECTION CHIP FAULT";
    case FEE_CODE_CHARGE_OVERCURRENT: return "CHARGE OVERCURRENT";
    default:                       return "UNKNOWN";
    }
}

/**
 * @brief Short name of an FPGA fault code.
 * @param fault FPGA fault code.
 * @return Fault name.
 */
const char *psu_event_log_fpga_fault_name(psu_fpga_fault_t fault)
{
    switch (fault) {
    case FPGA_FAULT_OVERCURRENT:     return "OVERCURRENT";
    case FPGA_FAULT_OVERVOLTAGE:     return "OVERVOLTAGE";
    case FPGA_FAULT_SENSOR_FAILURE:  return "SENSOR FAIL";
    case FPGA_FAULT_MCU_LOST:        return "MCU LOST";
    case FPGA_FAULT_UNDERVOLTAGE:    return "UNDERVOLTAGE";
    case FPGA_FAULT_OVERTEMPERATURE: return "OVERTEMPERATURE";
    case FPGA_FAULT_MCU_TRIP:        return "MCU TRIP";
    default:                         return "SPARE";
    }
}

/**
 * @brief Event class of an MCU fault code: trip hard = CRITICAL, trip soft = SHUTDOWN, the rest = WARNING.
 * @param code Fault code.
 * @return Event level.
 */
psu_event_level_t psu_event_log_fault_level(psu_fee_code_t code)
{
    switch (code) {
    case FEE_CODE_OVERCURRENT:
    case FEE_CODE_OVERVOLTAGE:
    case FEE_CODE_FPGA_TIMEOUT:
        return EVENT_LEVEL_CRITICAL;
    case FEE_CODE_OVERTEMPERATURE:
    case FEE_CODE_UNDERVOLTAGE:
        return EVENT_LEVEL_SHUTDOWN;
    case FEE_CODE_SENSOR_FAILURE:
    case FEE_CODE_BATTERY_LOW:
    case FEE_CODE_FAN_FAILURE:
    case FEE_CODE_CHARGE_OVERCURRENT:
        return EVENT_LEVEL_WARNING;
    default:
        return EVENT_LEVEL_INFO;
    }
}
