/*
 * Arduino core functions used:
 *   millis()
 *   Serial2.begin()
 *   Serial2.available()
 *   Serial2.read()
 *   Serial2.write()
 */

#include <Arduino.h>
#include <stdint.h>
#include "psu_board.h"
#include "psu_fpga_link.h"

/* ==================== LINK SETTINGS (keep equal to mcu_link.sv) ==================== */

#define FPGA_LINK_BAUD               115200UL   /* 8N1 */
#define FPGA_LINK_FRAME_PERIOD_MS    10UL       /* one frame to the FPGA every 10 ms */
#define FPGA_LINK_TIMEOUT_MS         50UL       /* no valid FPGA frame for this long = FPGA lost */
#define FPGA_FIRST_FRAME_TIMEOUT_MS  3000UL     /* ASSUMPTION: time the FPGA gets after power-on to send its first frame */

/* frame layout: header, data, header XOR data */
#define FPGA_FRAME_HEADER  0xA5   /* first byte of every FPGA -> ESP32 frame */
#define MCU_FRAME_HEADER   0x5A   /* first byte of every ESP32 -> FPGA frame */

/* FPGA data byte: STATE in bits 7..5, FAULT_CODE in bits 4..2, RELAY2 in bit 1, bit 0 always 0 */
#define FPGA_DATA_STATE_SHIFT  5
#define FPGA_DATA_FAULT_SHIFT  2
#define FPGA_DATA_FIELD_MASK   0x07   /* STATE and FAULT_CODE are 3 bits each */
#define FPGA_DATA_RELAY2_MASK  0x02   /* bit 1: 1 = relay 2 closed */
#define FPGA_DATA_UNUSED_MASK  0x01   /* bit 0 must be 0 */

/* ESP32 data byte: CHARGE_STOP in bit 2, CMD in bits 1..0 */
#define MCU_DATA_CHARGE_STOP   0x04

/* receive parser states */
#define LINK_RX_WAIT_HEADER  0
#define LINK_RX_WAIT_DATA    1
#define LINK_RX_WAIT_CHECK   2

/* receive state */
static uint8_t  g_link_rx_state  = LINK_RX_WAIT_HEADER;
static uint8_t  g_link_rx_data   = 0;      /* data byte of the frame being received */
static bool     g_link_seen      = false;  /* at least one valid frame since start */
static uint32_t g_link_frame_ms  = 0;      /* time of the last valid frame */
static uint32_t g_link_start_ms  = 0;      /* time the link was started */
static uint8_t  g_link_state     = 0;      /* STATE of the last valid frame */
static uint8_t  g_link_fault     = 0;      /* FAULT_CODE of the last valid frame */
static bool     g_link_relay2    = false;  /* RELAY2 of the last valid frame */

/* send state */
static uint32_t g_link_send_ms   = 0;      /* time of the last frame sent */

/**
 * @brief Check whether a data byte can be an FPGA data byte.
 * @param data Received byte.
 * @return true if the unused bits are 0 and STATE is a known state.
 */
static bool link_data_ok(uint8_t data)
{
    uint8_t state = (uint8_t)((data >> FPGA_DATA_STATE_SHIFT) & FPGA_DATA_FIELD_MASK);

    if ((data & FPGA_DATA_UNUSED_MASK) != 0) {
        return false;
    }
    if (state > (uint8_t)FPGA_STATE_CRITICAL) {
        return false;
    }
    return true;
}

/**
 * @brief Feed one received byte to the frame parser, a dropped byte equal to the header starts a new frame.
 * @param data   Received byte.
 * @param now_ms Current time in ms.
 */
static void link_parse_byte(uint8_t data, uint32_t now_ms)
{
    if (g_link_rx_state == LINK_RX_WAIT_HEADER) {
        if (data == FPGA_FRAME_HEADER) {
            g_link_rx_state = LINK_RX_WAIT_DATA;
        }
    }
    else if (g_link_rx_state == LINK_RX_WAIT_DATA) {
        if (link_data_ok(data)) {
            g_link_rx_data  = data;
            g_link_rx_state = LINK_RX_WAIT_CHECK;
        }
        else if (data == FPGA_FRAME_HEADER) {
            g_link_rx_state = LINK_RX_WAIT_DATA;
        }
        else {
            g_link_rx_state = LINK_RX_WAIT_HEADER;
        }
    }
    else {
        if (data == (uint8_t)(FPGA_FRAME_HEADER ^ g_link_rx_data)) {
            g_link_state    = (uint8_t)((g_link_rx_data >> FPGA_DATA_STATE_SHIFT) & FPGA_DATA_FIELD_MASK);
            g_link_fault    = (uint8_t)((g_link_rx_data >> FPGA_DATA_FAULT_SHIFT) & FPGA_DATA_FIELD_MASK);
            g_link_relay2   = ((g_link_rx_data & FPGA_DATA_RELAY2_MASK) != 0);
            g_link_seen     = true;
            g_link_frame_ms = now_ms;
            g_link_rx_state = LINK_RX_WAIT_HEADER;
        }
        else if (data == FPGA_FRAME_HEADER) {
            g_link_rx_state = LINK_RX_WAIT_DATA;
        }
        else {
            g_link_rx_state = LINK_RX_WAIT_HEADER;
        }
    }
}

/**
 * @brief Start UART2 on the FPGA link pins, no frame seen yet.
 */
void psu_fpga_link_init(void)
{
    Serial2.begin(FPGA_LINK_BAUD, SERIAL_8N1, (int8_t)FPGA_UART_RX_PIN, (int8_t)FPGA_UART_TX_PIN);

    g_link_rx_state = LINK_RX_WAIT_HEADER;
    g_link_seen     = false;
    g_link_start_ms = millis();
    g_link_send_ms  = g_link_start_ms;
}

/**
 * @brief Read every received byte, send a frame every FPGA_LINK_FRAME_PERIOD_MS, report the FPGA status.
 * @param send        true once the MCU self-test passed (frames are the MCU heartbeat).
 * @param cmd         Command for the FPGA, repeated in every frame.
 * @param charge_stop true = ask the FPGA to open relay 2, repeated in every frame.
 * @param[out] status FPGA status.
 */
void psu_fpga_link_update(bool send, psu_link_cmd_t cmd, bool charge_stop, psu_fpga_status_t *status)
{
    uint32_t now_ms = millis();
    uint8_t  data;

    /* received bytes */
    while (Serial2.available() > 0) {
        data = (uint8_t)Serial2.read();
        link_parse_byte(data, now_ms);
    }

    /* frame to the FPGA: header, command, checksum (wrap-safe elapsed time) */
    if (send && (uint32_t)(now_ms - g_link_send_ms) >= FPGA_LINK_FRAME_PERIOD_MS) {
        g_link_send_ms = now_ms;
        data = (uint8_t)cmd;
        if (charge_stop) {
            data = (uint8_t)(data | MCU_DATA_CHARGE_STOP);
        }
        Serial2.write((uint8_t)MCU_FRAME_HEADER);
        Serial2.write(data);
        Serial2.write((uint8_t)(MCU_FRAME_HEADER ^ data));
    }

    /* alive: a valid frame within the timeout */
    status->alive = false;
    if (g_link_seen && (uint32_t)(now_ms - g_link_frame_ms) < FPGA_LINK_TIMEOUT_MS) {
        status->alive = true;
    }

    /* lost: frames stopped, or the FPGA never started sending (frozen or not configured) */
    status->lost = false;
    if (g_link_seen && !status->alive) {
        status->lost = true;
    }
    if (!g_link_seen && (uint32_t)(now_ms - g_link_start_ms) >= FPGA_FIRST_FRAME_TIMEOUT_MS) {
        status->lost = true;
    }

    status->state = (psu_fpga_state_t)g_link_state;
    status->fault = (psu_fpga_fault_t)g_link_fault;
    status->relay2_closed = g_link_relay2;
}

