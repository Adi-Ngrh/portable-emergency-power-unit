#include <stddef.h>
#include "psu_ui_layout.h"

/* log row position: first row top, distance between rows */
#define LOG_Y0     167
#define LOG_PITCH  11

/* power rows: top of each row, the badge starts 5 px higher */
#define OUTPUT_Y   75
#define CHARGE_Y   101

/* power columns: label, voltage, current, power, relay badge */
#define COL_LABEL  8
#define COL_V      66
#define COL_A      124
#define COL_W      182
#define COL_RELAY  256

/* screen layout table (type, x, y, w, h, color, size, text, field) from psu_ui_layout.h */
const psu_ui_element_t g_ui_layout[] = {

    /* header */
    { UI_LABEL,        4,   7,   114, 8,  UI_COLOR_TEXT,     1, "PORTABLE POWER UNIT", UI_FIELD_NONE },
    { UI_WIFI_ICON,    239, 3,   22,  16, UI_COLOR_INACTIVE, 0, NULL,                  UI_FIELD_WIFI },
    { UI_BADGE,        264, 3,   53,  16, UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_STATE },
    { UI_FILL,         0,   22,  320, 1,  UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },

    /* battery tile */
    { UI_FRAME,        2,   26,  200, 32, UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },
    { UI_LABEL,        8,   38,  42,  8,  UI_COLOR_DIM,      1, "BATTERY",             UI_FIELD_NONE },
    { UI_BATTERY_ICON, 58,  34,  31,  15, UI_COLOR_ACCENT,   0, NULL,                  UI_FIELD_BATTERY_ICON },
    { UI_VALUE,        96,  38,  48,  8,  UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_BATTERY_PERCENT },

    /* temperature tile */
    { UI_FRAME,        206, 26,  112, 32, UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },
    { UI_LABEL,        212, 31,  24,  8,  UI_COLOR_DIM,      1, "TEMP",                UI_FIELD_NONE },
    { UI_VALUE,        242, 31,  66,  8,  UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_TEMPERATURE },
    { UI_VALUE,        212, 45,  84,  8,  UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_FAN },

    /* power tile: OUTPUT = Sensor A1 + relay 1, CHARGING = Sensor A2 + relay 2 */
    { UI_FRAME,        2,   62,  316, 60, UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },
    { UI_LABEL,        COL_LABEL, OUTPUT_Y, 48, 8, UI_COLOR_DIM, 1, "OUTPUT",          UI_FIELD_NONE },
    { UI_VALUE,        COL_V,     OUTPUT_Y, 54, 8, UI_COLOR_TEXT, 1, NULL,             UI_FIELD_OUTPUT_VOLTAGE },
    { UI_VALUE,        COL_A,     OUTPUT_Y, 54, 8, UI_COLOR_TEXT, 1, NULL,             UI_FIELD_OUTPUT_CURRENT },
    { UI_VALUE,        COL_W,     OUTPUT_Y, 66, 8, UI_COLOR_TEXT, 1, NULL,             UI_FIELD_OUTPUT_POWER },
    { UI_BADGE,        COL_RELAY, OUTPUT_Y - 5, 58, 18, UI_COLOR_TEXT, 1, NULL,        UI_FIELD_OUTPUT_RELAY },
    { UI_FILL,         8,   93,  304, 1,  UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },
    { UI_LABEL,        COL_LABEL, CHARGE_Y, 48, 8, UI_COLOR_DIM, 1, "CHARGING",        UI_FIELD_NONE },
    { UI_VALUE,        COL_V,     CHARGE_Y, 54, 8, UI_COLOR_TEXT, 1, NULL,             UI_FIELD_CHARGE_VOLTAGE },
    { UI_VALUE,        COL_A,     CHARGE_Y, 54, 8, UI_COLOR_TEXT, 1, NULL,             UI_FIELD_CHARGE_CURRENT },
    { UI_VALUE,        COL_W,     CHARGE_Y, 66, 8, UI_COLOR_TEXT, 1, NULL,             UI_FIELD_CHARGE_POWER },
    { UI_BADGE,        COL_RELAY, CHARGE_Y - 5, 58, 18, UI_COLOR_TEXT, 1, NULL,        UI_FIELD_CHARGE_RELAY },

    /* ports, 1 x 3 (behind relay 1) */
    { UI_FRAME,        2,   126, 316, 24, UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },
    { UI_LABEL,        8,   134, 30,  8,  UI_COLOR_DIM,      1, "PORTS",               UI_FIELD_NONE },
    { UI_BADGE,        42,  129, 88,  18, UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_AC },
    { UI_BADGE,        134, 129, 88,  18, UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_USB_A },
    { UI_BADGE,        226, 129, 88,  18, UI_COLOR_TEXT,     1, NULL,                  UI_FIELD_USB_C },

    /* event log */
    { UI_FRAME,        2,   154, 316, 84, UI_COLOR_BORDER,   0, NULL,                  UI_FIELD_NONE },
    { UI_LABEL,        8,   157, 108, 8,  UI_COLOR_DIM,      1, "EVENT LOG (UPTIME)",  UI_FIELD_NONE },
    { UI_VALUE,        164, 157, 72,  8,  UI_COLOR_DIM,      1, NULL,                  UI_FIELD_FPGA_FAULT },
    { UI_VALUE,        242, 157, 72,  8,  UI_COLOR_DIM,      1, NULL,                  UI_FIELD_ACTIVE_FAULT },
    { UI_VALUE,        8,   LOG_Y0 + 0 * LOG_PITCH, 300, 8, UI_COLOR_TEXT, 1, NULL,  UI_FIELD_LOG_0 + 0 },
    { UI_VALUE,        8,   LOG_Y0 + 1 * LOG_PITCH, 300, 8, UI_COLOR_TEXT, 1, NULL,  UI_FIELD_LOG_0 + 1 },
    { UI_VALUE,        8,   LOG_Y0 + 2 * LOG_PITCH, 300, 8, UI_COLOR_TEXT, 1, NULL,  UI_FIELD_LOG_0 + 2 },
    { UI_VALUE,        8,   LOG_Y0 + 3 * LOG_PITCH, 300, 8, UI_COLOR_TEXT, 1, NULL,  UI_FIELD_LOG_0 + 3 },
    { UI_VALUE,        8,   LOG_Y0 + 4 * LOG_PITCH, 300, 8, UI_COLOR_TEXT, 1, NULL,  UI_FIELD_LOG_0 + 4 },
    { UI_VALUE,        8,   LOG_Y0 + 5 * LOG_PITCH, 300, 8, UI_COLOR_TEXT, 1, NULL,  UI_FIELD_LOG_0 + 5 }
};

/* number of elements in g_ui_layout */
const uint16_t g_ui_layout_count = (uint16_t)(sizeof(g_ui_layout) / sizeof(g_ui_layout[0]));
