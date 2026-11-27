#define _POSIX_C_SOURCE 200809L

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <stdatomic.h>
#include <string.h>
#include <time.h>
#include <sched.h>
#include <pthread.h>
#include "locks.h"
static pthread_barrier_t barrier;

typedef struct {
    int tid;
    int cpu_id;
    zoo_lock_t *lock;
    volatile uint64_t *shared_val;
    atomic_int *stop_flag;
    uint64_t acquisitions;
} handoff_arg_t;

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
}

static int pin_to_cpu(int cpu_id) {
    if (cpu_id < 0) return 0;
    cpu_set_t cpuset;
    CPU_ZERO(&cpuset);
    CPU_SET(cpu_id, &cpuset);
    return pthread_setaffinity_np(pthread_self(), sizeof(cpu_set_t), &cpuset);
}

static void *handoff_worker(void *arg) {
    handoff_arg_t *ha = (handoff_arg_t *)arg;

    if (pin_to_cpu(ha->cpu_id) != 0) {
        fprintf(stderr,
                "Warning: failed to pin thread %d to CPU %d\n",
                ha->tid, ha->cpu_id);
    }

    uint64_t count = 0;

    pthread_barrier_wait(&barrier);
    pthread_barrier_wait(&barrier);

    while (!atomic_load_explicit(
               ha->stop_flag, memory_order_relaxed)) {

        zoo_lock_acquire(ha->lock);
        (*ha->shared_val)++;
        zoo_lock_release(ha->lock);

        count++;
    }

    ha->acquisitions = count;

    pthread_barrier_wait(&barrier);

    return NULL;
}

int main(int argc, char *argv[]) {
    if (argc < 5) {
        fprintf(stderr, "Usage: %s <LOCK_NAME> <DURATION_SEC> <CPU_T0> <CPU_T1>\n", argv[0]);
        fprintf(stderr, "  Pass negative CPU ID (e.g. -1 -1) for unpinned execution.\n");
        return 1;
    }

    lock_type_t lock_type;
    if (zoo_lock_parse(argv[1], &lock_type) != 0) {
        fprintf(stderr, "Error: Unknown lock '%s'\n", argv[1]);
        return 1;
    }

    double duration_sec = atof(argv[2]);
    int cpu0 = atoi(argv[3]);
    int cpu1 = atoi(argv[4]);
    if (duration_sec <= 0.0) {
        fprintf(stderr, "Error: DURATION_SEC must be positive\n");
        return 1;
    }

    zoo_lock_t lock;
    zoo_lock_init(&lock, lock_type);

    volatile uint64_t shared_val = 0;
    atomic_int stop_flag;
    atomic_init(&stop_flag, 0);

    pthread_t th[2];
    handoff_arg_t args[2] = {
        { .tid = 0, .cpu_id = cpu0, .lock = &lock, .shared_val = &shared_val, .stop_flag = &stop_flag, .acquisitions = 0 },
        { .tid = 1, .cpu_id = cpu1, .lock = &lock, .shared_val = &shared_val, .stop_flag = &stop_flag, .acquisitions = 0 }
    };

    if (pthread_barrier_init(&barrier, NULL, 3) != 0) {
        fprintf(stderr, "Error: barrier initialization failed\n");
        exit(EXIT_FAILURE);
    }    
    
    for (int t = 0; t < 2; t++) {
        if (pthread_create(&th[t], NULL, handoff_worker, &args[t]) != 0) {
            fprintf(stderr, "Error: pthread_create failed\n");
            atomic_store_explicit(&stop_flag, 1, memory_order_release);
            for (int j = 0; j < t; j++) pthread_join(th[j], NULL);
            zoo_lock_destroy(&lock);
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

    pthread_barrier_wait(&barrier);

    uint64_t t0 = now_ns();

    pthread_barrier_wait(&barrier);

    nanosleep(&sleep_ts, NULL);

    atomic_store_explicit(&stop_flag, 1, memory_order_release);

    pthread_barrier_wait(&barrier);

    uint64_t elapsed_ns = now_ns() - t0;

    for (int t = 0; t < 2; t++) {
        pthread_join(th[t], NULL);
    }

    pthread_barrier_destroy(&barrier);

    zoo_lock_destroy(&lock);

    uint64_t total_acq = args[0].acquisitions + args[1].acquisitions;
    double ns_per_handoff = (total_acq > 0) ? ((double)elapsed_ns / (double)total_acq) : 0.0;

    printf("%llu %llu %.4f %llu %llu\n",
           (unsigned long long)elapsed_ns,
           (unsigned long long)total_acq,
           ns_per_handoff,
           (unsigned long long)args[0].acquisitions,
           (unsigned long long)args[1].acquisitions);
    return 0;
}