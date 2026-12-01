#ifndef PSU_FSM_H
#define PSU_FSM_H

#include <stdint.h>
#include <stdbool.h>
#include "psu_fpga_link.h"

#ifdef __cplusplus
extern "C" {
#endif

/* MCU states (one-hot), WARNING and RECOVERY exist only on the MCU */
typedef enum
{
    FSM_STATE_OFF      = 0x01,
    FSM_STATE_BOOT     = 0x02,
    FSM_STATE_NORMAL   = 0x04,
    FSM_STATE_WARNING  = 0x08,
    FSM_STATE_CRITICAL = 0x10,
    FSM_STATE_SHUTDOWN = 0x20,
    FSM_STATE_RECOVERY = 0x40
} psu_fsm_state_t;

/* FSM inputs */
typedef struct
{
    uint32_t          now_ms;              /* current time */
    bool              self_test_passed;    /* Sensors A1, A2 and DS18B20 A answered (set once, at power-on) */
    bool              fpga_alive;          /* valid FPGA frame within the link timeout */
    bool              fpga_lost;           /* FPGA frames stopped or never came */
    psu_fpga_state_t  fpga_state;          /* FPGA state from the last frame, enum from psu_fpga_link.h */
    bool              trip_hard_request;   /* from FEE: overcurrent or overvoltage on Sensor A1 */
    bool              trip_soft_request;   /* from FEE: undervoltage or overtemperature on Sensor A1 / DS18B20 A */
    bool              warning_request;     /* from FEE: sensor failure, battery low or fan failure */
    bool              recovery_clear;      /* from FEE: the SHUTDOWN causes have cleared with margin */
} psu_fsm_inputs_t;

/* FSM outputs */
typedef struct
{
    bool           send_frames;   /* frames to the FPGA run once the self-test passed (they are the MCU heartbeat) */
    psu_link_cmd_t cmd;           /* command in every frame, enum from psu_fpga_link.h */
    bool           fpga_timeout;  /* CRITICAL because the FPGA frames were lost */
} psu_fsm_outputs_t;

/* FSM state */
typedef struct
{
    psu_fsm_state_t   state;
    bool              self_test_ok;   /* self-test passed since power-on */
    psu_link_cmd_t    trip_cmd;       /* trip waiting for the FPGA to confirm, enum from psu_fpga_link.h */
    uint32_t          state_ms;       /* time the current state was entered */
    psu_fsm_outputs_t out;
} psu_fsm_t;

void psu_fsm_init(psu_fsm_t *fsm, uint32_t now_ms);
void psu_fsm_update(psu_fsm_t *fsm, const psu_fsm_inputs_t *in);

#ifdef __cplusplus
}
#endif

#endif
