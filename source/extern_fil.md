# Extern Fil: Maybe It Can Work?

Fil-C does not *currently* allow any linking with other languages. This compromise is largely a deliberate scope reduction that enabled the project to come into existence at all: if I hadn't punted on interoperability, I would probably still be ruminating on how to make C memory safe and you wouldn't be reading this website.

Not supporting interoperability simplifies the implementation of Fil-C's memory safety guarantees substantially: it makes it easy to use an [accurate garbage collector](fugc.html), **allows [everything including the libc](runtime.html) to be memory safe**, and allows the use of a [bespoke calling convention](calling_convention.html) that is optimized specifically for Fil-C.

It's worth dwelling a bit on the memory safety benefits of Fil-C's lack of interoperability: it forces
the entire transitive closure of dependencies of a Fil-C program to be compiled with Fil-C, meaning
that Fil-C's guarantees extend to the entire process. The only exceptions are the Fil-C runtime itself
(~80,000 lines of code) and [constant-time crypto](constant_time_crypto.html) (only so long as I
haven't [made assembly memory safe](https://github.com/pizlonator/fil-c/tree/deluge/projects/sarcasm)).
The only language that comes close to this level of safety guarantee is Go if you disable cgo, but Go
has other safety issues (it's not memory safe if you race). Hence, any kind of extern Fil feature would
reduce Fil-C's safety guarantees.

Why would other languages even want to interoperate with Fil-C? What makes Fil-C interop so hard,
really? And what would it look like if we overcame those challenges? That's what this document is
about.

# The Opportunity Of Interoperability

Fil-C's unique value proposition is that it is memory safe down to *below* the libc. This dramatically
reduces the [trusted computing base](https://en.wikipedia.org/wiki/Trusted_computing_base) that Fil-C's
memory safety relies on, compared to other languages. On the other hand, Fil-C's main shortcoming
compared to other memory safe languages is that it's usually slower.

To appreciate Fil-C's value better, consider the following operations that you might want to perform in a memory safe language:

- Environment variable access
- Network address resolution
- Process spawning

More often than not, the standard libraries of other memory safe languages call out to a memory-unsafe libc to perform these operations. Those languages that avoid it (like network resolution in Go without cgo) pay the penalty of having subtly different semantics than what users would expect, simply because the libc versions of these features are canonical. But in Fil-C, these libc features are compiled in Fil-C so they are completely safe *and* you get the canonical semantics. The closest thing to a transition to unsafe code happens when making syscalls - but even then, the Fil-C runtime filters every system call to ensure it's not used in a way that violates memory safety. For example, you can't use `read` to overwrite past the end of a buffer or access freed memory in Fil-C. This means that using any of these low-level features in Fil-C is much safer than using them in other memory safe languages.

The problem of calling to unsafe C code is even more systemic. Some libraries only have well-supported
C or C++ versions. In Fil-C, [many of those libraries can just be recompiled to get full memory
safety](programs_that_work.html). If you're using a different memory safe language, chances are you
will use FFI to call out to the memory-unsafe Yolo-C versions of those libraries. The more dependencies
you have, the safer Fil-C becomes by comparison.

On the other hand, writing your whole program in Fil-C carries cost, since Fil-C is slower than many alternative languages. For most workloads, Fil-C is slower than Go, Rust, or Java.

**But what if the other memory safe languages never called to Yolo-C for anything, and instead called
  into Fil-C?** Performance-critical logic could be written in the other language, while any use of
  legacy functionality will still be safe thanks to Fil-C. And: what if Yolo-C and Fil-C could
  interoperate, so that Fil-C could be adopted incrementally?

# The Challenge Of Interoperability

Interoperating with Fil-C is hard for reasons that range from fundamental to just plain tedious.

The fundamental issue is [InvisiCaps](invisicaps.html). Fil-C expects that:

- Every object has an InvisiCaps header.
- The payload of every object is untrusted (can be scribbled with any bits without breaking any safety properties).
- The InvisiCaps header may point at an aux allocation that contains the trusted capability pointers. That's the only place where pointers are really stored; the object payloads contain at best something like an index (what we call the *ptr intval*).

Fil-C does not accommodate objects allocated without the InvisiCaps header. If Fil-C did
attempt to dereference such an object, **the program would crash** (or worse) because every pointer
dereference in Fil-C assumes that there is a specifically-formatted header below the lower bounds of
the object's payload.

Fil-C also does not accommodate objects that contain pointers that have no corresponding lower bound
stored in the InvisiCaps auxiliary allocation. Fil-C doesn't know how to deal with the Yolo-C version
of such objects (where the pointers are just integers and we just trust that the program got it right),
the strongly typed versions of those objects (where a static type system promises us some properties
about those pointers), or the dynamically typed version (where some pointer tagging scheme tells us
what kind of pointer we are dealing with). *Fil-C has a [well-defined semantics](gimso.html) for what
it means to access objects in memory*, and attempts to access objects that don't have the metadata
required for those semantics **will crash** (or worse).

Currently, the best that you can do is compile the code that uses "non-Fil-C" object models through
[the pizlonator](compiler.html), so the objects will end up having InvisiCaps headers and aux
allocations anyway. This is a fine solution, in the sense that it works. But it means inheriting all of
Fil-C's performance overhead in whatever language uses this solution.

Fil-C already supports this, in several ways.

[JavaScriptCore](https://github.com/pizlonator/fil-c/tree/deluge/projects/webkitgtk-2.44.3/Source/JavaScriptCore),
[Ruby](https://github.com/pizlonator/fil-c/tree/deluge/projects/ruby-3.3.10), the [Emacs Lisp
VM](https://github.com/pizlonator/fil-c/tree/deluge/projects/emacs-30.1),
[Perl](https://github.com/pizlonator/fil-c/tree/deluge/projects/perl-5.40.0),
[Python](https://github.com/pizlonator/fil-c/tree/deluge/projects/Python-3.12.5),
[Lua](https://github.com/pizlonator/fil-c/tree/deluge/projects/lua-5.4.7), and [other
languages](https://github.com/pizlonator/fil-c/tree/deluge/projects) work in Fil-C by having their
interpreters compiled with Fil-C. Whatever type system or dynamic tagging stuff those interpreters do
is layered on top of Fil-C InvisiCaps. You end up paying double overhead: the interpreter does its type
checking, and that is implemented in Fil-C, which does its capability checking, too.

[Rust](https://github.com/pizlonator/fil-c/blob/deluge/projects/rust.projeny) interoperates with Fil-C
by having `rustc` use the [Fil-C compiler pipeline](compiler.html). The Fil-C compiler pipeline gets no
benefit from Rust's type system with this architecture. This has the benefit of guarding against
soundness bugs in Rust's compiler, and it trivially makes `unsafe` code memory-safe. But it's clearly
suboptimal. It's reasonable to trust Rust's type system (both the Rust and the Fil-C threat models
assume a nonadversarial programmer, so compiler soundness issues are usually not security
vulnerabilities). The reason why Fil-Rust works this way is not because it's a good developer
experience, but because it ensures that every object has a Fil-C object header and pointer-carrying
objects have auxiliary allocations that carry the lower bounds of those pointers. It's the easy way,
not the right way, to interoperate between Fil-C and Rust.

[Assembly](https://github.com/pizlonator/fil-c/tree/deluge/projects/sarcasm) interoperates with Fil-C
because I wrote an assembler that instruments the assembly code to obey the InvisiCaps rules.
Shockingly, this does sort of work. Whether or not it's a good idea is a separate question.

There are also some tedious problems:

- Fil-C uses [an accurate garbage collector](fugc.html). This means that any Fil-C pointers passed to other languages have to be tracked by those languages' runtimes in a way that preserves the GC's integrity.
- Fil-C uses a bespoke calling convention. So, it's not straightforward for a language that knows how to call into Yolo-C to "just" call into Fil-C instead. The other compiler must be taught the [Fil calling convention](calling_convention.html).
- Fil-C needs to know about all of the threads so that the [safepointing
  infrastructure](safepoints.html) works.
- Fil-C currently relies on a [bespoke Yolo-libc that sits below the Fil-C runtime](runtime.html).
  Ideally, the Fil-C runtime would either not rely on libc at all, or would be able to use the system's
  libc as the Yolo-libc.
- Fil-C doesn't allow creating a capability for already-allocated memory. This is closely related to
  the fact that Fil-C doesn't allow subobject capabilities and doesn't support memory-mapped IO (except
  via `mmap`). The choice of avoiding subobject capabilities simplifies the design of InvisiCaps and
  makes Fil-C's security properties easier to reason about - but it's a choice that's worth
  reconsidering if it improves interoperability.

These issues are all fixable, either with changes to how Fil-C works, or by putting in some extra work
at the glue layer between Fil-C and other languages.

# Bridging Object Models

Let's consider the ways that Fil-C and other languages could be made to interoperate that don't involve
doubling up on object model overhead:

- Fil Native Interface, *i.e. something like the Java Native Interface*
- The `Fil` type *for statically-typed languages*
- FrankenGC *for garbage-collected languages that have RTTI*

## Fil Native Interface

Fil-C has the same safety model as Java:

- Accurate garbage collection
- All threads under the runtime's control
- Esoteric object representation, not to be mucked with from the outside

Java solves the interoperability problem with the [Java Native
Interface](https://docs.oracle.com/en/java/javase/27/docs/specs/jni/index.html) *(that document is a
great read for understanding some of the problems that Fil-C also faces)*. Fil-C could do the same!

Yolo-C code could `#include <fni.h>`, refer to all Fil-C pointers using a `fptr` type, and access the
contents of Fil-C objects using some API that loans you a pointer to the object's payload. `fptr` would
be an opaque type that holds a strong reference (more specifically, a root) to the Fil-C object it
points to (hence, it would probably be implemented as an index into some strong pointer table
maintained by the FNI system). Then there would be some additional API for storing a `fptr` into some
offset in another `fptr`, and for loading `fptr` from `fptr`.

To accommodate the fact that Fil-C uses a different ABI, the FNI API would expose functions to reflect
Fil-C symbols by name (like `fptr FilGetSymbol(const char* name)`) and to call functions in a FFI-like
way (`void FilCall(fptr function, fptr args, fptr rets)`). There would be similarly goofy-looking APIs
for exposing Yolo-C functions to Fil-C.

A major shortcoming of this approach - shared by JNI - is that there would be no straightforward way
for Fil-C to be able to access native objects directly. We could expose a Fil-C "buffer" API for doing
raw manipulation of data from Yolo-land. If we gave Fil-C the ability to create subobject capabilities,
then this would also enable creating Fil-C pointers to external data, which would allow us to expose
Yolo-C-side objects to Fil-C more easily. There's a major downside to this, however: Fil-C would have
to trust that the data outlives all Fil-C pointers to that data. Hence, it might be correct to *not*
add subobject capabilities and this "external data" capability system. The cost would be some friction
(and data copying); the benefit would be more safety.

This approach would enable incremental adoption of Fil-C in Yolo-C programs. It would make it possible
to use Fil-C on operating systems that don't have an open source userland (like Windows or Apple's
operating systems). And, since almost all memory safe languages have an interface to Yolo-C, FNI
could be used to bridge Fil-C to any other memory-safe language. But it comes with significant problems:

- It's gross like JNI. For every Yolo-C function exposed to Fil-C, you'd have to write a bunch of
  boilerplate. Gross!

- There's a large safety risk. For example, FNI's ability to lend you a pointer to the innards of a
  Fil-C object could easily be misused to corrupt the Fil-C heap.

- Poor interoperability with garbage collectors outside of Fil-C. Say you use FNI to bridge Fil-C to
  Java, Ruby, or any other garbage collected language. If you created an object cycle that spanned the
  two heaps, then this cycle would leak, since both garbage collectors would see object references
  pointing into their heaps as roots. Interestingly, this isn't a problem if the Fil-C code is written
  in the `malloc`/`free` style (i.e. it frees everything it allocates instead of just relying on the
  GC). If the Fil-C code frees everything, then the FUGC will clean it up anyway (and replace all
  capabilities that used to point at the freed memory to the free singleton capability).

Additionally, some changes would have to be made to how the Fil-C runtime handles the registration of
threads ([there's a PR for that](https://github.com/pizlonator/fil-c/pull/356)) and how the Fil-C
runtime uses Yolo-libc (probably, we'd switch to having the Fil-C runtime sit on top of the libc that
comes with the system, though the details are murky).

Despite the downsides, I think it's inevitable that some version of FNI gets implemented eventually.
The upsides outweigh the downsides.

## The `Fil` Type (so Rust can use Fil-C)

Statically typed languages offer us an opportunity for bidirectional calling to Fil-C without the
safety risks. Ideally, we would create a version of those languages where their native calling
interface to Yolo-C is removed entirely - anywhere that a Yolo-C invocation would have been needed, a
Fil-C invocation is used instead.

Without loss of generality, let's assume that the statically typed language that we're interoperating
with is Rust.

Bidirectional calling would work by exposing a `Fil<T>` type in Rust. With enough operator overloading,
traits, and macros, that type could be made to behave roughly like a pointer where `T` is restricted to
primitive types, "structs" of primitive types, and `Fil<>` pointers - exactly what the Fil-C heap can
accommodate. Crucially, Rust's pointers would not be able to show up in the payload of `Fil<>`. Here's
an example of how you would define a struct and create an instance of it:

    fil_struct! {
        struct Node {
            next: Fil<Node>,
            pp: Fil<Fil<u8>>,
            val: u32,
        }
    }
    
    let mut n = Node::new(Fil::null(), Fil::null(), 7);
    n.set_val(9);

We could then expose some way of getting a `Fil<>` pointer to Fil-C functions and then calling those
functions. This might look like:

    fil_function! {
        fn Compare(a: Fil<Node>, b: Fil<Node>) -> i32;
    }

Given a value `f` of type `Fil<Compare>`, we could do `f.call(x, y)`. Then we could add some way of
defining externs:

    fil_extern! {
        fn my_compare: Compare;
    }
    
    let f: Fil<Compare> = my_compare();
    f.call(x, y);

**Armed with this machinery, Rust would be able to freely call into Fil-C, removing the need for the
hardest-to-avoid uses of `unsafe` in Rust!** If you want to do something like calling a system
dependency or using some libc functionality (like environment variables), you'd do it using the `Fil<>`
API. `unsafe` would remain only for supporting the implementation of core Rust libraries, and maybe
for intrinsics. Hence, even more Rust software could be written with `unsafe` forbidden.

### Exposing Rust to Fil-C

But what about the other direction? We could create a `fil_close` and `fil_open` set of APIs that work
like so:

- `fil_close` takes a `Send + 'static` value and returns a `Fil<Closed>`. This behaves similarly to
  doing an `Arc::new(Mutex::new(value))`.

- You can `let mut x = fil_open::<sometype>(somefilptr)`, which panics if `somefilptr` wasn't the result of a `fil_close` with exactly `sometype`.

Armed with this, you could provide Fil-C with a way to hang onto Rust data and return it back to Rust.
Fil-C would see the pointer as a *special pointer* - a mechanism Fil-C already has for opaque data,
such as thread handles. Fil-C would not be able to read, write, or call such a pointer. The pointer
would panic unless used on the Rust side in `fil_open`.

Given a function definition like the `Compare` above, we could even support closing functions from
Rust:


    let cmp: Fil<Compare> = Compare::close(move |a, b| { ...stuff... });

And then we could pass `cmp` to Fil-C, and Fil-C would see this as a function that it could call. We
could go further and have:

    fil_export! {
        fn my_compare(a: Fil<Node>, b: Fil<Node>) -> i32 {
            a.val().load().cmp(&b.val().load()) as i32
        }
    }

And now we have not just bidirectional calling, but bidirectional linking, too!

### The `Fil` Type's Trickery

One of the tricks of the `Fil<>` type is that it means two different things depending on where it's
stored, much like how [InvisiCaps](invisicaps.html) have two representations:

- When the `Fil` type is in flight in Rust data, it's a 64-bit index into a strong reference root table
  provided by the Fil-C runtime.

- When the `Fil` type is at rest in the Fil-C heap, it's represented as an at-rest InvisiCap, so it's a
  64-bit pointer intval, with the 64-bit lower stored in the aux allocation.

Rust never sees the at-rest version, and it's a useful coincidence that they have the same size and
alignment for struct layout purposes. Loading (and storing) through a `Fil` causes one level of
unwrapping (or wrapping) to happen: given a load from `Fil<Stuff>`, `Stuff`'s `Fil`s get transformed
from at-rest InvisiCaps into strong references (or the other way around for storing).

### Other Issues

Let's consider how this approach would solve some of the other problems of Fil-C interop:

- Fil-C's garbage collector would not concern itself with Rust data, except the Fil<> type, which would
  just be a strong root.
- The Fil-C calling convention would only come into play when executing the `call()` operation on
  `Fil<>`, or when closing or exporting Rust functions. The compiler could emit thunks at those points.
- Rust's thread API could sit on top of Fil-C's threads, so that all Rust threads are always known
  to the Fil-C runtime.
- Rust's only libc could be the Fil-C user libc, which is entirely memory-safe.
- This design avoids the need for subobject capabilities. But adding support for those would allow us
  to create a `Fil<>` pointer that dynamically borrows Rust data within some scope; when we exit the
  scope we could disable the capability.
- This assumes that the Fil-C code is either `free`ing any objects it allocates and shares with Rust,
  or it avoids creating reference cycles where a Fil-C object closes over Rust data that contains a
  Fil-C pointer back to that object. This is probably an OK assumption, since the ability to safely
  call `free` in Fil-C to reclaim memory gives the programmer a workaround for reference cycles.

(I haven't implemented this other than a dirty prototype. Tell your bolt muncher to send patches if you
think this is cool.)

## FrankenGC

Say we wanted to have the best possible interop between Go and Fil-C, or between any garbage collected
language and Fil-C. Assuming the language is powerful enough, we could give it something like the `Fil`
type from the previous section - but instead of having the `Fil<>` pointer be a strong root, we could
have a single combined garbage collector between the two languages.

Here are some ways to achieve that.

### FUGC is all you need

We could delete the garbage collector used by that language, and have that language use FUGC instead.
This is an excellent choice, since FUGC has great performance and no global stop-the-world pause
(unlike Go's garbage collector, for example, which does still have a short stop the world pause).

### Turn off FUGC

Alternatively, we could turn off FUGC in Fil-C and have Fil-C use the other language's garbage
collector. This might work, if that garbage collector supports all of the features that the Fil-C
runtime wants (like multiple threads, weak references, weak maps, and the capability redirection on
`free()`).

### Stitch the GCs together

Garbage collectors can be stitched together to create a monster. My favorite way to do this is to
synchronize the two garbage collectors' mark (or copy) phases. Both collectors start and terminate
together. If one garbage collector sees a pointer to the other's heap, it passes that object to the
other's worklist.

If the other garbage collector is also an incremental update advancing wavefront concurrent collector,
then it's straightforward to make this work while keeping both collectors' concurrency. Otherwise, this
could be done in stop-the-world mode.

Patches are welcome for implementing any of these approaches, so long as FUGC remains available as the
default mode (without correctness or performance regressions).

# Extern Fil: Maybe It Can Work.

I've outlined a number of challenges and opportunities with giving Fil-C interoperability with other
languages and I showed some ways that it could be done with Yolo-C, Rust, and garbage collected
languages.

If you're interested in working on this, then do it! Either as your own fork of Fil-C, or as patches
you contribute back. Have fun!

