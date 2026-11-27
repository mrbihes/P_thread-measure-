#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <stdatomic.h>
#include <time.h>
#include <pthread.h>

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

//============== Peterson's Lock (C11 atomic seq_cst) =======================//
static atomic_int occupied[2] = {0, 0};
static atomic_int last = 0;

static inline void peterson_lock(int id) {
    int other = 1 - id;
    atomic_store_explicit(&occupied[id], 1, memory_order_seq_cst);
    atomic_store_explicit(&last, id, memory_order_seq_cst);
    while (atomic_load_explicit(&occupied[other], memory_order_seq_cst) &&
           atomic_load_explicit(&last, memory_order_seq_cst) == id) {
        // busy wait
    }
}

static inline void peterson_unlock(int id) {
    atomic_store_explicit(&occupied[id], 0, memory_order_seq_cst);
}
//===========================================================================//

typedef struct {
    int id;
    uint64_t start;
    uint64_t end;
    int W;
    shared_t *S;
} thread_arg_t;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void *worker(void *arg) {
    thread_arg_t *ta = (thread_arg_t *)arg;
    pthread_barrier_wait(&barrier); // Ready
    pthread_barrier_wait(&barrier); // Start
    for (uint64_t i = ta->start; i < ta->end; i++) {
        uint64_t h = private_work(i, ta->W);
        peterson_lock(ta->id);
        shared_work(ta->S, h, NBUCKETS);
        peterson_unlock(ta->id);
    }
    pthread_barrier_wait(&barrier); // Finish
    return NULL;
}

int main(int argc, char *argv[]) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <TOTAL_ITERS> <W>\n", argv[0]);
        return 1;
    }

    uint64_t total_iters = strtoull(argv[1], NULL, 10);
    int W                = atoi(argv[2]);

    if (total_iters < 2) {
        fprintf(stderr, "Error: TOTAL_ITERS must be >= 2\n");
        return 1;
    }

    shared_t S;
    memset(&S, 0, sizeof(S));
    atomic_store_explicit(&occupied[0], 0, memory_order_seq_cst);
    atomic_store_explicit(&occupied[1], 0, memory_order_seq_cst);
    atomic_store_explicit(&last, 0, memory_order_seq_cst);

    pthread_t threads[2];
    thread_arg_t args[2];
    uint64_t mid = total_iters / 2ULL;

    if (pthread_barrier_init(&barrier, NULL, 3) != 0) {
        fprintf(stderr, "Error: pthread_barrier_init failed\n");
        return EXIT_FAILURE;
    }

    for (int t = 0; t < 2; t++) {
        args[t].id    = t;
        args[t].start = (t == 0) ? 0ULL : mid;
        args[t].end   = (t == 0) ? mid  : total_iters;
        args[t].W     = W;
        args[t].S     = &S;

        if (pthread_create(&threads[t], NULL, worker, &args[t]) != 0) {
            fprintf(stderr, "Error: pthread_create failed\n");
            return 1;
        }
    }

    pthread_barrier_wait(&barrier); // Ready
    double t0 = now_sec();
    pthread_barrier_wait(&barrier); // Start
    pthread_barrier_wait(&barrier); // Finish
    double elapsed = now_sec() - t0;

    for (int t = 0; t < 2; t++) {
        pthread_join(threads[t], NULL);
    }
    pthread_barrier_destroy(&barrier);

    uint64_t expected_total    = total_iters;
    uint64_t actual_total      = S.total;
    uint64_t expected_hist_sum = total_iters * (uint64_t)NBUCKETS;
    uint64_t actual_hist_sum   = 0;
    for (int b = 0; b < NBUCKETS; b++) {
        actual_hist_sum += S.hist[b];
    }

    const char *status = (actual_total == expected_total &&
                          actual_hist_sum == expected_hist_sum)
                             ? "OK"
                             : "RACE_MISMATCH";

    printf("%.6f %llu %llu %llu %llu %s\n",
           elapsed,
           (unsigned long long)expected_total,
           (unsigned long long)actual_total,
           (unsigned long long)expected_hist_sum,
           (unsigned long long)actual_hist_sum,
           status);

    return 0;
}