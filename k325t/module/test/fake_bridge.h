/* fake_bridge.h -- force-included into m65io.c for the offline tests: its spidev ioctls go to
 * fake_bridge.c (gcc -include fake_bridge.h m65io.c fake_bridge.c) */
#define ioctl fake_ioctl
