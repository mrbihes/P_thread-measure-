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

// Deterministic random generator (use this instead of rand())
static inline uint64_t splitmix64(uint64_t *s) {
    uint64_t z = (*s += 0x9E3779B97F4A7C15ULL);
    z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
    z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
    return z ^ (z >> 31);
}

// PARALLEL PART: build record number i (64 bytes) and hash it W times.
// Touches only local variables, so it needs no lock.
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
    return h;                           // the "score" of this record
}

// SERIAL PART: add the record's score into the shared table.
static void shared_work(shared_t *S, uint64_t h, int C) {
    uint64_t x = h;
    for (int k = 0; k < C; k++) {       // C updates to the shared histogram
        x = x * 6364136223846793005ULL + 1442695040888963407ULL;
        S->hist[x >> 58]++;             // top 6 bits choose one of 64 buckets
    }
    S->total++;
    if (h > S->max_score) S->max_score = h;
}
//=========================================================================//

typedef struct {
    uint64_t start;
    uint64_t end;
    int W;
    shared_t *S;
    zoo_lock_t *lock;
} thread_arg_t;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void run_serial_reference(shared_t *ref, uint64_t total_iters, int W) {
    memset(ref, 0, sizeof(*ref));
    for (uint64_t i = 0; i < total_iters; i++) {
        uint64_t h = private_work(i, W);
        shared_work(ref, h, NBUCKETS);
    }
}

static int compare_with_reference(const shared_t *par, const shared_t *ref, const char *lock_name) {
    int ok = 1;
    if (par->total != ref->total) {
        fprintf(stderr, "[FAIL][%s] S->total mismatch: got %llu, expected %llu\n",
                lock_name,
                (unsigned long long)par->total,
                (unsigned long long)ref->total);
        ok = 0;
    }
    if (par->max_score != ref->max_score) {
        fprintf(stderr, "[FAIL][%s] S->max_score mismatch: got %llu, expected %llu\n",
                lock_name,
                (unsigned long long)par->max_score,
                (unsigned long long)ref->max_score);
        ok = 0;
    }
    for (int b = 0; b < NBUCKETS; b++) {
        if (par->hist[b] != ref->hist[b]) {
            fprintf(stderr, "[FAIL][%s] S->hist[%d] mismatch: got %llu, expected %llu\n",
                    lock_name, b,
                    (unsigned long long)par->hist[b],
                    (unsigned long long)ref->hist[b]);
            ok = 0;
        }
    }
    return ok;
}

static void *worker(void *arg) {
    thread_arg_t *ta = (thread_arg_t *)arg;

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    for (uint64_t i = ta->start; i < ta->end; i++) {
        uint64_t h = private_work(i, ta->W);

        zoo_lock_acquire(ta->lock);
        shared_work(ta->S, h, NBUCKETS);
        zoo_lock_release(ta->lock);
    }

    pthread_barrier_wait(&barrier);

    return NULL;
}

int main(int argc, char *argv[]) {
    if (argc < 5) {
        fprintf(stderr, "Usage: %s <LOCK_NAME> <TOTAL_ITERS> <W> <N_THREADS> [--verify|--bench]\n", argv[0]);
        return 1;
    }

    lock_type_t lock_type;
    if (zoo_lock_parse(argv[1], &lock_type) != 0) {
        fprintf(stderr, "Error: Unknown lock '%s' (expected TAS|TTAS|TTAS_BACKOFF|TICKET|MUTEX)\n", argv[1]);
        return 1;
    }

    uint64_t total_iters = strtoull(argv[2], NULL, 10);
    int W                = atoi(argv[3]);
    int n_threads        = atoi(argv[4]);
    int do_verify        = (argc >= 6 && strcmp(argv[5], "--verify") == 0);

    if (n_threads < 1) {
        fprintf(stderr, "Error: N_THREADS must be >= 1\n");
        return 1;
    }

    shared_t S;
    memset(&S, 0, sizeof(S));

    zoo_lock_t lock;
    zoo_lock_init(&lock, lock_type);

    pthread_t *threads = malloc((size_t)n_threads * sizeof(pthread_t));
    thread_arg_t *args = malloc((size_t)n_threads * sizeof(thread_arg_t));
    if (!threads || !args) {
        fprintf(stderr, "Error: memory allocation failed\n");
        zoo_lock_destroy(&lock);
        free(threads);
        free(args);
        return 1;
    }

    uint64_t base = total_iters / (uint64_t)n_threads;
    uint64_t rem  = total_iters % (uint64_t)n_threads;

    if (pthread_barrier_init(&barrier, NULL, n_threads + 1) != 0) {
        fprintf(stderr, "Error: barrier initialization failed\n");
        exit(EXIT_FAILURE);
    }

    for (int t = 0; t < n_threads; t++) {
        uint64_t start = (uint64_t)t * base + ((uint64_t)t < rem ? (uint64_t)t : rem);
        uint64_t count = base + ((uint64_t)t < rem ? 1ULL : 0ULL);

        args[t].start = start;
        args[t].end   = start + count;
        args[t].W     = W;
        args[t].S     = &S;
        args[t].lock  = &lock;

        if (pthread_create(&threads[t], NULL, worker, &args[t]) != 0) {
            fprintf(stderr, "Error: pthread_create failed\n");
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
    free(threads);
    free(args);

    uint64_t expected_total    = total_iters;
    uint64_t expected_hist_sum = total_iters * (uint64_t)NBUCKETS;
    uint64_t actual_hist_sum   = 0;
    for (int b = 0; b < NBUCKETS; b++) {
        actual_hist_sum += S.hist[b];
    }

    const char *status = "OK";
    if (do_verify) {
        shared_t ref;
        run_serial_reference(&ref, total_iters, W);
        if (!compare_with_reference(&S, &ref, zoo_lock_name(lock_type))) {
            status = "MISMATCH";
        }
    } else if (S.total != expected_total || actual_hist_sum != expected_hist_sum) {
        status = "MISMATCH";
    }

    // Machine-readable summary line for 6_lock_zoo.sh:
    // <elapsed_sec> <expected_total> <actual_total> <expected_hist_sum> <actual_hist_sum> <max_score> <status>
    printf("%.6f %llu %llu %llu %llu %llu %s\n",
           elapsed,
           (unsigned long long)expected_total,
           (unsigned long long)S.total,
           (unsigned long long)expected_hist_sum,
           (unsigned long long)actual_hist_sum,
           (unsigned long long)S.max_score,
           status);

    if (strcmp(status, "OK") != 0) {
        return 2;
    }
    return 0;
}