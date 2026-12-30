#pragma once
#include <stdint.h>
#include <stddef.h>

// The child receives only fixed diskutil argument vectors. No shell, inherited
// environment, network endpoint or on-disk output is involved.
typedef int (*PSCancelled)(void *);
int ps_disk_plist(int list_physical, unsigned char *buffer, size_t limit, size_t *written,
                  uint64_t deadline_ns, PSCancelled cancelled, void *context);
int ps_media_active(const char *name, int *active);
