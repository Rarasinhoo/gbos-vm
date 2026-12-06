/* Bridge a Linux Bluetooth HCI device (hci0, HCI_CHANNEL_USER) to a PTY for
 * Cuttlefish's serial Bluetooth AIDL HAL (--serial /dev/vm_hci0).
 * If /sys/class/bluetooth/hci0 is absent (e.g. netsimd on /dev/hvc0),
 * symlinks /dev/vm_hci0 -> /dev/hvc0 and exits.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>

#ifndef AF_BLUETOOTH
#define AF_BLUETOOTH 31
#endif
#ifndef BTPROTO_HCI
#define BTPROTO_HCI 1
#endif
#ifndef HCI_CHANNEL_USER
#define HCI_CHANNEL_USER 1
#endif
#ifndef HCIDEVDOWN
#define HCIDEVDOWN _IOW('H', 202, int)
#endif

struct sockaddr_hci {
    sa_family_t hci_family;
    unsigned short hci_dev;
    unsigned short hci_channel;
};

static int write_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            return -1;
        }
        off += (size_t)n;
    }
    return 0;
}

static ssize_t h4_packet_len(const uint8_t *buf, size_t len) {
    if (len < 1) return -1;
    switch (buf[0]) {
    case 0x01: /* Command: type(1) + opcode(2) + plen(1) */
        if (len < 4) return -1;
        return 4 + buf[3];
    case 0x02: /* ACL: type(1) + handle(2) + dlen(2) */
        if (len < 5) return -1;
        return 5 + (buf[3] | (buf[4] << 8));
    case 0x03: /* SCO: type(1) + handle(2) + plen(1) */
        if (len < 4) return -1;
        return 4 + buf[3];
    case 0x04: /* Event: type(1) + evt(1) + plen(1) */
        if (len < 3) return -1;
        return 3 + buf[2];
    case 0x05: /* ISO: type(1) + handle(2) + dlen(2, 14-bit) */
        if (len < 5) return -1;
        return 5 + ((buf[3] | (buf[4] << 8)) & 0x3fff);
    default:
        return -2;
    }
}

static int open_hci_user(uint16_t dev) {
    int fd = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI);
    if (fd < 0) {
        perror("VM_BT socket(AF_BLUETOOTH)");
        return -1;
    }
    /* HCI_CHANNEL_USER requires the interface to be down first. */
    ioctl(fd, HCIDEVDOWN, (int)dev);

    struct sockaddr_hci addr;
    memset(&addr, 0, sizeof(addr));
    addr.hci_family = AF_BLUETOOTH;
    addr.hci_dev = dev;
    addr.hci_channel = HCI_CHANNEL_USER;
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("VM_BT bind(HCI_CHANNEL_USER)");
        close(fd);
        return -1;
    }
    return fd;
}

int main(void) {
    const char *link_path = "/dev/vm_hci0";
    if (access("/sys/class/bluetooth/hci0", F_OK) != 0) {
        unlink(link_path);
        if (access("/dev/hvc0", F_OK) == 0) {
            if (symlink("/dev/hvc0", link_path) < 0) {
                perror("VM_BT symlink /dev/hvc0");
                return 1;
            }
            printf("VM_BT bridged /dev/vm_hci0 -> /dev/hvc0\n");
        } else {
            printf("VM_BT no hci0 and no hvc0\n");
        }
        fflush(stdout);
        return 0;
    }

    int hci_fd = open_hci_user(0);
    if (hci_fd < 0) return 1;

    int master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0 || grantpt(master) < 0 || unlockpt(master) < 0) {
        perror("VM_BT pty");
        return 1;
    }
    char *slave = ptsname(master);
    if (!slave) {
        perror("VM_BT ptsname");
        return 1;
    }
    struct termios tio;
    if (tcgetattr(master, &tio) == 0) {
        cfmakeraw(&tio);
        tcsetattr(master, TCSANOW, &tio);
    }
    chmod(slave, 0660);
    chown(slave, 1002, 1002); /* bluetooth:bluetooth */

    unlink(link_path);
    if (symlink(slave, link_path) < 0) {
        perror("VM_BT symlink slave");
        return 1;
    }
    printf("VM_BT hci0 HCI_CHANNEL_USER ready on %s -> %s\n", link_path, slave);
    fflush(stdout);

    uint8_t pty_buf[8192];
    size_t pty_len = 0;
    uint8_t hci_buf[8192];
    struct pollfd fds[2] = {
        { .fd = master, .events = POLLIN },
        { .fd = hci_fd, .events = POLLIN },
    };

    while (poll(fds, 2, -1) >= 0) {
        if (fds[0].revents & POLLIN) {
            ssize_t n = read(master, pty_buf + pty_len, sizeof(pty_buf) - pty_len);
            if (n <= 0) {
                if (n < 0 && errno == EINTR) continue;
                /* HAL closed/restarted; keep PTY open and wait */
                usleep(50000);
                continue;
            }
            pty_len += (size_t)n;
            size_t off = 0;
            while (off < pty_len) {
                ssize_t plen = h4_packet_len(pty_buf + off, pty_len - off);
                if (plen == -1) break;
                if (plen == -2 || plen > (ssize_t)sizeof(pty_buf)) {
                    fprintf(stderr, "VM_BT bad H4 type 0x%02x; resync\n", pty_buf[off]);
                    off++;
                    continue;
                }
                if (pty_len - off < (size_t)plen) break;
                if (write_all(hci_fd, pty_buf + off, (size_t)plen) < 0) {
                    perror("VM_BT write hci_fd");
                    return 1;
                }
                off += (size_t)plen;
            }
            if (off > 0) {
                memmove(pty_buf, pty_buf + off, pty_len - off);
                pty_len -= off;
            }
        }
        if (fds[1].revents & POLLIN) {
            ssize_t n = read(hci_fd, hci_buf, sizeof(hci_buf));
            if (n > 0) {
                if (write_all(master, hci_buf, (size_t)n) < 0) {
                    perror("VM_BT write pty");
                }
            } else if (n < 0 && errno != EINTR && errno != EAGAIN) {
                perror("VM_BT read hci_fd");
                return 1;
            }
        }
        if (fds[1].revents & (POLLERR | POLLHUP)) {
            fprintf(stderr, "VM_BT hci_fd hangup\n");
            return 1;
        }
    }
    return 0;
}
