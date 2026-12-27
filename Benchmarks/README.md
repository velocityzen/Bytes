# Benchmarks

These benchmarks measure BytesReader. They use [ordo-one/benchmark](https://github.com/ordo-one/benchmark). They are in a package of their own, so BytesReader does not depend on the benchmark package.

Each benchmark records time, instructions, system calls, allocations, and the retains and releases of objects. These values are for one call. The peak memory is the largest memory of the process while the benchmark ran.

Each function is measured with a file and with the same bytes in memory. The benchmark `read the start (baseline)` is the minimum for a file. It opens the file and reads 64 bytes with `FileHandle`.

## Run the benchmarks

You need macOS 27 and Swift 6.4 or later. Run this command in this directory:

```bash
swift package --allow-writing-to-package-directory benchmark
```

## Compare before and after a change

Record a baseline before the change:

```bash
swift package --allow-writing-to-package-directory benchmark baseline update before
```

After the change, compare the new code with it:

```bash
swift package benchmark baseline compare before
```

Look at the allocations, the retains and the releases first. They are almost the same in each run of the same code. Times change with the load of the computer.

`baseline check` fails only if one of those counts changes by more than 5 percent:

```bash
swift package benchmark baseline check before
```
