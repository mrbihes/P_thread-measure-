#ifndef LOCKS_H
#define LOCKS_H

#include <stdatomic.h>
#include <pthread.h>

//======================= Step 27: CPU Spin Hint ==========================//
#if defined(USE_PAUSE) && (defined(__x86_64__) || defined(__i386__))
#include <immintrin.h>
#define SPIN_HINT() _mm_pause()
#else
#define SPIN_HINT() ((void)0)
#endif
//=========================================================================//

typedef enum {
    LOCK_TAS = 0,
    LOCK_TTAS,
    LOCK_TTAS_BACKOFF,
    LOCK_TICKET,
    LOCK_MUTEX,
    LOCK_COUNT
} lock_type_t;

// 1. TAS (Test-And-Set) using atomic_flag
typedef struct {
    atomic_flag flag;
} tas_lock_t;

// 2. TTAS (Test-Test-And-Set) using atomic_int (0 = free, 1 = taken)
typedef struct {
    atomic_int state;
} ttas_lock_t;

// 3. TTAS with exponential backoff (16 -> 1024 spins)
typedef struct {
    atomic_int state;
} ttas_backoff_lock_t;

// 4. Ticket lock (next_ticket, now_serving)
typedef struct {
    atomic_uint next_ticket;
    atomic_uint now_serving;
} ticket_lock_t;

// 5. Unified lock wrapper (includes pthread_mutex_t reference)
typedef struct {
    lock_type_t type;
    union {
        tas_lock_t          tas;
        ttas_lock_t         ttas;
        ttas_backoff_lock_t ttas_backoff;
        ticket_lock_t       ticket;
        pthread_mutex_t     mutex;
    } impl;
} zoo_lock_t;

const char *zoo_lock_name(lock_type_t type);
int  zoo_lock_parse(const char *name, lock_type_t *out_type);
void zoo_lock_init(zoo_lock_t *lock, lock_type_t type);
void zoo_lock_acquire(zoo_lock_t *lock);
void zoo_lock_release(zoo_lock_t *lock);
void zoo_lock_destroy(zoo_lock_t *lock);

#endif // LOCKS_H