const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const log = std.log;

const Cmp = @import("cmp");
const utils = @import("utils");

// TODO:
// deleting and/or execing

const result_mapping = blk: {
	const Tag = Cmp.ResultTag;
	const info = @typeInfo(Tag);
	var out: [info.@"enum".field_values.len][]const u8 = undefined;
	for (0..info.@"enum".field_values.len) |i| out[i] = switch (@as(Tag, @fromBackingInt(info.@"enum".field_values[i]))) {
		Tag.different => "different",
		Tag.diffkind => "difftype",
		Tag.directory => "directory",
		Tag.err => "error",
		Tag.incomparable => "incomparable",
		Tag.link => "hardlink",
		Tag.same => "same",
	};
	break :blk out;
};

const file_kind_mapping = blk: {
	const Kind = Io.File.Kind;
	const info = @typeInfo(Kind);
	var out: [info.@"enum".field_values.len][]const u8 = undefined;
	for (0..info.@"enum".field_values.len) |i| out[i] = switch (@as(Kind, @fromBackingInt(info.@"enum".field_values[i]))) {
		Kind.block_device => "block",
		Kind.character_device => "character",
		Kind.directory => "directory",
		Kind.file => "normal",
		Kind.named_pipe => "fifo",
		Kind.sym_link => "link",
		Kind.unix_domain_socket => "socket",
		Kind.door => "door",
		Kind.event_port => "event_port",
		Kind.whiteout => "whiteout",
		Kind.unknown => "unknown",
	};
	break :blk out;
};

const ProgramError = error {
	BadArgCount,
	NotEnoughFiles,
	UnrecognizedOption,
	UnrecognizedFilter,
	BadArgs,
	BadNumber,
	BadPrefix,
};

const ArgTag = enum {
	print_help,
	set_count,
	zero,
	recurse,
	dfs,
	print_type,
	print_result,
	print_headers,
	filter,
	filter_type,
	verbose,
	prefix,
};

const Arg = struct {
	short: u8 = 0,
	long: []const u8 = "",
	desc: []const u8 = "description",
	args: []const []const u8 = &.{},
	tag: ArgTag,

	fn len(self: @This()) usize {
		return self.args.len;
	}
};

const delimiters = ",:| ";

const arguments = [_]Arg {
	Arg{ .tag = .set_count, .short = 's', .long = "set-count",
		.args = &.{"NUM"},
		.desc = "How many files to compare at once. NUM must be 0 or >= 2.",
	},
	Arg{ .tag = .recurse, .short = 'R', .long = "recursive",
		.desc = "Recursively compare files down sets of directories, using the first dir as a baseline.",
	},
	Arg{ .tag = .dfs, .short = 'd', .long = "emit-dirs-on-exit",
		.desc = "Emit directory results only when exiting them in recursive mode, like DFS.",
	},
	Arg{ .tag = .zero, .short = '0',
		.desc = "Sets output delimiter to `\\0` instead of newline.",
	},
	Arg{ .tag = .filter, .short = 'F', .long = "filter",
		.args = &.{"RESULT[{,RESULT}...]"},
		.desc = "Filter output by RESULT type.",
	},
	Arg{ .tag = .filter_type, .short = 'T', .long = "filter-type",
		.args = &.{"TYPE[{,TYPE}...]"},
		.desc = "Filter output by TYPE filetype.",
	},
	Arg{ .tag = .print_type, .short = 't', .long = "print-type",
		.desc = "Print file type (where applicable) with the result.",
	},
	Arg{ .tag = .print_result, .short = 'r', .long = "print-result",
		.desc = "Print results in recursive mode.",
	},
	Arg{ .tag = .print_headers, .short = 'H', .long = "headers",
		.desc = "Print indexed input file paths for each comparison.",
	},
	Arg{ .tag = .verbose, .short = 'v', .long = "verbose",
		.desc = "Equivalent to `-Hrt`.",
	},
	Arg{ .tag = .prefix, .short = 'p', .long = "prefix",
		.args = &.{"NUM"},
		.desc = "Prepend the input file path as indexed by NUM to paths emitted by recursive mode.",
	},
	Arg{ .tag = .print_help, .short = 'h', .long = "help",
		.desc = "Print this help message.",
	},
};

const Options = struct {
	arena: std.mem.Allocator,
	helping_out: bool = false,
	set_count: usize = 0,
	delimiter: u8 = '\n',
	recurse: bool = false,
	dfs: bool = false,
	print_type: bool = false,
	print_result: bool = false,
	print_headers: bool = false,
	filterResults: ?std.AutoHashMap(Cmp.ResultTag, void) = null,
	filterKinds: ?std.AutoHashMap(Io.File.Kind, void) = null,
	prefix: ?usize = null,

	const Self = @This();

	fn configure(self: *@This(), arg: Arg, params: []const []const u8) !void {
		std.debug.assert(params.len > 0);
		const len = arg.len();
		if (len > params.len - 1) return ProgramError.BadArgCount;
		switch (arg.tag) {
			.print_help => self.helping_out = true,
			.set_count => self.set_count = std.fmt.parseUnsigned(u16, params[1], 10) catch return ProgramError.BadNumber,
			.zero => self.delimiter = 0,
			.recurse => self.recurse = true,
			.dfs => self.dfs = true,
			.print_type => self.print_type = true,
			.print_result => self.print_result = true,
			.print_headers => self.print_headers = true,
			.filter => try self.filterAdd(.filter, params[1]),
			.filter_type => try self.filterAdd(.filter_type, params[1]),
			.verbose => {
				self.print_headers = true;
				self.print_result = true;
				self.print_type = true;
			},
			.prefix => self.prefix = std.fmt.parseUnsigned(u16, params[1], 10) catch return ProgramError.BadNumber,
		}
	}

	fn filterAdd(self: *Self, comptime tag: ArgTag, param: []const u8) !void {
		const mapping = if (tag == .filter) result_mapping else file_kind_mapping;
		const filter = &if (tag == .filter) self.filterResults else self.filterKinds;
		const T = if (tag == .filter) Cmp.ResultTag else Io.File.Kind;
		const fields = @typeInfo(T).@"enum".field_values;
		if (filter.*) |*fil| {
			var strIter = std.mem.splitAny(u8, param, delimiters);
			outer: while (strIter.next()) |str| {
				inline for (mapping, 0..) |realstr, i| if (std.mem.eql(u8, realstr, str)) {
					try fil.put(@fromBackingInt(fields[i]), {});
					continue :outer;
				};
				return ProgramError.UnrecognizedFilter;
			}
		} else {
			filter.* = .init(self.arena);
			try self.filterAdd(tag, param);
		}
	}

};

fn printHelp() void {
	std.debug.print("Usage:\n{s} [OPTION]... FILE1 FILE2 [FILE]...\n\nOptions:\n", .{programName});
	for (arguments) |arg| {
		if (arg.short != 0) std.debug.print("-{c}", .{arg.short});
		if (arg.long.len > 0) {
			if (arg.short != 0) std.debug.print(", ", .{});
			std.debug.print("--{s}", .{arg.long});
		}
		for (arg.args) |a| {
			std.debug.print(" {s}", .{a});
		}
		std.debug.print("\n    {s}\n", .{arg.desc});
	}
	std.debug.print("\nFilter information:\n\n", .{});
	std.debug.print("Possible RESULT names:\n", .{});
	for (result_mapping) |str| std.debug.print("    {s}\n", .{str});
	std.debug.print("\nPossible TYPE names:\n", .{});
	for (file_kind_mapping) |str| std.debug.print("    {s}\n", .{str});
	std.debug.print("TYPE can also be matched by only using the first character.\n", .{});
	std.debug.print("\nFilter names can be delimited with the following characters: \"" ++ delimiters ++ "\"\n", .{});
}

// getopts style parsing. any potential further options are ignored after seeing any non-option arguments.
fn getopts(strings: []const [:0]const u8, opts: *Options) !usize {
	var i: usize = 0;
	outer: while (i < strings.len) : (i += 1) {
		if (strings[i][0] == '-') {
			if (strings[i][1] == '-') { // long
				if (strings[i][2] == 0) {
					// `--`
					i += 1;
					break :outer;
				}
				// search for `=`
				const equals = std.mem.find(u8, strings[i][2..], "=");
				const str = if (equals) |j| strings[i][2..][0..j]
					else strings[i][2..];
				for (arguments) |arg| if (std.mem.eql(u8, str, arg.long)) {
					// print("{s}\n", .{str});
					const strs: []const []const u8 = blk: {
						if (equals) |j| {
							if (arg.len() != 1) return ProgramError.BadArgCount;
							break: blk &.{str, strings[i][2..][j+1..]};
						}
						else i += arg.len();
						break :blk strings[i..];
					};
					try opts.configure(arg, strs);
					continue :outer;
				};
				return ProgramError.UnrecognizedOption;
			} else { // short
				inner: for (1..strings[i].len) |ci| {
					for (arguments) |arg| if (strings[i][ci] == arg.short) {
						const arglen = arg.len();
						if (arglen > 0) {
							if (ci+1 == strings[i].len) {
								// for things like `-ts 10`
								try opts.configure(arg, strings[i..]);
								i += arglen;
								continue :outer;
							} else if (arglen == 1) {
								// for things like `-s10`
								try opts.configure(arg, &.{ "", strings[i][ci+1..] });
								continue :outer;
							}
							return ProgramError.BadArgs;
						}
						// for things like `-h` or `-th`
						try opts.configure(arg, &.{""});
						continue :inner;
					};
					return ProgramError.UnrecognizedOption;
				}
				continue :outer;
			}
		}
		break :outer;
	}
	return i;
}

var options: Options = undefined;
var programName: []const u8 = undefined;
fn mainWrapper(init: std.process.Init) !void {
	const arena = init.arena.allocator();
	// var safer = std.heap.SafeAllocator.init(arena, .{});
	// defer _ = safer.deinit();
	// var fbaBuf: [1024*128]u8 = undefined;
	// var fba = std.heap.FixedBufferAllocator.init(&fbaBuf);
	// const gpa = fba.allocator();
	const gpa = arena;
	// const gpa = safer.allocator();
	// const gpa = fba.allocator();
	// const gpa: std.mem.Allocator = std.heap.smp_allocator;
	const io = init.io;
	const strings = try init.minimal.args.toSlice(arena);

	programName = strings[0];
	options = Options{.arena = arena};

	var i = try getopts(strings[1..], &options) + 1;

	if (options.helping_out) {
		printHelp();
		return;
	}

	std.debug.assert(strings[i..].len >= 0);
	if (options.set_count == 0) options.set_count = strings[i..].len
	else if (strings[i..].len % options.set_count != 0) return ProgramError.NotEnoughFiles;
	if (strings[i..].len == 0) {
		printHelp();
		return;
	}
	if (options.set_count < 2) return ProgramError.NotEnoughFiles;
	if (options.prefix) |j| if (j >= options.set_count) return ProgramError.BadPrefix;

	var stdoutbuf: [8192]u8 = undefined;
	var file_writer = Io.File.stdout().writerStreaming(io, &stdoutbuf);
	const writer = &file_writer.interface;

	const cwd = Io.Dir.cwd();
	var out: Cmp.Result = undefined;
	while (i < strings.len) : (i += options.set_count) {
		const input = .{.dir = cwd, .names = strings[i..][0..options.set_count]};
		out = try Cmp.compare(arena, io, input);

		if (options.print_headers) for (strings[i..][0..options.set_count], 0..options.set_count) |str, n|
			try writer.print("{d} {s}{c}", .{n, str, options.delimiter});

		if (options.recurse) {
			if (options.print_headers) {
				try printResult(writer, out, strings[i..]);
				try writer.print("{c}", .{options.delimiter});
			}

			if (out == .directory or (out == .link and out.link == .directory)) {
				const dfs = Cmp.IteratorOpts{.enter_hardlink_dirs = true, .dirs_emit_on_exit = true};
				const notdfs = Cmp.IteratorOpts{.enter_hardlink_dirs = true, .store_names = true};
				try if (options.dfs)
					iteratifier(try Cmp.iteratorInit(dfs, gpa, io, input),
					writer, strings[i..])
				else
					iteratifier(try Cmp.iteratorInit(notdfs, gpa, io, input),
					writer, strings[i..]);
			}
			if (i + options.set_count < strings.len) try writer.print("{c}", .{options.delimiter});
		} else {
			try printResult(writer, out, strings[i..]);
			try writer.print("{c}", .{options.delimiter});
		}
		try writer.flush();
	}
}

pub fn main(init: std.process.Init) !void {
	// handle program errors
	mainWrapper(init) catch |e| {
		std.debug.print("ERROR: ", .{});
		switch (e) {
			ProgramError.BadArgs => std.debug.print("Bad arguments.\n", .{}),
			ProgramError.BadNumber => std.debug.print("Integer couldn't be parsed.\n", .{}),
			ProgramError.BadArgCount => {
				std.debug.print("Flag did not recieve correct number of arguments.\n", .{});
				printHelp();
			},
			ProgramError.NotEnoughFiles => std.debug.print("Not enough files specified for comparison.\n", .{}),
			ProgramError.UnrecognizedOption => {
				std.debug.print("Flag not recognized.\n", .{});
				printHelp();
			},
			ProgramError.UnrecognizedFilter => {
				std.debug.print("Filter not recognized.\n", .{});
				printHelp();
			},
			ProgramError.BadPrefix => std.debug.print("Prefix is out of bounds.\n", .{}),
			error.OutOfMemory => std.debug.print("Out of memory.\n", .{}),
			else => {
				std.debug.print("Unexpected.\n", .{});
				return e;
			}
		}
		std.process.exit(1);
	};
}

fn iteratifier(iter: anytype, writer: *Io.Writer, strings: []const []const u8) !void {
	var iterV = @constCast(&iter);
	defer iterV.deinit();
	while (try iterV.next()) |res| {
		if (filterer(res)) {
			if (options.print_result) {
				try printResult(writer, res, strings);
				try writer.print(" ", .{});
			}
			if (options.prefix) |j| try writer.print("{s}/", .{strings[j]});
			try writer.print("{s}{c}", .{try iterV.nameFull(), options.delimiter});
			try writer.flush();
		}
	}
}

fn getKind(res: Cmp.Result) ?Io.File.Kind {
	switch (res) {
		.same,
		.different,
		.incomparable,
		.link
		=> |kind| return kind,
		else => return null
	}
}

fn filterer(res: Cmp.Result) bool {
	if (options.filterResults) |rset| {
		if (rset.get(res)) |_| {} else return false;
	}

	if (options.filterKinds) |kset| {
		if (getKind(res)) |k| {
			if (kset.get(k)) |_| {} else return false;
		} else return false;
	}

	return true;
}

fn printResult(writer: *Io.Writer, res: Cmp.Result, names: []const []const u8) !void {
	std.debug.assert(names.len >= 2);
	switch (res) {
		// .err => |err| try writer.print("error '{s}' for: {s}", .{@errorName(err.@"0"), names[err.@"1"]}),
		.err => |err| try writer.print("error {s}", .{@errorName(err.@"0")}),
		else => |val| {
			try writer.print("{s}", .{result_mapping[utils.enumIndex(res)]});
			if (options.print_type) if (getKind(val)) |kind| {
				try writer.print(" {s}", .{file_kind_mapping[utils.enumIndex(kind)]});
			};
		}
	}
}
