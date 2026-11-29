app [target] {
	star: platform "../../roc-fuzz/platform/main.roc",
	tar: "../package/main.roc",
}

# roc-star workloads of the reader and the writer. Each workload builds its
# archive or members in `setup` (not measured) and measures one read or one
# write in `run`. Each `run` gives back its input with its result, so that the
# runner frees them after the measurement: freeing a large input (an `munmap`)
# is not a cost of the read. See "Workloads" in README.md.
#
#     roc build --debug bench/workloads.roc --output=.work/bench/workloads-1
#     .work/bench/workloads-1 bench
#     .work/bench/workloads-1 bench 'read: collect one large member'

import star.Bench
import star.Star
import tar.Tar
import "../tests/fixtures/roc-HDQnwrX2Bcm8Jsf8RMC9ZdbVGwPiqD2nCLP7Zf1osfgU.tar" as roc_bundle : List(U8)

# The chunk size of a read: the size of a chunk of a request body.
chunk_size : U64
chunk_size = 65536

# Limits high enough for each workload: a workload measures the cost, not a limit.
big_limits : Tar.Limits
big_limits = Tar.Limits.{
	max_members: 1000000,
	max_path_bytes: 1048576,
	max_total_path_bytes: 1073741824,
	max_total_size: 1073741824,
	max_collect_bytes: 1073741824,
	max_meta_bytes: 16777216,
}

skip_all : Tar.Entry -> Tar.Action
skip_all = |_| Skip

collect_all : Tar.Entry -> Tar.Action
collect_all = |_| Collect(1073741824)

# Read the archive, chunk by chunk, and give a number that depends on each
# event (so no work is optimised away).
read : List(List(U8)), (Tar.Entry -> Tar.Action) -> U64
read = |chunks, choose| {
	var $t = Tar.new(big_limits)
	var $got = 0
	for c in chunks {
		match $t.push(c, choose) {
			Ok((t2, events)) => {
				$t = t2
				for e in events {
					match e {
						Entry(entry) => {
							$got = $got + 1 + entry.path.count_utf8_bytes()
						}

						Content(_, data) => {
							$got = $got + data.len()
						}
					}
				}
			}

			Err(e) => crash Tar.err_to_str(e)
		}
	}
	match $t.finish() {
		Ok(s) => $got + s.bytes
		Err(e) => crash Tar.err_to_str(e)
	}
}

# The archive in chunks of `size` bytes.
chunked : List(U8), U64 -> List(List(U8))
chunked = |bytes, size| bytes.chunks_of(size)

create : List(Tar.Member) -> List(U8)
create = |members| match Tar.create(members) {
	Ok(bytes) => bytes
	Err(e) => crash Tar.write_err_to_str(e)
}

# `n` regular files of `size` bytes each, in a few directories.
files : U64, U64 -> List(Tar.Member)
files = |n, size| {
	var $out = List.with_capacity(n)
	var $i = 0
	while $i < n {
		$out = $out.append(Tar.file("src/d${($i % 16).to_str()}/file${$i.to_str()}.roc", List.repeat('x', size)))
		$i = $i + 1
	}
	$out
}

# A path of `len` bytes with no `/`, so the writer gives it a pax `path` record.
long_name : U64, U64 -> Str
long_name = |i, len| {
	head = "f${i.to_str()}-".to_utf8()
	Str.from_utf8(head.concat(List.repeat('a', len - U64.min(len, head.len())))) ?? "f"
}

# 100 empty files, each with a path of `len` bytes.
long_files : U64 -> List(Tar.Member)
long_files = |len| {
	var $out = []
	for i in 0.U64..<100 {
		$out = $out.append(Tar.file(long_name(i, len), []))
	}
	$out
}

# A path of `len` bytes in parts of 8 bytes ("abcdefg/"), for the path checks.
deep_path : U64 -> Str
deep_path = |len| {
	var $out = List.with_capacity(len)
	while $out.len() < len {
		$out = $out.concat("abcdefg/".to_utf8())
	}
	Str.from_utf8($out.take_first(len - 1).append('z')) ?? "z"
}

# The writer, one member at a time: the sum of the chunk sizes.
stream_write : List(Tar.Member) -> U64
stream_write = |members| {
	var $w = Tar.writer({})
	var $bytes = 0
	for m in members {
		match $w.add(m) {
			Ok(added) => {
				$w = added.writer
				$bytes = $bytes + added.chunk.len()
			}

			Err(e) => crash Tar.write_err_to_str(e)
		}
	}
	$bytes + $w.end().len()
}

# The headers below are of the test writer of fuzz/roundtrip.roc: they give
# archives that `Tar.create` does not write (many pax records, GNU `L`).
header : List(U8), U64, U8 -> List(U8)
header = |name, size, type| {
	fields = name.concat(List.repeat(0, 100 - name.len()))
		.concat(octal(0o644, 8))
		.concat(octal(0, 8))
		.concat(octal(0, 8))
		.concat(octal(size, 12))
		.concat(octal(0, 12))
		.concat(List.repeat(' ', 8))
		.append(type)
		.concat(List.repeat(0, 100))
		.concat(['u', 's', 't', 'a', 'r', 0, '0', '0'])
		.concat(List.repeat(0, 247))
	sum = fields.fold(0.U64, |acc, b| acc + b.to_u64())
	fields.take_first(148).concat(octal(sum, 7)).append(' ').concat(fields.drop_first(156))
}

octal : U64, U64 -> List(U8)
octal = |value, width| {
	var $digits = []
	var $v = value
	for _k in 0.U64..<(width - 1) {
		$digits = $digits.prepend('0' + ($v % 8).to_u8_wrap())
		$v = $v // 8
	}
	$digits.append(0)
}

pad : U64 -> List(U8)
pad = |n| List.repeat(0, (512 - n % 512) % 512)

record : Str, List(U8) -> List(U8)
record = |key, value| {
	body = [' '].concat(key.to_utf8()).concat(['=']).concat(value).concat(['\n'])
	var $n = body.len() + 1
	while $n != body.len() + $n.to_str().count_utf8_bytes() {
		$n = $n + 1
	}
	$n.to_str().to_utf8().concat(body)
}

# One member after a pax `x` header of `n` records (n - 1 ignored `comment`
# records, then its `path`).
many_records : U64 -> List(U8)
many_records = |n| {
	var $data = []
	var $i = 1
	while $i < n {
		$data = $data.concat(record("comment", "c${$i.to_str()}".to_utf8()))
		$i = $i + 1
	}
	data = $data.concat(record("path", "the/path/of/the/member.roc".to_utf8()))
	header("pax".to_utf8(), data.len(), 'x')
		.concat(data)
		.concat(pad(data.len()))
		.concat(header("short".to_utf8(), 0, '0'))
		.concat(List.repeat(0, 1024))
}

# 100 members, each after a GNU `L` header with a name of `len` bytes.
gnu_long_names : U64 -> List(U8)
gnu_long_names = |len| {
	var $out = []
	var $i = 0
	while $i < 100 {
		name = long_name($i, len).to_utf8().append(0)
		$out = $out
			.concat(header("././@LongLink".to_utf8(), name.len(), 'L'))
			.concat(name)
			.concat(pad(name.len()))
			.concat(header("short".to_utf8(), 0, '0'))
		$i = $i + 1
	}
	$out.concat(List.repeat(0, 1024))
}

# A package bundle: `main.roc`, then `n` modules of 1 to 8 KiB and a few
# large host libraries, as in a platform release.
bundle : U64 -> List(Tar.Member)
bundle = |n| {
	var $out = [Tar.file("main.roc", List.repeat('m', 263))]
	var $i = 0
	while $i < n {
		size = 1024 + ($i * 2654435761) % 7168
		$out = $out.append(Tar.file("src/Module${$i.to_str()}.roc", List.repeat('r', size)))
		$i = $i + 1
	}
	for host in ["targets/arm64mac/libhost.a", "targets/x64musl/libhost.a", "targets/x64glibc/libhost.a"] {
		$out = $out.append(Tar.file(host, List.repeat('h', 2097152)))
	}
	$out
}

# The registry job of `bench/app.roc` (mode `tarzstd` with `raw=1`, with no
# zstd): keep `main.roc` and list the paths.
registry : List(List(U8)) -> (U64, U64)
registry = |chunks| {
	var $t = Tar.new(Tar.Limits.{ max_total_size: 1073741824 })
	var $header = 0
	var $paths = []
	for c in chunks {
		match $t.push(c, |e| if (e.path == "main.roc") Collect(1048576) else Skip) {
			Ok((t2, events)) => {
				$t = t2
				for e in events {
					match e {
						Entry(entry) => {
							$paths = $paths.append(entry.path)
						}

						Content(_, data) => {
							$header = data.len()
						}
					}
				}
			}

			Err(e) => crash Tar.err_to_str(e)
		}
	}
	match $t.finish() {
		Ok(_) => ($header, $paths.len())
		Err(e) => crash Tar.err_to_str(e)
	}
}

member_sizes : List(U64)
member_sizes = [250, 500, 1000, 2000, 4000, 8000]

kib_sizes : List(U64)
kib_sizes = [256, 512, 1024, 2048, 4096, 8192]

path_sizes : List(U64)
path_sizes = [256, 512, 1024, 2048, 4096, 8192]

target = Star.suite([
	# The reader, by the number of members (512 bytes of data each).
	Bench.workload({
		name: "read: skip many small members",
		sizes: member_sizes,
		setup: |n| chunked(create(files(n, 512)), chunk_size),
		run: |chunks| (read(chunks, skip_all), chunks),
	}),
	Bench.workload({
		name: "read: collect many small members",
		sizes: member_sizes,
		setup: |n| chunked(create(files(n, 512)), chunk_size),
		run: |chunks| (read(chunks, collect_all), chunks),
	}),
	Bench.workload({
		name: "read: many small members in 100-byte chunks",
		sizes: member_sizes,
		setup: |n| chunked(create(files(n, 512)), 100),
		run: |chunks| (read(chunks, collect_all), chunks),
	}),
	Bench.workload({
		name: "read: many small members in one chunk",
		sizes: member_sizes,
		setup: |n| [create(files(n, 512))],
		run: |chunks| (read(chunks, collect_all), chunks),
	}),
	# The reader, by the size of one member in KiB.
	Bench.workload({
		name: "read: skip one large member",
		sizes: kib_sizes,
		setup: |kib| chunked(create([Tar.file("big.bin", List.repeat('b', kib * 1024))]), chunk_size),
		run: |chunks| (read(chunks, skip_all), chunks),
	}),
	Bench.workload({
		name: "read: collect one large member",
		sizes: kib_sizes,
		setup: |kib| chunked(create([Tar.file("big.bin", List.repeat('b', kib * 1024))]), chunk_size),
		run: |chunks| (read(chunks, collect_all), chunks),
	}),
	# The reader, by the length of a path (100 members), and by pax records.
	Bench.workload({
		name: "read: pax paths of 100 members",
		sizes: path_sizes,
		setup: |len| chunked(create(long_files(len)), chunk_size),
		run: |chunks| (read(chunks, skip_all), chunks),
	}),
	Bench.workload({
		name: "read: GNU long names of 100 members",
		sizes: path_sizes,
		setup: |len| chunked(gnu_long_names(len), chunk_size),
		run: |chunks| (read(chunks, skip_all), chunks),
	}),
	Bench.workload({
		name: "read: one pax header of many records",
		sizes: member_sizes,
		setup: |n| chunked(many_records(n), chunk_size),
		run: |chunks| (read(chunks, skip_all), chunks),
	}),
	# The writer.
	Bench.workload({
		name: "create: many small files",
		sizes: member_sizes,
		setup: |n| files(n, 512),
		run: |members| (create(members), members),
	}),
	Bench.workload({
		name: "writer: many small files, one chunk each",
		sizes: member_sizes,
		setup: |n| files(n, 512),
		run: |members| (stream_write(members), members),
	}),
	Bench.workload({
		name: "create: one large file",
		sizes: kib_sizes,
		setup: |kib| [Tar.file("big.bin", List.repeat('b', kib * 1024))],
		run: |members| (create(members), members),
	}),
	Bench.workload({
		name: "create: pax paths of 100 members",
		sizes: path_sizes,
		setup: |len| long_files(len),
		run: |members| (create(members), members),
	}),
	# The path checks, by the length of a path in parts of 8 bytes (at most
	# 255 bytes: a longer path is `TooLong` at once).
	Bench.workload({
		name: "check_portable_path: one deep path",
		sizes: [30, 60, 120, 240],
		setup: |len| deep_path(len),
		run: |path| (Tar.check_portable_path(path).is_ok(), path),
	}),
	# Representative jobs.
	Bench.scenario({
		name: "registry: list a 240-member bundle and keep main.roc",
		setup: || chunked(create(bundle(240)), chunk_size),
		run: |chunks| (registry(chunks), chunks),
	}),
	Bench.scenario({
		name: "read the roc bundle fixture",
		setup: || [roc_bundle],
		run: |chunks| (read(chunks, collect_all), chunks),
	}),
])
