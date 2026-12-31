# Fil-C Forks

Fil-C is simultaneously a [language](gimso.html), a [runtime](runtime.html), a
[compiler](compiler.html), and an [ecosystem](installation.html). But what if you like the language,
but not the way that I have implemented it? That's fine! This page documents all of the forks of Fil-C
that I'm aware of. If you have your own fork, please [share it with
us](https://discord.gg/dPyNUaeajg)!.

## Filnix - Fil-C on Nix

[Filnix is a NixOS distribution of Fil-C](https://filnix.org/) maintained by Mikael Brockman. Thanks to
the power of Nix, you can pick and choose which packages are built with Fil-C. Nix figures out how to
manage the coexistence of the Yolo-C stack on your system with the Fil-C stack.

The Filnix project includes interesting technology that forks various parts of the Fil-C stack:

- [nanofil](https://filnix.org/nanofil/) is a Fil-C compiler implemented in Rocq. [Nanofil provides
  formally verified memory safety](https://filnix.org/gimso/) and comes with [extensive
  documentation](https://filnix.org/nanofil/formal.html).
- [FTLC](https://filnix.org/ftlc/index.html) as yet another Fil-C compiler via FTLC checked mode.
- [Memory safe Determinate Nix](https://filnix.org/docs/determinate-nix.html) is a build of Nix itself
  with Fil-C.
- [A simplified version of libpizlo](https://filnix.org/libpizlo/) that makes major changes to the
  allocator.

Filnix also includes many enhancements to the Fil-C runtime, including [sharing pointers via shared
memory](https://filnix.org/docs/zmark-shared.html), [sealed
closures](https://filnix.org/docs/sealed-closures.html), and [function order
shuffling](https://filnix.org/docs/funkyenv.html). Filnix comes with a recent official Fil-C toolchain
as its default in addition to a "staging" variant that includes these extensions.

## Jonas' Unofficial Fil-C Distribution

Jonas Borchelt maintains an unofficial Fil-C distribution called
[filc-patches](https://github.com/JonasBorchelt/filc-patches/). Notably, this port is rebased to the
latest version of LLVM/clang. It also includes numerous fixes that have not yet been upstreamed into
Fil-C proper.

## Filian - Fil-C adapted to Debian

[Filian is a Debian distribution of Fil-C](https://gitlab.cr.yp.to/djb/filian) maintained by D. J.
Bernstein. He [has written a lot about Fil-C](https://cr.yp.to/2025/fil-c.html), including performance
benchmarks.

Filian can be installed on a Debian 13 amd64 (i.e. x86_64) system. It leverages Debian's
multi-ABI support and adds a Fil-C ABI called `amd64filc0`.

## Your Fork Here

It's great that Fil-C has inspired folks to make their own forks of the compiler and distribution!
There are likely countless ways to make C and C++ memory safe. Fil-C is just one of them. If you have
you own way to do it, [join our community](https://discord.gg/dPyNUaeajg) and tell us about what you've
done!
