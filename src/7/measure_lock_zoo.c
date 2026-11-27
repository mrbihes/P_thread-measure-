#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <stdatomic.h>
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
    int tid;
    uint64_t start;
    uint64_t end;
    int W;
    shared_t *S;
    zoo_lock_t *lock;
} uncontended_arg_t;

typedef struct {
    int tid;
    shared_t *S;
    zoo_lock_t *lock;
    atomic_int *stop_flag;
    uint64_t acquisitions;
} fairness_arg_t;

static double now_sec(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void *uncontended_worker(void *arg) {
    uncontended_arg_t *ta = (uncontended_arg_t *)arg;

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

static void *fairness_worker(void *arg) {
    fairness_arg_t *fa = (fairness_arg_t *)arg;

    uint64_t local_count = 0;
    uint64_t idx = (uint64_t)fa->tid * 1000003ULL + 1ULL;

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    while (!atomic_load_explicit(
               fa->stop_flag, memory_order_relaxed)) {

        uint64_t h = private_work(idx++, 0);

        zoo_lock_acquire(fa->lock);
        shared_work(fa->S, h, NBUCKETS);
        zoo_lock_release(fa->lock);

        local_count++;
    }

    fa->acquisitions = local_count;

    pthread_barrier_wait(&barrier);

    return NULL;
}

volatile int dummy;  // to prevent compiler from optimizing away the work

// Pure serial reference function (no thread creation/joining inside)
static double run_serial_work(shared_t *S, uint64_t total_iters, int W) {
    double t0 = now_sec();
    for (uint64_t i = 0; i < total_iters; i++) {
        uint64_t h = private_work(i, W);
        dummy ^=h;
        shared_work(S, h, NBUCKETS);
    }
    double t1 = now_sec()- t0;
    return t1;
}

static void print_uncontended_result(const shared_t *S, uint64_t total_iters, double elapsed) {
    uint64_t expected_total    = total_iters;
    uint64_t expected_hist_sum = total_iters * (uint64_t)NBUCKETS;
    uint64_t actual_hist_sum   = 0;
    for (int b = 0; b < NBUCKETS; b++) {
        actual_hist_sum += S->hist[b];
    }

    printf("%.9f %llu %llu %llu %llu %llu\n",
           elapsed,
           (unsigned long long)expected_total,
           (unsigned long long)S->total,
           (unsigned long long)expected_hist_sum,
           (unsigned long long)actual_hist_sum,
           (unsigned long long)S->max_score);
}

static void print_fairness_result(const fairness_arg_t *args, int n_threads, double elapsed) {
    uint64_t total_acq = 0;
    uint64_t min_acq = UINT64_MAX;
    uint64_t max_acq = 0;
    for (int t = 0; t < n_threads; t++) {
        uint64_t x = args[t].acquisitions;
        total_acq += x;
        if (x < min_acq) min_acq = x;
        if (x > max_acq) max_acq = x;
    }
    if (min_acq == UINT64_MAX) min_acq = 0;

    printf("%.6f %llu %llu %llu ",
           elapsed,
           (unsigned long long)total_acq,
           (unsigned long long)min_acq,
           (unsigned long long)max_acq);
    for (int t = 0; t < n_threads; t++) {
        printf("%llu%s",
               (unsigned long long)args[t].acquisitions,
               (t + 1 < n_threads) ? "," : "\n");
    }
}

int main(int argc, char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <serial|uncontended|fairness> ...\n", argv[0]);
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
        //double elapsed = run_serial_work(&S, total_iters, W);
        double t0 = now_sec();
        for (uint64_t i = 0; i < total_iters; i++) {
            uint64_t h = private_work(i, W);
            shared_work(&S, h, NBUCKETS);
        }
        double elapsed = now_sec()- t0;
        printf("%.9f\n", elapsed);
        return 0;
    } else if (strcmp(argv[1], "uncontended") == 0) {
        if (argc < 5) {
            fprintf(stderr, "Usage: %s uncontended <LOCK_NAME> <TOTAL_ITERS> <W>\n", argv[0]);
            return 1;
        }
        lock_type_t lock_type;
        if (zoo_lock_parse(argv[2], &lock_type) != 0) {
            fprintf(stderr, "Error: Unknown lock '%s'\n", argv[2]);
            return 1;
        }
        uint64_t total_iters = strtoull(argv[3], NULL, 10);
        int W = atoi(argv[4]);
        zoo_lock_t lock;
        zoo_lock_init(&lock, lock_type);

        if (pthread_barrier_init(&barrier, NULL, 2) != 0) {
            fprintf(stderr, "Error: barrier initialization failed\n");
            exit(EXIT_FAILURE);
        }

        pthread_t th;
        uncontended_arg_t arg = {
            .tid = 0,
            .start = 0,
            .end = total_iters,
            .W = W,
            .S = &S,
            .lock = &lock
        };

        
        if (pthread_create(&th, NULL, uncontended_worker, &arg) != 0) {
            fprintf(stderr, "Error: pthread_create failed\n");
            zoo_lock_destroy(&lock);
            return 1;
        }

        pthread_barrier_wait(&barrier);

        double t0 = now_sec();

        pthread_barrier_wait(&barrier);
        pthread_barrier_wait(&barrier);

        double elapsed = now_sec() - t0;

        pthread_join(th, NULL);
        pthread_barrier_destroy(&barrier);

        zoo_lock_destroy(&lock);
        print_uncontended_result(&S, total_iters, elapsed);
        return 0;
    } else if (strcmp(argv[1], "fairness") == 0) {
        if (argc < 5) {
            fprintf(stderr, "Usage: %s fairness <LOCK_NAME> <N_THREADS> <DURATION_SEC>\n", argv[0]);
            return 1;
        }
        lock_type_t lock_type;
        if (zoo_lock_parse(argv[2], &lock_type) != 0) {
            fprintf(stderr, "Error: Unknown lock '%s'\n", argv[2]);
            return 1;
        }
        int n_threads = atoi(argv[3]);
        double duration_sec = atof(argv[4]);
        if (n_threads < 1 || duration_sec <= 0.0) {
            fprintf(stderr, "Error: invalid threads or duration\n");
            return 1;
        }

        zoo_lock_t lock;
        zoo_lock_init(&lock, lock_type);

        if (pthread_barrier_init(&barrier, NULL, n_threads + 1) != 0) {
            fprintf(stderr, "Error: barrier initialization failed\n");
            exit(EXIT_FAILURE);
        }

        atomic_int stop_flag;
        atomic_init(&stop_flag, 0);

        pthread_t *threads = malloc((size_t)n_threads * sizeof(pthread_t));
        fairness_arg_t *args = calloc((size_t)n_threads, sizeof(fairness_arg_t));
        if (!threads || !args) {
            fprintf(stderr, "Error: memory allocation failed\n");
            zoo_lock_destroy(&lock);
            free(threads);
            free(args);
            return 1;
        }

        for (int t = 0; t < n_threads; t++) {
            args[t].tid = t;
            args[t].S = &S;
            args[t].lock = &lock;
            args[t].stop_flag = &stop_flag;
            args[t].acquisitions = 0;
        }

        
        for (int t = 0; t < n_threads; t++) {
            if (pthread_create(&threads[t], NULL, fairness_worker, &args[t]) != 0) {
                fprintf(stderr, "Error: pthread_create failed\n");
                atomic_store_explicit(&stop_flag, 1, memory_order_release);
                for (int j = 0; j < t; j++) pthread_join(threads[j], NULL);
                zoo_lock_destroy(&lock);
                free(threads);
                free(args);
                exit(EXIT_FAILURE);
                return 1;
            }
        }

        struct timespec sleep_ts;
        time_t sec_part = (time_t)duration_sec;
        long nsec_part = (long)((duration_sec - (double)sec_part) * 1e9);
        if (nsec_part < 0) nsec_part = 0;
        if (nsec_part >= 1000000000L) nsec_part = 999999999L;
        sleep_ts.tv_sec = sec_part;
        sleep_ts.tv_nsec = nsec_part;

        // All workers are ready.
        pthread_barrier_wait(&barrier);

        // Start the fairness measurement.
        double t0 = now_sec();

        // Release all workers.
        pthread_barrier_wait(&barrier);

        nanosleep(&sleep_ts, NULL);

        atomic_store_explicit(&stop_flag, 1, memory_order_release);

        // Wait until every worker finishes.
        pthread_barrier_wait(&barrier);

        double elapsed = now_sec() - t0;

        for (int t = 0; t < n_threads; t++) {
            pthread_join(threads[t], NULL);
        }

        pthread_barrier_destroy(&barrier);

        zoo_lock_destroy(&lock);
        print_fairness_result(args, n_threads, elapsed);

        free(threads);
        free(args);
        return 0;
    } else {
        fprintf(stderr, "Error: unknown mode '%s'\n", argv[1]);
        return 1;
    }
}