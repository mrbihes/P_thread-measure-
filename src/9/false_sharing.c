#define _POSIX_C_SOURCE 200809L

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdatomic.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
static pthread_barrier_t barrier;

typedef struct {
    int tid;
    uint64_t iters;
    _Atomic uint64_t *slot;
} fs_arg_t;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void *fs_worker(void *arg) {
    fs_arg_t *fa = (fs_arg_t *)arg;

    _Atomic uint64_t *slot = fa->slot;
    uint64_t n = fa->iters;

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    for (uint64_t i = 0; i < n; i++) {
        atomic_fetch_add_explicit(
            slot, 1ULL, memory_order_relaxed
        );
    }

    pthread_barrier_wait(&barrier);

    return NULL;
}

int main(int argc, char *argv[]) {
    if (argc < 5) {
        fprintf(stderr, "Usage: %s <packed|padded> <N_THREADS> <ITERS_PER_THREAD> <CACHE_LINE_BYTES>\n", argv[0]);
        return 1;
    }

    const char *mode = argv[1];
    int n_threads = atoi(argv[2]);
    uint64_t iters_per_thread = strtoull(argv[3], NULL, 10);
    size_t line_size = (size_t)strtoull(argv[4], NULL, 10);

    int is_padded = 0;
    if (strcmp(mode, "packed") == 0) {
        is_padded = 0;
    } else if (strcmp(mode, "padded") == 0) {
        is_padded = 1;
    } else {
        fprintf(stderr, "Error: mode must be 'packed' or 'padded'\n");
        return 1;
    }

    if (n_threads < 1 || iters_per_thread == 0) {
        fprintf(stderr, "Error: invalid thread count or iteration count\n");
        return 1;
    }

    if (line_size < sizeof(_Atomic uint64_t)) {
        line_size = 64;
    }

    size_t align = line_size;
    if (align < sizeof(void *)) align = sizeof(void *);

    size_t stride_bytes = is_padded ? line_size : sizeof(_Atomic uint64_t);
    size_t total_bytes = (size_t)n_threads * stride_bytes;
    size_t alloc_bytes = ((total_bytes + align - 1) / align) * align;

    uint8_t *buf = aligned_alloc(align, alloc_bytes);
    if (!buf) {
        fprintf(stderr, "Error: aligned_alloc failed\n");
        return 1;
    }
    memset(buf, 0, alloc_bytes);

    pthread_t *threads = malloc((size_t)n_threads * sizeof(pthread_t));
    fs_arg_t *args = calloc((size_t)n_threads, sizeof(fs_arg_t));
    if (!threads || !args) {
        fprintf(stderr, "Error: malloc failed\n");
        free(threads);
        free(args);
        free(buf);
        return 1;
    }

    for (int t = 0; t < n_threads; t++) {
        _Atomic uint64_t *slot_ptr = (_Atomic uint64_t *)(buf + (size_t)t * stride_bytes);
        atomic_init(slot_ptr, 0ULL);
        args[t].tid = t;
        args[t].iters = iters_per_thread;
        args[t].slot = slot_ptr;
    }

    if (pthread_barrier_init(&barrier, NULL, n_threads + 1) != 0) {
        fprintf(stderr, "Error: barrier initialization failed\n");
        exit(EXIT_FAILURE);
    }

    for (int t = 0; t < n_threads; t++) {
        if (pthread_create(&threads[t], NULL, fs_worker, &args[t]) != 0) {
            fprintf(stderr, "Error: pthread_create failed\n");
            for (int j = 0; j < t; j++) pthread_join(threads[j], NULL);
            free(threads);
            free(args);
            free(buf);
            exit(EXIT_FAILURE);
            return 1;
        }
    }

    pthread_barrier_wait(&barrier);

    double t0 = now_sec();

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    double elapsed = now_sec() - t0;

    for (int t = 0; t < n_threads; t++) {
        pthread_join(threads[t], NULL);
    }

    pthread_barrier_destroy(&barrier);

    uint64_t sum_val = 0;
    for (int t = 0; t < n_threads; t++) {
        _Atomic uint64_t *slot_ptr = (_Atomic uint64_t *)(buf + (size_t)t * stride_bytes);
        sum_val += atomic_load_explicit(slot_ptr, memory_order_relaxed);
    }

    uint64_t expected_sum = (uint64_t)n_threads * iters_per_thread;
    int ok = (sum_val == expected_sum) ? 1 : 0;

    printf("%.6f %llu %llu %d\n",
           elapsed,
           (unsigned long long)sum_val,
           (unsigned long long)expected_sum,
           ok);

    free(threads);
    free(args);
    free(buf);
    return ok ? 0 : 2;
}