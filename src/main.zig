const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const log = std.log;

const Cmp = @import("cmp");
const utils = @import("utils");

// TODO:
// filtering
// deleting and/or execing

const result_mapping = blk: {
	const Tag = Cmp.ResultTag;
	const info = @typeInfo(Tag);
	var out: [info.@"enum".field_values.len][]const u8 = undefined;
	for (0..info.@"enum".field_values.len) |i| out[i] = switch (@as(Tag, @fromBackingInt(info.@"enum".field_values[i]))) {
		Tag.different => "different",
		Tag.diffkind => "different type",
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
		Kind.block_device => "block device",
		Kind.character_device => "character device",
		Kind.directory => "directory",
		Kind.file => "normal",
		Kind.named_pipe => "fifo",
		Kind.sym_link => "symlink",
		Kind.unix_domain_socket => "socket",
		Kind.door => "door",
		Kind.event_port => "event port",
		else => "unknown file type"
	};
	break :blk out;
};

const ProgramError = error {
	NotEnoughArgs,
	UnrecognizedOption,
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
		print_types,
		print_help,
	},

	fn len(self: @This()) usize {
		return self.args.len;
	}
};

const arguments = [_]Arg {
	Arg{ .tag = .print_help, .short = 'h', .long = "help",
		.desc = "Print this help message." },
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
		.desc = "Similar to depth-first-search, emit directory results when exiting them.",
	},
	Arg{ .tag = .print_types, .short = 't', .long = "print-types",
		.desc = "Also show filetype after each comparison result, where possible.",
	},
};

const Options = struct {
	set_count: usize = 0,
	delimiter: u8 = '\n',
	recurse: bool = false,
	dfs: bool = false,
	print_types: bool = false,
	helping_out: bool = false,
	
	fn configure(self: *@This(), arg: Arg, params: []const []const u8) !void {
		std.debug.assert(params.len > 0);
		const len = arg.len();
		if (len > params.len - 1) return ProgramError.NotEnoughArgs;
		switch (arg.tag) {
			.set_count => self.set_count = try std.fmt.parseUnsigned(u16, params[1], 10),
			.zero => self.delimiter = 0,
			.recurse => self.recurse = true,
			.dfs => self.dfs = true,
			.print_types => self.print_types = true,
			.print_help => self.helping_out = true,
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
		std.debug.print(":\n    {s}\n", .{arg.desc});
	}
}

var options = Options{};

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

pub fn main(init: std.process.Init) !void {
	const arena: std.mem.Allocator = init.arena.allocator();
	// const gpa: std.mem.Allocator = std.heap.smp_allocator;
	const io = init.io;
	const strings = try init.minimal.args.toSlice(arena);

	var i = try getopts(strings[1..], &options) + 1;

	if (options.helping_out) {
		printHelp(strings[0]);
		return;
	}

	std.debug.assert(strings[i..].len >= 0);

	if (options.set_count == 0) options.set_count = strings[i..].len
	else if (strings[i..].len % options.set_count != 0) return ProgramError.BadArgs;

	var stdoutbuf: [8192]u8 = undefined;
	var file_writer = Io.File.stdout().writerStreaming(io, &stdoutbuf);
	const writer = &file_writer.interface;

	const printer = if (options.print_types) &makePrinter(true) else &makePrinter(false);

	if (options.set_count == 1) return ProgramError.BadArgs;

	const cwd = Io.Dir.cwd();
	var out: Cmp.Result = undefined;
	while (i < strings.len) : (i += options.set_count) {
		const input = .{.dir = cwd, .names = strings[i..][0..options.set_count]};
		if (options.recurse) {
			try if (options.dfs)
				iteratifier(try Cmp.iteratorInit(.{ .dirs_emit_on_exit = true }, arena, io, input),
				writer, printer, strings[i..])
			else
				iteratifier(try Cmp.iteratorInit(.{ .store_names = true }, arena, io, input),
				writer, printer, strings[i..]);
		} else {
			out = try Cmp.compare(arena, io, input);
			try printer(writer, out, strings[i..]);
			try writer.print("{c}", .{options.delimiter});
			try writer.flush();
		}
	}
}

fn iteratifier(iter: anytype, writer: *Io.Writer, printer: *const Printer, strings: []const []const u8) !void {
	var iterV = @constCast(&iter);
	while (try iterV.next()) |res| {
		try printer(writer, res, strings);
		// if (res == .err) try writer.print("/{s}{c}", .{try iterV.nameFull(), options.delimiter})
		// else try writer.print(": {s}{c}", .{try iterV.nameFull(), options.delimiter});
		try writer.print(": {s}{c}", .{try iterV.nameFull(), options.delimiter});
		try writer.flush();
	}
}

const Printer = fn (*Io.Writer, Cmp.Result, []const []const u8) Io.Writer.Error!void;
fn makePrinter(comptime print_types: bool) Printer {
	const s = struct {
		fn printResult(writer: *Io.Writer, res: Cmp.Result, names: []const []const u8) !void {
			std.debug.assert(names.len >= 2);
			outer: switch (res) {
				// .err => |err| try writer.print("error '{s}' for: {s}", .{@errorName(err.@"0"), names[err.@"1"]}),
				.err => |err| try writer.print("error -- {s}", .{@errorName(err.@"0")}),
				else => |val| {
					try writer.print("{s}", .{result_mapping[utils.enumIndex(res)]});
					if (print_types) {
						const kind: Io.File.Kind = switch (val) {
							.same => val.same,
							.different => val.different,
							.incomparable => val.incomparable,
							.link => val.link,
							else => break :outer,
						};
						try writer.print(" -- {s}", .{file_kind_mapping[utils.enumIndex(kind)]});
					}
				}
			}
		}
	};
	return s.printResult;
}
