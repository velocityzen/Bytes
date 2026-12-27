# Benchmarks

These benchmarks measure the speed and the memory use of Bytes. They use [ordo-one/benchmark](https://github.com/ordo-one/benchmark). They are in a separate package, so Bytes itself does not depend on the benchmark package.

Each benchmark records the time, the instructions, the system calls and the memory allocations of one call. It also records how often Swift retains and releases objects, which is the cost of reference counting. The peak memory is different, because it is for the whole process and not for one call.

Most benchmarks run twice, with a file and with the same bytes in memory. The benchmark `read the start (baseline)` shows the lowest possible cost for a file. It opens the file and reads 64 bytes with `FileHandle`, without Bytes.

## Run the benchmarks

You need macOS 27 or later and Swift 6.4 or later. Run this command in the `Benchmarks` directory:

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

Look at the allocations, the retains and the releases first. These counts are almost the same in each run of the same code. The times are less reliable, because they depend on the load of the computer.

To get a pass or a fail, use `baseline check`. It fails only if one of those counts changes by more than 5 percent:

```bash
swift package benchmark baseline check before
```
