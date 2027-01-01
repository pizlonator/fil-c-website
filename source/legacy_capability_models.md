# Fil-C's Legacy Capability Models

Fil-C is now on its *fourth* capability model, called [InvisiCaps](invisicaps.html). The last three
capability models were quite innovative, but did not meet Fil-C's goals of fanatical compatibility.
They also performed worse than InvisiCaps.

This document describes how those abandoned capability models worked. This ought to be a fun read for
anyone who is interested in understanding the whole space of capability models for making C/C++ memory
safe. It also helps to underscore the fact that *there are likely countless ways to make C memory
safe* that have yet to be discovered!

Fil-C's first capability model was **PLUT** (Pointer * Lower * Upper * Type). PLUTs were replaced
with **SideCaps** (Sidecar plus Capability) because PLUTs were not safe under races. SideCaps were
then replaced by **MonoCaps** (Monotonic Capabilities) because SideCaps were *way* too slow and
required knowing the type at allocation time. Finally, MonoCaps were replaced with **InvisiCaps**
because MonoCaps could not handle pointer-integer unions that morphed between pointers and integers.
Each of these capability models came with other constraints (PLUTs and SideCaps used isoheaps while
MonoCaps and InvisiCaps used GC; PLUTs and SideCaps supported subobject capabilities while MonoCaps
and InvisiCaps dropped that feature). Each of these capability transitions also resulted in a
speed-up, except the PLUT-to-SideCap transition, which was an enormous regression.

After reviewing all of these capability models, this document concludes with some thoughts about
what alternative capability models might be possible.

<a name="plut"></a>
## PLUT

I first started working on Fil-C in November 2023 as an experiment to see if I could surgically add
memory safety to clang by leveraging the fact that [the LLVM IR that clang generates is remarkably
well-behaved with respect to pointers](compiler.html#clangcodegen). So, my initial implementation was
incredibly simple:

- I injected the transformation - then called "Deluge" (an inside joke that some folks will get if
  they've been around secure ROMs and boot loaders) - right at the beginning of clang's LLVM pipeline,
  so that it would see pointers exactly as clang generated them.
- I leveraged [libpas](https://docs.webkit.org/Deep%20Dive/Libpas/Libpas.html) isoheaps for protection
  against use-after-free. There was no garbage collection. Isoheaps achieve UAF protection by ensuring
  that if memory gets reused after being freed, it'll have the same type (and, except in rare cases,
  exactly the same bounds) as the object that was freed. Hence, use-after-free does not lead to
  pointer-integer type confusion, making it uninteresting for someone trying to build a
  memory-unsafety exploit.
- I did not have support for threading, shared memory, signal handling, or anything fancy.

The capability model was as simple as it could possibly be. Pointers became 256-bit and carried four
components:

- The pointer itself.
- The lower bound.
- The upper bound.
- The type.

The type was an object that could be pointed at from userland (using `ztype*`). In the simplest form,
this object described a pattern of pointer fields. For example, you could have a 64-byte type that
indicated that the first 32 bytes were primitive values and the second 32 bytes were pointers. This
could be used as the type field of any pointer that pointed at memory that was a multiple of 64 bytes
in size. If the pointer's size (i.e. difference between upper and lower) was 64 bytes, then this
simply means that the first 32 bytes after the lower bound was primitive, and then the next 32 bytes
are a pointer. But say that the pointer's size was bigger - like maybe 256 bytes. In that case, the
fact that it had this 64 byte type means that the pointer points at a repeating pattern of 32
primitive bytes followed by 32 pointer bytes.

Types could also represent flexible arrays - to match this C idiom:

    struct flex {
        int length;
        double whatever;
        void* array[1];
    };

Where we would allocate `struct flex` using:

    struct flex* f = malloc(offsetof(struct flex, array) + sizeof(void*) * length);
    f->length = length;

This would be represented using a type object that has two types inside it:

- The type of the base (i.e. the `int` and the `double`, plus whatever padding is needed).
- The type of the trailing array member (in this case, `void*`).

If a pointer's type was a flex type, then we could deduce the flexible array's length by subtracting
the base type's size from the pointer's size, and then dividing that by the trailing array member's
size.

PLUTs provide memory safety assuming that any location in memory that ever contained a PLUT will
forever contain a PLUT. Ditto for primitive data. Hence why PLUTs were paired with isoheaps. Isoheaps
were strictly chosen based on allocation type, and Fil-C in this early Deluge version required calls
to `malloc` to be replaced with calls to a new `zalloc` API that took a type as an argument. (More
precisely: `malloc` would allocate primitive data, so the type was the primitive type, and attempts to
store pointers to such memory would always trap.) Every memory access not only checked bounds, but
also checked if the type of the access (either primitive or pointer) matched the type of that word in
memory, as determined by the pointer's type, and the pointer's "offset" within that type.

This capability model had some major shortcomings:

- It's 256 bits! Yikes!
- It's not thread-safe. If two threads raced on storing a PLUT pointer, then the tearing would result
  in a corrupt pointer. You can't mix-and-match lower bound, upper bound, and type and expect to get a
  pointer that behaves soundly. The whole memory safety guarantee comes crashing down as soon as any
  kind of concurrency is introduced (threads, shared memory, or signal handlers).
- The type of each allocation has to be known at allocation time.
- Pointer-integer unions basically don't work; they only "work" if you never morph between the integer
  and pointer case after allocation.
- It's quite slow, because of how massive pointers are and because every memory access requires a type
  check. That type check requires modulo arithmetic with a variable denominator (the type's size).

The most severe of these constraints was the lack of thread safety. Pretty much every interesting
piece of software uses threads somehow. Hence, once I had an initial proof-of-concept of Fil-C with
PLUTs, I started investigating how to add thread-safety to the capability model.

<a name="sidecaps"></a>
## SideCaps

Is it possible to make PLUTs memory-safe under races *without resorting to locking*? **YES!**
Shockingly, it's possible to do this *with just 128-bit atomics*. I'm a huge fan of lock-free
algorithms, and I especially like to play with wacky implementations of transactional memory and
multi-CAS (multi-word compare-and-swap). But I'm pretty sure I've never done anything quite as
diabolical as SideCaps. Hopefully you'll enjoy reading this section as much as I enjoyed implementing
SideCaps. The craziness of the algorithm sparks enough joy to make you almost forget that SideCaps
make C 200x slower, require 256 bits per pointer, 128-bit atomics, knowing the type of the allocation
at allocation time, and turning unions into panics.

### How can this even be possible

The problem is we want to store and load 256 bits of data atomically using just 128-bit atomics, and
that data has many interdependencies. The lower bound and the upper bound cannot be allowed to tear,
since if we tear a pointer with bounds like `[16, 32)` and `[48, 64)` we might get a pointer with
`[16, 64)` as the bounds, which unsoundly gives us access to two objects at once and the `[32, 48)`
region in between that we weren't supposed to have access to. The lower bound and upper bound are both
dependent on the type and cannot be torn from it, since that might result in us being able to
reinterpret a pointer as primitive data or vice-versa, which would then allow an adversarial program
to turn the pointer's capability meta-data (the lower, upper, and type) into whatever they like.

But here are two intuitions:

1. The lower and upper bounds only contain 48 bits of data (each) on any reasonable 64-bit CPU. The
   pointer only contains 48 bits of data, except if the pointer is being used to box an integer (we
   support int-to-pointer casts by giving that pointer NULL lower/upper/type). The type could be an
   index into a table, in which case 30 bits is probably enough. Hence, the 256-bit pointer *really
   just contains about 174 bits of useful data*.
2. Multi-word CAS implementations create atomicity for an arbitrary number of bits spread across an
   arbitrary number of atomic words in memory by enabling readers of those bits to check if the
   various atomic words are all part of a single coherent state. Each atomic word has something other
   than its normal payload that is used for telling us *how to interpret that word in relation to the
   other words*.

We have 128-bit atomics. So, we need to store 174 bits of data inside two 128-bit atomic words in such
a way that if we load those two words, we can:

- Determine if those two words can be trusted to be part of the same pointer.
- Do something useful (ideally, something wait-free) with the pointer if we detect tearing.

### The Capability

What if we only cared about the kinds of pointers where we could index them positively - i.e. `ptr -
42` would always result in a pointer that behaved as if it was out-of-bounds even if `ptr` was a
pointer to the inside of an object? That would be useful enough for *most* users of C. It would almost
certainly be enough for any `ptr` that was used atomically or deliberately raced on. We only need 48
+ 48 + 30 = 126 bits, which fits in a 128-bit atomic word with two bits to spare. 

In other words, if we wanted to, we could build a 128-bit capability system that just simply disallows
negative indexing of pointers. You can have a pointer to the base of an object, you can positively
index it to get to fields and array elements, but you can't do the reverse. That's almost good enough!

Just to make it clear, this 128-bit **capability word** contains:

- The pointer.
- The upper bound.
- The type.
- Two extra bits.

But we can do even better. We'll use the remaining two bits, plus a *sidecar* word to create a 256-bit
capability model with full thread-safety and negative indexing support *so long as the sidecar and
capability don't tear under races*.

### The Sidecar

Let's momentarily ignore the following nasty situations:

- Flex objects.
- Out-of-bounds pointers.
- Pointers used to just box integers.

If we assume this, then we could have a 128-bit **sidecar word** that contains:

- The pointer.
- The lower bound.
- The type.
- Two extra bits.

And there you have it, a 256-bit thread-safe pointer representation, if you ignore the nasty
situations (which we'll return to):

- The capability and sidecar both contain the pointer, type, and the extra bits.
- The capability contains the upper bound.
- The sidecar contains the lower bound.

We use 128-bit atomics to store/load the capability, and 128-bit atomics to store/load the sidecar.

Upon loading a capability and sidecar, we:

- **Always trust the capability.**
- Decide whether to trust the sidecar based on whether its pointer and type matches the capability's
  pointer and type.
    - *If they match:* Then we trust the sidecar, and we have a full PLUT (pointer, lower, upper, and
      type).
    - *If they don't match:* Then we rebuild the sidecar from the capability, inferring the lower
      bound using the upper bound and type. We infer it conservatively. For example, given pointer =
      176, upper = 288, and a type with size = 32, we infer that lower = 160 (since we're assuming no
      out-of-bounds pointers for now, we just pick the highest possible value of lower bound that
      results in an in-bounds pointer).

This works great, so long as we don't see flex objects, pointers that box integers, or out-of-bounds
pointers. Let's dwell a bit on why it works before considering the nasty situations. Fil-C with
SideCaps uses an isoheaped design, where the type is picked at allocation time, and once a range in
memory is used for an allocation of some type, that range in memory *will only ever be reused for
allocations of exactly the same type*.

If we never vended any subobject capabilities and obeyed strict size-segregated isoheap rules, then
if a capability and sidecar just had the same pointer, then it would have to be the case that the
upper and lower bounds were from the same object. The only way to violate that rule was out-of-bounds
pointers (which we'll get to), violations of isoheaps (which are impossible - Fil-C with SideCaps
didn't provide any other allocator), or subobject capabilities.

Subobject capabilities break the simple "pointer matches" rule because the type might then mismatch.
For example, you could have started with an allocation that had a primitive array inside it, and then
created a subobject capability just into the primitive array. In that case, the pointer matching could
result in us ascribing the primitive type to a pointer that had either the upper or lower bound
encompassing something beyond that primitive array. Hence why the sidecar also carries the type,
and we require the type to also match. Ignoring the nasty situations that we'll get to, the
worst case of a race is:

- A pointer's lower bounds become much more conservative, making it impossible to negatively index it
  without a panic. This is a safe outcome, though it might make an otherwise correct C program panic,
  if that program combined negative indexing of pointers with pointer atomics or pointer races.
- Two subobject capabilities that were both in-bounds, overlapped on the pointer, and had the same
  type could race to combine into a larger subobject capability that was still within the larger
  object. Hence, SideCaps strongly enforce object-level capability, enforce subobject capabilities if
  races do not happen, and very lucky races may lead to the capability system reverting to
  object-level capabilities at worst.
- For very large allocations, libpas isoheaps allow array allocations of a given type to reuse memory
  with a "skew", so if raced-on pointers are combined with use-after-free, a capability covering an
  array allocation of some type could be mixed with another overlapping array allocation of the same
  type to produce a larger capability. This doesn't lead to type confusion and only combines
  capabilities that had been stored to the same location in memory. Also, the optimization in libpas
  that allows this is easy to disable (and, most likely, disabling it doesn't cause real-world
  impact).

### The Nasty Situations

Now let's consider the nasty situations that we ignored so far:

- Flex objects.
- Out-of-bounds pointers.
- Pointers used to just box integers.

The first two cases are handled by using the two extra bits in the capability and sidecar.
The two extra capability bits encode the following enumeration:

- `capability_at_lower`, which means that the pointer is exactly at the lower bound, allowing us to
  ignore the sidecar completely.
- `capability_in_array`, which is the normal case described in the previous sections.
- `capability_flex_base`, in which case the capability word's type is the flex base type and the
  sidecar is special. Note that if we know that the pointer is in the flex base, then we can precisely
  infer the lower bounds from the flex base type's size and the upper bound.
- `capability_oob`, in which case the capability doesn't have either the upper bounds or the type, and
  the sidecar is special.

The sidecar bits encode a different enumeration:

- `sidecar_lower`, which is the normal sidecar described in the previous sections.
- `sidecar_flex_upper`, which corresponds to `capability_flex_base` and tells us the full flex type
  and the true upper bounds.
- `sidecar_oob_capability`, which contains the lower, upper, and type, but not the pointer.

Pointers used to just box integers are encoded using the type set to 0. In that case, the bits in
the capability that would have been used for encoding the pointer and upper bounds are used to encode
the full 64-bit integer.

Putting this together, the full capability-sidecar test to determine if the sidecar is trusted is:

- If the capability's type is zero (boxed integer case), we ignore the sidecar.
- If the capability is `capability_at_lower`, we ignore the sidecar and take the pointer's value to be
  the lower bound.
- If the capability is `capability_in_array`, we require the sidecar to be `sidecar_lower` and both
  the pointer and type must match. As a special case for flex objects, we allow the sidecar's type to
  be a flex base type while the capability's type is the flex array element type, so long as the flex
  array element type is the element type of that flex type. This is because pointers to the array
  portion of a flex object are represented using `capability_in_array`/`sidecar_lower`, but the
  capability's type is just the array type (so that if the sidecar tears, we reconstruct a pointer
  that cannot be negatively indexed into the flex base).
- If the capability is `capability_flex_base`, we require the sidecar to be `sidecar_flex_upper`, the
  pointers must match, and the types must match.
- If the capability is `capability_oob`, then we require that the sidecar is `sidecar_oob_capability`.
  This means that SideCaps allow races on out-of-bounds pointers to produce pointers that mix
  capabilities (lower, upper, type) from one out-of-bounds pointer with the pointer value of some
  other out-of-bounds pointer. If you're extremely lucky, that pointer might even be in-bounds.
  However, you will only ever get access to valid capabilities that had legitimately been stored into
  that location in memory.

### Did it work?

Yeah. Boy, did it work. You can see the [lobste.rs
discussion](https://lobste.rs/s/1utowa/fil_c_manifesto_garbage_memory_safety_out), where various
Internet Experts (TM) rightly point out that "200x slowdown is clearly not practical".

If the performance issue was the only issue then I might have tried to stick with SideCaps. But the
main reason to dislike SideCaps is that they required knowing the allocation type at allocation time,
just like with PLUTs. This meant that *substantial* changes to C code needed to be made to adapt it to
Fil-C. It also made C++ support difficult, because of how C++ defines overloading of the `new`
operator.

<a name="monocaps"></a>
## MonoCaps

The biggest problem with PLUTs and SideCaps is that if you were allocating a data-structure that could
possibly have pointers, you had to replace `malloc` calls:

    struct foo* f = malloc(sizeof(struct foo));

with calls to some other API, like:

    struct foo* f = zalloc(struct foo, 1);

This meant hundreds of code changes in OpenSSL, curl, and OpenSSH. It also meant that porting larger
software was impractical and sometimes impossible. For example, it was super hard to adapt any memory
allocation where the allocation site had no knowledge of what type the allocation was going to have.
This was common anytime someone built a custom object model in C, which is extremely common - even
curl and OpenSSL do it.

SideCaps and PLUTs were GC-free; they relied on isoheaps instead. The main downside of isoheaps is
that the allocator must know the type of the allocation, because the use-after-free safety of isoheaps
depends on each virtual address forever having the same type. Hence, when allocating memory, you have
to provide the type of the allocation and then there is no opportunity for that type to ever change
after the object is allocated.

MonoCaps, or **monotonic capabilities**, are the capability model I came up with to deal with this
issue. The idea is simple:

- [Garbage collection](fugc.html) instead of isoheaps. This removes the requirement that each memory
  location keeps the same type forever. If the GC recycles a memory location, that location's type can
  change. This also means that the allocator does not need to know the type at the time of allocation.
- Each allocated object has a *capability object* that describes the object's bounds and type. The
  type is a vector of bytes, which describe the type of each word within the object. MonoCaps use
  16-byte (128-bit) words for pointers, so the MonoCap header has one byte for each 16-byte word.
- The type of each word obeys a lattice of states (hence the "monotonic" part of the name). Words
  start out *unset*, and then upon first access, transition to either *int* or *ptr*. When the object
  is freed, the states transition to *free*.

The pointer representation is a tuple of 64-bit untrusted pointer integer value (*intval* in
[InvisiCap](invisicaps.html) jargon) and a trusted object pointer.

MonoCaps did not support subobject capabilities, but could be straightforwardly modified to support
them. Not supporting subobject capabilities makes the implementation simple, and so therefore more
likely to be correct. The only downside of not supporting subobject capabilities is that intraobject
overflows between primitive data are allowed. This is a fine trade-off because *that's not the
bug that the attacker is trying to exploit*. Attackers are only interested in intraobject overflows if
this leads to pointer-integer type confusion, since what they're after is control over memory.
Intraobject overflows that do not lead to pointer-integer type confusion are only useful if the
primitive data into which the index overflows is extremely valuable. It's more likely that the
attacker will find a non-memory-safety logic bug in your program than that they'll find an
intra-object primitive array overflow that gives control over some super valuable primitive field.

The initial implementation of MonoCaps was on my M1 Mac, so it leveraged the fact that 128-bit atomics
on Apple Silicon are free. Hence, there was no possibility of the MonoCap intval tearing from the
object pointer. However, when I ported Fil-C to x86_64, I decided to switch to allowing tearing
between the pointer intval and object pointer. This is a safe choice because the tearing is not
exploitable. If the program races on a pointer, the outcome is either that it gets lucky (no tear) and
everything works, or that there is a tear and then accesses to the pointer panic. However, if you
marked a pointer `volatile`, `std::atomic`, or `_Atomic`, then Fil-C used 128-bit atomics for the
MonoCap accesses (which is more expensive, but prevents tearing).

MonoCaps were a memory win (128-bit pointers instead of 256-bit pointers), a win for programs that use
pointer atomics (no chance of a raced-on pointer losing its precise lower bounds), a performance win
(overhead dropped to about 10x on average, instead of 200x), and most importantly, an enormous
compatibility win (you could just `malloc` an object and use it without ever telling Fil-C the type).

MonoCaps pioneered Fil-C's current approach to use-after-free: calling `free()` disables the
capability in place, and the GC redirects pointers to freed capabilities to the global free singleton.
Hence, a pointer that used to point at an object that has since been freed will always panic on
access, regardless of whether the GC runs or not, and regardless of how much heap grooming happens.

Unfortunately, MonoCaps did not achieve the level of compatibility that I wanted. Many C/C++ programs
want to ping-pong between a memory location having a pointer and an integer, either because they're
using unions or because they're just treating pointers as integers and storing stuff at
carefully-calculated offsets from the base of the allocation. For example, to get SQLite to work in
MonoCaps, I had to change various `union`s in SQLite to `struct`s, greatly increasing memory usage
along the way (that change was necessary because SQLite would use the pointer case of the union, and
then within the same allocation, switch to using the integer case, and vice-versa - a clear violation
of the "monotonic" type property; on the other hand changing the `union` to a `struct` meant that the
different type cases became separate fields). Eventually, I found it hard to keep converting programs
to MonoCaps. Some programs don't even use the `union` construct in the language but just perform wacky
pointer accesses using different types.

Also, MonoCaps changed `sizeof(void*)`, which required a lot of changes. Lots of programs expect that
on x86_64, `sizeof(void*)` is 8.

Hence why I came up with [InvisiCaps](invisicaps.html). InvisiCaps solve the compatibility problems of
MonoCaps. InvisiCaps are also faster, since they do not require every memory access to do a type
check. Primitive memory accesses are much faster in InvisiCaps than in MonoCaps for that reason.
Unfortunately, InvisiCaps do use more memory (whereas MonoCaps require 1 byte for each 16 bytes of
payload, InvisiCaps may in the worst case require 8 bytes for each 8 bytes of payload, due to the
auxiliary allocation).

## Many Other Caps

The document already hinted at the possibility of other capability models:

- A capability model like SideCaps, except without the sidecar at all: disallow negative indexing of
  pointers that had been stored in memory, so that the entire pointer can be represented using 128
  bits (pointer, upper, type).
- Both MonoCaps and InvisiCaps have closely related variants that allow subobject capabilities.
  **Fil-C disallows subobject capabilities as a matter of policy, because the value of supporting them
  is smaller than the cost.** But, if you feel strongly that subobject capabilities are needed, they
  could be supported by InvisiCaps by just making the capability header be a separate object rather
  than assuming that it sits below the lower bounds of the payload. There are probably other ways to
  do it, too.

Perhaps the largest opportunity for an alternative capability model is InvisiCaps without GC. GC ended
up being part of Fil-C because of MonoCaps, which strongly require GC to enable freed object words
to transition back to the *unset* type. The GC allows that by proving that the memory is not
referenced by anyone anymore, so nobody will notice the violation of monotonicity. InvisiCaps have no
such requirement. InvisiCaps inherited GC mostly because it was already part of the Fil-C runtime at
the time when I did the MonoCaps-to-InvisiCaps rewrite.

Here's how InvisiCaps could work without GC: establish one heap that holds just the object payloads
and their headers, and ensure that memory reuse within that heap obeys segregated storage law (i.e.
memory reuse never results in the beginning of an object later becoming the middle of an object, or
vice-versa). Then create a separate heap for the auxiliary allocations, and a third heap for the
atomic boxes. The auxiliary allocation heap does not have to obey segregated storage law. The atomic
box heap only needs to support one type. This arrangement of heaps is enough to support memory-safe
use-after-free. The difference from current InvisiCaps is that using a freed object would not be a
panic. Instead, accessing freed memory would work, but would never lead to a pointer-integer type
confusion.

There are likely countless other capability models. This document describes 8 models (PLUTs, SideCaps,
MonoCaps, InvisiCaps, SideCaps without the sidecar, MonoCaps with subobject capabilities, InvisiCaps
with subobject capabilities, and InvisiCaps without GC). If I was able to think of this many
capability models since November 2023, I'm sure others can think of even more variants. And maybe one
of those variants achieves lower overhead than InvisiCaps! Maybe there's a way to achieve parity with
Yolo-C while maintaining fanatical compatibility and comprehensive memory safety!


