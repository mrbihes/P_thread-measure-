#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
static pthread_barrier_t barrier;
//======================= COPIED from documentation =======================//
#define NBUCKETS 64
#define C_WORK   16

// No-lock experiment with reduced critical-section work C = 16
typedef struct {
    volatile uint64_t hist[NBUCKETS];   // shared histogram: 512 bytes = 8 cache lines
    volatile uint64_t total;            // number of records processed
    volatile uint64_t max_score;        // largest record score seen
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
// Deliberately called WITHOUT a lock and with C = 16 instead of 64.
static void shared_work(shared_t *S, uint64_t h, int C) {
    uint64_t x = h;
    for (int k = 0; k < C; k++) {       // C updates to the shared histogram
        x = x * 6364136223846793005ULL + 1442695040888963407ULL;
        S->hist[x >> 58]++;             // top 6 bits choose one of 64 buckets
    }
    S->total++;
    if (h > S->max_score) S->max_score = h;
}
//=====================================================================//

typedef struct {
    uint64_t start;
    uint64_t end;
    int W;
    int C;
    shared_t *S;
} thread_arg_t;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void *worker(void *arg) {
    thread_arg_t *ta = (thread_arg_t *)arg;

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    for (uint64_t i = ta->start; i < ta->end; i++) {
        uint64_t h = private_work(i, ta->W);
        shared_work(ta->S, h, ta->C);
    }

    pthread_barrier_wait(&barrier);

    return NULL;
}

int main(int argc, char *argv[]) {
    if (argc < 4) {
        fprintf(stderr, "Usage: %s <TOTAL_ITERS> <W> <N_THREADS> [C]\n", argv[0]);
        return 1;
    }

    uint64_t total_iters = strtoull(argv[1], NULL, 10);
    int W                = atoi(argv[2]);
    int n_threads        = atoi(argv[3]);
    int C                = (argc >= 5) ? atoi(argv[4]) : C_WORK;

    if (n_threads < 1 || C < 1) {
        fprintf(stderr, "Error: N_THREADS and C must be >= 1\n");
        return 1;
    }

    shared_t S;
    memset(&S, 0, sizeof(S));

    pthread_t *threads = malloc((size_t)n_threads * sizeof(pthread_t));
    thread_arg_t *args = malloc((size_t)n_threads * sizeof(thread_arg_t));
    if (!threads || !args) {
        fprintf(stderr, "Error: memory allocation failed\n");
        free(threads);
        free(args);
        exit(EXIT_FAILURE);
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
        args[t].C     = C;
        args[t].S     = &S;

        if (pthread_create(&threads[t], NULL, worker, &args[t]) != 0) {
            fprintf(stderr, "Error: pthread_create failed\n");
            free(threads);
            free(args);
            return 1;
        }
    }


    // Wait until all workers are ready.
    pthread_barrier_wait(&barrier);

    // Start measuring the parallel region.
    double t0 = now_sec();

    // Allow all workers to begin.
    pthread_barrier_wait(&barrier);

    // Wait until all workers finish their work.
    pthread_barrier_wait(&barrier);

    // Stop measuring.
    double elapsed = now_sec() - t0;

    // Join threads outside the measured region.
    for (int t = 0; t < n_threads; t++) {
        pthread_join(threads[t], NULL);
    }

    // Release barrier resources.
    pthread_barrier_destroy(&barrier);

    uint64_t expected_total    = total_iters;
    uint64_t actual_total      = S.total;
    uint64_t expected_hist_sum = total_iters * (uint64_t)C;
    uint64_t actual_hist_sum   = 0;
    for (int b = 0; b < NBUCKETS; b++) {
        actual_hist_sum += S.hist[b];
    }

    // Machine-readable summary line for 4_bad_way_change_c.sh:
    // <elapsed_sec> <expected_total> <actual_total> <expected_hist_sum> <actual_hist_sum>
    printf("%.6f %llu %llu %llu %llu\n",
           elapsed,
           (unsigned long long)expected_total,
           (unsigned long long)actual_total,
           (unsigned long long)expected_hist_sum,
           (unsigned long long)actual_hist_sum);

    printf("C=%d total=%llu max_score=%llu\n",
           C,
           (unsigned long long)S.total,
           (unsigned long long)S.max_score);
    printf("hist=");
    for (int b = 0; b < NBUCKETS; b++) {
        printf("%llu%s", (unsigned long long)S.hist[b], (b + 1 < NBUCKETS) ? "," : "\n");
    }

    free(threads);
    free(args);
    return 0;
}