#ifndef BOOTDEV_H
#define BOOTDEV_H
#include <stddef.h>
extern char bootdev_name[24];
extern char bootdev_dir[200];
int bootdev_is_host(void);
void bootdev_detect(int argc, char **argv);
void bootdev_prepare(void);
void bootdev_prepare_restart(void);
const char *bootdev_root(char *out, size_t cap);
#endif
