/* rhci's memory limit in the mruby builds.
 *
 * Every allocation mruby makes goes through mrb_basic_alloc_func. The rhci
 * binary (mrbgems/rhci/tools/rhci/rhci.c) defines it as rhci_memory_alloc,
 * which keeps each block's size in a header in front of it, counts the
 * bytes mruby holds, and refuses a block that would take them past the
 * limit. mruby answers a refusal with a full collection and one retry, and
 * then raises its preallocated NoMemoryError, which allocates nothing;
 * Rhci::VM::Machine turns that into the "memory limit" error.
 *
 * mruby retries a refused block right after its full collection. If even
 * then the block would leave less than a tenth of the limit free, it is
 * refused again: otherwise a program whose live data has reached the
 * limit would crawl from one full collection to the next, each freeing
 * room for only a few more blocks (GHC's -M stops short of its limit for
 * the same reason).
 *
 * mruby skips that collection while its incremental collector is
 * sweeping, and would raise at once, though the sweep is about to free
 * garbage. During a sweep a block is therefore let through, within
 * RESERVE; the next refusal after the sweep gets its collection.
 *
 * After a refusal the Ruby side relaxes the limit by RESERVE, so unwinding
 * and reporting have room, and re-arms it before the next evaluation.
 *
 * Where mruby keeps its default allocator (the mruby test interpreter),
 * nothing is counted and the limit is inactive: Rhci::Memory.active? says
 * so. Blocks are never mixed: what mruby frees went through this function
 * (mruby's own malloc/free pairs, such as its mempool, stay plain).
 */
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

#include <mruby.h>
#include <mruby/class.h>
#include <mruby/gc.h>

/* A block's header: its size, padded to the strictest alignment of the
 * standard types (C99 has no max_align_t), so the block after it is
 * aligned as malloc's would be. */
typedef union {
  size_t size;
  long double ld;
  long long ll;
  double d;
  void *p;
} rhci_block;

#define RESERVE ((size_t)64 << 20)

static size_t used = 0;     /* bytes mruby holds */
static size_t limit = 0;    /* 0: no limit */
static int relaxed = 0;     /* the limit is raised by RESERVE */
static int active = 0;      /* this allocator is in use */
static mrb_state *state = NULL; /* the rhci binary's one interpreter */
static int refused = 0;     /* the last request was refused: the next is
                               mruby's retry after a full collection */

void *
rhci_memory_alloc(void *p, size_t size)
{
  rhci_block *b = p ? (rhci_block *)p - 1 : NULL;
  size_t old = b ? b->size : 0;
  active = 1;
  if (size == 0) {
    if (b) {
      used -= old;
      free(b);
    }
    return NULL;
  }
  int retry = refused;
  refused = 0;
  if (limit && size > old) {
    size_t cap = relaxed ? limit + RESERVE : limit;
    if (retry && !relaxed) cap -= limit / 10;
    size_t more = size - old;
    if (more > cap || used > cap - more) {
      int sweeping = state != NULL && state->gc.state == MRB_GC_STATE_SWEEP;
      size_t room = limit + RESERVE;
      if (!sweeping || more > room || used > room - more) {
        refused = 1;
        return NULL;
      }
    }
  }
  if (size > SIZE_MAX - sizeof(rhci_block)) return NULL;
  rhci_block *n = (rhci_block *)realloc(b, sizeof(rhci_block) + size);
  if (n == NULL) return NULL;
  used = used - old + size;
  n->size = size;
  return n + 1;
}

/* Rhci::Memory.limit = bytes (0 or nil: none) */
static mrb_value
memory_set_limit(mrb_state *mrb, mrb_value self)
{
  mrb_value v;
  mrb_get_args(mrb, "o", &v);
  limit = mrb_nil_p(v) ? 0 : (size_t)mrb_as_int(mrb, v);
  relaxed = 0;
  return v;
}

/* Rhci::Memory.used: the bytes mruby holds (counted only when active?). */
static mrb_value
memory_used(mrb_state *mrb, mrb_value self)
{
  return mrb_int_value(mrb, (mrb_int)used);
}

/* Rhci::Memory.active?: the counting allocator is in use. */
static mrb_value
memory_active(mrb_state *mrb, mrb_value self)
{
  return mrb_bool_value(active);
}

/* Rhci::Memory.relax / .rearm: lift the limit by RESERVE after a refusal,
 * and restore it. */
static mrb_value
memory_relax(mrb_state *mrb, mrb_value self)
{
  relaxed = 1;
  return mrb_nil_value();
}

static mrb_value
memory_rearm(mrb_state *mrb, mrb_value self)
{
  relaxed = 0;
  return mrb_nil_value();
}

/* Rhci::Memory.physical: the machine's RAM in bytes, or nil. */
static mrb_value
memory_physical(mrb_state *mrb, mrb_value self)
{
#if defined(_SC_PHYS_PAGES) && defined(_SC_PAGESIZE)
  long pages = sysconf(_SC_PHYS_PAGES);
  long page = sysconf(_SC_PAGESIZE);
  if (pages > 0 && page > 0) return mrb_int_value(mrb, (mrb_int)pages * (mrb_int)page);
#endif
  return mrb_nil_value();
}

void
rhci_memory_init(mrb_state *mrb)
{
  state = mrb;
  struct RClass *rhci = mrb_define_module(mrb, "Rhci");
  struct RClass *m = mrb_define_module_under(mrb, rhci, "Memory");
  mrb_define_class_method(mrb, m, "limit=", memory_set_limit, MRB_ARGS_REQ(1));
  mrb_define_class_method(mrb, m, "used", memory_used, MRB_ARGS_NONE());
  mrb_define_class_method(mrb, m, "active?", memory_active, MRB_ARGS_NONE());
  mrb_define_class_method(mrb, m, "relax", memory_relax, MRB_ARGS_NONE());
  mrb_define_class_method(mrb, m, "rearm", memory_rearm, MRB_ARGS_NONE());
  mrb_define_class_method(mrb, m, "physical", memory_physical, MRB_ARGS_NONE());
}
