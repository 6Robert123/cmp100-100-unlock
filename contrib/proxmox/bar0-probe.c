/* CMP 100-100 (10de:15c2): reversible BAR0 write probe with a snapshot of the PCIe link registers.
 *
 * Used by the host-gen2-*.sh scripts on the Proxmox HOST (the card is bound to vfio-pci; BAR0 is mapped
 * through /sys/bus/pci/devices/BDF/resource0). It also works inside a Linux guest with the card idle.
 *
 * For each ADDR=VALUE (in order): read old, write, read back (STICKS / DROPPED / CHANGED). Snapshots of the
 * watch registers are printed BEFORE, AFTER the writes, and AFTER the restore. Restore writes the old values back
 * in reverse order; --keep leaves the written values in place (they are volatile: qm stop / qm start resets them).
 * It never touches the upstream port and never triggers a retrain. Default = dry run (reads only); writes need --apply.
 *
 *   sudo ./bar0-probe BDF                                  # read-only snapshot of the link registers
 *   sudo ./bar0-probe BDF ADDR=VALUE [ADDR=VALUE ...] [--apply] [--keep]
 *   ./bar0-probe --resource0 FILE ...                      # test against a file instead of a device
 *
 * 0x8872C (XVE_FUSE_OVERRIDE) is a volatile mirror, not a fuse: nothing here burns fuses or writes the SPI flash.
 * Do not access BAR0 while QEMU/vfio or the guest firmware may be resetting the card (see README.md: host NMI).
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#define BAR0_LEN 0x1000000u
#define MAXOPS 16

static volatile uint32_t *bar;
static inline uint32_t rd(uint32_t a) { return bar[a / 4]; }
static inline void wr(uint32_t a, uint32_t v)
{
	bar[a / 4] = v;
	__asm__ __volatile__("" ::: "memory");
}

static const struct { uint32_t a; const char *n; } W[] = {
	{ 0x88084, "LnkCap (mirror)" },    { 0x88088, "LnkCtl/LnkSta" },     { 0x880A4, "LnkCap2" },
	{ 0x880A8, "LnkCtl2 (TLS [3:0])" }, { 0x8872C, "XVE_FUSE_OVERRIDE" }, { 0x2241C, "PTOP_FS4" },
	{ 0x8841C, "CYA" },                { 0x8C040, "LINK_CONFIG_0" },     { 0x8C1C0, "PL_LINK_RATE?" },
	{ 0x8C2C0, "0x8c2c0" },            { 0x8C300, "XP_PL_CYA_1" },       { 0x8C080, "cur. width" },
	{ 0x88610, "0x88610" },            { 0x88AB4, "PLM" },
};

static void snap(const char *tag, const uint32_t *extra, int ne)
{
	printf("-- %s\n", tag);
	for (unsigned i = 0; i < sizeof W / sizeof W[0]; i++)
		printf("   0x%06x %-22s 0x%08x\n", W[i].a, W[i].n, rd(W[i].a));
	for (int i = 0; i < ne; i++) {
		int dup = 0;
		for (unsigned j = 0; j < sizeof W / sizeof W[0]; j++) dup |= W[j].a == extra[i];
		if (!dup) printf("   0x%06x %-22s 0x%08x\n", extra[i], "(probe target)", rd(extra[i]));
	}
}

int main(int argc, char **argv)
{
	const char *bdf = NULL, *res0 = NULL;
	int apply = 0, keep = 0, n = 0;
	uint32_t addr[MAXOPS], val[MAXOPS], old[MAXOPS], rb[MAXOPS];
	for (int i = 1; i < argc; i++) {
		if (!strcmp(argv[i], "--apply")) apply = 1;
		else if (!strcmp(argv[i], "--keep")) keep = 1;
		else if (!strcmp(argv[i], "--resource0") && i + 1 < argc) res0 = argv[++i];
		else if (strchr(argv[i], '=')) {
			if (n >= MAXOPS) { fputs("too many ops\n", stderr); return 2; }
			char *eq = strchr(argv[i], '=');
			addr[n] = (uint32_t)strtoul(argv[i], NULL, 0);
			val[n] = (uint32_t)strtoul(eq + 1, NULL, 0);
			if (addr[n] & 3 || addr[n] >= BAR0_LEN) { fputs("bad address\n", stderr); return 2; }
			n++;
		} else if (argv[i][0] != '-') bdf = argv[i];
		else { fprintf(stderr, "unknown option %s\n", argv[i]); return 2; }
	}
	if (!bdf && !res0) { fprintf(stderr, "usage: %s BDF [ADDR=VALUE...] [--apply] [--keep]   (no ops = read-only snapshot)\n", argv[0]); return 2; }
	char path[256], buf[64];
	if (res0) snprintf(path, sizeof path, "%s", res0);
	else {
		if (geteuid() != 0) { fputs("need root\n", stderr); return 2; }
		for (int k = 0; k < 2; k++) {
			snprintf(path, sizeof path, "/sys/bus/pci/devices/%s/%s", bdf, k ? "device" : "vendor");
			FILE *f = fopen(path, "r");
			if (!f || !fgets(buf, sizeof buf, f) || strncmp(buf, k ? "0x15c2" : "0x10de", 6)) { fputs("not a 10de:15c2 device\n", stderr); return 2; }
			fclose(f);
		}
		snprintf(path, sizeof path, "/sys/bus/pci/devices/%s/config", bdf);
		int cf = open(path, O_RDWR | O_CLOEXEC);
		uint16_t cmd = 0;
		if (cf < 0 || pread(cf, &cmd, 2, 4) != 2) { perror("config"); return 2; }
		if (!(cmd & 2)) { cmd |= 2; if (pwrite(cf, &cmd, 2, 4) != 2) { perror("config write"); return 2; } }
		close(cf);
		snprintf(path, sizeof path, "/sys/bus/pci/devices/%s/resource0", bdf);
	}
	int fd = open(path, (apply ? O_RDWR : O_RDONLY) | O_SYNC | O_CLOEXEC);
	if (fd < 0) { perror(path); return 2; }
	struct stat st;
	if (fstat(fd, &st) || st.st_size < (off_t)BAR0_LEN) { fputs("BAR0 too small\n", stderr); return 2; }
	bar = mmap(NULL, BAR0_LEN, apply ? PROT_READ | PROT_WRITE : PROT_READ, MAP_SHARED, fd, 0);
	if (bar == MAP_FAILED) { perror("mmap"); return 2; }
	if (rd(0) == 0xffffffffu) { fputs("BOOT_0 = 0xffffffff: card not accessible\n", stderr); return 2; }

	snap("BEFORE", addr, n);
	if (!apply) {
		for (int i = 0; i < n; i++) printf("DRY-RUN: would write 0x%06x = 0x%08x (now 0x%08x)\n", addr[i], val[i], rd(addr[i]));
		return 0;
	}
	for (int i = 0; i < n; i++) {
		old[i] = rd(addr[i]);
		wr(addr[i], val[i]);
		rb[i] = rd(addr[i]);
		printf("WRITE 0x%06x: 0x%08x -> 0x%08x, readback 0x%08x  %s\n", addr[i], old[i], val[i], rb[i],
		       rb[i] == val[i] ? "STICKS" : rb[i] == old[i] ? "DROPPED" : "CHANGED");
	}
	snap("AFTER WRITES", addr, n);
	int bad = 0;
	if (!keep) {
		for (int i = n - 1; i >= 0; i--) {
			int ok = 0;
			for (int t = 0; t < 20 && !ok; t++) {
				wr(addr[i], old[i]);
				ok = rd(addr[i]) == old[i];
				if (!ok) usleep(1000);
			}
			if (!ok) { bad++; fprintf(stderr, "!!! 0x%06x NOT restored (want 0x%08x, now 0x%08x)\n", addr[i], old[i], rd(addr[i])); }
		}
		snap("AFTER RESTORE", addr, n);
	} else puts("--keep: values left as written (qm stop/start to reset)");
	printf("PROBE_RESULT ops=%d restored=%s\n", n, keep ? "no(--keep)" : bad ? "FAILED" : "yes");
	if (bad) fputs("!!! restore failed: qm stop / qm start the VM before anything else.\n", stderr);
	return bad ? 1 : 0;
}
