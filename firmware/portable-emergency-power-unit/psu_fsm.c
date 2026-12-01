#include "psu_fsm.h"

/* ==================== RECOVERY SETTINGS (tweak here) ==================== */

#define FSM_RECOVERY_WAIT_MS         5000UL  /* ASSUMPTION: time in SHUTDOWN (guard met) before asking the FPGA for RESET */
#define FSM_RECOVERY_ACK_TIMEOUT_MS  200UL   /* ASSUMPTION: time the FPGA gets to leave SHUTDOWN after RESET */

/**
 * @brief Reset the FSM at power-on.
 * @param fsm    FSM instance.
 * @param now_ms Current time in ms.
 */
void psu_fsm_init(psu_fsm_t *fsm, uint32_t now_ms)
{
    fsm->state        = FSM_STATE_OFF;
    fsm->self_test_ok = false;
    fsm->trip_cmd     = LINK_CMD_NONE;
    fsm->state_ms     = now_ms;

    fsm->out.send_frames  = false;
    fsm->out.cmd          = LINK_CMD_NONE;
    fsm->out.fpga_timeout = false;
}

/**
 * @brief Run one FSM update: MCU decisions, backup trips, then follow the FPGA.
 * @param fsm FSM instance.
 * @param in  FSM inputs.
 */
void psu_fsm_update(psu_fsm_t *fsm, const psu_fsm_inputs_t *in)
{
    /* state enum from psu_fsm.h */
    psu_fsm_state_t next_state = fsm->state;
    /* wrap-safe time in the current state */
    uint32_t        state_time = (uint32_t)(in->now_ms - fsm->state_ms);

    if (in->self_test_passed) {
        fsm->self_test_ok = true;
    }

    /* MCU decisions: WARNING and RECOVERY exist only on the MCU */
    switch (fsm->state) {

    /* OFF and BOOT: follow the FPGA (below) */
    case FSM_STATE_OFF:
    case FSM_STATE_BOOT:
        break;

    /* NORMAL: warnings keep the relay closed */
    case FSM_STATE_NORMAL:
        if (in->warning_request) {
            next_state = FSM_STATE_WARNING;
        }
        break;

    /* WARNING: back to NORMAL when the warnings clear */
    case FSM_STATE_WARNING:
        if (!in->warning_request) {
            next_state = FSM_STATE_NORMAL;
        }
        break;

    /* SHUTDOWN: ask for RESET once the causes have cleared and the wait has passed */
    case FSM_STATE_SHUTDOWN:
        if (in->recovery_clear && state_time >= FSM_RECOVERY_WAIT_MS) {
            next_state = FSM_STATE_RECOVERY;
        }
        break;

    /* RECOVERY: RESET is sent, the FPGA leaving SHUTDOWN is handled below; refused or no answer -> SHUTDOWN */
    case FSM_STATE_RECOVERY:
        if (state_time >= FSM_RECOVERY_ACK_TIMEOUT_MS) {
            next_state = FSM_STATE_SHUTDOWN;
        }
        break;

    /* CRITICAL: final until the power switch is turned off and on again */
    case FSM_STATE_CRITICAL:
        break;

    default:
        next_state = FSM_STATE_OFF;
        break;
    }

    /* backup trips: keep asking until the FPGA confirms, hard wins over soft */
    if (fsm->state == FSM_STATE_NORMAL || fsm->state == FSM_STATE_WARNING) {
        if (in->trip_hard_request) {
            fsm->trip_cmd = LINK_CMD_TRIP_HARD;
        }
        else if (in->trip_soft_request && fsm->trip_cmd == LINK_CMD_NONE) {
            fsm->trip_cmd = LINK_CMD_TRIP_SOFT;
        }
    }

    /* FPGA decisions, highest priority first: lost frames, then the FPGA state */
    if (fsm->state != FSM_STATE_CRITICAL) {
        if (in->fpga_lost) {
            next_state = FSM_STATE_CRITICAL;
            fsm->out.fpga_timeout = true;
        }
        else if (in->fpga_alive && fsm->self_test_ok) {
            if (in->fpga_state == FPGA_STATE_CRITICAL) {
                next_state = FSM_STATE_CRITICAL;
            }
            else if (in->fpga_state == FPGA_STATE_SHUTDOWN) {
                if (fsm->state == FSM_STATE_OFF || fsm->state == FSM_STATE_BOOT ||
                    fsm->state == FSM_STATE_NORMAL || fsm->state == FSM_STATE_WARNING) {
                    next_state = FSM_STATE_SHUTDOWN;
                }
            }
            else if (in->fpga_state == FPGA_STATE_OFF) {
                if (fsm->state != FSM_STATE_OFF) {
                    next_state = FSM_STATE_OFF;
                }
            }
            else if (in->fpga_state == FPGA_STATE_BOOT) {
                if (fsm->state == FSM_STATE_OFF || fsm->state == FSM_STATE_SHUTDOWN ||
                    fsm->state == FSM_STATE_RECOVERY) {
                    next_state = FSM_STATE_BOOT;
                }
            }
            else if (in->fpga_state == FPGA_STATE_NORMAL) {
                if (fsm->state == FSM_STATE_OFF || fsm->state == FSM_STATE_BOOT ||
                    fsm->state == FSM_STATE_SHUTDOWN || fsm->state == FSM_STATE_RECOVERY) {
                    next_state = FSM_STATE_NORMAL;
                }
            }
        }
    }

    /* state change: restart the state timer, a confirmed trip is done */
    if (next_state != fsm->state) {
        fsm->state_ms = in->now_ms;
        if (next_state == FSM_STATE_SHUTDOWN || next_state == FSM_STATE_CRITICAL) {
            fsm->trip_cmd = LINK_CMD_NONE;
        }
    }
    fsm->state = next_state;

    /* outputs */
    fsm->out.send_frames = fsm->self_test_ok;
    if (fsm->state == FSM_STATE_NORMAL || fsm->state == FSM_STATE_WARNING) {
        fsm->out.cmd = fsm->trip_cmd;
    }
    else if (fsm->state == FSM_STATE_RECOVERY) {
        fsm->out.cmd = LINK_CMD_RESET;
    }
    else {
        fsm->out.cmd = LINK_CMD_NONE;
    }
}
