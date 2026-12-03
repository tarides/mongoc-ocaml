/* A malloc-counting shim for glibc, loaded with LD_PRELOAD by the --alloc pass
   of bench.exe. Every allocation function forwards to glibc's own
   implementation (the __libc_* symbols) and counts:

   - [0] allocation calls: malloc, calloc, realloc, reallocarray,
     posix_memalign, aligned_alloc, memalign, valloc and pvalloc;
   - [1] the bytes those calls request;
   - [2] blocks freed: free with a non-NULL pointer, and realloc to size 0;
   - [3] the live bytes, by malloc_usable_size: added on allocation, subtracted
     on free and by realloc for the old block, so that a leak shows as a
     positive difference (unsigned arithmetic: read it as signed).

   bench.exe finds the counters with dlsym(RTLD_DEFAULT, ...) and reads them
   before and after each timed phase. The counters are atomic, so libmongoc's
   background threads do not corrupt them, but their allocations are counted
   too. Linux and glibc only. */

#define _GNU_SOURCE
#include <errno.h>
#include <malloc.h>
#include <stddef.h>
#include <stdint.h>

extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
extern void __libc_free(void *);
extern void *__libc_memalign(size_t, size_t);
extern void *__libc_valloc(size_t);
extern void *__libc_pvalloc(size_t);

uint64_t mongoc_bench_malloc_counters[4];

static inline void add(int i, uint64_t n) {
  __atomic_fetch_add(&mongoc_bench_malloc_counters[i], n, __ATOMIC_RELAXED);
}

static inline void *count(size_t bytes, void *p) {
  add(0, 1);
  add(1, bytes);
  if (p != NULL)
    add(3, malloc_usable_size(p));
  return p;
}

static inline void release(void *p) {
  if (p != NULL)
    add(3, -(uint64_t)malloc_usable_size(p));
}

void *malloc(size_t size) { return count(size, __libc_malloc(size)); }

void *calloc(size_t n, size_t size) {
  size_t bytes;
  if (__builtin_mul_overflow(n, size, &bytes))
    bytes = SIZE_MAX;
  return count(bytes, __libc_calloc(n, size));
}

/* realloc(p, 0) frees p and returns NULL. On failure, p is left as it was. */
void *realloc(void *p, size_t size) {
  size_t old = p == NULL ? 0 : malloc_usable_size(p);
  void *q = __libc_realloc(p, size);
  if (q != NULL || size == 0)
    add(3, -(uint64_t)old);
  if (size == 0 && p != NULL)
    add(2, 1);
  return count(size, q);
}

void *reallocarray(void *p, size_t n, size_t size) {
  size_t bytes;
  if (__builtin_mul_overflow(n, size, &bytes)) {
    errno = ENOMEM;
    return NULL;
  }
  return realloc(p, bytes);
}

void free(void *p) {
  if (p != NULL)
    add(2, 1);
  release(p);
  __libc_free(p);
}

void *memalign(size_t alignment, size_t size) {
  return count(size, __libc_memalign(alignment, size));
}

void *aligned_alloc(size_t alignment, size_t size) {
  return count(size, __libc_memalign(alignment, size));
}

int posix_memalign(void **result, size_t alignment, size_t size) {
  void *p;
  if (alignment == 0 || alignment % sizeof(void *) != 0 ||
      (alignment & (alignment - 1)) != 0)
    return EINVAL;
  p = count(size, __libc_memalign(alignment, size));
  if (p == NULL)
    return ENOMEM;
  *result = p;
  return 0;
}

void *valloc(size_t size) { return count(size, __libc_valloc(size)); }
void *pvalloc(size_t size) { return count(size, __libc_pvalloc(size)); }
