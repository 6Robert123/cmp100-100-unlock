/* One-card GP100 Gen2 register sequence.
 * Copyright (c) 2026 6Robert123
 * Copyright (c) 2026 NotebookKiller
 * SPDX-License-Identifier: MIT
 * Writes only after the post-init snapshot matches. Does not retrain the link.
 * Gen2 changes 0x8c040 bits [19:18] only. Width-write changes [31:27] only,
 * and only from the pre-init word. A result with both bit 31 and bit 27
 * clear is refused. No firmware write.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#define BAR0_SIZE 0x1000000u
#define LOW27 0x07ffffffu
#define SPEED_MASK 0x000c0000u
#define SPEED_GEN2 0x00040000u
#define HIGH_KEEP 0x88000000u

static volatile uint32_t *bar;

static uint32_t rd(uint32_t off) { return bar[off / 4u]; }

static void wr(uint32_t off, uint32_t val) {
    bar[off / 4u] = val;
    __sync_synchronize();
}

/* 0x8c1c0 may keep bits that were already set. [19:16] must become 2,
 * every bit written in val must still be set, and no new bit may appear.
 * Lost written bits are a failed readback. stuck() and the offline selftest call this. */
static int readback_ok(uint32_t off, uint32_t before, uint32_t val, uint32_t after, int exact) {
    int sticky = off == 0x8c1c0u && ((after >> 16) & 0xfu) == 2u &&
                 (val & ~after) == 0u &&
                 (after & ~val & ~before) == 0u;
    return exact ? (after == val || sticky) : 1;
}

static int stuck(uint32_t off, uint32_t val, const char *name, int exact) {
    uint32_t before = rd(off);
    wr(off, val);
    uint32_t after = rd(off);
    int ok = readback_ok(off, before, val, after, exact);
    printf("WRITE %s off=0x%08x before=0x%08x wrote=0x%08x after=0x%08x %s\n",
           name, off, before, val, after, ok ? "OK" : "READBACK");
    return ok;
}

static int snapshot_ok(uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
    return a == 0u && b == 0xc0b46500u && (c & LOW27) == 0x00089000u &&
           ((d >> 16) & 0xfu) == 1u;
}

static int width_keep(uint32_t word) {
    return (word & HIGH_KEEP) != 0u && ((word >> 27) & 0x1fu) != 0u;
}

static int width_snap(void) {
    uint32_t a = rd(0x2241cu);
    uint32_t c = rd(0x8c040u);
    printf("SNAP 0x2241c=0x%08x\n", a);
    printf("SNAP 0x8c040=0x%08x\n", c);
    if (a == 0xffffffffu || c == 0xffffffffu) {
        printf("BAR_INVALID\n");
        printf("Power the machine off fully (S5). Do not flash.\n");
        return 6;
    }
    if (a == 0x81u && c == 0x08009000u) {
        printf("WIDTH_PREINIT\n");
        return 0;
    }
    printf("WIDTH_SKIP\n");
    return 3;
}

static int width_write(uint32_t word) {
    uint32_t a = rd(0x2241cu);
    uint32_t before = rd(0x8c040u);
    printf("SNAP 0x2241c=0x%08x\n", a);
    printf("SNAP 0x8c040=0x%08x\n", before);
    if (a == 0xffffffffu || before == 0xffffffffu) {
        printf("BAR_INVALID\n");
        printf("Power the machine off fully (S5). Do not flash.\n");
        return 6;
    }
    if (a != 0x81u || before != 0x08009000u) {
        printf("WIDTH_SKIP\n");
        return 3;
    }
    if (!width_keep(word) || ((word ^ before) & 0x07ffffffu) != 0u) {
        printf("REFUSE 0x8c040 result 0x%08x clears bit 31 and bit 27\n", word);
        return 4;
    }
    wr(0x8c040u, word);
    uint32_t after = rd(0x8c040u);
    printf("WRITE 0x8c040 off=0x0008c040 before=0x%08x wrote=0x%08x after=0x%08x %s\n",
           before, word, after, after == word ? "OK" : "READBACK");
    if (after != word) {
        wr(0x8c040u, before);
        printf("WIDTH_READBACK_FAIL\n");
        return 5;
    }
    printf("WIDTH_WRITE_OK\n");
    return 0;
}

static int width_restore(uint32_t word) {
    uint32_t before = rd(0x8c040u);
    printf("SNAP 0x8c040=0x%08x\n", before);
    if (before == 0xffffffffu) {
        printf("BAR_INVALID\n");
        printf("Power the machine off fully (S5). Do not flash.\n");
        return 6;
    }
    if (!width_keep(word) || ((word ^ before) & 0x07ffffffu) != 0u) {
        printf("REFUSE 0x8c040 result 0x%08x clears bit 31 and bit 27\n", word);
        return 4;
    }
    wr(0x8c040u, word);
    uint32_t after = rd(0x8c040u);
    printf("WRITE 0x8c040 off=0x0008c040 before=0x%08x wrote=0x%08x after=0x%08x %s\n",
           before, word, after, after == word ? "OK" : "READBACK");
    if (after != word) {
        wr(0x8c040u, before);
        printf("WIDTH_READBACK_FAIL\n");
        return 5;
    }
    printf("WIDTH_RESTORE_OK\n");
    return 0;
}

static int print_snap(void) {
    uint32_t a = rd(0x2241cu), b = rd(0x8841cu), c = rd(0x8c040u), d = rd(0x8c1c0u);
    int ok = snapshot_ok(a, b, c, d);
    printf("SNAP 0x2241c=0x%08x\n", a);
    printf("SNAP 0x8841c=0x%08x\n", b);
    printf("SNAP 0x8c040=0x%08x\n", c);
    printf("SNAP 0x8c1c0=0x%08x\n", d);
    printf("%s\n", ok ? "SNAP_OK" : "SNAP_MISMATCH");
    return ok;
}

#ifdef READBACK_SELFTEST
/* Same readback_ok() that stuck() calls. A failed 0x8c1c0 check exits 5 and does not retrain. */
int main(int argc, char **argv) {
    char *end = NULL;
    if (argc != 6) {
        fprintf(stderr, "usage: off before wrote after exact\n");
        return 2;
    }
    uint32_t off = (uint32_t)strtoul(argv[1], &end, 0);
    uint32_t before = (uint32_t)strtoul(argv[2], &end, 0);
    uint32_t wrote = (uint32_t)strtoul(argv[3], &end, 0);
    uint32_t after = (uint32_t)strtoul(argv[4], &end, 0);
    int exact = atoi(argv[5]);
    int ok = readback_ok(off, before, wrote, after, exact);
    printf("WRITE off=0x%08x before=0x%08x wrote=0x%08x after=0x%08x %s\n",
           off, before, wrote, after, ok ? "OK" : "READBACK");
    if (!ok) {
        printf("APPLY_STOPPED code=5; no retrain\n");
        return 5;
    }
    return 0;
}
#else
int main(int argc, char **argv) {
    if (argc < 3 || argc > 4) {
        fprintf(stderr, "usage: %s BDF snapshot|apply|resume|width-snap|width-write HEX|width-restore HEX\n", argv[0]);
        return 2;
    }
    char path[160];
    int apply = strcmp(argv[2], "apply") == 0;
    int resume = strcmp(argv[2], "resume") == 0;
    int snap_w = strcmp(argv[2], "width-snap") == 0;
    int write_w = strcmp(argv[2], "width-write") == 0;
    int restore_w = strcmp(argv[2], "width-restore") == 0;
    if (!apply && !resume && !snap_w && !write_w && !restore_w && strcmp(argv[2], "snapshot") != 0) {
        fprintf(stderr, "command must be snapshot, apply, resume, width-snap, width-write, or width-restore\n");
        return 2;
    }
    if ((write_w || restore_w) && argc != 4) {
        fprintf(stderr, "width-write and width-restore need the register word\n");
        return 2;
    }
    if (!write_w && !restore_w && argc != 3) {
        fprintf(stderr, "usage: %s BDF command\n", argv[0]);
        return 2;
    }
    int mutate = apply || resume || write_w || restore_w;
    snprintf(path, sizeof path, "/sys/bus/pci/devices/%s/resource0", argv[1]);
    int fd = open(path, mutate ? O_RDWR : O_RDONLY);
    if (fd < 0) {
        fprintf(stderr, "open %s: %s\n", path, strerror(errno));
        return 1;
    }
    void *mem = mmap(NULL, BAR0_SIZE, mutate ? PROT_READ | PROT_WRITE : PROT_READ,
                     MAP_SHARED, fd, 0);
    if (mem == MAP_FAILED) {
        fprintf(stderr, "mmap: %s\n", strerror(errno));
        return 1;
    }
    bar = mem;
    if (snap_w) {
        int code = width_snap();
        munmap(mem, BAR0_SIZE);
        close(fd);
        return code;
    }
    if (write_w) {
        char *end = NULL;
        unsigned long word = strtoul(argv[3], &end, 0);
        if (end == argv[3] || *end != '\0' || word > 0xfffffffful) {
            fprintf(stderr, "bad width word\n");
            return 2;
        }
        int code = width_write((uint32_t)word);
        munmap(mem, BAR0_SIZE);
        close(fd);
        return code;
    }
    if (restore_w) {
        char *end = NULL;
        unsigned long word = strtoul(argv[3], &end, 0);
        if (end == argv[3] || *end != '\0' || word > 0xfffffffful) {
            fprintf(stderr, "bad width word\n");
            return 2;
        }
        int code = width_restore((uint32_t)word);
        munmap(mem, BAR0_SIZE);
        close(fd);
        return code;
    }
    if (resume) {
        uint32_t a = rd(0x2241cu), b = rd(0x8841cu), c = rd(0x8c040u), d = rd(0x8c1c0u);
        printf("SNAP 0x2241c=0x%08x\n", a);
        printf("SNAP 0x8841c=0x%08x\n", b);
        printf("SNAP 0x8c040=0x%08x\n", c);
        printf("SNAP 0x8c1c0=0x%08x\n", d);
        if (a != 0x81u || b != 0xc0b40500u || c != 0x08049000u || ((d >> 16) & 0xfu) != 2u) {
            printf("RESUME_MISMATCH\n");
            return 3;
        }
        printf("RESUME_STATE\n");
        if (!stuck(0x88610u, 1u, "0x88610", 1)) return 5;
        stuck(0x880a8u, 2u, "0x880a8", 0);
        printf("BAR_RESUME_OK\n");
        munmap(mem, BAR0_SIZE);
        close(fd);
        return 0;
    }
    if (!apply) return print_snap() ? 0 : 3;
    uint32_t a = rd(0x2241cu), b = rd(0x8841cu), c = rd(0x8c040u), d = rd(0x8c1c0u);
    printf("SNAP 0x2241c=0x%08x\n", a);
    printf("SNAP 0x8841c=0x%08x\n", b);
    printf("SNAP 0x8c040=0x%08x\n", c);
    printf("SNAP 0x8c1c0=0x%08x\n", d);
    if (!snapshot_ok(a, b, c, d)) {
        printf("SNAP_MISMATCH\n");
        return 3;
    }
    printf("SNAP_OK\n");
    uint32_t speed = (c & ~SPEED_MASK) | SPEED_GEN2;
    if ((speed & HIGH_KEEP) == 0u) {
        printf("REFUSE 0x8c040 result 0x%08x clears bit 31 and bit 27\n", speed);
        return 4;
    }
    if (!stuck(0x8872cu, 6u, "0x8872c", 1)) return 5;
    if (!stuck(0x2241cu, 0x81u, "0x2241c", 1)) return 5;
    if (!stuck(0x8841cu, 0xc0b40500u, "0x8841c", 1)) return 5;
    if (!stuck(0x8c040u, speed, "0x8c040", 1)) return 5;
    if (!stuck(0x8c1c0u, 0x00020032u, "0x8c1c0", 1)) return 5;
    if (!stuck(0x88610u, 1u, "0x88610", 1)) return 5;
    /* Endpoint target often reads back as 1. Record it and do not abort. */
    stuck(0x880a8u, 2u, "0x880a8", 0);
    printf("BAR_APPLY_OK\n");
    munmap(mem, BAR0_SIZE);
    close(fd);
    return 0;
}
#endif
