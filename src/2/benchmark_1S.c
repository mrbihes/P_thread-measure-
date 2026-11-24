#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <time.h>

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
        for (int j = 0; j < 64; j++) { h ^= p[j]; h *= 1099511628211ULL; }
    return h;                  // the "score" of this record
}

// SERIAL PART: add the record's score into the shared table.
// Must run under the lock in the parallel versions.
static void shared_work(shared_t *S, uint64_t h, int C) {
    uint64_t x = h;
    for (int k = 0; k < C; k++) {              // C updates to the shared histogram
        x = x * 6364136223846793005ULL + 1442695040888963407ULL;
        S->hist[x >> 58]++;                    // top 6 bits choose one of 64 buckets
    }
    S->total++;
    if (h > S->max_score) S->max_score = h;
}

//=====================================================================//


static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

int main(int argc, char *argv[]) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <TOTAL_ITERS> <W>\n", argv[0]);
        return 1;
    }

    uint64_t total_iters = strtoull(argv[1], NULL, 10);
    uint64_t W           = strtoull(argv[2], NULL, 10);

    shared_t S ;
    memset(&S, 0, sizeof(S));

    volatile uint64_t sink = 0;
    uint64_t h = 0;

    double t0 = now_sec();
    for (uint64_t i = 0; i < total_iters; i++) {
        h ^= private_work(i, W);
    }
    double elapsed_w = now_sec() - t0;
    sink = h;

    t0 = now_sec();
    for (uint64_t i = 0; i < total_iters; i++) {
        shared_work(&S, h ^ i, NBUCKETS);
    }
    double elapsed_c = now_sec() - t0;

    (void)sink;

    double t_W = (elapsed_w / (double)total_iters) * 1e9;
    double t_C = (elapsed_c / (double)total_iters) * 1e9;
    double F_meas = t_C / (t_W + t_C);

    // Output
    printf("%.6f %.6f %.6f\n", t_W, t_C, F_meas);

    printf("total=%llu max_score=%llu\n",
           (unsigned long long)S.total,
           (unsigned long long)S.max_score);
    printf("hist=");
    for (int b = 0; b < NBUCKETS; b++) {
        printf("%llu%s", (unsigned long long)S.hist[b], (b + 1 < NBUCKETS) ? "," : "\n");
    }

    return 0;
}