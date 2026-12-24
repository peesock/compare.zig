# compare.zig

A small zig library and program for comparing 2 or more files or directories of any type on
unix-like operating systems.

## Function
Ignoring typical file metadata like timestamps, this utility reports whether files are all equal to
each other or not based on file content or function.

For regular files, this means reading file content and comparing 2 buffers byte-by-byte.

For symlinks, their target path is read and compared.

For block and character devices, their special device numbers are read and compared.

All other file types, like sockets, fifos, and directories, cannot be easily or directly compared,
especially without other side effects.

However, directories are common enough that they have a dedicated iterator.

### Results
Currently the API exposes the following results:
- same: file content or function is the same
- different: content or function is different
- diffkind: file types are different
- link: files are hardlinks (or they are the same file)
- incomparable: files cannot be compared
- directory: files are directories
- err: accessing, statting, or reading a file resulted in an error

`directory` would normally fall under `incomparable`, but it's common enough to get its own item.

File types are also returned wherever they make sense to do so.

### Directory Comparison
This utility provides an iterator for directories with the same semantics as the normal compare
function.

The iterator traverses directories assuming that their structure mirrors each other, reporting results for
each file within them using the first directory as the iterating base.

Meaning, if there are 2 directories, a and b:
```
a
├── file1
└── file2
b
├── file1
├── file2
└── file3
```
And if `a` was the first argument, it would compare the following files:
```
a/file1 == b/file1
a/file2 == b/file2
```
and end.

If `b` was first, `a/file3` and `b/file3` would also be compared:
```
b/file1 == a/file1
b/file2 == a/file2
b/file3 == a/file3
```
`a/file3` does not exist, so that result would be a file error.

It is recursive and supports a cheap DFS (depth-first-search) mode as well.

## Program
Running `zig build --release=fast` provides a handy CLI wrapper around the library with
various options, including filters, and a getopts-style interface.

```
Usage:
./zig-out/bin/comparer [OPTION]... FILE1 FILE2 [FILE]...

Options:
-s, --set-count NUM
    How many files to compare at once. NUM must be 0 or >= 2.
-R, --recursive
    Recursively compare files down sets of directories, using the first dir as a baseline.
-d, --emit-dirs-on-exit
    Emit directory results only when exiting them in recursive mode, like DFS.
-0
    Sets output delimiter to `\0` instead of newline.
-F, --filter RESULT[{,RESULT}...]
    Filter output by RESULT type.
-T, --filter-type TYPE[{,TYPE}...]
    Filter output by TYPE filetype.
-t, --print-type
    Print file type (where applicable) with the result.
-r, --print-result
    Print results in recursive mode.
-H, --headers
    Print indexed input file paths for each comparison.
-v, --verbose
    Equivalent to `-Hrt`
-p, --prefix NUM
    Prepend the input file path as indexed by NUM to paths emitted by recursive mode.
-h, --help
    Print this help message.

Filter information:

Possible RESULT names:
    same
    different
    difftype
    hardlink
    incomparable
    directory
    error

Possible TYPE names:
    block
    character
    directory
    fifo
    link
    normal
    socket
    whiteout
    door
    event_port
    unknown
TYPE can also be matched by only using the first character.

Filter names can be delimited with the following characters: ",:| "
```

## todo:
- Multithreaded regular file reading for large files
