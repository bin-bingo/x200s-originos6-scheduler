/* Small allow-listed EAS ioctl writer for the X200s standalone camera guard.
 * Only the three camera camera-boost write requests are accepted. */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

struct eas_write {
    unsigned long request;
    int value;
    const char *label;
};

int main(int argc, char **argv) {
    static const struct eas_write camera[] = {
        {0x40046716UL, 24, "eas:0x40046716"},
        {0x40046718UL, 22, "eas:0x40046718"},
        {0x4004671AUL, 22, "eas:0x4004671A"},
    };
    const struct eas_write *set = NULL;
    size_t count = 0, i;
    int fd, result = 0;

    if (argc == 2 && strcmp(argv[1], "camera") == 0) {
        set = camera;
        count = sizeof(camera) / sizeof(camera[0]);
    } else {
        fprintf(stderr, "usage: hp-eas camera\n");
        return 2;
    }
    fd = open("/proc/easmgr/eas_ioctl", O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        fprintf(stderr, "open /proc/easmgr/eas_ioctl: %s\n", strerror(errno));
        return 1;
    }
    for (i = 0; i < count; i++) {
        int value = set[i].value;
        if (ioctl(fd, set[i].request, &value) != 0) {
            fprintf(stderr, "%s: %s\n", set[i].label, strerror(errno));
            result = 1;
        } else {
            printf("%s=ok\n", set[i].label);
        }
    }
    close(fd);
    return result;
}
