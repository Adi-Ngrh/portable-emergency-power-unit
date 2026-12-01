#ifndef PSU_BOARD_H
#define PSU_BOARD_H

#include <stdbool.h>

/* ==================== SENSORS A1, A2 AND DS18B20 A ==================== */

#define SDA_PIN         21     /* I2C bus 1 SDA, Sensor A1 (INA226, charging system path) */
#define SCL_PIN         22     /* I2C bus 1 SCL, Sensor A1 */
#define SDA2_PIN        25     /* I2C bus 2 SDA, Sensor A2 (INA226, PSU charging port path) */
#define SCL2_PIN        26     /* I2C bus 2 SCL, Sensor A2 */
#define DS18B20_PIN     4      /* OneWire bus, both DS18B20 A sensors share it */
#define DS18B20_COUNT   2      /* sensors on the bus, the higher temperature is used */
#define DS18B20_INSTALLED 0    /* 0 = not soldered yet, its self-test check and reads are skipped; set 1 once soldered */

/* ==================== FAN TACH ==================== */

#define FAN_TACH_PIN    27     /* fan tach input (ASSUMPTION: free pin, not soldered yet) */
#define FAN_TACH_INSTALLED 0   /* 0 = no tach wired, fan failure is never reported; set 1 once wired */

/* ==================== TFT (MSP2807, ILI9341) ==================== */

#define TFT_SCK_PIN     33     /* SCK, routed through the GPIO matrix (easier to solder than GPIO18) */
#define TFT_MOSI_PIN    14     /* MOSI, module SDI (GPIO23 is used elsewhere) */
#define TFT_MISO_PIN    -1     /* not connected, the firmware never reads the display */
#define TFT_CS_PIN      5      /* VSPI SS */
#define TFT_DC_PIN      16
#define TFT_RST_PIN     17
#define TFT_LED_PIN     32     /* backlight, high = on */

/* ==================== FPGA LINK (UART2) ==================== */

#define FPGA_UART_TX_PIN    13 /* to FPGA uart_rx (FPGA pin 42), already soldered */
#define FPGA_UART_RX_PIN    35 /* from FPGA uart_tx (FPGA pin 41), input-only pin, already soldered */

/* ==================== I2C BUS ==================== */

#define I2C_CLOCK_HZ    100000UL   /* 100 kHz */
#define INA226_ADDR     0x40       /* both modules, one per I2C bus */

#ifdef __cplusplus
extern "C" {
#endif

bool psu_board_init(void);

#ifdef __cplusplus
}
#endif

#endif
