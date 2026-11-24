#include <stdio.h>
#include <stdint.h>
#include <time.h>
#include <inttypes.h>
#include <stdlib.h>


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


volatile uint64_t sink = 0;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

int main(int argc, char *argv[])
{

    if (argc != 2) {
        fprintf(stderr, "Usage: benchmark_0S <TOTAL_ITERS>\n");
        return 1;
    }

    uint64_t TOTAL_ITERS = strtoull(argv[1], NULL, 10);

    shared_t S ;
    memset(&S, 0, sizeof(S));


    //uint64_t TOTAL_ITERS = 1000000;
    uint64_t W = 1;
    uint64_t C = 64;

    //struct timespec start, end;

    double t0 = now_sec();

    for (uint64_t i = 0; i < TOTAL_ITERS; i++) {

        uint64_t h = private_work(i, W);
        
        sink ^= h;

        shared_work(&S, h, C);
    }

    double elapsed = now_sec() - t0;

    printf("Execution time: %.6f seconds\n", elapsed);

    return 0;
}

