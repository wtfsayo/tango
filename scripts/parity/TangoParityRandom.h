#ifndef TANGO_PARITY_RANDOM_H
#define TANGO_PARITY_RANDOM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

void tango_parity_random_seed(uint32_t seed);
double tango_parity_random_unit(void);

#ifdef __cplusplus
}
#endif

#endif /* TANGO_PARITY_RANDOM_H */
