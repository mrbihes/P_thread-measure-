# Predictions for the Five Lock Implementations

Before running the experiments, I made the following predictions about how the five locking mechanisms would behave as the number of threads (N) increases.

## 1. Predicted Speedup

- **TAS:** Since TAS is a simple lock implementation, I expect it to perform reasonably well at low thread counts because of its simplicity. However, as N increases, contention will become a problem, so its speedup should decrease compared with more advanced locks.

- **TTAS:** I expect TTAS to generally achieve better speedup than TAS because it checks the lock state before attempting to acquire it, reducing unnecessary atomic operations.

- **TTAS with Backoff:** I predict that TTAS with backoff will generally perform better than standard TTAS, especially under high contention, because backoff reduces repeated simultaneous attempts to acquire the lock.

- **Ticket Lock:** I expect the Ticket lock to benefit when there is more private work (larger W), because threads spend more time working outside the critical section. However, its performance may decrease at high thread counts because of contention and waiting.

- **pthread_mutex_t:** Since pthread_mutex_t is an operating-system-supported synchronization mechanism, I expect its performance to be relatively stable. I predict that it will perform similarly to TTAS with backoff.

## 2. Predicted Karp-Flatt Value

I expect the Karp-Flatt metric to follow approximately the opposite order of the speedup performance. Locks with better scalability should have lower effective serial fractions, while locks with more contention should have higher values.

My predicted order, from highest to lowest Karp-Flatt value, is:

**TAS > TTAS > TTAS with Backoff ≈ pthread_mutex_t ≈ Ticket Lock**

I also expect the Karp-Flatt value to increase as N increases because synchronization and contention overhead become more significant.

## 3. Predicted Fairness

I expect pthread_mutex_t and TTAS with backoff to provide the best fairness, followed by Ticket Lock, TTAS, and finally TAS.

My predicted order, from highest to lowest fairness, is:

**pthread_mutex_t ≈ TTAS with Backoff > Ticket Lock > TTAS > TAS**

The reason is that TAS and TTAS do not guarantee an acquisition order, so some threads may acquire the lock more frequently than others. Ticket Lock provides an ordered acquisition mechanism, while pthread_mutex_t and backoff are expected to distribute access more evenly.

These predictions are hypotheses made before collecting the experimental results. They will be compared with the actual measurements to identify where my expectations were correct and where the observed behavior was different.