#define _POSIX_C_SOURCE 200809L

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include "locks.h"
static pthread_barrier_t barrier;

//======================= COPIED from documentation =======================//
#define NBUCKETS 64

typedef struct {
    uint64_t hist[NBUCKETS];   // shared histogram: 512 bytes = 8 cache lines
    uint64_t total;            // number of records processed
    uint64_t max_score;        // largest record score seen
} shared_t;

static inline uint64_t splitmix64(uint64_t *s) {
    uint64_t z = (*s += 0x9E3779B97F4A7C15ULL);
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}

static uint64_t private_work(uint64_t i, int W) {
    uint64_t rec[8], seed = i;
    for (int j = 0; j < 8; j++) rec[j] = splitmix64(&seed);
    const uint8_t *p = (const uint8_t *)rec;
    uint64_t h = 1469598103934665603ULL;
    for (int r = 0; r < W; r++)
        for (int j = 0; j < 64; j++) {
            h ^= p[j];
            h *= 1099511628211ULL;
        }
    return h;
}

static void shared_work(shared_t *S, uint64_t h, int C) {
    uint64_t x = h;
    for (int k = 0; k < C; k++) {
        x = x * 6364136223846793005ULL + 1442695040888963407ULL;
        S->hist[x >> 58]++;
    }
    S->total++;
    if (h > S->max_score) S->max_score = h;
}
//=========================================================================//

typedef struct {
    int tid;
    uint64_t start;
    uint64_t end;
    uint64_t ops_done;
    int W;
    shared_t *S;
    zoo_lock_t *lock;
} worker_arg_t;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void *worker_fn(void *arg) {
    worker_arg_t *wa = (worker_arg_t *)arg;
    uint64_t count = 0;

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    for (uint64_t i = wa->start; i < wa->end; i++) {
        uint64_t h = private_work(i, wa->W);

        zoo_lock_acquire(wa->lock);
        shared_work(wa->S, h, NBUCKETS);
        zoo_lock_release(wa->lock);

        count++;
    }

    wa->ops_done = count;

    pthread_barrier_wait(&barrier);

    return NULL;
}


volatile int dummy;  // to prevent compiler from optimizing away the work


static double run_serial_work(shared_t *S, uint64_t total_iters, int W) {
    double t0 = now_sec();
    for (uint64_t i = 0; i < total_iters; i++) {
        uint64_t h = private_work(i, W);
        dummy ^= h;
        shared_work(S, h, NBUCKETS);
    }
    return now_sec() - t0;
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <serial|bench> ...\n", argv[0]);
        return 1;
    }

    shared_t S;
    memset(&S, 0, sizeof(S));

    if (strcmp(argv[1], "serial") == 0) {
        if (argc < 4) {
            fprintf(stderr, "Usage: %s serial <TOTAL_ITERS> <W>\n", argv[0]);
            return 1;
        }
        uint64_t total_iters = strtoull(argv[2], NULL, 10);
        int W = atoi(argv[3]);
        double elapsed = run_serial_work(&S, total_iters, W);
        printf("%.9f\n", elapsed);
        return 0;
    }

    if (strcmp(argv[1], "bench") == 0) {
        if (argc < 6) {
            fprintf(stderr, "Usage: %s bench <LOCK_NAME> <TOTAL_ITERS> <W> <N_THREADS>\n", argv[0]);
            return 1;
        }
        lock_type_t lock_type;
        if (zoo_lock_parse(argv[2], &lock_type) != 0) {
            fprintf(stderr, "Error: Unknown lock '%s'\n", argv[2]);
            return 1;
        }
        uint64_t total_iters = strtoull(argv[3], NULL, 10);
        int W = atoi(argv[4]);
        int n_threads = atoi(argv[5]);
        if (n_threads < 1) {
            fprintf(stderr, "Error: invalid N_THREADS=%d\n", n_threads);
            return 1;
        }

        zoo_lock_t lock;
        zoo_lock_init(&lock, lock_type);

        pthread_t *threads = malloc((size_t)n_threads * sizeof(pthread_t));
        worker_arg_t *args = calloc((size_t)n_threads, sizeof(worker_arg_t));
        if (!threads || !args) {
            fprintf(stderr, "Error: allocation failed\n");
            zoo_lock_destroy(&lock);
            free(threads);
            free(args);
            return 1;
        }

        uint64_t base = total_iters / (uint64_t)n_threads;
        uint64_t rem  = total_iters % (uint64_t)n_threads;
        uint64_t cur  = 0;

        for (int t = 0; t < n_threads; t++) {
            uint64_t chunk = base + ((uint64_t)t < rem ? 1ULL : 0ULL);
            args[t].tid = t;
            args[t].start = cur;
            args[t].end = cur + chunk;
            args[t].ops_done = 0;
            args[t].W = W;
            args[t].S = &S;
            args[t].lock = &lock;
            cur += chunk;
        }

        if (pthread_barrier_init(&barrier, NULL, n_threads + 1) != 0) {
            fprintf(stderr, "Error: barrier initialization failed\n");
            exit(EXIT_FAILURE);
        }

        for (int t = 0; t < n_threads; t++) {
            if (pthread_create(&threads[t], NULL, worker_fn, &args[t]) != 0) {
                fprintf(stderr, "Error: pthread_create failed\n");
                for (int j = 0; j < t; j++) pthread_join(threads[j], NULL);
                zoo_lock_destroy(&lock);
                free(threads);
                free(args);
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

        zoo_lock_destroy(&lock);

        uint64_t ops_min = UINT64_MAX;
        uint64_t ops_max = 0;
        uint64_t sum_ops = 0;
        for (int t = 0; t < n_threads; t++) {
            uint64_t op = args[t].ops_done;
            sum_ops += op;
            if (op < ops_min) ops_min = op;
            if (op > ops_max) ops_max = op;
        }
        if (ops_min == UINT64_MAX) ops_min = 0;

        uint64_t expected_hist_sum = total_iters * (uint64_t)NBUCKETS;
        uint64_t actual_hist_sum = 0;
        for (int b = 0; b < NBUCKETS; b++) {
            actual_hist_sum += S.hist[b];
        }

        int ok = (S.total == total_iters &&
                  sum_ops == total_iters &&
                  actual_hist_sum == expected_hist_sum) ? 1 : 0;

        printf("%.6f %llu %llu %d\n",
               elapsed,
               (unsigned long long)ops_min,
               (unsigned long long)ops_max,
               ok);

        free(threads);
        free(args);
        return 0;
    }

    fprintf(stderr, "Error: unknown mode '%s'\n", argv[1]);
    return 1;
}