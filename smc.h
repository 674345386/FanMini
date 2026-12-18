#ifndef FANMINI_SMC_H
#define FANMINI_SMC_H

/* Snapshot accessors are valid until the next smc_refresh on this thread.
   Call smc_refresh and copy the values before refreshing again. */

int smc_refresh(void);
int smc_fan_count(void);
float smc_fan_actual(int fan);
float smc_fan_target(int fan);
float smc_fan_min(int fan);
float smc_fan_max(int fan);
int smc_fan_mode(int fan);

int smc_temp_count(void);
const char *smc_temp_key(int index);
float smc_temp_celsius(int index);

int smc_set_manual(int rpm);
int smc_set_auto(void);
const char *smc_last_error(void);

#endif
