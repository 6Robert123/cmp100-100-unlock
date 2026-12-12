/* CMP 100-100 memory spot check and pinned copy bandwidth.
 * Copyright (c) 2026 6Robert123. MIT.
 * Alias patterns follow validation/cuda_vram_alias_test.c.
 * Prints the PCI bus id. Does not reset the device or write firmware.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef int CUresult;
typedef int CUdevice;
typedef void *CUcontext;
typedef uint64_t CUdeviceptr;

#define LOAD(name) do { *(void **)(&name) = dlsym(lib, #name); if (!(name)) { \
    fprintf(stderr, "missing CUDA symbol %s\n", #name); return 2; } } while (0)
#define CUDA(call) do { CUresult r_ = (call); if (r_) { \
    fprintf(stderr, "%s failed: %d\n", #call, r_); return 3; } } while (0)

static uint64_t nsec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

int main(int argc, char **argv) {
    void *lib = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
    CUresult (*cuInit)(unsigned);
    CUresult (*cuDeviceGet)(CUdevice *, int);
    CUresult (*cuDeviceGetPCIBusId)(char *, int, CUdevice);
    CUresult (*cuCtxCreate_v2)(CUcontext *, unsigned, CUdevice);
    CUresult (*cuCtxDestroy_v2)(CUcontext);
    CUresult (*cuDeviceTotalMem_v2)(size_t *, CUdevice);
    CUresult (*cuMemGetInfo_v2)(size_t *, size_t *);
    CUresult (*cuMemAlloc_v2)(CUdeviceptr *, size_t);
    CUresult (*cuMemFree_v2)(CUdeviceptr);
    CUresult (*cuMemsetD32_v2)(CUdeviceptr, unsigned, size_t);
    CUresult (*cuMemcpyDtoH_v2)(void *, CUdeviceptr, size_t);
    CUresult (*cuMemcpyHtoD_v2)(CUdeviceptr, const void *, size_t);
    CUresult (*cuMemHostAlloc)(void **, size_t, unsigned);
    CUresult (*cuMemFreeHost)(void *);
    CUdevice dev;
    CUcontext ctx;
    CUdeviceptr ptr = 0, bw_ptr = 0;
    char bdf[32];
    size_t total, free_b, alloc_b, seg = 256ull << 20, bw_bytes = 64ull << 20;
    void *pinned = NULL;
    unsigned segments, i, repeats = 4, r, failures = 0, bw_bad = 0;
    int full = argc == 2 && !strcmp(argv[1], "--full");
    uint64_t h2d_ns = 0, d2h_ns = 0, t0;

    if (!lib) { fprintf(stderr, "dlopen libcuda: %s\n", dlerror()); return 2; }
    LOAD(cuInit); LOAD(cuDeviceGet); LOAD(cuDeviceGetPCIBusId);
    LOAD(cuCtxCreate_v2); LOAD(cuCtxDestroy_v2);
    LOAD(cuDeviceTotalMem_v2); LOAD(cuMemGetInfo_v2);
    LOAD(cuMemAlloc_v2); LOAD(cuMemFree_v2); LOAD(cuMemsetD32_v2);
    LOAD(cuMemcpyDtoH_v2); LOAD(cuMemcpyHtoD_v2);
    LOAD(cuMemHostAlloc); LOAD(cuMemFreeHost);
    CUDA(cuInit(0));
    CUDA(cuDeviceGet(&dev, 0));
    CUDA(cuDeviceGetPCIBusId(bdf, (int)sizeof bdf, dev));
    printf("BDF=%s\n", bdf);
    CUDA(cuCtxCreate_v2(&ctx, 0, dev));
    CUDA(cuDeviceTotalMem_v2(&total, dev));
    CUDA(cuMemGetInfo_v2(&free_b, &alloc_b));
    printf("CUDA_TOTAL_MIB=%zu CUDA_FREE_MIB=%zu\n", total >> 20, free_b >> 20);

    if (free_b > bw_bytes + (256ull << 20)) {
        CUDA(cuMemHostAlloc(&pinned, bw_bytes, 1));
        memset(pinned, 0xa5, bw_bytes);
        CUDA(cuMemAlloc_v2(&bw_ptr, bw_bytes));
        CUDA(cuMemcpyHtoD_v2(bw_ptr, pinned, bw_bytes));
        for (r = 0; r < repeats; r++) {
            t0 = nsec();
            CUDA(cuMemcpyHtoD_v2(bw_ptr, pinned, bw_bytes));
            h2d_ns += nsec() - t0;
        }
        memset(pinned, 0, bw_bytes);
        for (r = 0; r < repeats; r++) {
            t0 = nsec();
            CUDA(cuMemcpyDtoH_v2(pinned, bw_ptr, bw_bytes));
            d2h_ns += nsec() - t0;
        }
        if (((unsigned char *)pinned)[0] != 0xa5 ||
            ((unsigned char *)pinned)[bw_bytes - 1] != 0xa5) bw_bad = 1;
        printf("BW_H2D_MIB_S=%.1f BW_D2H_MIB_S=%.1f BW_MIB=%zu BW_REPEATS=%u BW_CHECK=%s\n",
               (double)bw_bytes * repeats / (1024.0 * 1024.0) * 1e9 / (double)h2d_ns,
               (double)bw_bytes * repeats / (1024.0 * 1024.0) * 1e9 / (double)d2h_ns,
               bw_bytes >> 20, repeats, bw_bad ? "FAIL" : "PASS");
        CUDA(cuMemFree_v2(bw_ptr));
        bw_ptr = 0;
        CUDA(cuMemFreeHost(pinned));
        pinned = NULL;
        CUDA(cuMemGetInfo_v2(&free_b, &alloc_b));
    } else {
        printf("BW_H2D_MIB_S=not_measured BW_D2H_MIB_S=not_measured\n");
    }

    if (free_b <= (768ull << 20)) {
        fprintf(stderr, "not enough free VRAM\n");
        CUDA(cuCtxDestroy_v2(ctx));
        dlclose(lib);
        return 4;
    }
    alloc_b = (free_b - (512ull << 20)) / seg * seg;
    CUDA(cuMemAlloc_v2(&ptr, alloc_b));
    segments = (unsigned)(alloc_b / seg);
    printf("ALLOC_MIB=%zu SEGMENTS=%u SEGMENT_MIB=256 MODE=%s\n",
           alloc_b >> 20, segments, full ? "full" : "quick");
    if (!full) {
        for (i = 0; i < segments; i++) {
            uint32_t pattern = 0xc1000000u ^ (i * 0x01010101u);
            CUDA(cuMemsetD32_v2(ptr + (uint64_t)i * seg, pattern, seg / 4));
        }
        for (i = 0; i < segments; i++) {
            uint32_t got[2], want = 0xc1000000u ^ (i * 0x01010101u);
            CUDA(cuMemcpyDtoH_v2(&got[0], ptr + (uint64_t)i * seg, 4));
            CUDA(cuMemcpyDtoH_v2(&got[1], ptr + (uint64_t)(i + 1) * seg - 4, 4));
            if (got[0] != want || got[1] != want) {
                printf("MISMATCH segment=%u want=0x%08x first=0x%08x last=0x%08x\n",
                       i, want, got[0], got[1]);
                failures++;
            }
        }
        printf("RESULT=%s FAILURES=%u TESTED_MIB=%zu\n",
               failures ? "ALIAS_OR_CORRUPTION" : "PASS_QUICK", failures, alloc_b >> 20);
    } else {
        uint32_t *host = malloc(seg);
        unsigned pass, word_cap = 32;
        if (!host) { fprintf(stderr, "host allocation failed\n"); return 4; }
        for (pass = 0; pass < 2; pass++) {
            for (i = 0; i < segments; i++) {
                uint32_t pattern = (pass ? 0x3effffffu : 0xc1000000u) ^ (i * 0x01010101u);
                CUDA(cuMemsetD32_v2(ptr + (uint64_t)i * seg, pattern, seg / 4));
            }
            for (i = 0; i < segments; i++) {
                uint32_t want = (pass ? 0x3effffffu : 0xc1000000u) ^ (i * 0x01010101u);
                size_t word;
                CUDA(cuMemcpyDtoH_v2(host, ptr + (uint64_t)i * seg, seg));
                for (word = 0; word < seg / 4; word++) {
                    if (host[word] != want) {
                        if (failures < word_cap)
                            printf("MISMATCH pass=%u segment=%u byte=%zu want=0x%08x got=0x%08x\n",
                                   pass, i, word * 4, want, host[word]);
                        failures++;
                    }
                }
                printf("PASS_PROGRESS pass=%u segment=%u/%u failures=%u\n",
                       pass + 1, i + 1, segments, failures);
                fflush(stdout);
            }
        }
        free(host);
        printf("RESULT=%s FAILURES=%u TESTED_MIB=%zu\n",
               failures ? "ALIAS_OR_CORRUPTION" : "PASS_FULL", failures, alloc_b >> 20);
    }
    if (ptr) CUDA(cuMemFree_v2(ptr));
    CUDA(cuCtxDestroy_v2(ctx));
    dlclose(lib);
    return (failures || bw_bad) ? 5 : 0;
}
