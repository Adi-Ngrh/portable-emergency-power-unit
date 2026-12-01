#ifndef PSU_FPGA_LINK_H
#define PSU_FPGA_LINK_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* FPGA state, STATE[2:0] of the FPGA frame (same codes as fsm.sv) */
typedef enum
{
    FPGA_STATE_OFF      = 0,
    FPGA_STATE_BOOT     = 1,
    FPGA_STATE_NORMAL   = 2,
    FPGA_STATE_SHUTDOWN = 3,
    FPGA_STATE_CRITICAL = 4
} psu_fpga_state_t;

/* FPGA fault, FAULT_CODE[2:0] of the FPGA frame, valid only in SHUTDOWN / CRITICAL (same codes as fee.sv and fsm.sv) */
typedef enum
{
    FPGA_FAULT_OVERCURRENT     = 0,
    FPGA_FAULT_OVERVOLTAGE     = 1,
    FPGA_FAULT_SENSOR_FAILURE  = 2,
    FPGA_FAULT_MCU_LOST        = 3,
    FPGA_FAULT_UNDERVOLTAGE    = 4,
    FPGA_FAULT_OVERTEMPERATURE = 5,
    FPGA_FAULT_MCU_TRIP        = 6,
    FPGA_FAULT_SPARE           = 7
} psu_fpga_fault_t;

/* command to the FPGA, CMD[1:0] of the ESP32 frame (bit 2 is CHARGE_STOP, sent separately) */
typedef enum
{
    LINK_CMD_NONE      = 0,
    LINK_CMD_TRIP_SOFT = 1,   /* FPGA goes to SHUTDOWN */
    LINK_CMD_TRIP_HARD = 2,   /* FPGA goes to CRITICAL */
    LINK_CMD_RESET     = 3    /* FPGA leaves SHUTDOWN if its own sensors are clear */
} psu_link_cmd_t;

/* what the MCU knows about the FPGA */
typedef struct
{
    bool             alive;   /* a valid FPGA frame arrived within FPGA_LINK_TIMEOUT_MS */
    bool             lost;    /* frames stopped, or none came after start: protection chip fault */
    psu_fpga_state_t state;   /* from the last valid frame */
    psu_fpga_fault_t fault;   /* from the last valid frame */
    bool             relay2_closed;  /* relay 2 (PSU charging port) state from the last valid frame */
} psu_fpga_status_t;

void psu_fpga_link_init(void);
void psu_fpga_link_update(bool send, psu_link_cmd_t cmd, bool charge_stop, psu_fpga_status_t *status);

#ifdef __cplusplus
}
#endif

#endif
