#pragma once
#include <stdint.h>
uint64_t physical_footprint(void);
int inspect_ipa(const char *source, const char *destination);
int unpack_ipa(const char *source, const char *destination);
