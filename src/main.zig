const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const log = std.log;

const Cmp = @import("cmp");
const utils = @import("utils");

// TODO:
// error messages
// filter args with commas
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
	NotEnoughArgs,
	UnrecognizedOption,
	UnrecognizedFilter,
	BadArgs,
};

const Arg = struct {
	short: u8 = 0,
	long: []const u8 = "",
	desc: []const u8 = "description",
	args: []const []const u8 = &.{},
	tag: enum {
		set_count,
		zero,
		recurse,
		dfs,
		omit_types,
		print_help,
		omit_result,
		filter,
		filter_kind,
	},

	fn len(self: @This()) usize {
		return self.args.len;
	}
};

const arguments = [_]Arg {
	Arg{ .tag = .set_count, .short = 's', .long = "set-count",
		.args = &.{"N"},
		.desc = "How many files to compare at once. `N` must be 0 or >= 2.",
	},
	Arg{ .tag = .zero, .short = '0',
		.desc = "Sets output delimiter to `\\0`.",
	},
	Arg{ .tag = .recurse, .short = 'r', .long = "recursive",
		.desc = "Recursively compare files down sets of directories.",
	},
	Arg{ .tag = .dfs, .short = 'd', .long = "emit-dirs-on-exit",
		.desc = "Similar to depth-first-search, emit directory results only when exiting them. Needs `-r`.",
	},
	Arg{ .tag = .omit_types, .short = 'T', .long = "print-types",
		.desc = "Do not show filetype after each comparison result.",
	},
	Arg{ .tag = .omit_result, .short = 'R', .long = "omit-result",
		.desc = "Do not print results, only files."
	},
	Arg{ .tag = .filter, .short = 'f', .long = "filter",
		.args = &.{"RESULT"},
		.desc = "Filter output by `RESULT` type. Can be repeated to add more filters."
	},
	Arg{ .tag = .filter_kind, .short = 't', .long = "filter-filetype",
		.args = &.{"TYPE"},
		.desc = "Filter output by `TYPE` filetype. Can be repeated to add more filters."
	},
	Arg{ .tag = .print_help, .short = 'h', .long = "help",
		.desc = "Print this help message."
	},
};


const Options = struct {
	arena: std.mem.Allocator,
	set_count: usize = 0,
	delimiter: u8 = '\n',
	recurse: bool = false,
	dfs: bool = false,
	omit_types: bool = false,
	helping_out: bool = false,
	omit_result: bool = false,
	filterResults: ?std.AutoHashMap(Cmp.ResultTag, void) = null,
	filterKinds: ?std.AutoHashMap(Io.File.Kind, void) = null,

	const Self = @This();

	fn configure(self: *@This(), arg: Arg, params: []const []const u8) !void {
		std.debug.assert(params.len > 0);
		const len = arg.len();
		if (len > params.len - 1) return ProgramError.NotEnoughArgs;
		sw: switch (arg.tag) {
			.set_count => self.set_count = try std.fmt.parseUnsigned(u16, params[1], 10),
			.zero => self.delimiter = 0,
			.recurse => self.recurse = true,
			.dfs => self.dfs = true,
			.omit_types => self.omit_types = true,
			.print_help => self.helping_out = true,
			.omit_result => self.omit_result = true,
			.filter => {
				if (self.filterResults) |*filterResults| {
					const fields = @typeInfo(Cmp.ResultTag).@"enum".field_values;
					inline for (result_mapping, 0..) |str, i| if (std.mem.eql(u8, str, params[1])) {
						try filterResults.put(@fromBackingInt(fields[i]), {});
						break :sw;
					};
					return ProgramError.UnrecognizedFilter;
				} else {
					self.filterResults = .init(self.arena);
					continue :sw .filter;
				}
			},
			.filter_kind => {
				if (self.filterKinds) |*filterKinds| {
					const fields = @typeInfo(Io.File.Kind).@"enum".field_values;
					inline for (file_kind_mapping, 0..) |str, i| if (str[0] == params[1][0]) {
						try filterKinds.put(@fromBackingInt(fields[i]), {});
						break :sw;
					};
					return ProgramError.UnrecognizedFilter;
				} else {
					self.filterKinds = .init(self.arena);
					continue :sw .filter_kind;
				}
			},
		}
	}
};

fn printHelp(programName: []const u8) void {
	std.debug.print("Usage: \n{s} [OPTION]... FILE1 FILE2 [FILE]...\n\nOptions:\n", .{programName});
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
	std.debug.print("\nPossible RESULT names:", .{});
	for (result_mapping) |str| std.debug.print("\n    {s}", .{str});
	std.debug.print("\n\nPossible TYPE names:", .{});
	for (file_kind_mapping) |str| std.debug.print("\n    {s}", .{str});
	std.debug.print("\nTYPE can also be matched by only using the first character.\n", .{});
}

// getopts style parsing. any potential further options are ignored after seeing any non-option arguments.
// todo: --long-option=equals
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
				for (arguments) |arg| if (std.mem.eql(u8, strings[i][2..], arg.long)) {
					// print("{s}\n", .{strings[i][2..]});
					const strs: []const []const u8 = strings[i..];
					try opts.configure(arg, strs);
					i += arg.len();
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
pub fn main(init: std.process.Init) !void {
	const arena = init.arena.allocator();
	options = Options{.arena = arena};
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

	var i = try getopts(strings[1..], &options) + 1;

	if (options.helping_out) {
		printHelp(strings[0]);
		return;
	}

	std.debug.assert(strings[i..].len >= 0);
	if (strings[i..].len < 2) return ProgramError.BadArgs;
	if (options.set_count == 0) options.set_count = strings[i..].len
	else if (strings[i..].len % options.set_count != 0) return ProgramError.BadArgs;

	var stdoutbuf: [8192]u8 = undefined;
	var file_writer = Io.File.stdout().writerStreaming(io, &stdoutbuf);
	const writer = &file_writer.interface;

	const cwd = Io.Dir.cwd();
	var out: Cmp.Result = undefined;
	while (i < strings.len) : (i += options.set_count) {
		const input = .{.dir = cwd, .names = strings[i..][0..options.set_count]};
		if (options.recurse) {
			try if (options.dfs)
				iteratifier(try Cmp.iteratorInit(.{ .dirs_emit_on_exit = true }, gpa, io, input),
				writer, strings[i..])
			else
				iteratifier(try Cmp.iteratorInit(.{ .store_names = true }, gpa, io, input),
				writer, strings[i..]);
		} else {
			out = try Cmp.compare(arena, io, input);
			if (filterer(out)) {
				try printResult(writer, out, strings[i..]);
				try writer.print("{c}", .{options.delimiter});
				try writer.flush();
			}
		}
	}
}

fn iteratifier(iter: anytype, writer: *Io.Writer, strings: []const []const u8) !void {
	var iterV = @constCast(&iter);
	defer iterV.deinit();
	while (try iterV.next()) |res| {
		if (filterer(res)) {
			if (!options.omit_result) {
				try printResult(writer, res, strings);
				try writer.print(": {s}{c}", .{try iterV.nameFull(), options.delimiter});
			} else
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
			if (!options.omit_types) if (getKind(val)) |kind| {
				try writer.print(" {s}", .{file_kind_mapping[utils.enumIndex(kind)]});
			};
		}
	}
}
