#ifndef PSU_FAN_TACH_H
#define PSU_FAN_TACH_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

void psu_fan_tach_init(void);
bool psu_fan_tach_update(bool fan_powered);

#ifdef __cplusplus
}
#endif

#endif
