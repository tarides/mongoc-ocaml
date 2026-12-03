/* The C side of the benchmark harness: the clock, the malloc counters of
   malloc_count.c, and the C baseline of each task, written call for call with
   the libbson and libmongoc functions the binding calls (see tasks_c.ml).

   Each task function runs one whole "do task" phase, so that the OCaml loop
   times C and OCaml alike. Inputs are copied into C memory during set-up and
   held in custom blocks (handles), released explicitly by the harness. */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <mongoc/mongoc.h>

#include <caml/alloc.h>
#include <caml/custom.h>
#include <caml/fail.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

/* Keeps the compiler from removing an allocation whose result is not read. */
#define ESCAPE(p) __asm__ volatile("" : : "r"(p) : "memory")

/* Clock: monotonic nanoseconds since bench_clock_init, as a double, exact for
   104 days. */

static struct timespec clock_base;

CAMLprim value bench_clock_init(value unit) {
  (void)unit;
  clock_gettime(CLOCK_MONOTONIC, &clock_base);
  return Val_unit;
}

CAMLprim double bench_now(value unit) {
  struct timespec ts;
  (void)unit;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)(ts.tv_sec - clock_base.tv_sec) * 1e9 +
         (double)(ts.tv_nsec - clock_base.tv_nsec);
}

CAMLprim value bench_now_byte(value unit) {
  return caml_copy_double(bench_now(unit));
}

/* malloc counters: found once, before any measurement, since dlsym may
   allocate. */

static const uint64_t *malloc_counters = NULL;

CAMLprim value bench_malloc_init(value unit) {
  (void)unit;
  malloc_counters = dlsym(RTLD_DEFAULT, "mongoc_bench_malloc_counters");
  return Val_bool(malloc_counters != NULL);
}

/* Writes the four counters of malloc_count.c (allocation calls, bytes
   requested, blocks freed, live bytes) into a float array of length 4,
   without allocating. Live bytes are signed. */
CAMLprim value bench_malloc_read(value counters) {
  int i;
  for (i = 0; i < 4; i++)
    Store_double_flat_field(
        counters, i,
        malloc_counters == NULL
            ? 0.
            : (double)(int64_t)__atomic_load_n(&malloc_counters[i],
                                               __ATOMIC_RELAXED));
  return Val_unit;
}

/* Handles: a C pointer and the function that releases it. */

typedef struct {
  void *p;
  void (*release)(void *);
} handle_t;

#define Handle_val(v) ((handle_t *)Data_custom_val(v))

static void handle_release(value v) {
  handle_t *h = Handle_val(v);
  if (h->p != NULL) {
    h->release(h->p);
    h->p = NULL;
  }
}

static struct custom_operations handle_ops = {
    "mongoc_bench.handle",       handle_release,
    custom_compare_default,      custom_hash_default,
    custom_serialize_default,    custom_deserialize_default,
    custom_compare_ext_default,  custom_fixed_length_default};

static value handle(void *p, void (*release)(void *)) {
  value v = caml_alloc_custom(&handle_ops, sizeof(handle_t), 0, 1);
  Handle_val(v)->p = p;
  Handle_val(v)->release = release;
  return v;
}

static void *get(value v) {
  void *p = Handle_val(v)->p;
  if (p == NULL)
    caml_failwith("bench: released handle");
  return p;
}

CAMLprim value bench_release(value v) {
  handle_release(v);
  return Val_unit;
}

static void fail(const char *what, const bson_error_t *error) {
  char message[sizeof error->message + 128];
  snprintf(message, sizeof message, "%s: %s", what, error->message);
  caml_failwith(message);
}

/* A NUL-terminated copy of an OCaml string. */

static void release_free(void *p) { free(p); }

CAMLprim value bench_cstr(value s) {
  size_t n = caml_string_length(s);
  char *c = malloc(n + 1);
  if (c == NULL)
    caml_raise_out_of_memory();
  memcpy(c, String_val(s), n + 1);
  return handle(c, release_free);
}

/* Documents. */

static void release_bson(void *p) { bson_destroy(p); }

static bson_t *parse(const char *json) {
  bson_error_t error;
  bson_t *b = bson_new_from_json((const uint8_t *)json, -1, &error);
  if (b == NULL)
    fail("bson_new_from_json", &error);
  return b;
}

CAMLprim value bench_doc_of_json(value json) {
  return handle(parse(String_val(json)), release_bson);
}

/* An array of [n] pointers to the same document, for insert_many. The array
   does not own the document. */
CAMLprim value bench_doc_array(value doc, value n) {
  bson_t *d = get(doc);
  long i, k = Long_val(n);
  const bson_t **a = malloc(k * sizeof *a);
  if (a == NULL)
    caml_raise_out_of_memory();
  for (i = 0; i < k; i++)
    a[i] = d;
  return handle(a, release_free);
}

/* BSON tasks. */

CAMLprim value bench_encode(value json, value n) {
  const char *s = get(json);
  long i, k = Long_val(n);
  for (i = 0; i < k; i++)
    bson_destroy(parse(s));
  return Val_unit;
}

static char *as_json(const bson_t *b, int canonical) {
  return canonical ? bson_as_canonical_extended_json(b, NULL)
                   : bson_as_relaxed_extended_json(b, NULL);
}

CAMLprim value bench_decode(value doc, value canonical, value n) {
  const bson_t *d = get(doc);
  int c = Bool_val(canonical);
  long i, k = Long_val(n);
  for (i = 0; i < k; i++) {
    char *s = as_json(d, c);
    if (s == NULL)
      caml_failwith("bson_as_*_extended_json returned NULL");
    bson_free(s);
  }
  return Val_unit;
}

/* The sanity check: as_X (new_from_json (as_X (new_from_json json))) equals
   as_X (new_from_json json). */
CAMLprim value bench_round_trip(value json, value canonical) {
  int c = Bool_val(canonical);
  bson_error_t error;
  bson_t *b1, *b2;
  char *j1, *j2;
  int equal;
  b1 = bson_new_from_json((const uint8_t *)String_val(json), -1, &error);
  if (b1 == NULL)
    return Val_false;
  j1 = as_json(b1, c);
  bson_destroy(b1);
  if (j1 == NULL)
    return Val_false;
  b2 = bson_new_from_json((const uint8_t *)j1, -1, &error);
  if (b2 == NULL) {
    bson_free(j1);
    return Val_false;
  }
  j2 = as_json(b2, c);
  bson_destroy(b2);
  equal = j2 != NULL && strcmp(j1, j2) == 0;
  bson_free(j1);
  bson_free(j2);
  return Val_bool(equal);
}

/* Micro-benchmark: the call overhead of a function that allocates nothing. */
CAMLprim value bench_get_major_version(value n) {
  long i, k = Long_val(n), sum = 0;
  for (i = 0; i < k; i++)
    sum += mongoc_get_major_version();
  return Val_long(sum);
}

/* Clients and collections. */

static void release_client(void *p) { mongoc_client_destroy(p); }
static void release_collection(void *p) { mongoc_collection_destroy(p); }

CAMLprim value bench_client(value uri) {
  bson_error_t error;
  mongoc_uri_t *u = mongoc_uri_new_with_error(String_val(uri), &error);
  mongoc_client_t *client;
  if (u == NULL)
    fail("mongoc_uri_new_with_error", &error);
  client = mongoc_client_new_from_uri_with_error(u, &error);
  mongoc_uri_destroy(u);
  if (client == NULL)
    fail("mongoc_client_new_from_uri_with_error", &error);
  return handle(client, release_client);
}

CAMLprim value bench_collection(value client, value db, value name) {
  return handle(mongoc_client_get_collection(get(client), String_val(db),
                                             String_val(name)),
                release_collection);
}

/* The harness's helper, run through a client of its own: drops and creates a
   collection with the create command, as the spec's insert tasks do before
   each iteration. Not timed. */
CAMLprim value bench_recreate(value client, value db, value name) {
  bson_error_t error;
  mongoc_database_t *d = mongoc_client_get_database(get(client), String_val(db));
  mongoc_collection_t *c = mongoc_database_get_collection(d, String_val(name));
  /* Dropping a collection that does not exist is not an error since MongoDB
     7.0; before, it fails with NamespaceNotFound (26). */
  if (!mongoc_collection_drop(c, &error) && error.code != 26) {
    mongoc_collection_destroy(c);
    mongoc_database_destroy(d);
    fail("mongoc_collection_drop", &error);
  }
  mongoc_collection_destroy(c);
  c = mongoc_database_create_collection(d, String_val(name), NULL, &error);
  mongoc_database_destroy(d);
  if (c == NULL)
    fail("mongoc_database_create_collection", &error);
  mongoc_collection_destroy(c);
  return Val_unit;
}

static int command(mongoc_client_t *client, const char *name, bson_t *reply) {
  bson_t cmd = BSON_INITIALIZER;
  bson_error_t error;
  int ok;
  BSON_APPEND_INT32(&cmd, name, 1);
  ok = mongoc_client_command_simple(client, "admin", &cmd, NULL, reply, &error);
  bson_destroy(&cmd);
  return ok;
}

static void append_string(bson_t *out, const char *key, const bson_t *reply,
                          const char *path) {
  bson_iter_t iter, found;
  if (bson_iter_init(&iter, reply) &&
      bson_iter_find_descendant(&iter, path, &found) &&
      BSON_ITER_HOLDS_UTF8(&found))
    BSON_APPEND_UTF8(out, key, bson_iter_utf8(&found, NULL));
  else
    BSON_APPEND_UTF8(out, key, "unknown");
}

static int has_field(const bson_t *reply, const char *key) {
  bson_iter_t iter;
  return bson_iter_init_find(&iter, reply, key);
}

/* The server's version, topology and storage engine, as relaxed extended
   JSON. */
CAMLprim value bench_server_info(value client) {
  CAMLparam1(client);
  CAMLlocal1(result);
  mongoc_client_t *c = get(client);
  bson_t out = BSON_INITIALIZER, reply;
  char *json;
  if (command(c, "buildInfo", &reply))
    append_string(&out, "version", &reply, "version");
  else
    BSON_APPEND_UTF8(&out, "version", "unknown");
  bson_destroy(&reply);
  if (command(c, "hello", &reply)) {
    bson_iter_t iter;
    const char *topology = "standalone";
    if (has_field(&reply, "setName"))
      topology = "replica set";
    else if (bson_iter_init_find(&iter, &reply, "msg") &&
             BSON_ITER_HOLDS_UTF8(&iter) &&
             strcmp(bson_iter_utf8(&iter, NULL), "isdbgrid") == 0)
      topology = "sharded";
    BSON_APPEND_UTF8(&out, "topology", topology);
  } else
    BSON_APPEND_UTF8(&out, "topology", "unknown");
  bson_destroy(&reply);
  if (command(c, "serverStatus", &reply))
    append_string(&out, "storage_engine", &reply, "storageEngine.name");
  else
    BSON_APPEND_UTF8(&out, "storage_engine", "unknown");
  bson_destroy(&reply);
  json = bson_as_relaxed_extended_json(&out, NULL);
  bson_destroy(&out);
  result = caml_copy_string(json);
  bson_free(json);
  CAMLreturn(result);
}

/* The MONGOC_ENABLE_* build options of the libmongoc headers, as lines
   "NAME=VALUE". */
CAMLprim value bench_build_options(value unit) {
  char buffer[2048];
  size_t n = 0;
  (void)unit;
  buffer[0] = '\0';
#define OPTION(name, v)                                                        \
  n += snprintf(buffer + n, sizeof buffer - n, "%s=%d\n", name, v)
#ifdef MONGOC_ENABLE_SSL
  OPTION("MONGOC_ENABLE_SSL", MONGOC_ENABLE_SSL);
#endif
#ifdef MONGOC_ENABLE_SSL_OPENSSL
  OPTION("MONGOC_ENABLE_SSL_OPENSSL", MONGOC_ENABLE_SSL_OPENSSL);
#endif
#ifdef MONGOC_ENABLE_SSL_SECURE_TRANSPORT
  OPTION("MONGOC_ENABLE_SSL_SECURE_TRANSPORT",
         MONGOC_ENABLE_SSL_SECURE_TRANSPORT);
#endif
#ifdef MONGOC_ENABLE_SSL_SECURE_CHANNEL
  OPTION("MONGOC_ENABLE_SSL_SECURE_CHANNEL", MONGOC_ENABLE_SSL_SECURE_CHANNEL);
#endif
#ifdef MONGOC_ENABLE_CRYPTO
  OPTION("MONGOC_ENABLE_CRYPTO", MONGOC_ENABLE_CRYPTO);
#endif
#ifdef MONGOC_ENABLE_CRYPTO_LIBCRYPTO
  OPTION("MONGOC_ENABLE_CRYPTO_LIBCRYPTO", MONGOC_ENABLE_CRYPTO_LIBCRYPTO);
#endif
#ifdef MONGOC_ENABLE_CRYPTO_COMMON_CRYPTO
  OPTION("MONGOC_ENABLE_CRYPTO_COMMON_CRYPTO",
         MONGOC_ENABLE_CRYPTO_COMMON_CRYPTO);
#endif
#ifdef MONGOC_ENABLE_CRYPTO_CNG
  OPTION("MONGOC_ENABLE_CRYPTO_CNG", MONGOC_ENABLE_CRYPTO_CNG);
#endif
#ifdef MONGOC_ENABLE_CRYPTO_SYSTEM_PROFILE
  OPTION("MONGOC_ENABLE_CRYPTO_SYSTEM_PROFILE",
         MONGOC_ENABLE_CRYPTO_SYSTEM_PROFILE);
#endif
#ifdef MONGOC_ENABLE_SASL
  OPTION("MONGOC_ENABLE_SASL", MONGOC_ENABLE_SASL);
#endif
#ifdef MONGOC_ENABLE_SASL_CYRUS
  OPTION("MONGOC_ENABLE_SASL_CYRUS", MONGOC_ENABLE_SASL_CYRUS);
#endif
#ifdef MONGOC_ENABLE_SASL_SSPI
  OPTION("MONGOC_ENABLE_SASL_SSPI", MONGOC_ENABLE_SASL_SSPI);
#endif
#ifdef MONGOC_ENABLE_SRV
  OPTION("MONGOC_ENABLE_SRV", MONGOC_ENABLE_SRV);
#endif
#ifdef MONGOC_ENABLE_COMPRESSION
  OPTION("MONGOC_ENABLE_COMPRESSION", MONGOC_ENABLE_COMPRESSION);
#endif
#ifdef MONGOC_ENABLE_COMPRESSION_SNAPPY
  OPTION("MONGOC_ENABLE_COMPRESSION_SNAPPY", MONGOC_ENABLE_COMPRESSION_SNAPPY);
#endif
#ifdef MONGOC_ENABLE_COMPRESSION_ZLIB
  OPTION("MONGOC_ENABLE_COMPRESSION_ZLIB", MONGOC_ENABLE_COMPRESSION_ZLIB);
#endif
#ifdef MONGOC_ENABLE_COMPRESSION_ZSTD
  OPTION("MONGOC_ENABLE_COMPRESSION_ZSTD", MONGOC_ENABLE_COMPRESSION_ZSTD);
#endif
#ifdef MONGOC_ENABLE_SHM_COUNTERS
  OPTION("MONGOC_ENABLE_SHM_COUNTERS", MONGOC_ENABLE_SHM_COUNTERS);
#endif
#ifdef MONGOC_ENABLE_RDTSCP
  OPTION("MONGOC_ENABLE_RDTSCP", MONGOC_ENABLE_RDTSCP);
#endif
#ifdef MONGOC_ENABLE_CLIENT_SIDE_ENCRYPTION
  OPTION("MONGOC_ENABLE_CLIENT_SIDE_ENCRYPTION",
         MONGOC_ENABLE_CLIENT_SIDE_ENCRYPTION);
#endif
#ifdef MONGOC_ENABLE_MONGODB_AWS_AUTH
  OPTION("MONGOC_ENABLE_MONGODB_AWS_AUTH", MONGOC_ENABLE_MONGODB_AWS_AUTH);
#endif
#undef OPTION
  return caml_copy_string(buffer);
}

/* Server tasks. */

static long find_one(mongoc_collection_t *coll, const bson_t *opts, long n) {
  long i, found = 0;
  char json[64];
  bson_error_t error;
  for (i = 1; i <= n; i++) {
    const bson_t *doc;
    bson_t *filter;
    mongoc_cursor_t *cursor;
    snprintf(json, sizeof json, "{\"_id\": %ld}", i);
    filter = parse(json);
    cursor = mongoc_collection_find_with_opts(coll, filter, opts, NULL);
    if (mongoc_cursor_next(cursor, &doc))
      found++;
    else if (mongoc_cursor_error(cursor, &error)) {
      mongoc_cursor_destroy(cursor);
      bson_destroy(filter);
      fail("mongoc_cursor_next", &error);
    }
    mongoc_cursor_destroy(cursor);
    bson_destroy(filter);
  }
  return found;
}

CAMLprim value bench_find_one(value coll, value opts, value n) {
  return Val_long(find_one(get(coll), get(opts), Long_val(n)));
}

/* find_one, with a collection handle made and destroyed for each operation. */
CAMLprim value bench_find_one_handle_per_op(value client, value db, value name,
                                            value opts, value n) {
  mongoc_client_t *c = get(client);
  const bson_t *o = get(opts);
  long i, k = Long_val(n), found = 0;
  char json[64];
  bson_error_t error;
  for (i = 1; i <= k; i++) {
    const bson_t *doc;
    bson_t *filter;
    mongoc_cursor_t *cursor;
    mongoc_collection_t *coll =
        mongoc_client_get_collection(c, String_val(db), String_val(name));
    snprintf(json, sizeof json, "{\"_id\": %ld}", i);
    filter = parse(json);
    cursor = mongoc_collection_find_with_opts(coll, filter, o, NULL);
    if (mongoc_cursor_next(cursor, &doc))
      found++;
    else if (mongoc_cursor_error(cursor, &error)) {
      mongoc_cursor_destroy(cursor);
      bson_destroy(filter);
      mongoc_collection_destroy(coll);
      fail("mongoc_cursor_next", &error);
    }
    mongoc_cursor_destroy(cursor);
    bson_destroy(filter);
    mongoc_collection_destroy(coll);
  }
  return Val_long(found);
}

/* Drains a cursor over the whole collection. Variant 0 reads each document
   where the cursor holds it (borrow), 1 copies it with bson_copy and destroys
   the copy, 2 copies its bytes with malloc and memcpy and frees them. */
CAMLprim value bench_find_many(value coll, value filter, value variant) {
  const bson_t *doc;
  bson_error_t error;
  long count = 0;
  int v = Int_val(variant);
  mongoc_cursor_t *cursor =
      mongoc_collection_find_with_opts(get(coll), get(filter), NULL, NULL);
  while (mongoc_cursor_next(cursor, &doc)) {
    if (v == 1) {
      bson_t *copy = bson_copy(doc);
      bson_destroy(copy);
    } else if (v == 2) {
      uint8_t *bytes = malloc(doc->len);
      if (bytes == NULL)
        abort();
      memcpy(bytes, bson_get_data(doc), doc->len);
      ESCAPE(bytes);
      free(bytes);
    }
    count++;
  }
  if (mongoc_cursor_error(cursor, &error)) {
    mongoc_cursor_destroy(cursor);
    fail("mongoc_cursor_next", &error);
  }
  mongoc_cursor_destroy(cursor);
  return Val_long(count);
}

CAMLprim value bench_insert_one(value coll, value doc, value opts, value n) {
  mongoc_collection_t *c = get(coll);
  const bson_t *d = get(doc), *o = get(opts);
  long i, k = Long_val(n);
  bson_error_t error;
  for (i = 0; i < k; i++) {
    bson_t reply;
    if (!mongoc_collection_insert_one(c, d, o, &reply, &error)) {
      bson_destroy(&reply);
      fail("mongoc_collection_insert_one", &error);
    }
    bson_destroy(&reply);
  }
  return Val_unit;
}

static void insert_many(mongoc_collection_t *coll, const bson_t **docs,
                        size_t n, const bson_t *opts) {
  bson_t reply;
  bson_error_t error;
  if (!mongoc_collection_insert_many(coll, docs, n, opts, &reply, &error)) {
    bson_destroy(&reply);
    fail("mongoc_collection_insert_many", &error);
  }
  bson_destroy(&reply);
}

CAMLprim value bench_insert_many(value coll, value docs, value n, value opts) {
  insert_many(get(coll), get(docs), Long_val(n), get(opts));
  return Val_unit;
}

static FILE *open_file(const char *dir, long i, const char *mode) {
  char path[4096];
  FILE *f;
  snprintf(path, sizeof path, "%s/ldjson%03ld.txt", dir, i);
  f = fopen(path, mode);
  if (f == NULL)
    caml_failwith("bench: cannot open an LDJSON file");
  return f;
}

/* Reads each file, parses each line, inserts the file's documents with one
   unordered insert_many, and returns the number of documents. */
CAMLprim value bench_ldjson_import(value coll, value dir, value files,
                                   value opts) {
  mongoc_collection_t *c = get(coll);
  const bson_t *o = get(opts);
  long f, total = 0;
  for (f = 0; f < Long_val(files); f++) {
    FILE *in = open_file(String_val(dir), f, "rb");
    char *line = NULL;
    size_t cap = 0, n = 0, size = 1024, i;
    ssize_t length;
    bson_t **docs = malloc(size * sizeof *docs);
    if (docs == NULL)
      abort();
    while ((length = getline(&line, &cap, in)) > 0) {
      if (line[length - 1] == '\n')
        line[length - 1] = '\0';
      if (n == size) {
        size *= 2;
        docs = realloc(docs, size * sizeof *docs);
        if (docs == NULL)
          abort();
      }
      docs[n++] = parse(line);
    }
    free(line);
    fclose(in);
    insert_many(c, (const bson_t **)docs, n, o);
    for (i = 0; i < n; i++)
      bson_destroy(docs[i]);
    free(docs);
    total += n;
  }
  return Val_long(total);
}

/* Writes the documents of the collection as relaxed extended JSON, [lines]
   per file, and returns the number of lines written. */
CAMLprim value bench_ldjson_export(value coll, value filter, value dir,
                                   value files, value lines) {
  const bson_t *doc;
  bson_error_t error;
  long f, l, written = 0;
  mongoc_cursor_t *cursor =
      mongoc_collection_find_with_opts(get(coll), get(filter), NULL, NULL);
  for (f = 0; f < Long_val(files); f++) {
    FILE *out = open_file(String_val(dir), f, "wb");
    setvbuf(out, NULL, _IOFBF, 65536);
    for (l = 0; l < Long_val(lines) && mongoc_cursor_next(cursor, &doc); l++) {
      char *s = bson_as_relaxed_extended_json(doc, NULL);
      fputs(s, out);
      fputc('\n', out);
      bson_free(s);
      written++;
    }
    if (fclose(out) != 0)
      caml_failwith("bench: cannot write an LDJSON file");
  }
  if (mongoc_cursor_error(cursor, &error)) {
    mongoc_cursor_destroy(cursor);
    fail("mongoc_cursor_next", &error);
  }
  mongoc_cursor_destroy(cursor);
  return Val_long(written);
}
