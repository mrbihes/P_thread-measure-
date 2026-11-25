#include "locks.h"
#include <string.h>

#define BACKOFF_MIN 16
#define BACKOFF_MAX 1024

const char *zoo_lock_name(lock_type_t type) {
    switch (type) {
        case LOCK_TAS:          return "TAS";
        case LOCK_TTAS:         return "TTAS";
        case LOCK_TTAS_BACKOFF: return "TTAS_BACKOFF";
        case LOCK_TICKET:       return "TICKET";
        case LOCK_MUTEX:        return "MUTEX";
        default:                return "UNKNOWN";
    }
}

int zoo_lock_parse(const char *name, lock_type_t *out_type) {
    if (!name || !out_type) return -1;
    if (strcmp(name, "TAS") == 0)          { *out_type = LOCK_TAS;          return 0; }
    if (strcmp(name, "TTAS") == 0)         { *out_type = LOCK_TTAS;         return 0; }
    if (strcmp(name, "TTAS_BACKOFF") == 0) { *out_type = LOCK_TTAS_BACKOFF; return 0; }
    if (strcmp(name, "TICKET") == 0)       { *out_type = LOCK_TICKET;       return 0; }
    if (strcmp(name, "MUTEX") == 0)        { *out_type = LOCK_MUTEX;        return 0; }
    return -1;
}

void zoo_lock_init(zoo_lock_t *lock, lock_type_t type) {
    lock->type = type;
    switch (type) {
        case LOCK_TAS:
            atomic_flag_clear_explicit(&lock->impl.tas.flag, memory_order_relaxed);
            break;
        case LOCK_TTAS:
            atomic_init(&lock->impl.ttas.state, 0);
            break;
        case LOCK_TTAS_BACKOFF:
            atomic_init(&lock->impl.ttas_backoff.state, 0);
            break;
        case LOCK_TICKET:
            atomic_init(&lock->impl.ticket.next_ticket, 0U);
            atomic_init(&lock->impl.ticket.now_serving, 0U);
            break;
        case LOCK_MUTEX:
            pthread_mutex_init(&lock->impl.mutex, NULL);
            break;
        default:
            break;
    }
}

void zoo_lock_acquire(zoo_lock_t *lock) {
    switch (lock->type) {
        case LOCK_TAS: {
            while (atomic_flag_test_and_set_explicit(&lock->impl.tas.flag,
                                                     memory_order_acquire)) {
                SPIN_HINT();
            }
            break;
        }
        case LOCK_TTAS: {
            for (;;) {
                while (atomic_load_explicit(&lock->impl.ttas.state,
                                            memory_order_relaxed) != 0) {
                    SPIN_HINT();
                }
                if (atomic_exchange_explicit(&lock->impl.ttas.state, 1,
                                             memory_order_acquire) == 0) {
                    break;
                }
                SPIN_HINT();
            }
            break;
        }
        case LOCK_TTAS_BACKOFF: {
            int delay = BACKOFF_MIN;
            for (;;) {
                while (atomic_load_explicit(&lock->impl.ttas_backoff.state,
                                            memory_order_relaxed) != 0) {
                    SPIN_HINT();
                }
                if (atomic_exchange_explicit(&lock->impl.ttas_backoff.state, 1,
                                             memory_order_acquire) == 0) {
                    break;
                }
                for (int s = 0; s < delay; s++) {
                    SPIN_HINT();
                }
                if (delay < BACKOFF_MAX) {
                    delay *= 2;
                    if (delay > BACKOFF_MAX) delay = BACKOFF_MAX;
                }
            }
            break;
        }
        case LOCK_TICKET: {
            unsigned int my_ticket = atomic_fetch_add_explicit(
                &lock->impl.ticket.next_ticket, 1U, memory_order_relaxed);
            while (atomic_load_explicit(&lock->impl.ticket.now_serving,
                                        memory_order_acquire) != my_ticket) {
                SPIN_HINT();
            }
            break;
        }
        case LOCK_MUTEX: {
            pthread_mutex_lock(&lock->impl.mutex);
            break;
        }
        default:
            break;
    }
}

void zoo_lock_release(zoo_lock_t *lock) {
    switch (lock->type) {
        case LOCK_TAS:
            atomic_flag_clear_explicit(&lock->impl.tas.flag, memory_order_release);
            break;
        case LOCK_TTAS:
            atomic_store_explicit(&lock->impl.ttas.state, 0, memory_order_release);
            break;
        case LOCK_TTAS_BACKOFF:
            atomic_store_explicit(&lock->impl.ttas_backoff.state, 0, memory_order_release);
            break;
        case LOCK_TICKET: {
            unsigned int cur = atomic_load_explicit(&lock->impl.ticket.now_serving,
                                                    memory_order_relaxed);
            atomic_store_explicit(&lock->impl.ticket.now_serving, cur + 1U,
                                  memory_order_release);
            break;
        }
        case LOCK_MUTEX:
            pthread_mutex_unlock(&lock->impl.mutex);
            break;
        default:
            break;
    }
}

void zoo_lock_destroy(zoo_lock_t *lock) {
    if (lock->type == LOCK_MUTEX) {
        pthread_mutex_destroy(&lock->impl.mutex);
    }
}